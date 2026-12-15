#!/usr/bin/env python3
"""固定合成模型批次；預設只準備，明示旗標才呼叫既有 Codex 登入。"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "python"))

from codex_client import CodexClient, CodexUnavailable
from jira_batch import CliRejected, _write
from synthetic_model import METADATA, SyntheticRejected, prepare_fixed_synthetic, run_fixed_synthetic


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--model", required=True)
    parser.add_argument("--endpoint")
    parser.add_argument("--reasoning-effort", choices=("low", "medium", "high", "xhigh"), default="medium")
    parser.add_argument("--timeout", type=float, default=180)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--allow-synthetic-call", action="store_true")
    args = parser.parse_args(argv)
    try:
        prepared = prepare_fixed_synthetic(args.model)
        client = None
        if args.allow_synthetic_call:
            config = Path(__file__).resolve().parents[3] / "config/cjira-providers.json"
            endpoint = args.endpoint or json.loads(config.read_text(encoding="utf-8"))["codex"]["endpoint"]
            client = CodexClient(endpoint=endpoint, reasoning_effort=args.reasoning_effort,
                                 timeout_seconds=args.timeout)
        args.output.mkdir(mode=0o700)
        _write(args.output / "request.json", json.dumps(prepared["request"], ensure_ascii=False, indent=2) + "\n")
        code = 0
        result = {key: prepared[key] for key in ("status", "source_count", "topic_count", "excluded",
                                                "fixture_sha256", "request_digest", "authority_attested",
                                                "downstream_eligible", "published")}
        if client is not None:
            try:
                result = run_fixed_synthetic(client, args.model)
            except (CodexUnavailable, SyntheticRejected) as error:
                reason = str(error)
                result.update(status="MODEL_RUN_FAILED",
                              failure_reason=reason if re.fullmatch(r"[A-Z_]{1,64}", reason) else "MODEL_REJECTED",
                              response_metadata={key: value for key, value in error.evidence.items()
                                                 if key in METADATA or key in
                                                 ("failure_category", "failure_reason", "cleanup_error_code")})
                code = 3
        _write(args.output / "result.json", json.dumps(result, ensure_ascii=False, indent=2) + "\n")
        summary = {key: result[key] for key in ("status", "source_count", "topic_count", "published")}
        summary["claim_count"] = result.get("claim_count", 0)
        summary["model_called"] = bool(result.get("response_metadata", {}).get("model_calls", 0))
        print(json.dumps(summary, ensure_ascii=False))
        return code
    except (OSError, ValueError, KeyError, TypeError, CliRejected):
        print("SYNTHETIC_MODEL_INPUT_OR_OUTPUT_REJECTED", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
