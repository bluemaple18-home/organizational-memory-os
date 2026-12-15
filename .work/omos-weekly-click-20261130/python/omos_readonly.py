#!/usr/bin/env python3
"""以固定 Ruby 基準讀取 OMOS S1 合成凍結快照。"""

import argparse
import hashlib
import json
import os
import plistlib
import re
import sqlite3
import stat
import sys
from contextlib import closing
from datetime import datetime, time, timedelta, timezone
from pathlib import Path
from xml.parsers.expat import ExpatError
from zoneinfo import ZoneInfo


TAIPEI = ZoneInfo("Asia/Taipei")
PERIOD_PREFIX = "urn:omos:personal-memory:review-period:"
CANDIDATE_PREFIX = "urn:omos:personal-memory:candidate:"
CANDIDATE_KIND = "PersonalMemoryCandidate"
TERMINAL_STATUSES = {"COMPLETE", "SKIPPED", "NO_PROMOTION"}
SCHEDULE_LABEL = "com.omos.personal-memory.weekly-review"
RECEIPT_NAME = "install-receipt.json"
MIGRATION = ("0001-initial-store", "0.0.0", "0.1.0")
TABLE_COLUMNS = {
    "schema_migrations": ("migration_id", "from_version", "to_version", "applied_at"),
    "memory_rows": (
        "row_id", "kind", "idempotency_key", "supersedes_ref", "canonical",
        "resource_json", "created_at",
    ),
    "closeouts": (
        "id", "review_period_id", "attempt_seq", "final_status", "is_terminal",
        "payload_json", "committed_at",
    ),
    "operation_journal": (
        "op_seq", "surface", "kind", "path_json", "binding_json", "payload_json",
        "occurred_at",
    ),
}
STANDING = {
    "NEEDS_CANDIDATE_INPUT": "還沒指定記憶類型，尚未成為提案",
    "PROPOSED": "提案，尚未驗證也未經你同意",
    "VERIFIED": "查核通過，還沒問過你",
    "VERIFICATION_FAILED": "查核沒通過，仍是提案",
    "DECLINED": "問過了，你說不要——仍保留為提案",
    "PROMOTED": "已查核並經你同意的記憶",
    "SUPERSEDED": "已被新的記憶取代（舊的仍留著）",
    "INVALIDATED": "已作廢（記錯了，但紀錄仍留著）",
}
FRACTION = re.compile(r"[Tt ]\d{2}:\d{2}:\d{2}[.,]([0-9]+)")
ISO_ROLLOVER = re.compile(r"(?<=[Tt ])(?:24:00:00|[0-2][0-9]:[0-5][0-9]:60)")
UNSAFE_CONTROL = re.compile(r"[\x00-\x08\x0b-\x1f\x7f-\x9f]")
RUBY_SPACE = re.compile(r"[ \t\n\v\f\r]+")


class SnapshotError(Exception):
    """快照或測試參數不符合唯讀入口的要求。"""


def validate_schema(db):
    tables = {
        name for (name,) in db.execute(
            "SELECT name FROM sqlite_schema WHERE type = 'table' AND name NOT GLOB 'sqlite_*'"
        )
    }
    if tables != TABLE_COLUMNS.keys():
        raise SnapshotError("UNSUPPORTED_SCHEMA：需要 OMOS schema 0.1.0")
    for table, columns in TABLE_COLUMNS.items():
        actual = tuple(row[1] for row in db.execute(f"PRAGMA table_xinfo({table})"))
        if actual != columns:
            raise SnapshotError(f"UNSUPPORTED_SCHEMA：{table} 欄位與 OMOS schema 0.1.0 不符")
    receipts = db.execute(
        "SELECT migration_id, from_version, to_version FROM schema_migrations ORDER BY rowid"
    ).fetchall()
    if receipts != [MIGRATION]:
        raise SnapshotError("UNSUPPORTED_SCHEMA：需要 OMOS schema 0.1.0 的 migration receipt")


