"""將 Host 已完整取回的 Jira Cloud 單票內容縮成可核對的來源快照。"""

import hashlib
import json
from datetime import datetime, timezone

from omos_capture_store import CaptureError, Source, _ref


PROFILE = "JIRA_CLOUD_ENTITY_SEGMENT_V1"
ISSUE_FIELDS = ("summary", "description", "updated")
COMMENT_FIELDS = ("id", "body", "created", "updated", "author", "updateAuthor",
                  "jsdPublic", "visibility")


def _fail(code):
    raise CaptureError(code)


def _canonical(value):
    def check(item):
        if type(item) is dict:
            if any(type(key) is not str or not key.isascii() for key in item):
                _fail("JIRA_SOURCE_NOT_I_JSON")
            for child in item.values():
                check(child)
        elif type(item) is list:
            for child in item:
                check(child)
        elif type(item) not in (str, int, bool, type(None)):
            _fail("JIRA_SOURCE_NOT_I_JSON")
    check(value)
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":"), allow_nan=False)


def _sha(raw):
    return hashlib.sha256(raw).hexdigest()


def _uuid(digest, salt):
    return _ref(digest, salt).rsplit(":", 1)[-1]


def _timestamp(value):
    try:
        if type(value) is not str:
            raise ValueError("timestamp")
        moment = datetime.fromisoformat(value.replace("Z", "+00:00"))
        if moment.utcoffset() is None:
            raise ValueError("timezone")
        return moment.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%fZ")
    except ValueError as exc:
        raise CaptureError("JIRA_SOURCE_VERSION_VALUE_INVALID") from exc


def _pages(raw_pages):
    if type(raw_pages) is not list or not raw_pages:
        _fail("JIRA_COMMENTS_READ_FAILED")
    expected_start, total, comments, receipts, formats, saw_last = 0, None, [], [], [], False
    for index, wrapped in enumerate(raw_pages):
        if type(wrapped) is not dict or wrapped.get("error") is not None:
            _fail("JIRA_COMMENTS_READ_FAILED")
        page = wrapped.get("data") if type(wrapped.get("data")) is dict else wrapped
        if any(field not in page for field in ("startAt", "maxResults", "total", "isLast", "comments")):
            _fail("JIRA_COMMENTS_METADATA_INCOMPLETE")
        start, maximum, count = (page[field] for field in ("startAt", "maxResults", "total"))
        if (any(type(value) is not int for value in (start, maximum, count))
                or type(page["isLast"]) is not bool or type(page["comments"]) is not list
                or maximum <= 0):
            _fail("JIRA_COMMENTS_METADATA_INVALID")
        if start != expected_start:
            _fail("JIRA_COMMENTS_PAGE_GAP")
        if total is not None and total != count:
            _fail("JIRA_COMMENTS_TOTAL_CHANGED")
        if len(page["comments"]) > maximum:
            _fail("JIRA_COMMENTS_PAGE_OVERFLOW")
        if saw_last:
            _fail("JIRA_COMMENTS_DUPLICATE_LAST_PAGE")
        total = count
        for item in page["comments"]:
            if type(item) is not dict or not str(item.get("id") or ""):
                _fail("JIRA_COMMENT_MALFORMED")
            comments.append({field: item[field] for field in COMMENT_FIELDS if field in item})
            formats.append(page.get("appliedContentFormat") or "unknown")
        expected_start += len(page["comments"])
        receipts.append({field: page.get(field) for field in
                         ("startAt", "maxResults", "total", "isLast", "appliedContentFormat")})
        if page["isLast"]:
            saw_last = True
            if expected_start != count:
                _fail("JIRA_COMMENTS_TRUNCATED")
            if index != len(raw_pages) - 1:
                _fail("JIRA_COMMENTS_TRAILING_PAGE")
        elif index == len(raw_pages) - 1:
            _fail("JIRA_COMMENTS_PAGE_CHAIN_INCOMPLETE")
    if not saw_last:
        _fail("JIRA_COMMENTS_PAGE_CHAIN_INCOMPLETE")
    ids = [str(item["id"]) for item in comments]
    if len(ids) != len(set(ids)):
        _fail("JIRA_COMMENTS_DUPLICATE_ID")
    return comments, receipts, formats


