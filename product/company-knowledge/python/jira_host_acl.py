"""以注入的公司 Host Reader 核對逐票 ACL，僅產生本行程證據。"""

from __future__ import annotations

import re
import secrets
from datetime import datetime, timezone
from typing import Any, Callable, Mapping, Protocol
from uuid import UUID

from company_store import CompanyStore, StoreRejected
from jira_queue import CLOUD_ID, FIXED_KEYS, SITE


class Unverified(Exception):
    """Reader、權限、來源或快照任一核對失敗。"""


class HostReader(Protocol):
    """公司 Host 注入的當次 OAuth Reader；此模組不建立連線。"""

    verified_oauth_scope: str
    verified_oauth_cloud_id: str
    verified_oauth_site: str

    def identity_fingerprint(self) -> str: ...

    def precheck(self, key: str) -> Mapping[str, Any]: ...

    def mypermissions(self, *, permissions: str, issue_key: str) -> Mapping[str, Any]: ...


_HEX64 = re.compile(r"[0-9a-f]{64}\Z")
_ISSUE_ID = re.compile(r"\d+\Z")


def _version(value: Any) -> datetime:
    if not isinstance(value, str) or not re.match(r"\d{4}-\d{2}-\d{2}T", value):
        raise ValueError("來源版本無效")
    parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
    if parsed.tzinfo is None:
        raise ValueError("來源版本缺時區")
    return parsed.astimezone(timezone.utc)


def _uuid7(now: datetime) -> UUID:
    """產生 CompanyStore 既有快照格式要求的 UUIDv7。"""
    milliseconds = int(now.timestamp() * 1000)
    if not 0 <= milliseconds < 1 << 48:
        raise ValueError("時間超出 UUIDv7 範圍")
    bits = (milliseconds << 80) | (7 << 76) | (secrets.randbits(12) << 64)
    bits |= (2 << 62) | secrets.randbits(62)
    return UUID(int=bits)