def snapshot_path(store):
    path = store.resolve(strict=True)
    if not stat.S_ISREG(path.stat().st_mode):
        raise SnapshotError(f"INVALID_SNAPSHOT：不是 SQLite 快照檔案：{store}")
    # 檢查輸入名稱與 symlink 目標。空的 sidecar 或斷掉的 symlink 也要拒絕。
    for base in dict.fromkeys((store, path)):
        for suffix in ("-wal", "-shm", "-journal"):
            sidecar = base.with_name(base.name + suffix)
            try:
                sidecar.lstat()
            except FileNotFoundError:
                continue
            raise SnapshotError(f"SNAPSHOT_HAS_SIDECAR：{sidecar}")
    with path.open("rb") as file:
        header = file.read(20)
    if header[:16] == b"SQLite format 3\x00" and header[18:20] != b"\x02\x02":
        raise SnapshotError("SNAPSHOT_NOT_WAL：需要由 Ruby WAL 資料庫完成 checkpoint 的凍結快照")
    return path


def memory_rows(db):
    return [
        (ref, kind, json.loads(resource))
        for ref, kind, resource in db.execute(
            "SELECT row_id, kind, resource_json FROM memory_rows ORDER BY rowid"
        )
    ]


def status(db, store_argument, path=None):
    mode = db.execute("PRAGMA journal_mode").fetchone()[0]
    if path is not None:
        # 只有 immutable 快照需要讀檔頭還原 WAL 狀態。活庫沿用既有 SQLite 連線。
        with path.open("rb") as file:
            if file.read(20)[18:20] == b"\x02\x02":
                mode = "wal"
    version = db.execute("SELECT sqlite_version()").fetchone()[0]
    rows = db.execute("SELECT COUNT(*) FROM memory_rows").fetchone()[0]
    print(f"store:           {store_argument}")
    print(f"sqlite_version:  {version}（產品連線回報）")
    print(f"journal_mode:    {mode}")
    print(f"schema_version:  {MIGRATION[2]}")
    print(f"rows:            {rows}")


def value_at(resource, *keys):
    for key in keys:
        if resource is None:
            return None
        resource = resource.get(key)
    return resource


def ruby_text(value):
    if value is None:
        return ""
    if isinstance(value, str):
        return value
    return ruby_json(value)


def ruby_json(value):
    if isinstance(value, dict):
        return "{" + ",".join(ruby_json(key) + ":" + ruby_json(item) for key, item in value.items()) + "}"
    if isinstance(value, list):
        return "[" + ",".join(map(ruby_json, value)) + "]"
    if isinstance(value, float):
        # Ruby JSON 的整數浮點值自 1e15 起使用科學記號，尾數保留小數點。
        text = repr(value)
        if "e" in text:
            mantissa, exponent = text.split("e")
            if "." not in mantissa:
                mantissa += ".0"
            return mantissa + "e" + exponent
        if abs(value) >= 1e15 and value.is_integer():
            digits = text.removeprefix("-").removesuffix(".0")
            sign = "-" if value < 0 else ""
            return f"{sign}{digits[0]}.{digits[1:].rstrip('0') or '0'}e+{len(digits) - 1}"
        return text
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"))


def display_text(value):
    text = value if isinstance(value, str) else ruby_json(value)
    text = UNSAFE_CONTROL.sub(lambda match: f"\\u{ord(match[0]):04x}", text)
    return RUBY_SPACE.sub(" ", text).strip(" ")


def puts(line):
    sys.stdout.write(line if line.endswith("\n") else line + "\n")


def promoted_records(rows):
    return {
        resource["origin_candidate_ref"]: ref
        for ref, kind, resource in rows
        if kind == "PersonalMemoryRecord" and isinstance(resource, dict)
        and resource.get("origin_candidate_ref") is not None
    }


def latest_receipts(rows, kind, subject_field, *issued_at):
    latest = {}
    for _, row_kind, resource in rows:
        if row_kind != kind or not isinstance(resource, dict):
            continue
        ref = resource.get(subject_field)
        if ref is None:
            continue
        previous = latest.get(ref)
        if previous is None or (
            ruby_text(value_at(previous, *issued_at)) < ruby_text(value_at(resource, *issued_at))
        ):
            latest[ref] = resource
    return latest


