"""Offline archive failure paths and adjudication of already validated replays."""

from __future__ import annotations

import tempfile
import unittest
from pathlib import Path

from tools.Sts2Replay import campaign_store, run_campaign as campaign


def _verifier(build: int) -> dict:
    return {"build": build, "protocol_sha256": "a" * 64,
            "processing_sha256": dict.fromkeys(("run_views.py", "run_projection.py", "protocol_projection.py"), "c" * 64)}


class _ArchiveCase(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name) / "campaign"
        self.source = Path(tmp.name) / "source"
        self.source.mkdir()
        self.verifier = _verifier(2)
        identity = {"game_version": "v0.115.0", "assembly_sha256": "b" * 64, "patch_ledger_hash": "c" * 64}
        self.meta = campaign_store.init_campaign(self.root, offline_identity=identity)
        self.archive = campaign._Archive(self.root, self.verifier)
        self.failure = {"schema": "sts2.run-differential.v1", "id": "failed", "status": "ORACLE_ERROR",
                        "verifier": self.verifier, "oracle": None, "audit": {"trusted": False},
                        "trace_path": None, "trace_sha256": None, "error": "oracle unavailable"}


class WholeRunArchiveTests(_ArchiveCase):
    def test_failed_attempts_survive_restart_without_polluting_battle_totals(self):
        self.archive.ingest(self.failure, self.source)
        self.assertTrue(self.archive.ingest(self.failure, self.source)["already_ingested"])
        with self.assertRaisesRegex(ValueError, "already used"):
            self.archive.ingest({**self.failure, "error": "different attempt"}, self.source)
        for status in ("TRUNCATED", "UNSUPPORTED", "UNTRUSTED"):
            self.archive.ingest({**self.failure, "id": status, "status": status, "oracle": self.meta["oracle"]}, self.source)
        summary = campaign._summary(campaign._Archive(self.root, self.verifier), False)
        self.assertEqual(summary["status_counts"], {"ORACLE_ERROR": 1, "TRUNCATED": 1, "UNSUPPORTED": 1,
                                                    "UNTRUSTED": 1, "MATCH": 0, "DIVERGED": 0})
        self.assertEqual(summary["totals"]["quarantined"], 4)
        self.assertEqual(summary["totals"]["trusted_partial"], 0)
        self.assertEqual(campaign_store.read_json(self.root / "campaign.json"), self.meta)
        self.assertEqual(campaign_store.read_json(self.root / "state/observed.json")["totals"]["scenarios"], 0)

    def test_stale_inputs_and_false_claims_cannot_replace_or_upgrade_evidence(self):
        for fields in ({"verifier": {}}, {"oracle": {**self.meta["oracle"], "game_version": "v0.114"}},
                       {"status": "MATCH", "oracle": self.meta["oracle"]},
                       {"status": "DIVERGED", "oracle": self.meta["oracle"]}):
            with self.subTest(fields=fields), self.assertRaises(ValueError):
                self.archive.ingest({**self.failure, **fields}, self.source)
        self.archive.ingest(self.failure, self.source)
        other = campaign._Archive(self.root, {"executable_sha256": "d" * 64})
        self.assertEqual(campaign._summary(other, False)["runs"][0]["verdict"], "STALE")
        with self.assertRaisesRegex(ValueError, "stale"):
            other.ingest(self.failure, self.source)

    def test_quarantine_is_content_addressed_and_detached_from_originals(self):
        trace = self.source / "failed.sts2rec"
        trace.write_bytes(b"partial recording")
        failure = {**self.failure, "trace_path": trace.name, "trace_sha256": campaign_store.digest(trace)}
        detail = self.archive.ingest(failure, self.source)
        trace.write_bytes(b"overwritten outside campaign")
        retained = self.root / detail["trace_path"]
        self.assertEqual(retained.read_bytes(), b"partial recording")
        self.assertEqual(self.archive.load(detail["report_sha256"]), failure)
        for path in (retained, self.root / detail["report_path"]):
            with self.subTest(path=path):
                path.unlink()
                path.write_bytes(b"modified")
                with self.assertRaisesRegex(ValueError, "corrupt"):
                    campaign._summary(self.archive, False)

    def test_partial_publication_is_not_a_run_and_recovery_does_not_clobber_others(self):
        self.archive.ingest(self.failure, self.source)
        second = {**self.failure, "id": "next"}
        self.archive.admit(second, self.source)  # interrupted before the single commit point
        recovered = campaign._Archive(self.root, self.verifier)
        self.assertEqual(list(recovered.runs), ["failed"])
        recovered.ingest(second, self.source)
        recovered.runs["next"]["pending"] = True
        recovered.commit()
        rows = campaign._summary(campaign._Archive(self.root, self.verifier), False)["runs"]
        self.assertEqual({r["id"]: r.get("verdict") for r in rows}, {"failed": None, "next": "PENDING"})
        doc = campaign_store.read_json(recovered.index)
        del doc["runs"]["failed"]
        campaign_store.write_json(recovered.index, doc)
        with self.assertRaisesRegex(ValueError, "index"):
            campaign._Archive(self.root, self.verifier)

    def test_reject_escape_and_poisoned_object_before_publish(self):
        outside = self.source.parent / "outside.sts2rec"
        outside.write_bytes(b"private")
        (self.source / "linked.sts2rec").symlink_to(outside)
        report = {**self.failure, "trace_sha256": campaign_store.digest(outside)}
        for raw in (str(outside), "../outside.sts2rec", "linked.sts2rec"):
            with self.subTest(raw=raw), self.assertRaises(ValueError):
                self.archive.ingest({**report, "trace_path": raw}, self.source)
        local = self.source / "legitimate.sts2rec"
        local.write_bytes(b"different bytes")
        with self.assertRaisesRegex(ValueError, "digest"):
            self.archive.ingest({**report, "trace_path": str(local)}, self.source)
        dest = self.archive.path("traces", campaign_store.digest(local))
        dest.symlink_to(outside)
        with self.assertRaisesRegex(ValueError, "regular"):
            self.archive.ingest({**report, "trace_path": local.name, "trace_sha256": campaign_store.digest(local)}, self.source)
        self.assertEqual(outside.read_bytes(), b"private")
        self.assertFalse(campaign._Archive(self.root, self.verifier).runs)


