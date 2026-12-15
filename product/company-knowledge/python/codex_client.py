"""既有一次性 Codex CLI adapter；僅使用 stdlib，不重試或切換模型。"""

import errno
import json
import math
import os
import re
import selectors
import signal
import subprocess
import tempfile
import time


LIMIT = 2 * 1024 * 1024
STDERR_LIMIT = 8192
MAX_SAFE_INTEGER = (1 << 53) - 1
CHILD_ENV_KEYS = ("HOME", "PATH", "TMPDIR", "USER", "LOGNAME", "LANG",
                  "LC_ALL", "LC_CTYPE", "CODEX_HOME")
COUNTS = ("input_tokens", "cached_input_tokens", "output_tokens")
CATEGORIES = {"MODEL_UNAVAILABLE", "AUTHENTICATION", "RATE_LIMIT", "CLI_CONFIGURATION",
              "REQUEST_REJECTED", "NETWORK", "UNKNOWN"}
FAILURES = {"CODEX_EXIT_FAILED", "CODEX_PROCESS_FAILED", "CODEX_TIMEOUT",
            "CODEX_EVENTS_TOO_LARGE", "CODEX_EVENTS_INVALID", "CODEX_MODEL_MISMATCH",
            "CODEX_THREAD_INVALID", "CODEX_EVENT_ORDER_INVALID", "CODEX_TOOL_EVENT_REJECTED",
            "CODEX_FINAL_INVALID", "CODEX_USAGE_INVALID", "CODEX_TURN_FAILED",
            "CODEX_UNKNOWN_EVENT_REJECTED", "CODEX_INCOMPLETE"}


class CodexUnavailable(ValueError):
    """固定錯誤碼與可保存 evidence；不把例外原文帶給 caller。"""

    def __init__(self, reason, evidence=None):
        super().__init__(reason if reason in FAILURES else "CODEX_PROCESS_FAILED")
        self.evidence = evidence or {}
        self.response = self.evidence


def _identifier(value):
    return isinstance(value, str) and re.fullmatch(r"[a-zA-Z0-9_-]{1,256}", value) is not None


def _model(value):
    return isinstance(value, str) and re.fullmatch(r"[a-zA-Z0-9_.:-]{1,256}", value) is not None


def _integer(value):
    return type(value) is int and 0 <= value <= MAX_SAFE_INTEGER


def _counts(usage):
    if not isinstance(usage, dict):
        return {}, None
    raw = {key: value for key, value in usage.items()
           if isinstance(key, str) and re.fullmatch(r"[a-z_]{1,64}", key) and _integer(value)}
    valid = all(key in raw for key in COUNTS) and raw[COUNTS[1]] <= raw[COUNTS[0]]
    return raw, {key: raw[key] for key in COUNTS} if valid else None


def _category(text):
    """只回傳沿用的固定類別，原文不離開記憶體。"""
    for pattern, category in (
        (r"model.{0,180}(?:not supported|not found|does not exist|not available)|unsupported.{0,50}model|model_not_found", "MODEL_UNAVAILABLE"),
        (r"401|403|unauthorized|forbidden|authentication|log.?in|access token|token.{0,30}expired", "AUTHENTICATION"),
        (r"429|rate.?limit|quota|usage.?limit|insufficient.?credit", "RATE_LIMIT"),
        (r"unexpected argument|unknown feature|invalid.{0,30}config|unrecognized.{0,30}option", "CLI_CONFIGURATION"),
        (r"400|422|invalid.{0,30}schema|invalid_request|unsupported.{0,30}parameter|bad request", "REQUEST_REJECTED"),
        (r"socket|timeout|TLS|certificate|resolv|connect|502|503|504|transport|websocket|stream", "NETWORK"),
    ):
        if re.search(pattern, text, re.IGNORECASE):
            return category
    return "UNKNOWN"


def _event(line):
    """重複 JSON key 也拒絕，避免不同讀取者對證據有不同解讀。"""
    def pairs(items):
        result = {}
        for key, value in items:
            if key in result:
                raise ValueError("CODEX_EVENTS_INVALID")
            result[key] = value
        return result

    value = json.loads(line, object_pairs_hook=pairs)
    if not isinstance(value, dict):
        raise ValueError("CODEX_EVENTS_INVALID")
    return value