def candidate_state(ref, promoted, verifications, acceptances, supersessions):
    if ref in promoted:
        correction = supersessions.get(promoted[ref])
        if correction is not None:
            resulting = correction.get("resulting_record_status")
            if resulting != "ACTIVE":
                return resulting, STANDING.get(resulting, "有效的記憶")
        return "PROMOTED", STANDING["PROMOTED"]
    if acceptances.get(ref, {}).get("decision") == "DECLINED":
        state = "DECLINED"
    else:
        verification = verifications.get(ref, {}).get("verification_status")
        state = {"PASS": "VERIFIED", "FAIL": "VERIFICATION_FAILED"}.get(verification, "PROPOSED")
    return state, STANDING[state]


def candidate_ref(digest):
    hex_id = hashlib.sha256(f"candidate:{digest}".encode()).hexdigest()
    uuid = f"{hex_id[:8]}-{hex_id[8:12]}-7{hex_id[13:16]}-8{hex_id[17:20]}-{hex_id[20:32]}"
    return CANDIDATE_PREFIX + uuid


def evidence_verifiable(root, digest):
    if not re.fullmatch(r"[0-9a-f]{64}", digest):
        return False
    raw = root / digest / "raw.bin"
    try:
        if raw.is_file():
            with raw.open("rb") as file:
                return hashlib.file_digest(file, "sha256").hexdigest() == digest
    except OSError:
        pass
    return False


def load_json(path):
    return json.loads(path.read_text(encoding="utf-8"))


def inbox_list(db, store):
    rows = memory_rows(db)
    candidates = {ref: resource for ref, kind, resource in rows if kind == CANDIDATE_KIND}
    promoted = promoted_records(rows)
    verifications = latest_receipts(rows, "VerificationReceipt", "subject_candidate_ref", "issued_at")
    acceptances = latest_receipts(rows, "AcceptanceReceipt", "subject_candidate_ref", "issued_at")
    supersessions = latest_receipts(
        rows, "MemorySupersessionReceipt", "target_record_ref", "chronology", "created_at"
    )
    root = store.parent / "evidence"
    envelopes = sorted(
        child / "envelope.json" for child in root.iterdir() if (child / "envelope.json").is_file()
    ) if root.is_dir() else []
    if not envelopes:
        print("inbox 是空的（尚未匯入任何檔案）")
        return
    for path in envelopes:
        envelope = load_json(path)
        digest = envelope["content_sha256"]
        ref = candidate_ref(digest)
        candidate = candidates.get(ref)
        if candidate is None:
            state = "NEEDS_CANDIDATE_INPUT"
            standing = STANDING[state]
        else:
            state, standing = candidate_state(ref, promoted, verifications, acceptances, supersessions)
        filename = ruby_text(value_at(envelope, "origin", "original_filename"))
        captured = ruby_text(envelope.get("captured_at"))
        kind = value_at(candidate, "memory_kind")
        kind = "—" if kind is None or kind is False else ruby_text(kind)
        verified = "是" if evidence_verifiable(root, digest) else "否"
        print(f"{digest[:12]}  {ruby_text(state)}")
        print(f"  狀態:     {standing}")
        print(f"  檔案:     {filename}（{captured}）")
        puts(f"  memory_kind: {kind}")
        print(f"  evidence 可驗證: {verified}")
    print(f"\n共 {len(envelopes)} 筆")


def ruby_integer(value):
    if isinstance(value, str):
        # Ruby Integer 自動判斷 0x／0b／0o／前導 0 的進位。
        value = value.strip(" \t\n\v\f\r")
        digits = value.lstrip("+-")
        if len(digits) > 1 and digits[0] == "0" and digits[1] in "0123456789_":
            sign = value[:-len(digits)]
            return int(sign + "0o" + digits[1:], 0)
        if digits.lower().startswith("0d"):
            return int(value.replace(digits[:2], "", 1), 10)
        return int(value, 0)
    if type(value) in (int, float):
        return int(value)
    raise ValueError("不是整數")


