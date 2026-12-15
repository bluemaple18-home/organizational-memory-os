"""只用合成事件與本機 Python 子程序驗證 adapter，不連線或呼叫模型。"""

import errno
import json
import os
from pathlib import Path
import signal
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

import codex_client
from codex_client import CodexClient, CodexUnavailable


MODEL = "fixture-model"
USAGE = {"input_tokens": 14974, "cached_input_tokens": 0, "output_tokens": 15,
         "cache_write_input_tokens": 0, "reasoning_output_tokens": 0}
CONFIRMED = {"cleanup_status": "CONFIRMED", "process_reap_status": "REAPED"}
SECRET = "不可保存的私密思考_secret_fixture"
ARGS = {"model": MODEL, "instructions": "合成指令", "input": "合成輸入",
        "schema": {"type": "object"}, "max_output_tokens": 100}


def events():
    """對應主線觀測：warning 先於 turn.started；不使用真實資料。"""
    return [
        {"type": "thread.started", "thread_id": "thread_1"},
        {"type": "item.completed", "item": {"type": "error", "id": "warning_1",
                                               "message": "429 quota " + SECRET}},
        {"type": "turn.started"},
        {"type": "item.completed", "item": {"type": "reasoning", "id": "reasoning_1", "text": SECRET}},
        {"type": "item.completed", "item": {"type": "agent_message", "id": "final_1", "text": "pong"}},
        {"type": "turn.completed", "usage": dict(USAGE)},
    ]


def encode(value):
    return "".join(json.dumps(event, ensure_ascii=False) + "\n" for event in value).encode()