class Checker:
    """逐票查當前權限並回讀同份公司知識資料包。"""

    def __init__(self, snapshot_store: CompanyStore, *,
                 clock: Callable[[], datetime] | None = None) -> None:
        if not isinstance(snapshot_store, CompanyStore):
            raise ValueError("缺少 CompanyStore 證據存放端")
        self._snapshot_store = snapshot_store
        self._clock = clock or (lambda: datetime.now(timezone.utc))

    @staticmethod
    def _reader_matches(reader: HostReader, cloud_id: str, identity: str) -> bool:
        return (reader.verified_oauth_scope == "read:jira-work"
                and reader.verified_oauth_cloud_id == cloud_id
                and reader.verified_oauth_site == SITE
                and reader.identity_fingerprint() == identity)

    def can_read(self, *, reader: HostReader, cloud_id: str, key: str,
                 identity: str) -> dict[str, str]:
        """讀取票本文前核對固定票權限及相同身分。"""
        try:
            if cloud_id != CLOUD_ID or key not in FIXED_KEYS or not self._reader_matches(reader, cloud_id, identity):
                raise Unverified("INVALID_READER_OR_SCOPE")
            before = reader.precheck(key)
            permissions = reader.mypermissions(permissions="BROWSE_PROJECTS", issue_key=key)
            after = reader.precheck(key)
            allowed = (isinstance(permissions, Mapping)
                       and isinstance(permissions.get("permissions"), Mapping)
                       and isinstance(permissions["permissions"].get("BROWSE_PROJECTS"), Mapping)
                       and permissions["permissions"]["BROWSE_PROJECTS"].get("havePermission") is True)
            if (not allowed or not isinstance(before, Mapping) or not isinstance(after, Mapping)
                    or before != after or before.get("issue_key") != key
                    or not str(before.get("issue_id", "")).isdecimal()
                    or not self._reader_matches(reader, cloud_id, identity)):
                raise Unverified("ISSUE_BROWSE_DENIED")
            _version(before.get("updated"))
            return dict(before)
        except Unverified:
            raise
        except Exception as error:
            raise Unverified("PRE_READ_ACL_CHECK_FAILED") from error

    def call(self, *, reader: HostReader, cloud_id: str, site: str, key: str,
             issue_id: str, source_version: str, source_digest: str,
             identity: str, nonce: str) -> dict[str, str]:
        """核對單票並回傳本地證據；不得作跨程序放行憑據。"""
        try:
            if (cloud_id != CLOUD_ID or site != SITE or key not in FIXED_KEYS
                    or not isinstance(issue_id, str) or not _ISSUE_ID.fullmatch(issue_id)
                    or not isinstance(source_digest, str) or not _HEX64.fullmatch(source_digest)
                    or not isinstance(identity, str) or not _HEX64.fullmatch(identity)
                    or not isinstance(nonce, str) or not nonce.strip()
                    or not self._reader_matches(reader, cloud_id, identity)):
                raise Unverified("INVALID_READER_OR_SOURCE")
            wanted_version = _version(source_version)
            current = reader.precheck(key)
            if (not isinstance(current, Mapping) or current.get("issue_key") != key
                    or str(current.get("issue_id")) != issue_id
                    or _version(current.get("updated")) != wanted_version):
                raise Unverified("SOURCE_FIELDS_MISMATCH")

            # Host Reader 必須以本次相同身分查詢 issueKey 的權限。
            result = reader.mypermissions(permissions="BROWSE_PROJECTS", issue_key=key)
            if (not isinstance(result, Mapping)
                    or not isinstance(result.get("permissions"), Mapping)
                    or not isinstance(result["permissions"].get("BROWSE_PROJECTS"), Mapping)
                    or result["permissions"]["BROWSE_PROJECTS"].get("havePermission") is not True):
                raise Unverified("ISSUE_BROWSE_DENIED")
            if not self._reader_matches(reader, cloud_id, identity):
                raise Unverified("READER_CHANGED")
            latest = reader.precheck(key)
            if (not isinstance(latest, Mapping) or latest.get("issue_key") != key
                    or str(latest.get("issue_id")) != issue_id
                    or _version(latest.get("updated")) != wanted_version):
                raise Unverified("SOURCE_FIELDS_CHANGED")
            if not self._reader_matches(reader, cloud_id, identity):
                raise Unverified("READER_CHANGED")

            checked_at = self._clock()
            if not isinstance(checked_at, datetime) or checked_at.tzinfo is None:
                raise Unverified("INVALID_CLOCK")
            checked_at = checked_at.astimezone(timezone.utc)
            snapshot_ref = f"urn:omos:acl-snapshot:{_uuid7(checked_at)}"
            proof = {
                "key": key, "issue_id": issue_id, "cloud_id": cloud_id, "site": site,
                "source_version": source_version, "source_digest": source_digest,
                "identity": identity, "nonce": nonce, "decision": "ALLOW_READ",
                "checked_at": checked_at.isoformat(timespec="seconds").replace("+00:00", "Z"),
                "acl_snapshot_ref": snapshot_ref,
            }
            record = {**proof, "permission": "BROWSE_PROJECTS", "permission_context": "issueKey"}
            stored_ref = self._snapshot_store.write_snapshot(snapshot_ref, record)
            if stored_ref != snapshot_ref:
                raise Unverified("SNAPSHOT_NOT_WRITTEN")
            if self._snapshot_store.read_snapshot(snapshot_ref) != record:
                raise Unverified("SNAPSHOT_NOT_REPLAYABLE")
            return proof
        except Unverified:
            raise
        except (AttributeError, KeyError, TypeError, ValueError, OverflowError, StoreRejected) as error:
            raise Unverified("ACL_CHECK_FAILED") from error
        except Exception as error:
            # Host Reader 的網路或授權錯誤不得外洩為允讀結果。
            raise Unverified("ACL_CHECK_FAILED") from error