def installed_cadence(home):
    path = home / "Library" / "LaunchAgents" / f"{SCHEDULE_LABEL}.plist"
    try:
        with path.open("rb") as file:
            plist = plistlib.load(file)
        if plist.get("Label") != SCHEDULE_LABEL:
            return None, None
        calendar = plist.get("StartCalendarInterval", {})
        args = plist.get("ProgramArguments")
        if not isinstance(args, list) or not isinstance(calendar, dict):
            return None, None
        result = []
        for key, flag in (("Hour", "--anchor-hour"), ("Weekday", "--anchor-weekday")):
            try:
                arg = ruby_integer(args[args.index(flag) + 1])
            except (ValueError, IndexError, OverflowError):
                arg = None
            field = calendar.get(key)
            result.append(field if type(field) in (int, float) and field == arg else None)
        return tuple(result)
    except (OSError, ValueError, AttributeError, plistlib.InvalidFileException,
            ExpatError, OverflowError):
        return None, None


def cadence(home, options):
    installed_hour, installed_weekday = installed_cadence(home)
    hour = options.anchor_hour if options.anchor_hour is not None else installed_hour
    weekday = options.anchor_weekday if options.anchor_weekday is not None else installed_weekday
    hour = 16 if hour is None else hour
    weekday = 5 if weekday is None else weekday
    if not 1 <= weekday <= 5:
        raise SnapshotError(f"anchor_weekday 必須是 1(週一)～5(週五)：{weekday}")
    if not 0 <= hour <= 24:
        raise SnapshotError("hour out of range")
    return int(hour), int(weekday)


def weekly_origin(store, home):
    path = home / ".omos" / "personal-memory" / RECEIPT_NAME
    if not path.is_file():
        path = store.parent / RECEIPT_NAME
    if not path.is_file():
        return None
    try:
        return load_json(path).get("weekly_review_origin_at")
    except json.JSONDecodeError:
        return None


def parse_timestamp(value, *, aware=False):
    text = value.strip()
    if text.endswith("z"):
        text = text[:-1] + "Z"
    rollover = ISO_ROLLOVER.search(text)
    if rollover is None:
        moment = datetime.fromisoformat(text)
    else:
        # 既有 Ruby 可讀隔日零時與 RFC3339 閏秒，datetime 需先調整欄位。
        midnight = rollover[0] == "24:00:00"
        base = "00:00:00" if midnight else rollover[0][:-2] + "59"
        normalized = text[:rollover.start()] + base + text[rollover.end():]
        moment = datetime.fromisoformat(normalized) + (
            timedelta(days=1) if midnight else timedelta(seconds=1)
        )
    if moment.tzinfo is None:
        if aware:
            raise ValueError("時間須包含時區偏移")
        moment = moment.replace(tzinfo=TAIPEI)
    # datetime 僅保留微秒。週期邊界是整秒，額外位數只需區分是否已超過。
    fraction = FRACTION.search(text)
    submicrosecond = fraction is not None and bool(fraction[1][6:].strip("0"))
    return moment.astimezone(timezone.utc), submicrosecond


def review_now():
    value = os.environ.get("OMOS_S1_NOW")
    if value is None:
        return datetime.now(timezone.utc)
    try:
        return parse_timestamp(value, aware=True)[0]
    except ValueError as exc:
        raise SnapshotError("INVALID_CLOCK：OMOS_S1_NOW 須為含時區的 ISO8601 時間") from exc


def anchor_date(moment, hour, weekday):
    local = moment.astimezone(TAIPEI)
    days_back = (local.isoweekday() - weekday) % 7
    if days_back == 0 and local.hour < hour:
        days_back = 7
    return local.date() - timedelta(days=days_back)


def local_anchor(day, hour):
    # Ruby Time.new 允許 24:00 並進到隔日零時。
    return datetime.combine(day, time.min, TAIPEI) + timedelta(hours=hour)


