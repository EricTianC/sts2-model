"""Offline unit tests for plugin_loader.py, campaign.py, and upgraded batch_oracle/headless features."""

from __future__ import annotations

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from tools.Sts2Replay import (
    batch_coverage,
    campaign,
    campaign_generators,
    campaign_ingest,
    campaign_recheck,
    campaign_store,
    campaign_tasks,
    differential,
    headless,
    plugin_loader,
    repair,
    replay_worker,
    scenario_spec,
)


def _write_fake_trace(path: Path, events: list[dict]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "w", encoding="utf-8") as fh:
        for ev in events:
            fh.write(json.dumps(ev, ensure_ascii=False) + "\n")


class PluginLoaderAndCampaignTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.catalog = scenario_spec.load_catalog()

    def test_plugin_loader_valid_nondet_and_invalid_specs(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tdir = Path(tmp)

            # 1. Valid plugin using full Python stdlib (json, hashlib, dataclasses) + custom choose_action
            good = tdir / "gen_good.py"
            good.write_text(
                "\n".join(
                    [
                        "from dataclasses import dataclass",
                        "import hashlib, json",
                        'GENERATOR_NAME = "gen_good"',
                        'RATIONALE = "Test stdlib access + determinism + choose_action"',
                        "@dataclass",
                        "class Pick:",
                        "    entry: str",
                        "def generate(rng, catalog, n):",
                        "    out = []",
                        "    for i in range(n):",
                        "        h = hashlib.sha256(f'{rng.randint(0, 999999)}:{i}'.encode()).hexdigest()[:8]",
                        "        p = Pick('SURVIVOR')",
                        "        out.append({",
                        "            'schema': 'sts2.scenario-spec.v1',",
                        "            'id': f'good_{i}_{h}',",
                        "            'mode': 'constructed_combat',",
                        "            'character': 'SILENT',",
                        "            'seed': f'S_{h}',",
                        "            'encounter': 'SHRINKER_BEETLE_WEAK',",
                        "            'deck': [p.entry, 'STRIKE_SILENT', 'DEFEND_SILENT'],",
                        "            'draw_order': [p.entry],",
                        "            'prefer_entries': [p.entry],",
                        "        })",
                        "    return out",
                        "def choose_action(rng, obs, legal_actions, mem):",
                        "    mem['calls'] = mem.get('calls', 0) + 1",
                        "    return None",
                    ]
                )
                + "\n",
                encoding="utf-8",
            )
            rep = plugin_loader.verify_plugin(good, self.catalog, sample_n=3)
            self.assertTrue(rep["ok"], rep["errors"])
            self.assertTrue(rep["deterministic"])
            self.assertTrue(rep["has_choose_action"])
            self.assertEqual(rep["valid_count"], 3)

            # 2. Nondeterministic plugin (uses global random instead of rng) must be rejected
            nondet = tdir / "gen_nondet.py"
            nondet.write_text(
                "\n".join(
                    [
                        "import random",
                        "def generate(rng, catalog, n):",
                        "    return [{",
                        "        'schema': 'sts2.scenario-spec.v1',",
                        "        'id': f'nd_{random.randint(1, 10**9)}',",
                        "        'mode': 'natural_run',",
                        "        'character': 'IRONCLAD',",
                        "        'seed': 'S1',",
                        "    }]",
                    ]
                )
                + "\n",
                encoding="utf-8",
            )
            rep_nd = plugin_loader.verify_plugin(nondet, self.catalog, sample_n=1)
            self.assertFalse(rep_nd["ok"])
            self.assertFalse(rep_nd["deterministic"])

            # 3. Hallucinated card ID must be rejected
            bad_card = tdir / "gen_bad_card.py"
            bad_card.write_text(
                "\n".join(
                    [
                        "def generate(rng, catalog, n):",
                        "    return [{",
                        "        'schema': 'sts2.scenario-spec.v1',",
                        "        'id': 'bc_01',",
                        "        'mode': 'constructed_combat',",
                        "        'character': 'IRONCLAD',",
                        "        'seed': 'S1',",
                        "        'deck': ['NOT_A_REAL_CARD'],",
                        "    }]",
                    ]
                )
                + "\n",
                encoding="utf-8",
            )
            rep_bc = plugin_loader.verify_plugin(bad_card, self.catalog, sample_n=1)
            self.assertFalse(rep_bc["ok"])
            self.assertTrue(any("NOT_A_REAL_CARD" in e for e in rep_bc["errors"]))

    def test_policy_validation_and_headless_timeout(self) -> None:
        base = {
            "schema": scenario_spec.SPEC_SCHEMA,
            "id": "pol_01",
            "mode": "natural_run",
            "character": "DEFECT",
            "seed": "P01",
        }
        for pol in (
            "basic_combat",
            "seeded_random",
            {"mode": "seeded_random", "pass_prob": 0.25},
            {"mode": "plugin", "plugin": "/tmp/gen_x.py"},
        ):
            ok, errs, norm = scenario_spec.validate_scenario_spec({**base, "policy": pol, "red_team": True}, self.catalog)
            self.assertTrue(ok, errs)
            assert norm is not None
            self.assertTrue(norm["red_team"])

        for attrs, expected in (({"generator": "pilot"}, 4), ({"red_team": True, "generator": "pilot"}, 7),
                                ({"generator": "pilot", "explore_steps": 2}, 2)):
            ok, errs, norm = scenario_spec.validate_scenario_spec({**base, "max_steps": 7, **attrs}, self.catalog)
            self.assertTrue(ok, errs)
            assert norm is not None
            self.assertEqual(norm["explore_steps"], expected)

        ok_bad, errs_bad, _ = scenario_spec.validate_scenario_spec({**base, "policy": "gimmick_mode"}, self.catalog)
        self.assertFalse(ok_bad)
        self.assertTrue(any("invalid policy" in e for e in errs_bad))

        # Test HeadlessOracleClient._readline_with_timeout kills hung subprocess cleanly
        client = headless.HeadlessOracleClient(default_timeout_sec=0.2)
        client._proc = subprocess.Popen(
            [sys.executable, "-c", "import time; time.sleep(10)"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            bufsize=0,
        )
        try:
            with self.assertRaises(headless.HeadlessOracleTimeoutError):
                client._call({"cmd": "ping"}, timeout_sec=0.15)
            self.assertIsNotNone(client._proc.poll())
        finally:
            client.__exit__(None, None, None)

    def test_extract_trace_coverage_boundaries_moves_relics_unplayed(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            trace = Path(tmp) / "synthetic.full.ndjson"
            events = [
                {
                    "seq": 1,
                    "combat_index": 1,
                    "event_kind": "combat_setup",
                    "payload": {"encounter_id": "ENCOUNTER.SHRINKER_BEETLE_WEAK"},
                    "state_snapshot": {
                        "run_state": {
                            "run_state_mode": "full",
                            "run_rng_set": {"rngs": {"combat_card_selection": {"counter": 1}}},
                            "players": [
                                {"relics": [{"entry": "PEN_NIB", "display_amount": 0, "is_used_up": False, "status": "Normal"}]}
                            ],
                        },
                        "combat_state": {
                            "round_number": 1,
                            "creatures": [
                                {"combat_id": 1, "is_player": True, "is_alive": True, "current_hp": 80, "max_hp": 80, "powers": []},
                                {"combat_id": 2, "model_id": "MONSTER.SHRINKER_BEETLE", "is_player": False, "is_pet": False, "is_alive": True, "monster": {"spawned_this_turn": True}, "powers": []},
                            ],
                            "players": [
                                {
                                    "player_net_id": "1",
                                    "osty_combat_id": 9,
                                    "is_osty_alive": True,
                                    "piles": {"Hand": [{"entry": "A"}] * 10, "Draw": [], "Discard": [{"entry": "B"}], "Exhaust": []},
                                }
                            ],
                        },
                    },
                },
                {
                    "seq": 2,
                    "combat_index": 1,
                    "event_kind": "combat_history_entry",
                    "payload": {
                        "history_entry": {
                            "entry_type": "MonsterPerformedMoveEntry",
                            "monster_id": "MONSTER.SHRINKER_BEETLE",
                            "move": {"id": "SHRINK_MOVE"},
                        }
                    },
                    "state_snapshot": {
                        "run_state": {
                            "run_state_mode": "full",
                            "run_rng_set": {"rngs": {"combat_card_selection": {"counter": 2}}},
                            "players": [
                                {"relics": [{"entry": "PEN_NIB", "display_amount": 1, "is_used_up": False, "status": "Normal"}]}
                            ],
                        },
                        "combat_state": {
                            "round_number": 5,
                            "creatures": [
                                {
                                    "combat_id": 1,
                                    "is_player": True,
                                    "is_alive": True,
                                    "current_hp": 10,
                                    "max_hp": 80,
                                    "powers": [{"entry": "STRENGTH_POWER", "amount": -2}],
                                },
                                {"combat_id": 2, "model_id": "MONSTER.SHRINKER_BEETLE", "is_player": False, "is_pet": False, "is_alive": True, "powers": []},
                                {"combat_id": 3, "model_id": "MONSTER.SLIME", "is_player": False, "is_pet": False, "is_alive": True, "monster": {"spawned_this_turn": True}, "powers": []},
                            ],
                            "players": [
                                {
                                    "player_net_id": "1",
                                    "osty_combat_id": 9,
                                    "is_osty_alive": False,
                                    "piles": {"Hand": [], "Draw": [{"entry": "B"}], "Discard": [], "Exhaust": [{"entry": "X"}]},
                                }
                            ],
                        },
                    },
                },
                {
                    "seq": 3,
                    "combat_index": 1,
                    "event_kind": "combat_history_entry",
                    "payload": {
                        "history_entry": {
                            "entry_type": "DamageReceivedEntry",
                            "receiver_combat_id": 1,
                            "damage_result": {"was_block_broken": True, "unblocked_damage": 15},
                        }
                    },
                    "state_snapshot": {
                        "combat_state": {
                            "round_number": 5,
                            "creatures": [
                                {"combat_id": 1, "is_player": True, "is_alive": True, "current_hp": 24, "max_hp": 80, "powers": []}
                            ],
                            "players": [],
                        }
                    },
                },
                {
                    "seq": 4,
                    "combat_index": 1,
                    "event_kind": "player_choice_received",
                    "payload": {"indexes": [-1]},
                },
                {
                    "seq": 5,
                    "combat_index": 1,
                    "event_kind": "action_before_execute",
                    "payload": {"action": {"action_class": "PlayCardAction", "card_model_id": "CARD.BASH", "card_upgrade_level": 0}},
                },
            ]
            _write_fake_trace(trace, events)
            spec = {"draw_order": ["BASH", "NEVER_PLAYED_CARD"], "prefer_entries": ["NEVER_PLAYED_CARD"]}
            cov = batch_coverage.extract_trace_coverage(trace, 1, spec=spec)
            self.assertEqual(cov["monster_moves_executed"], ["SHRINKER_BEETLE:SHRINK_MOVE"])
            self.assertEqual(cov["relics_counter_changed"], ["PEN_NIB"])
            self.assertEqual(cov["unplayed_targets"], ["NEVER_PLAYED_CARD"])
            flags = set(cov["boundary_flags"])
            for expected_flag in (
                "hand_full_10",
                "deck_reshuffled",
                "card_exhausted",
                "choice_skipped",
                "block_broken",
                "player_low_hp",
                "death_prevented",
                "osty_died_or_revived",
                "enemy_spawned",
                "negative_power",
                "multi_turn_5plus",
            ):
                self.assertIn(expected_flag, flags)

    def test_campaign_full_lifecycle_version_lock_triage_and_recheck(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root_tmp = Path(tmp)
            cdir = root_tmp / "camp"
            identity = {
                "oracle_kind": "sts2_headless_oracle",
                "oracle_version": "0.1.0",
                "game_version": "v0.115.0",
                "game_commit": "5b7e59a8",
                "assembly_sha256": "aaa111",
                "patch_ledger_hash": "bbb222",
            }
            meta = campaign_store.init_campaign(cdir, offline_identity=identity)
            self.assertEqual(meta["oracle"]["assembly_sha256"], "aaa111")

            # Register a generator plugin
            plug = root_tmp / "gen_demo.py"
            plug.write_text(
                "\n".join(
                    [
                        'GENERATOR_NAME = "gen_demo"',
                        'RATIONALE = "Demo plugin"',
                        "def generate(rng, catalog, n):",
                        "    return [{",
                        "        'schema': 'sts2.scenario-spec.v1',",
                        "        'id': f'demo_{i}',",
                        "        'mode': 'natural_run',",
                        "        'character': 'IRONCLAD',",
                        "        'seed': f'D_{rng.randint(1, 9999)}_{i}',",
                        "    } for i in range(n)]",
                    ]
                )
                + "\n",
                encoding="utf-8",
            )
            chk = campaign_generators.check_and_register_generator(cdir, plug, install=True, sample_n=2, catalog=self.catalog)
            self.assertTrue(chk["ok"], chk["errors"])
            self.assertTrue(chk["registered"])

            # Fake batch_out #1: 1 novel MATCH (kept), 1 redundant MATCH (not kept), 1 DIVERGED (kept)
            b1 = root_tmp / "batch1"
            (b1 / "traces").mkdir(parents=True)
            (b1 / "divergences").mkdir(parents=True)
            for fn in ("s_novel.sts2rec", "s_dup.sts2rec", "s_div.sts2rec"):
                (b1 / "traces" / fn).write_text("dummy\n", encoding="utf-8")
            sig_str = "DIVERGED:play_card:creatures.*.current_hp"
            (b1 / "divergences" / "s_div.diff.json").write_text(
                json.dumps(
                    {
                        "id": "s_div",
                        "status": "DIVERGED",
                        "signature": sig_str,
                        "spec": {"id": "s_div", "mode": "natural_run", "character": "IRONCLAD", "seed": "S3"},
                        "first_divergence": {"seq": 5, "label": "play_card", "differences": [{"path": "creatures.1.current_hp", "observed": 10, "predicted": 12}]},
                        "coverage": {"cards_played_base": ["BASH"]},
                    }
                ),
                encoding="utf-8",
            )
            (b1 / "summary.json").write_text(
                json.dumps({"oracle": identity, "status_counts": {"MATCH": 2, "DIVERGED": 1},
                            "stop_reason_counts": {"terminal": 2, "max_steps": 1}}),
                encoding="utf-8",
            )
            rows = [
                {
                    "id": "s_novel",
                    "status": "MATCH",
                    "stop_reason": "terminal",
                    "frames_matched": 10,
                    "frames_total": 10,
                    "generator": "gen_demo",
                    "trace_path": "traces/s_novel.sts2rec",
                    "coverage": {"cards_played_base": ["STRIKE_IRONCLAD"], "boundary_flags": ["block_broken"], "unplayed_targets": ["BARRICADE"]},
                    "spec": {"id": "s_novel", "mode": "natural_run", "character": "IRONCLAD", "seed": "S1"},
                },
                {
                    "id": "s_dup",
                    "status": "MATCH",
                    "stop_reason": "terminal",
                    "frames_matched": 8,
                    "frames_total": 8,
                    "generator": "gen_demo",
                    "trace_path": "traces/s_dup.sts2rec",
                    "coverage": {"cards_played_base": ["STRIKE_IRONCLAD"], "boundary_flags": ["block_broken"]},
                    "spec": {"id": "s_dup", "mode": "natural_run", "character": "IRONCLAD", "seed": "S2"},
                },
                {
                    "id": "s_div",
                    "status": "DIVERGED",
                    "stop_reason": "max_steps",
                    "signature": sig_str,
                    "frames_matched": 3,
                    "frames_total": 5,
                    "generator": "gen_demo",
                    "trace_path": "traces/s_div.sts2rec",
                    "diff_json_path": "divergences/s_div.diff.json",
                    "first_divergence": {"seq": 5, "label": "play_card", "differences": [{"path": "creatures.1.current_hp", "observed": 10, "predicted": 12}]},
                    "coverage": {"cards_played_base": ["BASH"]},
                    "spec": {"id": "s_div", "mode": "natural_run", "character": "IRONCLAD", "seed": "S3"},
                },
            ]
            for row in rows:
                row["audit"] = {"version": 2, "trusted": True, "scenario": "SATISFIED",
                                "oracle": "VALID", "recording": "COMPLETE", "issues": []}
            # Exercise non-terminal quarantine independently of raw prefix coverage.
            rows[1]["stop_reason"], rows[2]["stop_reason"] = "max_steps", "terminal"
            rows[0]["reached_coverage"] = rows[0]["verified_coverage"] = rows[0]["coverage"]
            rows[2]["reached_coverage"] = rows[2]["coverage"]
            (b1 / "results.jsonl").write_text("".join(json.dumps(r) + "\n" for r in rows), encoding="utf-8")
            ing = campaign_ingest.ingest_batch(cdir, b1, round_label="r01", catalog=self.catalog)
            self.assertEqual(ing["stop_reason_counts"], {"terminal": 2, "max_steps": 1})
            self.assertEqual(ing["traces_kept"], 3)  # The redundant MATCH lacks a terminal checkpoint.
            self.assertEqual(ing["evidence_counts"], {"TRUSTED": 2, "UNKNOWN": 1})
            self.assertEqual(len(ing["new_open_signatures"]), 1)
            sid = ing["new_open_signatures"][0]
            repeated = campaign_ingest.ingest_batch(cdir, b1, catalog=self.catalog)
            self.assertTrue(repeated["already_ingested"])
            self.assertEqual(campaign.get_status(cdir, catalog=self.catalog)["rounds"], 1)

            # Version lock mismatch must fail fast!
            b_bad = root_tmp / "batch_wrong_ver"
            b_bad.mkdir()
            (b_bad / "summary.json").write_text(
                json.dumps({"oracle": {**identity, "assembly_sha256": "different_hash"}, "status_counts": {}}),
                encoding="utf-8",
            )
            (b_bad / "results.jsonl").write_text("", encoding="utf-8")
            with self.assertRaises(ValueError):
                campaign_ingest.ingest_batch(cdir, b_bad, catalog=self.catalog)

            # next-tasks in all 3 modes
            t_plug = campaign_tasks.generate_next_tasks(cdir, mode="plugin", max_tasks=4, catalog=self.catalog)
            self.assertGreaterEqual(t_plug["tasks_created"], 3)
            self.assertTrue(any("BARRICADE" in Path(t["prompt_md"]).read_text(encoding="utf-8") for t in t_plug["tasks"]))

            t_rt = campaign_tasks.generate_next_tasks(cdir, mode="red-team", max_tasks=2, catalog=self.catalog)
            self.assertEqual(t_rt["tasks_created"], 2)

            t_tri = campaign_tasks.generate_next_tasks(cdir, mode="triage", max_tasks=4, catalog=self.catalog)
            self.assertEqual(t_tri["tasks_created"], 1)
            self.assertEqual(t_tri["tasks"][0]["task_id"], sid)

            # Prose, malformed JSON and unrelated adapter work cannot authorize a model task.
            (cdir / "triage/reports" / f"{sid}.md").write_text("# LEAN_BUG")
            report = Path(t_tri["tasks"][0]["expected_output"])
            for text in (" ", "{", "{}"):
                report.write_text(text)
                self.assertEqual(campaign.repair_status(cdir)["signatures"][0]["status"], "OPEN")
            hypothesis = {"sig_id": sid, "hit_count": 1, "revision": 0, "layer": "protocol",
                          "cause": "damage_extraction", "finding": "seq 5 hp 10 vs 12", "plan": "compare payload"}
            report.write_text(json.dumps(hypothesis))
            t_tri2 = campaign_tasks.generate_next_tasks(cdir, mode="triage", max_tasks=4, catalog=self.catalog)
            self.assertEqual(t_tri2["tasks_created"], 0)

            st = campaign.get_status(cdir, catalog=self.catalog)
            self.assertEqual(st["stop_reason_counts"], ing["stop_reason_counts"])
            self.assertEqual(st["signatures"]["counts"]["TRIAGED"], 1)
            self.assertEqual(campaign.repair_status(cdir)["signatures"][0]["route"], "protocol")
            with self.assertRaisesRegex(ValueError, "Not a Lean repair"):
                repair.make_task(cdir, json.loads((cdir / "state/signatures.json").read_bytes())["signatures"],
                                 {}, [sid], ["Sts2Model/Command/CardCmd.lean"])
            self.assertEqual(st["generators"]["gen_demo"]["runs"], 3)
            self.assertEqual(st["generators"]["gen_demo"]["diverged_hits"], 1)

            self.assertEqual(st["generators"]["gen_demo"]["new_signatures"], 1)
            self.assertEqual(st["coverage_counts"]["verified"]["cards_played_any"], 1)
            self.assertEqual(st["totals"]["trusted_match"], 1)
            self.assertEqual(st["coverage_counts"]["trusted"]["cards_played_any"], 1)
            self.assertEqual(st["coverage_counts"]["reached"]["cards_played_any"], 2)

            # Same coarse symptom, another recording with a different failing checkpoint.
            b2 = root_tmp / "batch2"
            (b2 / "traces").mkdir(parents=True)
            (b2 / "traces/second.sts2rec").write_bytes(b"second")
            second = {**rows[2], "id": "second", "trace_path": "traces/second.sts2rec",
                      "first_divergence": {**rows[2]["first_divergence"], "seq": 7}}
            (b2 / "results.jsonl").write_text(json.dumps(second))
            (b2 / "summary.json").write_text(json.dumps({"oracle": identity, "status_counts": {"DIVERGED": 1}}))
            with self.assertRaises(ValueError):
                campaign_ingest.ingest_batch(cdir, b2, round_label="r01", catalog=self.catalog)
            campaign_ingest.ingest_batch(cdir, b2, catalog=self.catalog)
            self.assertEqual(campaign.get_status(cdir, catalog=self.catalog)["stop_reason_counts"],
                             {"terminal": 3, "max_steps": 1})
            self.assertEqual(campaign.get_status(cdir, catalog=self.catalog)["generators"]["gen_demo"]["new_signatures"], 1)
            stale = campaign.repair_status(cdir)["signatures"][0]
            self.assertEqual((stale["samples"], stale["status"]), (2, "OPEN"))
            model = "Sts2Model/Command/CardCmd.lean"
            diagnosis = dict(hypothesis, layer="structural_gap", hit_count=2, cause="damage_application",
                             native="reference/sts2/Attack.cs:1", transition="apply damage after block",
                             change={model + ":1": "route attacks through damage"}, retain={},
                             positive="other attack", negative="fully blocked", primitive="damage")
            report.write_text(json.dumps(diagnosis))
            self.assertEqual(campaign.repair_status(cdir)["signatures"][0]["route"], "design_review")
            ledger = cdir / "state/signatures.json"
            doc = json.loads(ledger.read_bytes())
            sigs = doc["signatures"]
            repair.sync_report(cdir, sigs[sid])
            groups = repair.samples(cdir, json.loads((cdir / "campaign.json").read_bytes()), sigs)
            for invalid in ("tools/Sts2Replay/differential.py", "Sts2Tests/Data/x.tsv", "Sts2Model/../x.lean"):
                with self.assertRaises(ValueError):
                    repair.make_task(cdir, sigs, groups, [sid], [invalid])
            for path in (root_tmp / "reference/sts2/Attack.cs", root_tmp / model):
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text("// attack")
            with mock.patch.object(repair, "ROOT", root_tmp):
                with self.assertRaisesRegex(ValueError, "approve-structure"):
                    repair.make_task(cdir, sigs, groups, [sid], [model])
                with self.assertRaisesRegex(ValueError, "grants"):
                    repair.make_task(cdir, sigs, groups, [sid], [model, "Sts2Model/Extra.lean"], approve_structure=True)
                task = repair.make_task(cdir, sigs, groups, [sid], [model], approve_structure=True)
            ledger.write_text(json.dumps(doc))
            prompt = Path(task["tasks"][0]["prompt_md"]).read_text()
            self.assertIn("r01__s_div.sts2rec", prompt)
            self.assertIn("round_0002__second.sts2rec", prompt)
            second_path = cdir / "corpus/traces/round_0002__second.sts2rec"
            second_path.write_bytes(b"replaced")
            with mock.patch.object(repair, "ROOT", root_tmp), self.assertRaisesRegex(ValueError, "Unverified Oracle evidence"):
                repair.make_task(cdir, sigs, groups, [sid], [model], approve_structure=True)
            second_path.write_bytes(b"second")

            matched = {"status": "match", "frames": [{"seq": s, "differences": []} for s in (5, 7, 9)]}
            later = {**matched, "status": "diverged", "first_divergence": {
                "seq": 9, "label": "end_turn", "differences": [{"path": "creatures.1.block", "observed": 0, "predicted": 5}]}}
            later["frames"] = [*matched["frames"][:2], later["first_divergence"]]
            with (
                mock.patch.object(differential, "verifier_identity", return_value={"build": "test"}),
                mock.patch.object(replay_worker, "driver"),
                mock.patch.object(differential, "analyze_with_worker") as analyze,
                mock.patch.object(batch_coverage, "trace_coverage_layers", return_value={"reached_coverage": {}, "verified_coverage": {}}),
            ):
                analyze.side_effect = [(matched, None), (later, None)]
                rec1 = campaign_recheck.recheck_signatures(cdir, catalog=self.catalog)
                self.assertEqual(rec1["verified"], [])
                self.assertEqual(rec1["verdicts"], {"VERIFIED": 1, "UNMASKED": 1})
                new_sid = rec1["unmasked"][0]["new_sig_id"]
                analyze.side_effect = [(matched, None), (matched, None)]
                rec2 = campaign_recheck.recheck_signatures(cdir, catalog=self.catalog)
                self.assertEqual(set(rec2["verified"]), {sid, new_sid})
                self.assertEqual(rec2["checked"], 2)
                review = {"task_id": task["tasks"][0]["task_id"], "reviewer": "controller", "bypass": "no direct writes",
                          "positive": "other attack: HP -2", "negative": "block: HP unchanged", "proofs": "HP conservation"}
                self.assertFalse(any(i["status"] == "FIXED" for i in campaign.repair_status(cdir)["signatures"]))
                with self.assertRaisesRegex(ValueError, "all-traces"):
                    campaign_recheck.accept_repair(cdir, review)
                analyze.side_effect = [(matched, None)] * 4
                campaign_recheck.recheck_signatures(cdir, all_traces=True, catalog=self.catalog)
                with self.assertRaisesRegex(ValueError, "negative"):
                    campaign_recheck.accept_repair(cdir, dict(review, negative=" "))
                with mock.patch.object(differential, "verifier_identity", return_value={"build": "new"}):
                    with self.assertRaisesRegex(ValueError, "verifier changed"):
                        campaign_recheck.accept_repair(cdir, review)
                report.write_text(json.dumps(dict(diagnosis, primitive="other")))
                with self.assertRaisesRegex(ValueError, "Stale"):
                    campaign_recheck.accept_repair(cdir, review)
                report.write_text(json.dumps(diagnosis))
                self.assertEqual(campaign_recheck.accept_repair(cdir, review)["fixed"], [sid])
                analyze.side_effect = [TimeoutError("hung"), (matched, None)]
                rec3 = campaign_recheck.recheck_signatures(cdir, sig_filter=sid, catalog=self.catalog)
                self.assertEqual(rec3["verdicts"], {"BLOCKED": 1, "VERIFIED": 1})
                self.assertEqual(rec3["verified"], [])
                reopened = next(i for i in campaign.repair_status(cdir)["signatures"] if i["sig_id"] == sid)
                self.assertEqual((reopened["status"], reopened["review"]), ("OPEN", None))
                (cdir / "corpus/traces/r01__s_div.sts2rec").unlink()
                analyze.side_effect = [(matched, None)]
                rec4 = campaign_recheck.recheck_signatures(cdir, sig_filter=sid, catalog=self.catalog)
                self.assertEqual(rec4["missing_traces"], [sid])
                self.assertEqual(rec4["verified"], [])

    def test_repair_distinguishes_masked_changed_and_partial(self) -> None:
        old = {"signature": "old", "seq": 12}
        result = {"status": "DIVERGED", "signature": "other", "matched_seqs": set()}
        for seq, expected in [(8, "BLOCKED"), (12, "CHANGED"), (14, "BLOCKED")]:
            self.assertEqual(repair.verdict(old, {**result, "first_divergence": {"seq": seq}}), expected)
        self.assertEqual(repair.verdict(old, {**result, "status": "MATCH"}), "BLOCKED")
        self.assertEqual(repair.verdict(old, {**result, "matched_seqs": {12}, "status": "INCOMPLETE"}), "PARTIAL")
        self.assertEqual(repair.verdict(old, {**result, "signature": "old", "first_divergence": {"seq": 12}}), "STILL_FAILING")

    def test_historical_matching_trace_can_regress_without_rewriting_baseline(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            campaign_store.init_campaign(root, offline_identity={"game_version": "v0.115.0"})
            batch = root / "rounds" / "legacy"
            batch.mkdir(parents=True)
            row = {"id": "original", "status": "MATCH", "trace_path": "traces/original.sts2rec"}
            (batch / "results.jsonl").write_text(json.dumps(row))
            trace = root / "corpus/traces/legacy__original.sts2rec"
            trace.write_bytes(b"legacy")
            meta = json.loads((root / "campaign.json").read_bytes())
            meta["round_count"] = 1
            meta["rounds"] = [{"source_batch_dir": "old/rounds/legacy", "round_label": "legacy", "traces_kept": 1}]
            (root / "campaign.json").write_text(json.dumps(meta))
            failure = {"seq": 42, "label": "begin", "differences": [{"path": "rng.Niche.counter"}]}
            report = {"status": "diverged", "first_divergence": failure, "frames": [failure]}
            with (
                mock.patch.object(differential, "verifier_identity", return_value={"build": "changed"}),
                mock.patch.object(replay_worker, "driver"),
                mock.patch.object(differential, "analyze_with_worker", return_value=(report, None)),
                mock.patch.object(batch_coverage, "trace_coverage_layers", return_value={
                    "reached_coverage": {"cards_played_base": ["BASH"]}, "verified_coverage": {}}),
            ):
                for _ in range(2):
                    out = campaign_recheck.recheck_signatures(root, all_traces=True, catalog=self.catalog)
                    self.assertEqual(out["regressions"], ["corpus/traces/legacy__original.sts2rec"])
                    self.assertEqual(out["checked"], 1)
            self.assertFalse(out["results"][0]["trusted"])
            self.assertEqual(campaign.repair_status(root)["signatures"], [])
            status = campaign.get_status(root, catalog=self.catalog)
            self.assertEqual(status["replayed"]["reached_coverage"]["cards_played_any"], 1)
            self.assertEqual(status["replayed"]["verified_coverage"]["cards_played_any"], 0)
            self.assertEqual(status["coverage_counts"]["reached"]["cards_played_any"], 0)

    def test_repeated_failures_do_not_win_generator_budget(self) -> None:
        alloc = campaign_generators._allocate_counts([
            {"name": "old", "runs": 50, "diverged_hits": 50},
            {"name": "new", "runs": 50, "verified_hits": 5, "new_signatures": 1},
        ], 20)
        self.assertGreater(alloc["new"], alloc["old"])


if __name__ == "__main__":
    unittest.main()
