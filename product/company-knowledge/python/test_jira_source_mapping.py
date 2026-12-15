"""用既有 STD-02 固定案例驗舊 Jira 引用接續。"""

import copy
import hashlib
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from jira_source_mapping import MappingRejected, SCHEMA_DIR, bind_jira_evidence, map_jira_source
from company_store import CompanyStore, StoreRejected


class JiraSourceMappingTest(unittest.TestCase):
    def setUp(self) -> None:
        fixtures = json.loads((SCHEMA_DIR / "fixtures/std-02-source-anchor-positive-fixtures.json").read_text(encoding="utf-8"))
        self.anchor = next(row["anchor"] for row in fixtures["fixtures"]
                           if row["anchor"]["profile"] == "JIRA_CLOUD_ENTITY_SEGMENT_V1")
        evidence_fixtures = json.loads((SCHEMA_DIR / "fixtures/std-01-raw-evidence-positive-fixtures.json")
                                       .read_text(encoding="utf-8"))
        self.envelope = next(row["envelope"] for row in evidence_fixtures["fixtures"]
                             if row["envelope"]["evidence_ref"] == self.anchor["evidence_ref"])
        details = self.anchor["profile_details"]
        self.legacy = {
            "knowledge_id": "dafbdde4-f731-4c4f-87d1-8efe68fc456b",
            "revision": 2, "aspect_id": "main",
            "ref": f"{details['issue_key_alias']}#{details['json_pointer']}",
            "digest": self.anchor["representation"]["representation_digest"].removeprefix("sha256:"),
        }

    def test_maps_exact_old_jira_ref_without_reidentifying_record(self) -> None:
        mapped = map_jira_source(self.legacy, self.anchor)
        self.assertEqual(self.legacy["knowledge_id"], mapped["knowledge_id"])
        self.assertEqual(self.anchor["anchor_ref"], mapped["anchor_ref"])
        self.assertEqual("omos.source-anchor.v0.1", mapped["source_anchor_schema_version"])

    def test_mapping_preserves_verification_gaps_and_refuses_removed_payload(self):
        bound = bind_jira_evidence(self.legacy, self.anchor, self.envelope)
        self.assertEqual("NOT_RUN", bound["payload_verification_status"])
        self.assertFalse(bound["raw_payload_verified"])
        unrecorded = copy.deepcopy(self.envelope)
        unrecorded["provenance"].pop("verification_status")
        actual = bind_jira_evidence(self.legacy, self.anchor, unrecorded)
        self.assertIsNone(actual["payload_verification_status"])
        self.assertFalse(actual["raw_payload_verified"])
        for state in ("TOMBSTONED", "PURGED", "RETENTION_EXPIRED"):
            envelope = copy.deepcopy(self.envelope); envelope["payload_retention_state"] = state
            with self.subTest(state=state), self.assertRaises(MappingRejected):
                bind_jira_evidence(self.legacy, self.anchor, envelope)
        envelope = copy.deepcopy(self.envelope); envelope["provenance"]["verification_status"] = "FAIL"
        with self.assertRaises(MappingRejected):
            bind_jira_evidence(self.legacy, self.anchor, envelope)

    def test_personal_python_producer_fields_match_normal_company_caller(self):
        personal = Path(__file__).resolve().parents[3] / ".work/omos-weekly-click-20261130"
        script = ("import json,sys; sys.path.insert(0,sys.argv[1]); "
                  "from omos_jira_source import from_jira; "
                  "fixture=json.load(open(sys.argv[2])); source=from_jira(**fixture['jira_input']); "
                  "print(json.dumps({'anchors':source.anchors,'source_identity':source.source_identity,'source_version':source.source_version}))")
        completed = subprocess.run([sys.executable, "-B", "-c", script, str(personal / "python"),
                                    str(personal / "test/jira_ruby_source_fixture.json")],
                                   capture_output=True, text=True, check=True)
        produced = json.loads(completed.stdout)
        reference = produced["anchors"][0]
        # 合成正式配對沿現有 STD fixture；producer 的精簡引用本身不升格成 STD。
        anchor = copy.deepcopy(self.anchor)
        anchor.update(anchor_ref=reference["source_anchor_ref"], anchor_id=reference["source_anchor_ref"].rsplit(":", 1)[1],
                      profile=reference["source_anchor_profile"], profile_details=reference["profile_details"],
                      source_identity=produced["source_identity"], source_version=produced["source_version"])
        anchor["access"]["permission_decision_ref"] = reference["permission_decision_ref"]
        selector = reference["profile_details"]["text_selector"]
        anchor["representation"].update(representation_ref=selector["representation_ref"],
                                         representation_digest=selector["representation_digest"])
        anchor["quote"].update({key: selector[key] for key in ("exact", "prefix", "suffix")})
        envelope = copy.deepcopy(self.envelope)
        envelope.update(source_identity=anchor["source_identity"], source_version=anchor["source_version"],
                        permission_decision_ref=reference["permission_decision_ref"])
        details = reference["profile_details"]
        with tempfile.TemporaryDirectory() as root:
            store = CompanyStore(Path(root) / "private")
            draft = store.propose({"title": "同版來源相容", "body": selector["exact"], "scope": "SSP",
                "source_refs": [{"ref": details["issue_key_alias"] + "#" + details["json_pointer"],
                                 "digest": selector["representation_digest"].removeprefix("sha256:")}],
                "proposer": "提交者", "idempotency_key": "producer-conformance"})
            store.review(id=draft["id"], scope="SSP", expected_revision=1, reviewer="Owner", decision="APPROVE")
            before = store.path.read_bytes()
            mapped = store.map_jira_sources(id=draft["id"], scope="SSP", anchors=[anchor], envelopes=[envelope])[0]
            for key, value in reference.items():
                self.assertEqual(value, mapped[key])
            self.assertEqual(draft["id"], mapped["knowledge_id"])
            packet = Path(root) / "source.json"
            packet.write_text(json.dumps({"anchors": [anchor], "envelopes": [envelope]}), encoding="utf-8")
            packet.chmod(0o600)
            cli = Path(__file__).resolve().parents[1] / "bin/knowledge"
            run = subprocess.run([str(cli), "map-jira-sources", "--store", str(store.directory), "--id", draft["id"],
                                  "--scope", "SSP", "--input", str(packet)], capture_output=True, text=True)
            self.assertEqual(0, run.returncode, run.stderr)
            self.assertEqual(mapped, json.loads(run.stdout)[0])
            self.assertNotIn("representation_bytes_verified", mapped)
            self.assertNotIn("downstream_eligible", mapped)
            for bad in (reference, {**anchor, "schema_version": "omos.source-anchor.v99"}):
                with self.assertRaises(StoreRejected):
                    store.map_jira_sources(id=draft["id"], scope="SSP", anchors=[bad])
            self.assertEqual(before, store.path.read_bytes())

    def test_verifies_submitted_representation_bytes_and_unicode_selector(self) -> None:
        prefix, exact, suffix = "🙂處理前，", "請先檢查權限", "再存取資料。"
        text = prefix + exact + suffix
        anchor = copy.deepcopy(self.anchor)
        observed = "sha256:" + hashlib.sha256(text.encode("utf-8")).hexdigest()
        anchor["representation"]["representation_digest"] = observed
        selector = anchor["profile_details"]["text_selector"]
        selector.update({"representation_digest": observed, "start": len(prefix),
                         "end": len(prefix) + len(exact), "exact": exact, "prefix": prefix, "suffix": suffix})
        anchor["quote"].update({"exact": exact, "prefix": prefix, "suffix": suffix})
        legacy = {**self.legacy, "digest": observed.removeprefix("sha256:")}
        bound = bind_jira_evidence(legacy, anchor, self.envelope, representation_text=text)
        self.assertTrue(bound["representation_bytes_verified"])
        self.assertEqual(observed, bound["representation_digest"])
        self.assertNotIn("representation_bytes_verified", bind_jira_evidence(legacy, anchor, self.envelope))
        self.assertNotIn("downstream_eligible", bound)
        for changed in (text + "漂移", text.replace("🙂", "X"), [text], "\ud800"):
            with self.subTest(changed=repr(changed)), self.assertRaises(MappingRejected):
                bind_jira_evidence(legacy, anchor, self.envelope, representation_text=changed)
        for change in ("start", "prefix", "suffix"):
            altered = copy.deepcopy(anchor)
            if change == "start":
                altered["profile_details"]["text_selector"]["start"] += 1
            else:
                altered["profile_details"]["text_selector"][change] = "不存在"
                altered["quote"][change] = "不存在"
            with self.subTest(change=change), self.assertRaises(MappingRejected):
                bind_jira_evidence(legacy, altered, self.envelope, representation_text=text)

        with tempfile.TemporaryDirectory() as root:
            store = CompanyStore(Path(root) / "private")
            created = store.propose({"title": "合成來源", "body": exact, "scope": "SSP",
                                     "source_refs": [{"ref": legacy["ref"], "digest": legacy["digest"]}],
                                     "proposer": "提交者", "idempotency_key": "representation-bytes"})
            store.review(id=created["id"], scope="SSP", expected_revision=1,
                         reviewer="知識負責人", decision="APPROVE")
            packet = {"anchors": [anchor], "envelopes": [self.envelope],
                      "representations": {anchor["representation"]["representation_ref"]: text}}
            source = Path(root) / "evidence.json"
            source.write_text(json.dumps(packet), encoding="utf-8")
            source.chmod(0o600)
            cli = Path(__file__).resolve().parents[1] / "bin" / "knowledge"

            def call() -> subprocess.CompletedProcess[str]:
                return subprocess.run([str(cli), "map-jira-sources", "--store", str(store.directory),
                                       "--id", created["id"], "--scope", "SSP", "--input", str(source)],
                                      capture_output=True, text=True, check=False)

            before = store.path.read_bytes()
            result = call()
            self.assertEqual(0, result.returncode, result.stderr)
            self.assertTrue(json.loads(result.stdout)[0]["representation_bytes_verified"])
            for bad in ({}, None, {anchor["representation"]["representation_ref"]: text + "漂移"}):
                packet["representations"] = bad
                source.write_text(json.dumps(packet), encoding="utf-8")
                self.assertEqual(2, call().returncode)
            self.assertEqual(before, store.path.read_bytes())

    def test_binds_same_version_raw_evidence_and_anchor(self) -> None:
        bound = bind_jira_evidence(self.legacy, self.anchor, self.envelope)
        self.assertEqual(self.envelope["schema_version"], bound["raw_evidence_schema_version"])
        self.assertEqual(self.envelope["payload"]["payload_ref"], bound["source_payload_ref"])
        for change in ("source_version", "payload_digest", "acl"):
            changed = copy.deepcopy(self.envelope)
            if change == "source_version":
                changed["source_version"]["value"] = "不同版本"
            elif change == "payload_digest":
                changed["digests"]["raw_digest"] = "sha256:" + "0" * 64
            else:
                changed["access"]["acl_snapshot_ref"] = "urn:omos:acl-snapshot:0198e6d1-0999-7aaa-8bbb-111111111111"
            with self.subTest(change=change), self.assertRaises(MappingRejected):
                bind_jira_evidence(self.legacy, self.anchor, changed)

    def test_approved_store_record_maps_and_missing_anchor_fails_closed(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            store = CompanyStore(Path(root) / "private")
            created = store.propose({
                "title": "正式來源案例", "body": "經核准的內容", "scope": "SSP",
                "source_refs": [{"ref": self.legacy["ref"], "digest": self.legacy["digest"]}],
                "proposer": "提交者", "idempotency_key": "weekly-source-map-001",
            })
            store.review(id=created["id"], scope="SSP", expected_revision=1,
                         reviewer="知識負責人", decision="APPROVE")
            mapped = store.map_jira_sources(id=created["id"], scope="SSP", anchors=[self.anchor])
            self.assertEqual(created["id"], mapped[0]["knowledge_id"])
            self.assertEqual(self.anchor["evidence_ref"], mapped[0]["evidence_ref"])
            paired = store.map_jira_sources(id=created["id"], scope="SSP", anchors=[self.anchor],
                                            envelopes=[self.envelope])
            self.assertEqual(self.envelope["payload"]["payload_ref"], paired[0]["source_payload_ref"])
            with self.assertRaises(StoreRejected):
                store.map_jira_sources(id=created["id"], scope="SSP", anchors=[self.anchor], envelopes=[])
            with self.assertRaises(StoreRejected):
                store.map_jira_sources(id=created["id"], scope="SSP", anchors=[self.anchor],
                                       envelopes=[self.envelope, self.envelope])
            evidence_file = Path(root) / "jira-evidence.json"
            evidence_file.write_text(json.dumps({"anchors": [self.anchor], "envelopes": [self.envelope]}),
                                     encoding="utf-8")
            evidence_file.chmod(0o600)
            cli = Path(__file__).resolve().parents[1] / "bin" / "knowledge.py"
            result = subprocess.run([sys.executable, "-B", str(cli), "map-jira-sources", "--store",
                                     str(Path(root) / "private"), "--id", created["id"], "--scope", "SSP",
                                     "--input", str(evidence_file)], capture_output=True, text=True, check=False)
            self.assertEqual(0, result.returncode, result.stderr)
            self.assertEqual(paired, json.loads(result.stdout))
            with self.assertRaises(StoreRejected):
                store.map_jira_sources(id=created["id"], scope="SSP", anchors=[])
            with self.assertRaises(StoreRejected):
                store.map_jira_sources(id=created["id"], scope="SSP", anchors=[self.anchor, self.anchor])
            invalid = copy.deepcopy(self.anchor)
            invalid.pop("access")
            with self.assertRaises(StoreRejected):
                store.map_jira_sources(id=created["id"], scope="SSP", anchors=[self.anchor, invalid])

    def test_rejects_changed_digest_or_field(self) -> None:
        for field, value in [("digest", "0" * 64), ("ref", "PROJ-123#/fields/summary")]:
            with self.subTest(field=field), self.assertRaises(MappingRejected):
                map_jira_source({**self.legacy, field: value}, self.anchor)

    def test_rejects_incomplete_or_revoked_anchor(self) -> None:
        missing_access = copy.deepcopy(self.anchor)
        missing_access.pop("access")
        with self.assertRaises(MappingRejected):
            map_jira_source(self.legacy, missing_access)
        revoked = copy.deepcopy(self.anchor)
        revoked["source_availability"] = "ACCESS_REVOKED"
        with self.assertRaises(MappingRejected):
            map_jira_source(self.legacy, revoked)

    def test_rejects_uuidv4_relabel_as_canonical_anchor(self) -> None:
        changed = copy.deepcopy(self.anchor)
        changed["anchor_id"] = self.legacy["knowledge_id"]
        with self.assertRaises(MappingRejected):
            map_jira_source(self.legacy, changed)

    def test_rejects_anchor_identity_mismatch_and_empty_selector(self) -> None:
        mismatched = copy.deepcopy(self.anchor)
        mismatched["anchor_ref"] = "urn:omos:source-anchor:0198e6d2-0001-7aaa-8bbb-222222222222"
        with self.assertRaises(MappingRejected):
            map_jira_source(self.legacy, mismatched)
        empty = copy.deepcopy(self.anchor)
        empty["profile_details"]["text_selector"]["end"] = empty["profile_details"]["text_selector"]["start"]
        with self.assertRaises(MappingRejected):
            map_jira_source(self.legacy, empty)

    def test_rejects_field_selector_and_quote_disagreement(self) -> None:
        for change in ("field_id", "quote", "representation_ref"):
            changed = copy.deepcopy(self.anchor)
            if change == "field_id":
                changed["profile_details"]["field_id"] = "summary"
            elif change == "quote":
                changed["quote"]["exact"] = "不同內容"
            else:
                changed["profile_details"]["text_selector"]["representation_ref"] = "urn:wrong"
            with self.subTest(change=change), self.assertRaises(MappingRejected):
                map_jira_source(self.legacy, changed)


if __name__ == "__main__":
    unittest.main()