def period_week(day):
    year, week, _ = day.isocalendar()
    return f"{year:04d}-W{week:02d}"


def review_due(db, now, hour, weekday):
    day = anchor_date(now, hour, weekday)
    period_id = PERIOD_PREFIX + period_week(day)
    anchor = local_anchor(day, hour)
    deadline_day = day + timedelta(days=1)
    while deadline_day.isoweekday() > 5:
        deadline_day += timedelta(days=1)
    deadline = local_anchor(deadline_day, hour)

    rows = memory_rows(db)
    promoted = promoted_records(rows)
    handled = set()
    for (payload_json,) in db.execute(
        "SELECT payload_json FROM closeouts WHERE is_terminal = 1 "
        "ORDER BY review_period_id, attempt_seq"
    ):
        payload = json.loads(payload_json)
        same_period = payload.get("review_period_id") == period_id
        for ref, disposition in (payload.get("item_dispositions") or {}).items():
            category = disposition.get("category") if isinstance(disposition, dict) else disposition
            # 基準掃描所有終局週期，包含目前週期之後的處置。
            if same_period or category != "NEEDS_ORG_FOLLOWUP":
                handled.add(ref)

    items = []
    anchor_stamp = (anchor.astimezone(timezone.utc), False)
    for ref, kind, resource in rows:
        if kind != CANDIDATE_KIND or resource.get("candidate_status") != "PROPOSED":
            continue
        if ref in handled or ref in promoted:
            continue
        created = value_at(resource, "chronology", "created_at")
        if created is None:
            continue
        try:
            if parse_timestamp(created) > anchor_stamp:
                continue
        except ValueError:
            continue
        items.append((created, ref, resource))
    items.sort(key=lambda item: item[:2])

    terminal = db.execute(
        "SELECT 1 FROM closeouts WHERE review_period_id = ? AND is_terminal = 1 LIMIT 1", (period_id,)
    ).fetchone()
    passed = "（已過）" if now >= deadline else ""
    closed = "已提交" if terminal else "尚未提交"
    print(f"review period: {period_id}")
    print(f"  anchor:       {anchor.isoformat()}（起始 {day}）")
    print(f"  catch-up 截止: {deadline.isoformat()}{passed}")
    print(f"  本期 terminal closeout: {closed}")
    if not items:
        print("0 due items")
        return
    print(f"本週有 {len(items)} 筆待 review：")
    for created, ref, resource in items:
        print(f"  {display_text(resource.get('memory_kind'))}  {display_text(created)}")
        print(f"    {display_text(value_at(resource, 'content', 'statement_or_structured_content'))}")
        print(f"    candidate: {display_text(ref)}")


def review_history(db, origin, now, hour, weekday):
    origin_stamp = parse_timestamp(ruby_text(origin))
    day = anchor_date(origin_stamp[0], hour, weekday)
    if (local_anchor(day, hour).astimezone(timezone.utc), False) < origin_stamp:
        day = anchor_date(origin_stamp[0] + timedelta(weeks=1), hour, weekday)
    last = anchor_date(now, hour, weekday)

    print(f"週期帳（自 {ruby_text(origin)} 起）")
    weeks = missing = 0
    while day <= last:
        week = period_week(day)
        period_id = PERIOD_PREFIX + week
        entries = [
            json.loads(payload) for (payload,) in db.execute(
                "SELECT payload_json FROM closeouts WHERE review_period_id = ? ORDER BY attempt_seq",
                (period_id,),
            )
        ]
        # 依 Ruby 的 payload final_status 選第一筆終局；FAILED 仍計入 attempts。
        terminal = next((entry for entry in entries if entry.get("final_status") in TERMINAL_STATUSES), None)
        state = terminal["final_status"] if terminal else "MISSING"
        mark = "v" if terminal else "x"
        print(f"  {mark} {week}  {state:<13} 起 {day}  attempts={len(entries)}")
        rejected = db.execute(
            "SELECT COUNT(*) FROM operation_journal WHERE kind = 'CLOSEOUT_REJECTED' "
            "AND json_extract(payload_json, '$.review_period_id') = ?", (period_id,)
        ).fetchone()[0]
        if rejected:
            print(f"      ⚠ 有 {rejected} 次關帳嘗試因為沒有附對答內容被拒")
        interview = terminal.get("interview") if terminal else None
        if isinstance(interview, dict):
            print("      對答：")
            answers = interview.get("answers") or []
            for index, question in enumerate(interview.get("questions") or []):
                answer = answers[index] if index < len(answers) else None
                puts(f"        問 {ruby_text(question)}")
                puts(f"        答 {ruby_text(answer)}")
            decided = interview.get("decided_by") or {}
            if decided:
                print("      決定者：")
                for ref, who in decided.items():
                    puts(f"        {ref} → {ruby_text(who)}")
        weeks += 1
        missing += terminal is None
        day += timedelta(weeks=1)

    print(f"\n共 {weeks} 週，其中 {missing} 週未完成。")
    if missing:
        print("補做： omos-personal-memory review done --period <YYYY-Www> "
              "--item <candidate>=<CATEGORY> … --interview <FILE>")