def _diagnostic(raw):
    """失敗仍保存觀測用量；排除 final、reasoning 與任意錯誤原文。"""
    result = {"runtime_events": "", "runtime_item_types": [], "runtime_warnings": [],
              "runtime_warning_count": 0, "response_id_source": "codex_runtime_thread_item"}
    if not isinstance(raw, bytes):
        return result
    thread_id = item_id = None
    events = []
    for line in raw[:LIMIT].splitlines():
        try:
            event = _event(line)
        except (ValueError, UnicodeError, RecursionError):
            continue
        kind = event.get("type")
        safe = None
        if kind == "thread.started" and _identifier(event.get("thread_id")):
            thread_id = event["thread_id"]
            safe = {"type": kind, "thread_id": thread_id}
        elif kind in ("item.started", "item.updated", "item.completed"):
            item = event.get("item")
            if not isinstance(item, dict):
                continue
            item_type = item.get("type")
            safe_type = item_type if item_type in ("reasoning", "agent_message", "error") else "REJECTED"
            if safe_type not in result["runtime_item_types"]:
                result["runtime_item_types"].append(safe_type)
            if kind == "item.completed" and _identifier(item.get("id")):
                if item_type == "agent_message":
                    item_id = item["id"]
                    safe = {"type": kind, "item": {"type": item_type, "id": item_id}}
                elif item_type == "error":
                    category = (_category(item["message"]) if isinstance(item.get("message"), str)
                                else item.get("category"))
                    category = category if isinstance(category, str) and category in CATEGORIES else "UNKNOWN"
                    warning = {"id": item["id"], "category": category}
                    if warning not in result["runtime_warnings"]:
                        result["runtime_warnings"].append(warning)
                    safe = {"type": kind, "item": {"type": "error", **warning}}
        elif kind == "turn.completed":
            raw_counts, counts = _counts(event.get("usage"))
            if raw_counts:
                result["raw_usage"] = raw_counts
            if counts is not None:
                result["usage"] = counts
            safe = {"type": kind, "usage": raw_counts}
        elif kind in ("turn.started", "turn.failed", "error"):
            safe = {"type": kind}
        if _model(event.get("model")):
            result["response_model"] = event["model"]
            result["response_model_source"] = "codex_runtime_event"
        if safe:
            events.append(safe)
    result["runtime_warning_count"] = len({item["id"] for item in result["runtime_warnings"]})
    result["runtime_events"] = "".join(json.dumps(event, separators=(",", ":")) + "\n" for event in events)
    if thread_id and item_id:
        result["response_id"] = f"{thread_id}:{item_id}"
    return result


def _parse(raw, model):
    if not isinstance(raw, bytes) or len(raw) > LIMIT:
        raise CodexUnavailable("CODEX_EVENTS_INVALID")
    thread_id = final = usage = None
    started = completed = runtime_model = False
    items = {}
    for line in raw.splitlines():
        try:
            event = _event(line)
        except (ValueError, UnicodeError, RecursionError):
            raise CodexUnavailable("CODEX_EVENTS_INVALID") from None
        if "model" in event:
            if event["model"] != model:
                raise CodexUnavailable("CODEX_MODEL_MISMATCH")
            runtime_model = True
        kind = event.get("type")
        if kind in ("turn.failed", "error"):
            raise CodexUnavailable("CODEX_TURN_FAILED")
        if kind == "thread.started":
            if thread_id or started or not _identifier(event.get("thread_id")):
                raise CodexUnavailable("CODEX_THREAD_INVALID")
            thread_id = event["thread_id"]
        elif kind == "turn.started":
            if not thread_id or started or completed:
                raise CodexUnavailable("CODEX_EVENT_ORDER_INVALID")
            started = True
        elif kind in ("item.started", "item.updated", "item.completed"):
            item = event.get("item")
            if not isinstance(item, dict) or item.get("type") not in ("reasoning", "agent_message", "error"):
                raise CodexUnavailable("CODEX_TOOL_EVENT_REJECTED")
            # 原生 CLI 可先發 warning，再發 turn.started；只放寬 error item。
            warning = item["type"] == "error"
            if (not thread_id or completed or (not warning and (not started or final is not None))):
                raise CodexUnavailable("CODEX_EVENT_ORDER_INVALID")
            item_id, item_type = item.get("id"), item["type"]
            if not _identifier(item_id):
                raise CodexUnavailable("CODEX_EVENTS_INVALID")
            previous = items.get(item_id)
            if previous and (previous[0] != item_type or previous[1] == "item.completed"):
                raise CodexUnavailable("CODEX_EVENT_ORDER_INVALID")
            if ((kind == "item.started" and previous) or (kind == "item.updated" and not previous)):
                raise CodexUnavailable("CODEX_EVENT_ORDER_INVALID")
            items[item_id] = (item_type, kind)
            if kind == "item.completed" and item_type == "agent_message":
                if not isinstance(item.get("text"), str) or not item["text"].strip():
                    raise CodexUnavailable("CODEX_FINAL_INVALID")
                final = item
        elif kind == "turn.completed":
            if not started or completed or final is None or any(value[1] != "item.completed" for value in items.values()):
                raise CodexUnavailable("CODEX_EVENT_ORDER_INVALID")
            _, usage = _counts(event.get("usage"))
            if usage is None:
                raise CodexUnavailable("CODEX_USAGE_INVALID")
            completed = True
        else:
            raise CodexUnavailable("CODEX_UNKNOWN_EVENT_REJECTED")
    if not completed:
        raise CodexUnavailable("CODEX_INCOMPLETE")
    return {**_diagnostic(raw), "text": final["text"], "usage": usage,
            "response_id": f"{thread_id}:{final['id']}", "response_model": model,
            "response_model_source": "codex_runtime_event" if runtime_model else "requested_config",
            "model": model, "model_source": "runtime_event" if runtime_model else "requested_config"}


