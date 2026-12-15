#!/usr/bin/env python3
"""SSP 本機唯讀知識預覽；僅綁定 localhost。"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import secrets
import stat
import sys
from threading import Timer
from http import HTTPStatus
from http.cookies import SimpleCookie
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any
from urllib.parse import parse_qs, urlsplit

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "python"))

from knowledge_preview_note import KnowledgePreviewNote
from knowledge_batch_reader import BatchRejected, KnowledgeBatchReader


class PreviewRejected(ValueError):
    """收據、資料格式或角色可見範圍不符。"""


ROLES = {
    "company": "一般同事", "product": "SSP 產品", "engineering": "SSP 工程",
    "operations": "SSP 維運", "finance": "財務結算", "payout-decision": "補發決策",
}


def _private_bytes(directory: Path, name: str, limit: int = 10 * 1024 * 1024) -> bytes:
    path = directory / name
    try:
        info = path.lstat()
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid()
                or info.st_mode & 0o077 or info.st_size > limit):
            raise PreviewRejected("預覽檔案權限或大小不符")
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
        with os.fdopen(fd, "rb") as handle:
            current = os.fstat(handle.fileno())
            if (current.st_ino != info.st_ino or current.st_dev != info.st_dev
                    or not stat.S_ISREG(current.st_mode) or current.st_uid != os.geteuid()
                    or current.st_mode & 0o077 or current.st_size > limit):
                raise PreviewRejected("預覽檔案讀取期間已變更")
            raw = handle.read(limit + 1)
            if len(raw) > limit or os.fstat(handle.fileno()).st_size != current.st_size:
                raise PreviewRejected("預覽檔案讀取期間已變更")
            return raw
    except OSError as error:
        raise PreviewRejected("預覽檔案無法回讀") from error


def _decode(raw: bytes) -> dict[str, Any]:
    try:
        value = json.loads(raw.decode("utf-8"))
    except (UnicodeError, ValueError) as error:
        raise PreviewRejected("預覽 JSON 格式不符") from error
    if not isinstance(value, dict):
        raise PreviewRejected("預覽 JSON 格式不符")
    return value


class PreviewData:
    """啟動時核對同一份本機快照，處理請求時不寫檔。"""

    def __init__(self, rows: list[dict[str, Any]], audiences: dict[str, Any]) -> None:
        if not isinstance(rows, list) or not isinstance(audiences, dict):
            raise PreviewRejected("預覽資料格式不符")
        self.audiences = audiences
        self.rows: dict[str, dict[str, Any]] = {}
        try:
            seen: set[str] = set()
            for row in rows:
                if not isinstance(row, dict) or not isinstance(row.get("id"), str):
                    raise PreviewRejected("預覽知識識別不符")
                row_id = row["id"]
                if row_id in seen:
                    raise PreviewRejected("預覽知識識別重複")
                seen.add(row_id)
                if row_id not in audiences:
                    continue
                if (row.get("scope") != "SSP" or row.get("state") != "APPROVED"
                        or not isinstance(row.get("aspects"), list) or not row["aspects"]):
                    raise PreviewRejected("已授權知識的版本或狀態不符")
                self.rows[row_id] = row
            if not all(isinstance(key, str) and isinstance(policy, dict)
                       and isinstance(policy.get("readers"), list)
                       and isinstance(policy.get("aspects"), dict)
                       for key, policy in audiences.items()):
                raise PreviewRejected("角色可見範圍格式不符")
            if set(self.rows) != set(audiences):
                raise PreviewRejected("已授權知識缺少同版原件")
        except (KeyError, TypeError) as error:
            raise PreviewRejected("預覽資料格式不符") from error

    @classmethod
    def load(cls, directory: Path) -> PreviewData:
        directory = Path(directory)
        try:
            info = directory.lstat()
            if (not stat.S_ISDIR(info.st_mode) or info.st_uid != os.geteuid()
                    or info.st_mode & 0o077):
                raise PreviewRejected("預覽目錄權限不符")
            knowledge = _private_bytes(directory, "knowledge.json")
            policy = _private_bytes(directory, "preview-audiences.json")
            receipt = _decode(_private_bytes(directory, "receipt.json", 1024 * 1024))
            if [receipt.get("status"), receipt.get("published"), receipt.get("preview_sha256"),
                    receipt.get("audiences_sha256")] != [
                "LOCAL_PREVIEW_VERIFIED", False, hashlib.sha256(knowledge).hexdigest(),
                hashlib.sha256(policy).hexdigest(),
            ]:
                raise PreviewRejected("KM 預覽資料與驗收收據不符")
            parsed_policy = _decode(policy)
            if [parsed_policy.get("mode"), parsed_policy.get("published")] != ["LOCAL_PREVIEW", False]:
                raise PreviewRejected("KM 可見範圍設定不符")
            parsed_knowledge = _decode(knowledge)
            data = cls(parsed_knowledge["records"], parsed_policy["audiences"])
            data.receipt = receipt
            return data
        except (KeyError, TypeError, OSError) as error:
            raise PreviewRejected("KM 預覽資料格式不符") from error

    def get(self, row_id: str, role: str) -> dict[str, Any] | None:
        if role not in ROLES:
            raise PreviewRejected("無效的預覽角色")
        row = self.rows.get(row_id)
        if row is None or row_id not in self.audiences:
            return None
        access = KnowledgePreviewNote.access(self.audiences, role)
        try:
            if not access["readable_knowledge"](row_id):
                return None
            visible = {**row, "aspects": [aspect for aspect in row["aspects"]
                      if access["readable_aspect"](row_id, aspect["id"])]}
            return KnowledgePreviewNote.project(visible, role)
        except (KeyError, TypeError, ValueError) as error:
            raise PreviewRejected("角色投影資料格式不符") from error

    def records(self, role: str) -> list[dict[str, Any]]:
        return [note for row_id in self.audiences if (note := self.get(row_id, role)) is not None]


TOPICS = {
    "Prebid 競價 CPM 與報表金額": ((r"prebid", r"cpm|競價|底價|報表"),
                              (r"出價|競價|版位底價|cpm", r"報表金額|帳上金額|報表.*對不上")),
    "Teads channel 空白與下拉清單缺項": ((r"teads", r"channel|下拉|選項|匯入"),
                                     (r"channel|下拉|選過的選項|選過的項目", r"空白|選不到|缺項|消失|沒保留|不見|少了")),
    "第三方計費與分潤查核": ((r"第三方|criteo", r"計費|分潤|結算|補發"),
                        (r"停收|恢復收費|重新扣款|又開始扣款|停扣", r"分成|分潤|月結|結算|補發")),
    "請款報表的營業稅額欄": ((r"營業稅", r"請款|報表|欄位|計算|驗算|怎麼算|如何算"),
                       (r"稅額|稅金", r"未稅金額|未稅小計|稅前金額|稅前小計")),
    "網站申請通知信寄送失敗": ((r"網站申請|申請網站", r"通知信|通知郵件|確認信"),
                         (r"網站|站台|網址", r"(?:送出|提交|新增|登記).{0,24}(?:沒|未|沒有|收不到).{0,12}(?:信|郵件)")),
}
FOLLOW_UP = re.compile(r"\A(?:那麼?|所以)?[，,\s]*(?:接下來)?(?:要|該|可以)?(?:怎麼|如何)"
                       r"(?:處理|做|查|排查|確認|核對|驗算|辦)(?:呢|嗎)?[？?。！!]*\Z")
CLAUSES = re.compile(r"[；;。！？?!\n]+|[，,]\s*(?:還有|同時|以及)|[，,]?\s*(?:另外|順便|也想問|再問)")
NOTE_PATH = re.compile(r"/knowledge-note/([a-f0-9-]+)\.md\Z")
STATIC = {"/": ("index.html", "text/html"), "/preview.css": ("preview.css", "text/css"),
          "/preview.js": ("preview.js", "text/javascript"),
          "/batch.css": ("batch.css", "text/css"), "/batch.js": ("batch.js", "text/javascript")}
COOKIE = "cjira_knowledge_preview_role"
BATCH_NOTE_PATH = re.compile(r"/batch/knowledge-note/([a-z0-9-]+)\.md\Z")


class _BatchStore:
    """只供批次讀取器在記憶體核對原件；HTTP 永不回傳此字典。"""

    def __init__(self, data: PreviewData) -> None:
        self.data = data

    def get(self, *, id: str, scope: str) -> dict[str, Any]:
        if scope != "SSP" or id not in self.data.rows:
            raise BatchRejected("找不到資料")
        return self.data.rows[id]


def matching_titles(question: str) -> list[str]:
    """各子問句分別配對兩組線索，保留問題內出現順序。"""
    titles: list[str] = []
    for clause in CLAUSES.split(question):
        matches = []
        for title, rules in TOPICS.items():
            starts = []
            for patterns in rules:
                hits = [re.search(pattern, clause, re.I) for pattern in patterns]
                if all(hits):
                    starts.append(min(hit.start() for hit in hits if hit is not None))
            if starts:
                matches.append((min(starts), title))
        for _, title in sorted(matches):
            if title not in titles:
                titles.append(title)
    return titles


class PreviewServer(ThreadingHTTPServer):
    """固定 loopback 和每次啟動的角色 token。"""

    daemon_threads = True
    allow_reuse_address = False

    def __init__(self, port: int, data: PreviewData, assets: Path,
                 batch_directory: Path | None = None) -> None:
        self.data = data
        if not hasattr(data, "receipt"):
            raise PreviewRejected("KM 預覽缺少已核對收據")
        batch_directory = batch_directory or (HERE.parents[2] / ".work" / "artifacts"
                                               / "company-knowledge" / "ssp-100-question-flow.EDALNZ")
        self.batch_reader = KnowledgeBatchReader.load(batch_directory, data.receipt,
                                                       store=_BatchStore(data), audiences=data.audiences)
        self.batch_template = assets.joinpath("batch.html").read_text(encoding="utf-8")
        if self.batch_template.count("__BATCH_PAYLOAD__") != 1:
            raise PreviewRejected("批次頁樣板格式不符")
        self.static = {path: (assets.joinpath(name).read_bytes(), content_type)
                       for path, (name, content_type) in STATIC.items()}
        self.role_tokens = {role: secrets.token_hex(32) for role in ROLES}
        super().__init__(("127.0.0.1", port), PreviewHandler)
        self.authority = f"127.0.0.1:{self.server_port}"
        self.origin = f"http://{self.authority}"


class PreviewHandler(BaseHTTPRequestHandler):
    server: PreviewServer

    def log_message(self, format: str, *args: object) -> None:
        """避免將預覽問題寫入預設 stderr 紀錄。"""

    def do_GET(self) -> None:
        self._dispatch()

    def do_POST(self) -> None:
        self._dispatch()

    def do_HEAD(self) -> None:
        self._dispatch()

    def _reply(self, status: int, body: bytes = b"", content_type: str = "text/plain",
               headers: dict[str, str] | None = None) -> None:
        self.send_response(status)
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "same-origin")
        self.send_header("Content-Security-Policy", "default-src 'self'; frame-ancestors 'none'; base-uri 'none'")
        self.send_header("Content-Type", f"{content_type}; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        for key, value in (headers or {}).items():
            self.send_header(key, value)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def _json(self, status: int, value: dict[str, object], headers: dict[str, str] | None = None) -> None:
        self._reply(status, json.dumps(value, ensure_ascii=False).encode("utf-8"), "application/json", headers)

    def _params(self, query: str) -> dict[str, str]:
        if self.command == "POST":
            if self.headers.get("Content-Type", "").split(";", 1)[0] != "application/x-www-form-urlencoded":
                raise ValueError("表單格式不符")
            size = int(self.headers.get("Content-Length", "-1"))
            if size < 0 or size > 8192 or self.headers.get("Transfer-Encoding"):
                raise ValueError("表單大小不符")
            query = self.rfile.read(size).decode("utf-8", "strict")
        parsed = parse_qs(query, keep_blank_values=True, strict_parsing=False, max_num_fields=20)
        if any(len(values) != 1 for values in parsed.values()):
            raise ValueError("重複參數")
        return {key: values[0] for key, values in parsed.items()}

    def _role(self) -> str:
        jar = SimpleCookie()
        try:
            jar.load(self.headers.get("Cookie", ""))
        except Exception:
            return "company"
        token = jar[COOKIE].value if COOKIE in jar else ""
        return next((role for role, value in self.server.role_tokens.items() if secrets.compare_digest(token, value)),
                    "company")

    def _dispatch(self) -> None:
        path = urlsplit(self.path)
        route = path.path
        expected = "POST" if route in ("/api/answer", "/api/role") else "GET"
        if self.headers.get("Host") != self.server.authority:
            self._reply(HTTPStatus.FORBIDDEN)
            return
        if self.command != expected:
            self._reply(HTTPStatus.METHOD_NOT_ALLOWED, headers={"Allow": expected})
            return
        role = self._role()
        try:
            if route in self.server.static:
                body, content_type = self.server.static[route]
                self._reply(200, body, content_type)
            elif route == "/api/role":
                if self.headers.get("Origin") != self.server.origin:
                    self._reply(HTTPStatus.FORBIDDEN)
                    return
                chosen = self._params(path.query).get("role")
                if chosen not in ROLES:
                    self._json(400, {"error": "無效的預覽角色"})
                else:
                    cookie = f"{COOKIE}={self.server.role_tokens[chosen]}; Path=/; HttpOnly; SameSite=Strict"
                    self._json(200, {"role": chosen}, {"Set-Cookie": cookie})
            elif route == "/api/preview":
                self._json(200, {"roles": ROLES, "role": role, "records": self.server.data.records(role),
                                 "batch_graph": self.server.batch_reader is not None})
            elif route == "/api/answer":
                params = self._params(path.query)
                question = params.get("question", "")
                if not question.strip() or len(question) > 500:
                    self._json(400, {"error": "請輸入 1 至 500 字的問題"})
                    return
                follow_up = bool(FOLLOW_UP.fullmatch(question.strip()))
                if follow_up:
                    previous = params.get("previous_question", "")
                    question = previous if len(previous) <= 500 else ""
                records = {note["title"]: note for note in self.server.data.records(role)}
                results = [records[title] for title in matching_titles(question) if title in records]
                payload: dict[str, object] = {"status": "CITED_RESULTS" if results else "NO_TRUSTED_ANSWER",
                                              "results": results}
                if follow_up:
                    payload["follow_up"] = True
                self._json(200, payload)
            elif match := NOTE_PATH.fullmatch(route):
                note = self.server.data.get(match[1], role)
                if note:
                    self._reply(200, KnowledgePreviewNote.markdown(note).encode("utf-8"), "text/plain")
                else:
                    self._reply(404, "找不到資料".encode("utf-8"), "text/plain")
            elif route == "/batch" or route.startswith("/batch/"):
                reader = self.server.batch_reader
                if reader is None:
                    self._json(503, {"error": "批次資料未通過本機版本核對"})
                    return
                params = self._params(path.query)
                if route == "/batch" and "view" not in params:
                    self._reply(303, headers={"Location": "/batch?view=overview&dimension=3d"})
                    return
                projected = reader.project(role)
                notes = projected["concept_notes"]
                if match := BATCH_NOTE_PATH.fullmatch(route):
                    note = notes.get(match[1])
                    self._reply(200 if note else 404,
                                (note["markdown"] if note else "找不到資料").encode("utf-8"),
                                "text/plain")
                elif (route == "/batch" and params.get("view") in ("overview", "knowledge")
                      and ("knowledge" not in params or params["knowledge"] in notes)):
                    payload = json.dumps({"roles": ROLES, "role": role, **projected},
                                         ensure_ascii=False, allow_nan=False).replace("<", "\\u003c")
                    body = self.server.batch_template.replace("__BATCH_PAYLOAD__", payload).encode("utf-8")
                    self._reply(200, body, "text/html")
                else:
                    self._reply(404)
            elif route == "/favicon.ico":
                self._reply(204)
            else:
                self._reply(404)
        except (PreviewRejected, BatchRejected, KeyError, TypeError):
            self._json(500, {"error": "目前無法讀取 KM 預覽資料"})
        except (ValueError, UnicodeError):
            self._json(400, {"error": "請求格式不符"})


def main() -> int:
    parser = argparse.ArgumentParser(description="本機知識預覽")
    parser.add_argument("port", nargs="?", type=int, default=8765)
    args = parser.parse_args()
    if not 0 <= args.port <= 65535:
        parser.error("連接埠須為 0 至 65535")
    preview = HERE.parents[2] / ".work" / "artifacts" / "company-knowledge" / "f04a14-preview"
    try:
        data = PreviewData.load(preview)
        with PreviewServer(args.port, data, HERE.parent / "preview") as server:
            deadline = Timer(7200, server.shutdown)
            deadline.daemon = True
            deadline.start()
            print(f"{server.origin}/", flush=True)
            try:
                server.serve_forever(poll_interval=0.2)
            finally:
                deadline.cancel()
    except (PreviewRejected, BatchRejected, OSError, UnicodeError) as error:
        print(f"預覽無法啟動：{error}", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