def _attempt(name: str, *, mismatch: bool) -> dict:
    observed = {"phase": "event", "state": {"gold": 20}, "legal": []}
    predicted = {**observed, "state": {"gold": 21}} if mismatch else observed
    delta = {"path": "state.gold", "observed": 20, "predicted": 21}
    frame = {"step": 0, "action": None, "observed": observed, "predicted": predicted,
             "differences": [delta] if mismatch else []}
    return {"id": name, "capture_id": f"capture-{name}", "trace_sha256": campaign._sha(name.encode()),
            "verifier": _verifier(2), "oracle": {"game_version": "v0.115.0"}, "audit": {"trusted": True},
            "status": "DIVERGED" if mismatch else "TRUNCATED", "outcome": None,
            "config": {"character": "SILENT", "seed": "S", "game_mode": "Standard", "ascension": 0},
            "actions": [], "frames": [frame],
            "first_divergence": {"step": 0, "category": "value", **delta} if mismatch else None}


class RecheckVerdictTests(_ArchiveCase):
    def test_fixed_prefix_is_not_a_whole_run_or_a_license_to_promote_raw_truncations(self):
        old = {**_attempt("old", mismatch=True), "verifier": _verifier(1)}
        first = _attempt("first", mismatch=False)
        next_run = _attempt("second", mismatch=False)
        witness = campaign._witness(self.archive, {"original": "old", "checks": ["first", "second"]}, old, first,
                                    next_run, first["verifier"])
        self.assertEqual((witness["verdict"], witness["status"]), ("PREFIX_VERIFIED", "TRUNCATED"))
        with self.assertRaises(ValueError):
            campaign._eligible(self.archive, first, next_run, first["verifier"])
        next_run["frames"][0]["predicted"] = None
        self.assertEqual(campaign._verdict(self.archive, old, next_run), "INCOMPLETE")

    def test_root_cluster_does_not_certify_changed_native_state_or_a_recycled_capture(self):
        old, first, second = [_attempt(k, mismatch=True) for k in ("a", "b", "c")]
        entry = {"original": "a", "checks": ["b", "c"]}
        verifier = old["verifier"]
        self.assertEqual(campaign._witness(self.archive, entry, old, first, second, verifier)["verdict"], "REPRODUCED")
        for key in ("id", "capture_id", "trace_sha256"):
            with self.subTest(key=key), self.assertRaises(ValueError):
                campaign._witness(self.archive, entry, old, first, {**second, key: first[key]}, verifier)
        with self.assertRaises(ValueError):
            campaign._witness(self.archive, entry, old, first, second, {"build": 3})
        second["frames"][0]["observed"]["floor"] = 1
        self.assertEqual(campaign._signature(first), campaign._signature(second))
        self.assertEqual(campaign._verdict(self.archive, old, second), "NATIVE_CHANGED")
        with self.assertRaises(ValueError):
            campaign._witness(self.archive, entry, old, first, second, verifier)
