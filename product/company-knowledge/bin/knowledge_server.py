#!/usr/bin/env python3
"""以現有 Python Store 與公司 CUA 接點提供知識查用入口。"""

from __future__ import annotations

import argparse
import ipaddress
import json
import re
import ssl
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "python"))
from company_host import CompanyHost, HostRejected
from company_store import CompanyStore, StoreRejected
from knowledge_retrieval import RetrievalRejected
from synthetic_model import _constant, _pairs


class CompanyHandler(BaseHTTPRequestHandler):
    """身分取自可信 CUA，JSON 僅提供查用內容與原案例識別。"""

    protocol_version = "HTTP/1.0"
    server_version = "CompanyKnowledge"

    def log_message(self, *_args):
        # 避免 URL 的查詢、來源或憑證進入通用 HTTP log。
        pass

    def _reply(self, status, payload):
        body = json.dumps(payload, ensure_ascii=False, allow_nan=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        self._dispatch(False)

    def do_POST(self):
        self._dispatch(True)

    def _dispatch(self, post):
        try:
            if len(self.headers.get_all("Authorization", [])) != 1:
                raise HostRejected(401, "UNAUTHENTICATED")
            host = self.server.host
            principal = host.authority.authenticate(self.headers["Authorization"])
            url = urlsplit(self.path)
            params = parse_qs(url.query, keep_blank_values=True, errors="strict")
            if post:
                actions = {"/api/query": host.query, "/api/usage-report": host.report,
                           "/api/usage-evaluation": host.evaluate}
                if url.path not in actions or params or self.headers.get("Transfer-Encoding"):
                    raise ValueError("請求路徑或傳輸格式無效")
                if len(self.headers.get_all("Content-Length", [])) != 1:
                    raise ValueError("內容長度無效")
                size = int(self.headers["Content-Length"])
                if (self.headers.get_content_type() != "application/json"
                        or self.headers.get_content_charset("utf-8").lower() != "utf-8") or not 0 < size <= 32768:
                    raise ValueError("請求格式無效")
                raw = self.rfile.read(size)
                if len(raw) != size:
                    raise ValueError("請求不完整")
                payload = json.loads(raw, object_pairs_hook=_pairs, parse_constant=_constant)
                result = actions[url.path](principal, payload)
            elif url.path == "/api/session" and not params:
                result = {"identity": principal.account_id, "scope": host.scope,
                          "identity_basis": host.identity_basis}
            elif url.path == "/retrieve" and set(params) == {"q"} and len(params["q"]) == 1:
                result = host.retrieve(principal, params["q"][0])
            elif url.path == "/api/usage":
                if set(params) - {"status"} or "status" in params and (
                        len(params["status"]) != 1 or params["status"][0] not in ("PENDING", "COMPLETE")):
                    raise ValueError("待回報清單參數無效")
                result = host.usage(principal, params.get("status", [None])[0])
            elif match := re.fullmatch(r"/knowledge/([0-9a-f-]{36})", url.path):
                values = params.get("revision", [])
                if set(params) != {"revision"} or len(values) != 1 or not re.fullmatch(r"[1-9][0-9]{0,8}", values[0]):
                    raise ValueError("需指定精確核准版本")
                result = host.get(principal, match[1], int(values[0]))
            elif match := re.fullmatch(r"/api/usage-reference/([0-9a-f-]{36})", url.path):
                if params:
                    raise ValueError("引用參數無效")
                result = host.references(principal, match[1])
            else:
                self._reply(404, {"status": "NOT_FOUND"})
                return
        except HostRejected as error:
            self._reply(error.status, {"status": error.code})
            return
        except StoreRejected as error:
            # 原 Store 以 cause 保留 I/O 故障；業務拒絕仍不洩漏案件是否存在。
            if isinstance(error.__cause__, OSError):
                self._reply(503, {"status": "SERVICE_UNAVAILABLE", "outcome_unknown": error.outcome_unknown})
            else:
                self._reply(404, {"status": "NOT_FOUND"})
            return
        except RetrievalRejected:
            self._reply(503, {"status": "SERVICE_UNAVAILABLE"})
            return
        except (ValueError, UnicodeError, RecursionError):
            self._reply(400, {"status": "INVALID_REQUEST"})
            return
        except (OSError, AttributeError, KeyError, TypeError):
            self._reply(503, {"status": "SERVICE_UNAVAILABLE"})
            return
        self._reply(200, result)


class CompanyServer(HTTPServer):
    """每次只處理一個有界請求，沿 Store 原子鎖維持單一正式寫入。"""

    connection_timeout = 30

    def get_request(self):
        connection, address = super().get_request()
        connection.settimeout(self.connection_timeout)
        try:
            if isinstance(connection, ssl.SSLSocket):
                connection.do_handshake()
        except OSError:
            connection.close()
            raise
        return connection, address


def main(argv=None, *, authority=None, evaluation_client=None, evaluation_model=None, evaluation_authorize=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--store", type=Path, required=True)
    parser.add_argument("--scope", required=True)
    parser.add_argument("--tokenizer", type=Path, required=True)
    parser.add_argument("--listen", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--tls-cert", type=Path)
    parser.add_argument("--tls-key", type=Path)
    args = parser.parse_args(argv)
    if not 0 <= args.port <= 65535:
        parser.error("連接埠須為 0 至 65535")
    try:
        address = ipaddress.ip_address(args.listen)
        if address.version != 4:
            parser.error("目前監聽位置須為 IPv4")
        loopback = address.is_loopback
    except ValueError:
        parser.error("監聽位置須為明確 IP")
    if bool(args.tls_cert) != bool(args.tls_key) or not loopback and args.tls_cert is None:
        parser.error("公司網路監聽須同時提供 TLS certificate 與 private key")
    if authority is None:
        print("公司 CUA 接點待工程師接入；測試請由驗收程式注入假資料 authority", file=sys.stderr)
        return 2
    try:
        from tokenizers import Tokenizer
        store = CompanyStore(args.store)
        # 唯讀驗既有原件，啟動不播種合成資料。
        store.approved_revisions(scope=args.scope)
        host = CompanyHost(store, scope=args.scope, tokenizer=Tokenizer.from_file(str(args.tokenizer)),
                           authority=authority, evaluation_client=evaluation_client, evaluation_model=evaluation_model,
                           evaluation_authorize=evaluation_authorize)
        with CompanyServer((args.listen, args.port), CompanyHandler) as server:
            server.host = host
            if args.tls_cert:
                context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
                context.minimum_version = ssl.TLSVersion.TLSv1_2
                context.load_cert_chain(args.tls_cert, args.tls_key)
                server.socket = context.wrap_socket(server.socket, server_side=True, do_handshake_on_connect=False)
            print(json.dumps({"status": "READY", "address": server.server_address,
                              "scope": args.scope, "identity_provider": host.identity_basis}), flush=True)
            server.serve_forever()
    except (OSError, ValueError, StoreRejected):
        print("公司服務無法開啟，請核對私有 Store、tokenizer 及 TLS 設定", file=sys.stderr)
        return 2
    except KeyboardInterrupt:
        return 0
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
