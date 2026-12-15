#!/usr/bin/env python3
"""公司 Jira 固定來源的本機 Python 切片與待審草稿入口。"""

from __future__ import annotations

import argparse
import json
import os
import stat
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "python"))

from jira_first_batch import InvalidInput as DraftRejected, markdown, process as draft
from jira_measurement import prepare_batch
from jira_source_slice import InvalidInput as SourceRejected, process as source


class CliRejected(ValueError):
    """私有輸入或輸出不符合本機處理邊界。"""


def _read(path: Path) -> dict:
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
        with os.fdopen(fd, "r", encoding="utf-8") as handle:
            info = os.fstat(handle.fileno())
            if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid()
                    or info.st_mode & 0o077 or info.st_size > 8 * 1024 * 1024):
                raise CliRejected("輸入須為擁有者專用且不超過 8 MiB 的一般檔案")
            value = json.load(handle)
        if not isinstance(value, dict):
            raise CliRejected("輸入須為 JSON 物件")
        return value
    except (OSError, UnicodeError, json.JSONDecodeError) as error:
        raise CliRejected("私有輸入無法回讀") from error


def _write(path: Path, content: str) -> None:
    directory = path.parent
    staged = None
    try:
        info = directory.lstat()
        if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.geteuid() or info.st_mode & 0o077:
            raise CliRejected("輸出目錄須為擁有者專用的一般目錄")
        if path.is_symlink():
            raise CliRejected("輸出檔不可為 symlink")
        fd, staged = tempfile.mkstemp(prefix=".cjira-python-", suffix=".tmp", dir=directory)
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            os.fchmod(handle.fileno(), 0o600)
            handle.write(content)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(staged, path)
        staged = None
        directory_fd = os.open(directory, os.O_RDONLY | os.O_DIRECTORY)
        try:
            os.fsync(directory_fd)
        finally:
            os.close(directory_fd)
    except OSError as error:
        raise CliRejected("私有輸出未完成；請讀回核對") from error
    finally:
        if staged is not None and os.path.exists(staged):
            os.unlink(staged)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="固定 12 票 Jira 本機來源與待審草稿")
    parser.add_argument("command", choices=("source", "draft", "render", "prepare-model"))
    parser.add_argument("--input", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args(argv)
    try:
        payload = _read(args.input)
        if args.command == "source":
            result = source(payload)
            content = json.dumps(result, ensure_ascii=False, indent=2) + "\n"
            summary = {"status": result["status"], "ready": result["batch"]["ready_count"],
                       "published": False}
        elif args.command == "draft":
            if payload.get("status") != "READY_SOURCE_SLICE" or not isinstance(payload.get("source_packet"), dict):
                raise CliRejected("來源切片尚未完整")
            result = draft(payload["source_packet"])
            content = json.dumps(result, ensure_ascii=False, indent=2) + "\n"
            summary = {"status": "PROPOSAL_ONLY", "issues": result["batch"]["source_count"],
                       "published": False}
        elif args.command == "prepare-model":
            if set(payload) != {"report", "sources", "model"}:
                raise CliRejected("批次準備輸入須精確包含 report、sources、model")
            result = prepare_batch(**payload)
            content = json.dumps(result, ensure_ascii=False, indent=2) + "\n"
            summary = {field: result[field] for field in
                       ("status", "source_count", "prepared_count", "skipped_count",
                        "published", "downstream_eligible")}
        else:
            if payload.get("schema_version") != "cjira-first-batch-v1":
                raise CliRejected("待審草稿版本不符")
            content = markdown(payload)
            summary = {"status": "LOCAL_REVIEW_RENDERED", "published": False}
        _write(args.output, content)
        print(json.dumps(summary, ensure_ascii=False))
        return 0 if args.command != "source" or result["status"] == "READY_SOURCE_SLICE" else 3
    except (CliRejected, SourceRejected, DraftRejected, KeyError, TypeError, ValueError) as error:
        print(f"CJIRA_PYTHON_REJECTED: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