def from_jira(issue, comment_pages, cloud_id, authorization):
    if (type(authorization) is not dict
            or any(type(authorization.get(key)) is not str or not authorization[key]
                   for key in ("permission_ref", "source_system", "cloud_id", "issue_locator",
                               "access_mode", "authorized_at"))):
        _fail("JIRA_AUTHORIZATION_INCOMPLETE")
    if (authorization["source_system"] != "jira-cloud" or authorization["cloud_id"] != cloud_id
            or authorization["access_mode"] != "READ_ONLY"):
        _fail("JIRA_AUTHORIZATION_SCOPE_MISMATCH")
    if type(issue) is not dict or issue.get("error") is not None:
        _fail("JIRA_ISSUE_READ_FAILED")
    data = issue.get("data") if type(issue.get("data")) is dict else issue
    if type(data) is not dict:
        _fail("JIRA_ISSUE_READ_FAILED")
    issue_id, issue_key = data.get("id"), data.get("key")
    if type(issue_id) is not str or not issue_id.strip():
        _fail("JIRA_ISSUE_ID_MISSING")
    if type(issue_key) is not str or not issue_key.strip():
        _fail("JIRA_ISSUE_KEY_MISSING")
    if type(data.get("fields")) is not dict:
        _fail("JIRA_ISSUE_FIELDS_MISSING")
    if authorization["issue_locator"] not in (issue_id, issue_key):
        _fail("JIRA_AUTHORIZATION_IDENTITY_MISMATCH")
    updated = _timestamp(data["fields"].get("updated"))
    comments, receipts, formats = _pages(comment_pages)
    fields = {field: data["fields"].get(field) for field in ISSUE_FIELDS}
    fields["comment"] = {"comments": comments, "startAt": 0,
                         "maxResults": max((item["maxResults"] for item in receipts), default=0),
                         "total": len(comments), "isLast": True}
    payload = {"id": issue_id, "key": issue_key, "fields": fields,
               "appliedContentFormat": data.get("appliedContentFormat")}
    version_material = {"summary": fields["summary"], "description": fields["description"],
                        "comments": comments}
    source_version = {"basis": "COMPOUND_OBSERVED", "kind": "UPDATED_AT_DIGEST",
                      "value": updated,
                      "secondary_digest": "sha256:" + _sha(_canonical(version_material).encode("utf-8"))}
    raw = _canonical(payload).encode("utf-8")
    digest = _sha(raw)
    pointers = [("summary", "/fields/summary", fields["summary"], data.get("appliedContentFormat")),
                ("description", "/fields/description", fields["description"], data.get("appliedContentFormat"))]
    pointers = [entry for entry in pointers if isinstance(entry[2], str) and entry[2]]
    for index, item in enumerate(comments):
        if isinstance(item.get("body"), str) and item["body"]:
            pointers.append(("comment", f"/fields/comment/comments/{index}/body",
                             item["body"], formats[index]))
    if not pointers:
        _fail("JIRA_SOURCE_HAS_NO_ANCHORABLE_TEXT")
    anchors = []
    for field, pointer, text, renderer in pointers:
        details = {"deployment_type": "CLOUD", "cloud_id": cloud_id, "entity_type": "issue",
                   "issue_id": issue_id, "issue_key_alias": issue_key, "field_id": field,
                   "json_pointer": pointer,
                   "renderer_profile": f"ATLASSIAN_NATIVE_{str(renderer or '').upper()}",
                   "renderer_version": "UNVERSIONED_HOST_RENDERER",
                   "text_selector": {
                       "representation_ref": f"urn:omos:representation:{_uuid(digest, f'representation:{pointer}')}",
                       "representation_digest": "sha256:" + _sha(text.encode("utf-8")),
                       "start": 0, "end": len(text), "unit": "UNICODE_CODE_POINT",
                       "range_semantics": "START_INCLUSIVE_END_EXCLUSIVE", "exact": text,
                       "prefix": "", "suffix": "",
                   }}
        anchors.append({"source_anchor_ref": f"urn:omos:source-anchor:{_uuid(digest, f'source-anchor:{pointer}')}",
                        "source_anchor_profile": PROFILE,
                        "permission_decision_ref": authorization["permission_ref"],
                        "profile_details": details})
    restricted = sum("visibility" in item and item["visibility"] is not None for item in comments)
    internal = sum(item.get("jsdPublic") is False for item in comments)
    origin = {"kind": "JIRA_CLOUD", "cloud_id": cloud_id, "issue_id": issue_id,
              "issue_key": issue_key, "permission_decision_ref": authorization["permission_ref"],
              "issue_content_format": data.get("appliedContentFormat"),
              "comment_pagination": receipts}
    admission = {"capture_scope": "EMPLOYEE_PRIVATE", "consent_basis": "EXTERNAL_SYSTEM_AUTHORIZED_READ",
                 "content_encoding": "UTF-8", "source_system": "jira-cloud",
                 "permission_decision_ref": authorization["permission_ref"],
                 "access_observation": {"restricted_comment_count": restricted,
                                        "jsm_internal_comment_count": internal}}
    return Source(raw, PROFILE, origin,
                  {"source_system": "jira-cloud", "source_instance_id": cloud_id,
                   "entity_type": "issue", "native_id": issue_id, "parent_native_id": None},
                  [{"kind": "MUTABLE_KEY", "value": issue_key, "status": "ACTIVE"}],
                  source_version, anchors[0]["profile_details"], anchors, admission)