def _metadata(metadata):
    """runner 的 metadata 也只接納固定列舉，不能夾帶任意文字。"""
    result = {}
    if not isinstance(metadata, dict):
        return {"cleanup_status": "FAILED_UNCONFIRMED", "process_reap_status": "PENDING"}
    for key, allowed in (
        ("failure_reason", FAILURES), ("failure_category", CATEGORIES),
        ("cleanup_status", {"CONFIRMED", "FAILED_UNCONFIRMED"}),
        ("process_reap_status", {"REAPED", "PENDING", "NOT_STARTED"}),
        ("cleanup_error_code", {"EPERM", "IO_ERROR", "SYSTEM_ERROR", "WAIT_TIMEOUT"}),
    ):
        value = metadata.get(key)
        if isinstance(value, str) and value in allowed:
            result[key] = value
    if result.get("process_reap_status") == "PENDING":
        result.update(cleanup_status="FAILED_UNCONFIRMED")
        result.setdefault("cleanup_error_code", "WAIT_TIMEOUT")
    result.setdefault("cleanup_status", "FAILED_UNCONFIRMED")
    result.setdefault("process_reap_status", "PENDING")
    return result


def _cleanup(process, selector):
    """只終止 start_new_session 建立的自有 PGID，等待與回收都有期限。"""
    result = {"cleanup_status": "CONFIRMED", "process_reap_status": "NOT_STARTED"}

    def failed(error):
        result["cleanup_status"] = "FAILED_UNCONFIRMED"
        result.setdefault("cleanup_error_code", "EPERM" if getattr(error, "errno", None) == errno.EPERM
                          else "IO_ERROR" if isinstance(error, OSError) else "SYSTEM_ERROR")

    if process is not None:
        for sig in (signal.SIGTERM, signal.SIGKILL):
            try:
                os.killpg(process.pid, sig)
            except ProcessLookupError:
                break
            except OSError as error:
                if error.errno == errno.EPERM:
                    # 原生守衛可能在 group 已消失時回 EPERM；僅 ESRCH 能解除。
                    try:
                        os.killpg(process.pid, 0)
                    except ProcessLookupError:
                        break
                    except OSError:
                        pass
                failed(error)
            if sig == signal.SIGTERM:
                time.sleep(0.05)
                # 非阻塞回收已退出 leader，避免 zombie 造成下一次 killpg 的 EPERM；
                # 即使 leader 退出，仍繼續清理同組 descendant。
                try:
                    process.poll()
                except OSError as error:
                    failed(error)
        try:
            process.wait(timeout=0.2)
            result["process_reap_status"] = "REAPED"
        except subprocess.TimeoutExpired:
            result.update(process_reap_status="PENDING", cleanup_status="FAILED_UNCONFIRMED")
            result.setdefault("cleanup_error_code", "WAIT_TIMEOUT")
        except OSError as error:
            result["process_reap_status"] = "PENDING"
            failed(error)
        # leader 已回收不等於 descendant 全部離開；未能確認時拒絕成功。
        deadline = time.monotonic() + 0.2
        while True:
            try:
                os.killpg(process.pid, 0)
            except ProcessLookupError:
                break
            except OSError as error:
                failed(error)
                break
            if time.monotonic() >= deadline:
                result["cleanup_status"] = "FAILED_UNCONFIRMED"
                result.setdefault("cleanup_error_code", "WAIT_TIMEOUT")
                break
            time.sleep(0.01)
        for stream in (process.stdin, process.stdout, process.stderr):
            if stream is not None:
                try:
                    stream.close()
                except OSError as error:
                    failed(error)
    try:
        selector.close()
    except OSError as error:
        failed(error)
    return result