class CodexClientTest(unittest.TestCase):
    def client(self, value=None, *, success=True, metadata=None, **kwargs):
        raw = encode(events() if value is None else value)
        return CodexClient(sys.executable, process_runner=lambda *args, **options:
                           (raw, success, CONFIRMED if metadata is None else metadata), **kwargs)

    def reject(self, value, code=None, **kwargs):
        with self.assertRaises(CodexUnavailable) as raised:
            self.client(value, **kwargs).complete(**ARGS)
        error = raised.exception
        if code:
            self.assertEqual(code, str(error))
        self.assertNotIn(SECRET, json.dumps(error.evidence, ensure_ascii=False))
        return error.evidence

    def test_success_warning_raw_usage_and_exact_argv(self):
        work_paths = []

        def runner(argv, *, stdin_data, chdir, timeout_seconds):
            work_paths.append(chdir)
            schema_path = argv[argv.index("--output-schema") + 1]
            expected = [sys.executable, "exec", "--json", "--ephemeral", "--ignore-user-config",
                        "--skip-git-repo-check", "--sandbox", "read-only", "--cd", chdir,
                        "--output-schema", schema_path, "--color", "never", "-m", MODEL]
            for feature in ("shell_tool", "multi_agent", "plugins", "remote_plugin"):
                expected.extend(("--disable", feature))
            expected.extend(("-c", 'model_reasoning_effort="high"', "-"))
            self.assertEqual(expected, argv)
            self.assertEqual([], os.listdir(chdir))
            self.assertEqual(0o700, stat.S_IMODE(os.stat(chdir).st_mode))
            self.assertEqual(0o700, stat.S_IMODE(os.stat(Path(chdir).parent).st_mode))
            self.assertEqual(0o600, stat.S_IMODE(os.stat(schema_path).st_mode))
            self.assertEqual(ARGS["schema"], json.loads(Path(schema_path).read_text()))
            self.assertEqual(60, timeout_seconds)
            self.assertEqual("合成指令\n\n回覆最多 100 tokens；禁止使用任何工具。\n\n合成輸入", stdin_data)
            return encode(events()), True, dict(CONFIRMED)

        result = CodexClient(sys.executable, reasoning_effort="high", process_runner=runner).complete(**ARGS)
        self.assertFalse(os.path.exists(work_paths[0]))
        self.assertEqual("pong", result["text"])
        self.assertEqual({key: USAGE[key] for key in codex_client.COUNTS}, result["usage"])
        self.assertEqual(USAGE, result["raw_usage"])
        self.assertEqual("thread_1:final_1", result["response_id"])
        self.assertEqual(MODEL, result["response_model"])
        self.assertEqual("requested_config", result["response_model_source"])
        self.assertEqual("prompt_only", result["output_token_limit_enforcement"])
        self.assertEqual(("codex_cli", 1, 0), (result["transport"], result["model_calls"], result["api_calls"]))
        self.assertEqual([{"id": "warning_1", "category": "RATE_LIMIT"}], result["runtime_warnings"])
        self.assertEqual(1, result["runtime_warning_count"])
        self.assertNotIn(SECRET, json.dumps(result, ensure_ascii=False))
        self.assertEqual(result["cleanup_status"], CONFIRMED["cleanup_status"])

    def test_runtime_model_attestation_and_mismatch(self):
        value = events()
        value[0]["model"] = MODEL
        response = self.client(value).complete(**ARGS)
        self.assertEqual("codex_runtime_event", response["response_model_source"])
        self.assertEqual("runtime_event", response["model_source"])
        for invalid in ("other-model", None, True, {"private": SECRET}):
            with self.subTest(invalid=invalid):
                value[0]["model"] = invalid
                evidence = self.reject(value, "CODEX_MODEL_MISMATCH")
                self.assertEqual(USAGE, evidence["raw_usage"])

    def test_effort_and_validation_never_fallback_or_launch(self):
        calls = []
        runner = lambda *args, **kwargs: calls.append(args)
        for key, invalids in (
            ("endpoint", ("codex", "/nonexistent/codex", str(Path(sys.executable).parent), "")),
            ("reasoning_effort", (None, "minimal", "HIGH", [], True)),
            ("timeout_seconds", (0, -1, 301, True, "1", float("nan"), float("inf"))),
        ):
            for invalid in invalids:
                with self.subTest(key=key, invalid=invalid), self.assertRaises(ValueError):
                    options = {"endpoint": sys.executable, "process_runner": runner, key: invalid}
                    CodexClient(**options)
        for invalid in ("", "bad model", "-m other", "$(whoami)", "a\n", None, True):
            with self.subTest(model=invalid), self.assertRaises(ValueError):
                CodexClient(sys.executable, process_runner=runner).complete(**{**ARGS, "model": invalid})
        for invalid in (0, -1, True, "100", 1.5, 1 << 60):
            with self.subTest(tokens=invalid), self.assertRaises(ValueError):
                CodexClient(sys.executable, process_runner=runner).complete(**{**ARGS, "max_output_tokens": invalid})
        self.assertEqual([], calls)
        for effort in ("medium", "high", "low", "xhigh"):
            def accepted(argv, **kwargs):
                self.assertIn("model_reasoning_effort=" + json.dumps(effort), argv)
                return encode(events()), True, CONFIRMED
            CodexClient(sys.executable, reasoning_effort=effort, process_runner=accepted).complete(**ARGS)

    def test_nonexecutable_endpoint_and_invalid_request_rejected(self):
        with tempfile.NamedTemporaryFile() as file:
            with self.assertRaises(ValueError):
                CodexClient(file.name)
        for options in ({"schema": []}, {"schema": {"bad": float("nan")}},
                        {"schema": {"secret": object()}}, {"input": None}, {"instructions": "\ud800"}):
            with self.subTest(options=options), self.assertRaises(ValueError):
                self.client().complete(**{**ARGS, **options})

    def test_started_updated_completed_lifecycle(self):
        value = events()
        value[3:4] = [{"type": kind, "item": {"id": "reasoning_1", "type": "reasoning", "text": SECRET}}
                      for kind in ("item.started", "item.updated", "item.completed")]
        self.assertEqual("pong", self.client(value).complete(**ARGS)["text"])
        value.insert(-2, {"type": "item.started", "item": {"id": "final_1", "type": "agent_message"}})
        self.assertEqual("pong", self.client(value).complete(**ARGS)["text"])

    def test_order_missing_duplicate_and_unfinished_items(self):
        original = events()
        rejected = [original[:index] + original[index + 1:] for index in (0, 2, 4, 5)]
        rejected += [original[:index] + [original[index]] + original[index:] for index in range(len(original))]
        rejected += [[original[1], original[0], *original[2:]],
                     [original[0], original[3], *original[1:3], *original[4:]],
                     [*original[:4], original[5], original[4]],
                     [*original, original[3]],
                     [*original[:3], {"type": "item.updated", "item": {"id": "unstarted", "type": "reasoning"}}, *original[3:]],
                     [*original[:3], {"type": "item.started", "item": {"id": "unfinished", "type": "reasoning"}}, *original[3:]]]
        for value in rejected:
            with self.subTest(value=value):
                self.reject(value)

    def test_tools_unknown_failed_and_malformed_rejected(self):
        for item_type in ("command_execution", "mcp_tool_call", "web_search", "file_change",
                          "todo_list", "custom_tool_call", "unknown", None, {}, []):
            for kind in ("item.started", "item.updated", "item.completed"):
                value = events()
                value.insert(3, {"type": kind, "item": {"id": "tool_1", "type": item_type, "text": SECRET}})
                with self.subTest(item_type=item_type, kind=kind):
                    self.reject(value, "CODEX_TOOL_EVENT_REJECTED")
        for kind, code in (("turn.failed", "CODEX_TURN_FAILED"), ("error", "CODEX_TURN_FAILED"),
                           ("unknown", "CODEX_UNKNOWN_EVENT_REJECTED")):
            self.reject(events() + [{"type": kind, "message": SECRET}], code)
        for raw in (b"{bad\n", b"[]\n", b"null\n", b"\xff\n", b'{"type":"error","type":"thread.started"}\n'):
            client = CodexClient(sys.executable, process_runner=lambda *args, **kwargs: (raw, True, CONFIRMED))
            with self.assertRaises(CodexUnavailable) as raised:
                client.complete(**ARGS)
            self.assertEqual("CODEX_EVENTS_INVALID", str(raised.exception))

    def test_unsafe_usage_and_raw_usage_filtering(self):
        for key in codex_client.COUNTS:
            for invalid in (None, -1, True, False, 1.5, "1", 1 << 60):
                value = events()
                value[-1]["usage"][key] = invalid
                with self.subTest(key=key, invalid=invalid):
                    self.reject(value, "CODEX_USAGE_INVALID")
        value = events()
        value[-1]["usage"]["cached_input_tokens"] = USAGE["input_tokens"] + 1
        self.reject(value, "CODEX_USAGE_INVALID")
        value = events()
        value[-1]["usage"].update(reasoning_tokens=3, negative_tokens=-1, fraction_tokens=0.5,
                                 boolean_tokens=True, auth=SECRET, token2=5, camelCase=9, huge=1 << 60)
        result = self.client(value).complete(**ARGS)
        self.assertEqual({**USAGE, "reasoning_tokens": 3}, result["raw_usage"])

    def test_nonzero_and_post_usage_failure_preserve_safe_observations(self):
        value = events()
        value[-2]["item"]["text"] = SECRET
        for success, suffix, code in ((False, [], "CODEX_EXIT_FAILED"),
                                      (True, [{"type": "turn.failed", "message": SECRET}], "CODEX_TURN_FAILED")):
            evidence = self.reject(value + suffix, code, success=success)
            self.assertEqual(USAGE, evidence["raw_usage"])
            self.assertEqual({key: USAGE[key] for key in codex_client.COUNTS}, evidence["usage"])
            self.assertEqual("thread_1:final_1", evidence["response_id"])
            self.assertNotIn("text", evidence)

    def test_injected_metadata_cannot_leak_and_uncertain_cleanup_fails(self):
        metadata = {**CONFIRMED, "stderr": SECRET, "error": SECRET, "failure_category": SECRET}
        result = self.client(metadata=metadata).complete(**ARGS)
        self.assertNotIn(SECRET, json.dumps(result))
        for metadata in ({}, {"cleanup_status": "CONFIRMED", "process_reap_status": "PENDING"},
                         {**CONFIRMED, "cleanup_status": "FAILED_UNCONFIRMED", "cleanup_error_code": "EPERM"}):
            self.reject(events(), "CODEX_PROCESS_FAILED", metadata=metadata)
            self.reject(events(), "CODEX_EXIT_FAILED", metadata=metadata, success=False)
        metadata = {"failure_reason": "CODEX_TIMEOUT", "failure_category": "NETWORK",
                    "process_reap_status": "PENDING", "cleanup_status": "FAILED_UNCONFIRMED"}
        evidence = self.reject(events(), "CODEX_TIMEOUT", metadata=metadata, success=False)
        self.assertEqual(USAGE, evidence["raw_usage"])
        self.assertEqual("FAILED_UNCONFIRMED", evidence["cleanup_status"])

    def test_injected_exception_is_safe_and_not_success(self):
        def runner(*args, **kwargs):
            raise RuntimeError(SECRET)
        with self.assertRaises(CodexUnavailable) as raised:
            CodexClient(sys.executable, process_runner=runner).complete(**ARGS)
        self.assertEqual("CODEX_PROCESS_FAILED", str(raised.exception))
        self.assertEqual("FAILED_UNCONFIRMED", raised.exception.evidence["cleanup_status"])
        self.assertNotIn(SECRET, json.dumps(raised.exception.evidence))