def main():
    parser = argparse.ArgumentParser(
        prog="omos-personal-memory",
        usage="%(prog)s {status | inbox list | review due | review history} --store PATH "
              "[--home DIR] [--anchor-hour H] [--anchor-weekday D]",
        allow_abbrev=False,
    )
    parser.add_argument("--store", required=True)
    parser.add_argument("--home", type=Path)
    parser.add_argument("--anchor-hour")
    parser.add_argument("--anchor-weekday")
    parser.add_argument("words", nargs="*")
    options = parser.parse_intermixed_args()
    command = options.words[:1]
    sub = options.words[1:2]
    if command == ["inbox"] and sub != ["list"]:
        print("用法: omos-personal-memory inbox list", file=sys.stderr)
        return 2
    if command == ["review"] and sub not in (["due"], ["history"]):
        print("用法: omos-personal-memory review due|history", file=sys.stderr)
        return 2
    if command not in (["status"], ["inbox"], ["review"]):
        parser.error("只支援 status、inbox list、review due、review history")

    store = Path(options.store)
    try:
        for name in ("anchor_hour", "anchor_weekday"):
            value = getattr(options, name)
            if value is not None:
                try:
                    setattr(options, name, ruby_integer(value))
                except (ValueError, OverflowError):
                    raise SnapshotError(f"invalid argument: --{name.replace('_', '-')} {value}") from None
        if command == ["status"] and not os.path.exists(options.store):
            print(f"store 不存在: {options.store}（先執行 init）")
            return 1
        if command == ["review"]:
            home = options.home if options.home is not None else Path.home()
        if command == ["review"] and sub == ["history"]:
            origin = weekly_origin(store, home)
            if origin is None:
                print("REVIEW_HISTORY_NO_ORIGIN", file=sys.stderr)
                print("  找不到 weekly_review_origin_at——請先跑 install。", file=sys.stderr)
                return 2

        path = snapshot_path(store)
        with closing(sqlite3.connect(path.as_uri() + "?mode=ro&immutable=1", uri=True)) as db:
            validate_schema(db)
            if command == ["status"]:
                status(db, options.store, path)
            elif command == ["inbox"]:
                inbox_list(db, store)
            elif sub == ["due"]:
                review_due(db, review_now(), *cadence(home, options))
            else:
                review_history(db, origin, review_now(), *cadence(home, options))
    except SnapshotError as exc:
        print(exc, file=sys.stderr)
        return 1
    except FileNotFoundError as exc:
        print(f"SNAPSHOT_FILE_MISSING：{exc.filename or options.store}", file=sys.stderr)
        return 1
    except (sqlite3.Error, OSError, ValueError, TypeError, AttributeError, KeyError) as exc:
        print(f"SNAPSHOT_READ_ERROR：{exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