def _run_process(argv, *, stdin_data, chdir, timeout_seconds):
    """回傳 (stdout bytes, success bool, 安全 metadata dict)，不使用 communicate。"""
    output, sample = bytearray(), bytearray()
    process = None
    selector = selectors.DefaultSelector()
    reason = None
    success = False
    deadline = time.monotonic() + timeout_seconds
    try:
        process = subprocess.Popen(argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                   stderr=subprocess.PIPE, cwd=chdir, start_new_session=True,
                                   env={key: os.environ[key] for key in CHILD_ENV_KEYS if key in os.environ})
        pending = memoryview(stdin_data.encode("utf-8"))
        for stream, events in ((process.stdin, selectors.EVENT_WRITE),
                               (process.stdout, selectors.EVENT_READ), (process.stderr, selectors.EVENT_READ)):
            os.set_blocking(stream.fileno(), False)
            selector.register(stream, events)
        while selector.get_map() or process.poll() is None:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                reason = "CODEX_TIMEOUT"
                break
            for key, _ in selector.select(min(0.05, remaining)):
                stream = key.fileobj
                if stream is process.stdin:
                    try:
                        written = os.write(stream.fileno(), pending[:16384])
                        pending = pending[written:]
                    except BrokenPipeError:
                        reason = "CODEX_PROCESS_FAILED"
                        break
                    except BlockingIOError:
                        continue
                    if not pending:
                        selector.unregister(stream)
                        stream.close()
                else:
                    try:
                        data = os.read(stream.fileno(), 16384)
                    except BlockingIOError:
                        continue
                    if not data:
                        selector.unregister(stream)
                        stream.close()
                    elif stream is process.stdout:
                        available = LIMIT - len(output)
                        output.extend(data[:available])
                        if len(data) > available:
                            reason = "CODEX_EVENTS_TOO_LARGE"
                            break
                    else:
                        sample.extend(data[:max(0, STDERR_LIMIT - len(sample))])
            if reason:
                break
        if reason is None:
            success = process.returncode == 0
            if not success:
                reason = "CODEX_EXIT_FAILED"
    except (OSError, ValueError, UnicodeError):
        reason = "CODEX_PROCESS_FAILED"
    finally:
        metadata = _cleanup(process, selector)
    if reason:
        metadata["failure_reason"] = reason
        metadata["failure_category"] = _category(output.decode("utf-8", "replace") + sample.decode("utf-8", "replace"))
    return bytes(output), success, metadata