class NativeCodexClientTest(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix="codex-test-")
        self.addCleanup(self.directory.cleanup)
        self.endpoint = Path(self.directory.name) / "fake codex"

    def program(self, body):
        self.endpoint.write_text(f"#!{os.path.realpath(sys.executable)}\n"
                                 "import os, sys, time, json, signal\n" + body, encoding="utf-8")
        self.endpoint.chmod(0o700)
        return str(self.endpoint)

    def test_native_success_and_environment_allowlist(self):
        body = ("data = sys.stdin.read()\n"
                "assert '合成輸入' in data\n"
                "assert not os.listdir(os.getcwd())\n"
                "assert 'PRIVATE_TEST_SECRET' not in os.environ\n"
                f"os.write(1, {encode(events())!r})\n"
                f"os.write(2, {SECRET.encode()!r})\n")
        with patch.dict(os.environ, {"PRIVATE_TEST_SECRET": SECRET}):
            result = CodexClient(self.program(body), timeout_seconds=3).complete(**ARGS)
        self.assertEqual("pong", result["text"])
        self.assertEqual("REAPED", result["process_reap_status"])
        self.assertEqual("CONFIRMED", result["cleanup_status"])
        self.assertNotIn(SECRET, json.dumps(result, ensure_ascii=False))

    def test_native_concurrent_stdin_stdout_and_stderr_draining(self):
        # 子程序先塞滿輸出再讀大 stdin；循序 write/read 會卡死。
        body = ("os.write(2, b'x' * 300000)\n"
                f"os.write(1, {encode(events()[:3])!r})\n"
                "data = sys.stdin.read()\n"
                "assert len(data) > 300000\n"
                f"os.write(1, {encode(events()[3:])!r})\n")
        result = CodexClient(self.program(body), timeout_seconds=3).complete(**{**ARGS, "input": "z" * 400000})
        self.assertEqual("pong", result["text"])

    def failure(self, body, *, timeout=2, code):
        start = time.monotonic()
        with self.assertRaises(CodexUnavailable) as raised:
            CodexClient(self.program(body), timeout_seconds=timeout).complete(**ARGS)
        self.assertLess(time.monotonic() - start, timeout + 2)
        self.assertEqual(code, str(raised.exception))
        evidence = raised.exception.evidence
        self.assertNotIn(SECRET, json.dumps(evidence, ensure_ascii=False))
        self.assertEqual("REAPED", evidence["process_reap_status"])
        return evidence

    def test_native_nonzero_classification_and_observed_usage(self):
        body = ("sys.stdin.read()\n"
                f"os.write(1, {encode(events())!r})\n"
                f"os.write(2, b'401 authentication ' + {SECRET.encode()!r})\n"
                "sys.exit(7)\n")
        evidence = self.failure(body, code="CODEX_EXIT_FAILED")
        self.assertEqual("AUTHENTICATION", evidence["failure_category"])
        self.assertEqual(USAGE, evidence["raw_usage"])
        self.assertEqual("thread_1:final_1", evidence["response_id"])

    def test_native_stdout_limit_preserves_observed_usage(self):
        body = ("sys.stdin.read()\n"
                f"os.write(1, {encode(events())!r})\n"
                "while True: os.write(1, b'x' * 16384)\n")
        evidence = self.failure(body, code="CODEX_EVENTS_TOO_LARGE")
        self.assertEqual(USAGE, evidence["raw_usage"])

    def test_native_timeout_preserves_usage_and_reaps_term_resistant_child(self):
        body = ("sys.stdin.read()\n"
                "signal.signal(signal.SIGTERM, signal.SIG_IGN)\n"
                f"os.write(1, {encode(events())!r})\n"
                "time.sleep(20)\n")
        evidence = self.failure(body, timeout=1, code="CODEX_TIMEOUT")
        self.assertEqual(USAGE, evidence["raw_usage"])
        self.assertEqual("CONFIRMED", evidence["cleanup_status"])

    def test_native_stdin_backpressure_obeys_deadline(self):
        evidence = self.failure("time.sleep(20)\n", timeout=0.2, code="CODEX_TIMEOUT")
        self.assertEqual("CONFIRMED", evidence["cleanup_status"])
        endpoint = self.program("time.sleep(20)\n")
        started = time.monotonic()
        with self.assertRaises(CodexUnavailable) as raised:
            CodexClient(endpoint, timeout_seconds=0.2).complete(**{**ARGS, "input": "a" * 1000000})
        self.assertEqual("CODEX_TIMEOUT", str(raised.exception))
        self.assertLess(time.monotonic() - started, 2)

    def test_native_stderr_sample_is_only_8192_bytes(self):
        clean = [event for event in events() if event.get("item", {}).get("type") != "error"]
        body = ("sys.stdin.read()\n"
                f"os.write(1, {encode(clean)!r})\n"
                "os.write(2, b'x' * 8192 + b'401 authentication')\n"
                "sys.exit(1)\n")
        evidence = self.failure(body, code="CODEX_EXIT_FAILED")
        self.assertEqual("UNKNOWN", evidence["failure_category"])

    def test_native_cleanup_uncertainty_preserves_primary_error(self):
        real_cleanup = codex_client._cleanup

        def uncertain(process, selector):
            metadata = real_cleanup(process, selector)
            metadata.update(cleanup_status="FAILED_UNCONFIRMED", cleanup_error_code="EPERM")
            return metadata

        for mode, tail, code in (("success", "", "CODEX_PROCESS_FAILED"),
                                 ("exit", "sys.exit(3)\n", "CODEX_EXIT_FAILED"),
                                 ("timeout", "time.sleep(20)\n", "CODEX_TIMEOUT"),
                                 ("overflow", "while True: os.write(1, b'x' * 16384)\n", "CODEX_EVENTS_TOO_LARGE")):
            body = "sys.stdin.read()\n" + f"os.write(1, {encode(events())!r})\n" + tail
            with self.subTest(mode=mode), patch("codex_client._cleanup", side_effect=uncertain):
                evidence = self.failure(body, timeout=1 if mode == "timeout" else 5, code=code)
                self.assertEqual("FAILED_UNCONFIRMED", evidence["cleanup_status"])
                self.assertEqual(USAGE, evidence["raw_usage"])

    def test_native_signals_only_own_session_and_bounded_wait(self):
        real_popen, real_killpg = subprocess.Popen, os.killpg
        children, signals = [], []

        def popen(*args, **kwargs):
            self.assertTrue(kwargs["start_new_session"])
            self.assertNotIn("shell", kwargs)
            child = real_popen(*args, **kwargs)
            children.append(child)
            return child

        def killpg(pgid, sig):
            self.assertEqual(children[0].pid, pgid)
            self.assertNotEqual(os.getpgrp(), pgid)
            signals.append(sig)
            return real_killpg(pgid, sig)

        with patch("codex_client.subprocess.Popen", side_effect=popen), patch("codex_client.os.killpg", side_effect=killpg):
            self.failure("sys.stdin.read()\ntime.sleep(20)\n", timeout=0.2, code="CODEX_TIMEOUT")
        self.assertIn(signal.SIGTERM, signals)
        self.assertIsNotNone(children[0].returncode)

    def test_native_launch_error_has_safe_evidence(self):
        endpoint = self.program("sys.stdin.read()\n")
        with patch("codex_client.subprocess.Popen", side_effect=OSError(errno.EIO, SECRET)):
            with self.assertRaises(CodexUnavailable) as raised:
                CodexClient(endpoint).complete(**ARGS)
        self.assertEqual("CODEX_PROCESS_FAILED", str(raised.exception))
        self.assertEqual("NOT_STARTED", raised.exception.evidence["process_reap_status"])
        self.assertNotIn(SECRET, json.dumps(raised.exception.evidence, ensure_ascii=False))

    def test_private_directory_cleanup_failure_does_not_mask_timeout(self):
        original = tempfile.TemporaryDirectory.__exit__

        def fail_cleanup(instance, *args):
            original(instance, *args)
            raise OSError(errno.EIO, SECRET)

        # 本例只驗目錄清理失敗後仍保留已觀測timeout與用量，避免依賴子程序啟動速度。
        # 真程序timeout、TERM抗拒與回收由test_native_timeout_preserves_usage驗證。
        def timed_out(*_args, **_kwargs):
            return encode(events()), False, {**CONFIRMED, "failure_reason": "CODEX_TIMEOUT"}
        with patch("codex_client.tempfile.TemporaryDirectory.__exit__", new=fail_cleanup):
            with self.assertRaises(CodexUnavailable) as raised:
                CodexClient(self.program("sys.stdin.read()\n"), process_runner=timed_out).complete(**ARGS)
        self.assertEqual("CODEX_TIMEOUT", str(raised.exception))
        evidence = raised.exception.evidence
        self.assertEqual("FAILED_UNCONFIRMED", evidence["cleanup_status"])
        self.assertEqual(USAGE, evidence["raw_usage"])


if __name__ == "__main__":
    unittest.main()