class CodexClient:
    """一次 complete 對應一次 exec；max_output_tokens 僅寫入 prompt。

    process_runner(argv, *, stdin_data, chdir, timeout_seconds) 可注入；回傳
    (stdout bytes 或 str, success bool, metadata dict)。metadata 必須確認
    cleanup_status=CONFIRMED、process_reap_status=REAPED；其餘僅接納固定列舉。
    endpoint 即使使用測試 runner 也須為絕對可執行檔。
    """

    def __init__(self, endpoint, reasoning_effort="medium", timeout_seconds=60, process_runner=None):
        if not isinstance(endpoint, str) or not os.path.isabs(endpoint) or not os.path.isfile(endpoint) or not os.access(endpoint, os.X_OK):
            raise ValueError("CODEX_ENDPOINT_INVALID")
        if not isinstance(reasoning_effort, str) or reasoning_effort not in ("medium", "high", "low", "xhigh"):
            raise ValueError("CODEX_REASONING_EFFORT_INVALID")
        if (type(timeout_seconds) not in (int, float) or not math.isfinite(timeout_seconds)
                or not 0 < timeout_seconds <= 300):
            raise ValueError("CODEX_TIMEOUT_INVALID")
        if process_runner is not None and not callable(process_runner):
            raise ValueError("CODEX_RUNNER_INVALID")
        self.endpoint = endpoint
        self.reasoning_effort = reasoning_effort
        self.timeout_seconds = timeout_seconds
        self.process_runner = process_runner if process_runner is not None else _run_process

    def complete(self, *, model, instructions, input, schema, max_output_tokens) -> dict:
        if not _model(model):
            raise ValueError("CODEX_MODEL_INVALID")
        if not isinstance(instructions, str) or not isinstance(input, str) or not isinstance(schema, dict):
            raise ValueError("CODEX_REQUEST_INVALID")
        if not _integer(max_output_tokens) or max_output_tokens == 0:
            raise ValueError("CODEX_TOKEN_LIMIT_INVALID")
        try:
            schema_json = json.dumps(schema, ensure_ascii=False, allow_nan=False)
            prompt = f"{instructions}\n\n回覆最多 {max_output_tokens} tokens；禁止使用任何工具。\n\n{input}"
            prompt.encode("utf-8")
            schema_json.encode("utf-8")
        except (ValueError, TypeError, UnicodeError, RecursionError):
            raise ValueError("CODEX_REQUEST_INVALID") from None
        raw = b""
        metadata = {"cleanup_status": "CONFIRMED", "process_reap_status": "NOT_STARTED"}
        reason = None
        response = None
        try:
            with tempfile.TemporaryDirectory(prefix="cjira-codex-") as root:
                work = os.path.join(root, "work")
                os.mkdir(work, 0o700)
                schema_path = os.path.join(root, "schema.json")
                with open(os.open(schema_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w", encoding="utf-8") as file:
                    file.write(schema_json)
                argv = [self.endpoint, "exec", "--json", "--ephemeral", "--ignore-user-config",
                        "--skip-git-repo-check", "--sandbox", "read-only", "--cd", work,
                        "--output-schema", schema_path, "--color", "never", "-m", model]
                for feature in ("shell_tool", "multi_agent", "plugins", "remote_plugin"):
                    argv.extend(("--disable", feature))
                argv.extend(("-c", "model_reasoning_effort=" + json.dumps(self.reasoning_effort), "-"))
                try:
                    raw, success, supplied = self.process_runner(argv, stdin_data=prompt, chdir=work,
                                                               timeout_seconds=self.timeout_seconds)
                    metadata = _metadata(supplied)
                    if isinstance(raw, str):
                        raw = raw.encode("utf-8")
                    if not isinstance(raw, bytes) or type(success) is not bool:
                        reason = "CODEX_PROCESS_FAILED"
                    elif len(raw) > LIMIT:
                        reason = "CODEX_EVENTS_TOO_LARGE"
                    else:
                        reason = metadata.get("failure_reason")
                        if not reason and not success:
                            reason = "CODEX_EXIT_FAILED"
                        if not reason and (metadata.get("cleanup_status") != "CONFIRMED"
                                           or metadata.get("process_reap_status") != "REAPED"):
                            reason = "CODEX_PROCESS_FAILED"
                        if not reason:
                            response = _parse(raw, model)
                except CodexUnavailable as error:
                    reason = str(error)
                except Exception:
                    # 注入 runner 也不能把任意例外／stderr 原文變成 caller evidence。
                    reason = "CODEX_PROCESS_FAILED"
                    metadata = {"cleanup_status": "FAILED_UNCONFIRMED", "process_reap_status": "PENDING",
                                "cleanup_error_code": "SYSTEM_ERROR"}
        except (OSError, ValueError):
            metadata.update(cleanup_status="FAILED_UNCONFIRMED", cleanup_error_code="IO_ERROR")
            reason = reason or "CODEX_PROCESS_FAILED"
        common = {"transport": "codex_cli", "model_calls": 1 if metadata.get("process_reap_status") != "NOT_STARTED" else 0,
                  "api_calls": 0, "output_token_limit_enforcement": "prompt_only",
                  "requested_max_output_tokens": max_output_tokens}
        if reason:
            evidence = {**_diagnostic(raw), **metadata, **common}
            evidence["failure_category"] = metadata.get("failure_category", "UNKNOWN")
            evidence["failure_reason"] = reason
            if evidence.get("cleanup_status") != "CONFIRMED" or evidence.get("process_reap_status") == "PENDING":
                evidence["cleanup_status"] = "FAILED_UNCONFIRMED"
            raise CodexUnavailable(reason, evidence) from None
        return {**response, **metadata, **common}
