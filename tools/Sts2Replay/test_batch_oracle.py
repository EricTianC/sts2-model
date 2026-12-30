"""Unit tests for batch_oracle.py and omp_shards.py (offline, stdlib-only)."""

from __future__ import annotations

import json
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from tools.Sts2Replay import (
    batch_coverage,
    batch_oracle,
    differential,
    headless,
    omp_shards,
    recording,
    scenario_execution,
    scenario_fuzz,
    scenario_policy,
    replay_worker,
    scenario_spec,
)


def _reply(*actions: dict, active: bool = True, choice: dict | None = None) -> dict:
    return {
        "observation": {
            "in_combat": active, "pending_choice": choice, "run_ended": False,
            "combat_ended": not active and choice is None,
            "state_origin": "constructed_combat",
        },
        "legal_actions": {"actions": [{"kind": "answer_choice", "choice": choice}] if choice else list(actions)},
    }


class BatchOracleAndOmpShardsTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.catalog = scenario_spec.load_catalog()

    def test_catalog_counts(self) -> None:
        self.assertEqual(len(self.catalog["cards"]), 718)
        self.assertEqual(len(self.catalog["relics"]), 316)
        self.assertEqual(len(self.catalog["powers"]), 303)
        self.assertEqual(len(self.catalog["potions"]), 68)
        self.assertEqual(len(self.catalog["monsters"]), 122)
        self.assertEqual(len(self.catalog["encounters"]), 80)

    def test_validate_scenario_spec_valid_and_invalid(self) -> None:
        valid = {
            "schema": scenario_spec.SPEC_SCHEMA,
            "id": "silent_survivor_01",
            "mode": "constructed_combat",
            "character": "SILENT",
            "seed": "SEED_001",
            "encounter": "SHRINKER_BEETLE_WEAK",
            "deck": [
                {"entry": "SURVIVOR", "upgraded": False},
                {"entry": "BLADE_DANCE", "upgraded": True},
                "STRIKE_SILENT",
            ],
            "draw_order": [
                {"entry": "BLADE_DANCE", "upgraded": True},
                "SURVIVOR",
            ],
            "relics": ["VAJRA"],
            "potions": ["FIRE_POTION"],
            "action_script": [
                {"kind": "play_card", "entry": "BLADE_DANCE"},
                {"kind": "play_card", "entry": "SURVIVOR"},
                {"kind": "answer_choice", "option_indices": [0]},
            ],
        }
        ok, errs, norm = scenario_spec.validate_scenario_spec(valid, self.catalog)
        self.assertTrue(ok, errs)
        self.assertIsNotNone(norm)
        assert norm is not None
        self.assertEqual(norm["deck"][2], {"entry": "STRIKE_SILENT", "upgraded": False})
        for invalid in (-1, True, 3):
            ok, errors, _ = scenario_spec.validate_scenario_spec(
                {**valid, "max_steps": 2, "explore_steps": invalid}, self.catalog,
            )
            self.assertFalse(ok)
            self.assertIn("explore_steps", "; ".join(errors))

        for bad in ({"kind": "play_card", "target_index": True}, {"kind": "play_card", "target_id": 0},
                    {"kind": "play_card", "entry": "NOT_A_CARD"}, {"kind": "use_potion", "slot": -1},
                    {"kind": "answer_choice", "option_indices": [1, 1]},
                    {"kind": "answer_choice", "skip": True, "option_indices": [0]}):
            ok, errors, _ = scenario_spec.validate_scenario_spec({**valid, "action_script": [bad]}, self.catalog)
            self.assertFalse(ok, bad)
            self.assertIn("action_script[0]", "; ".join(errors))

        # Unknown card + draw_order exceeding deck + hp > max_hp
        bad = {
            "schema": scenario_spec.SPEC_SCHEMA,
            "id": "bad_01",
            "mode": "constructed_combat",
            "character": "SILENT",
            "seed": "S1",
            "max_hp": 50,
            "hp": 60,
            "encounter": "FAKE_ENCOUNTER",
            "deck": [{"entry": "SURVIVOR", "upgraded": False}],
            "draw_order": [
                {"entry": "SURVIVOR", "upgraded": False},
                {"entry": "SURVIVOR", "upgraded": False},
            ],
            "relics": ["NOT_A_RELIC"],
            "potions": ["NOT_A_POTION"],
        }
        ok2, errs2, norm2 = scenario_spec.validate_scenario_spec(bad, self.catalog)
        self.assertFalse(ok2)
        self.assertIsNone(norm2)
        joined = "\n".join(errs2)
        self.assertIn("FAKE_ENCOUNTER", joined)
        self.assertIn("exceeds count in deck", joined)
        self.assertIn("NOT_A_RELIC", joined)
        self.assertIn("NOT_A_POTION", joined)
        self.assertIn("hp (60) cannot exceed max_hp (50)", joined)

    def _write_prefix_trace(self, path: Path) -> dict:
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
                            {
                                "relics": [
                                    {"entry": "VAJRA", "display_amount": 0, "is_used_up": False, "status": "Normal"}
                                ]
                            }
                        ],
                    },
                    "combat_state": {
                        "round_number": 1,
                        "creatures": [
                            {
                                "combat_id": 1,
                                "is_player": True,
                                "is_alive": True,
                                "current_hp": 80,
                                "max_hp": 80,
                                "powers": [],
                            }
                        ],
                        "players": [],
                    },
                },
            },
        ]
        for seq, card in enumerate(("BASH", "SURVIVOR", "STRIKE_SILENT"), start=2):
            events.append(
                {
                    "seq": seq,
                    "combat_index": 1,
                    "event_kind": "action_before_execute",
                    "payload": {
                        "action": {
                            "action_class": "PlayCardAction",
                            "card_model_id": f"CARD.{card}",
                            "card_upgrade_level": 0,
                        }
                    },
                }
            )
        path.parent.mkdir(parents=True, exist_ok=True)
        with open(path, "w", encoding="utf-8") as fh:
            for ev in events:
                fh.write(json.dumps(ev, ensure_ascii=False) + "\n")
        return {"draw_order": ["BASH", "SURVIVOR", "STRIKE_SILENT"]}

    def test_trace_coverage_layers_prefix_clipping_zero(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            trace = Path(tmp) / "prefix.full.ndjson"
            spec = self._write_prefix_trace(trace)
            empty = batch_coverage.empty_coverage()

            # First compared frame diverges => verified prefix clips to zero; reached keeps through it.
            report = {"frames": [{"seq": 2, "differences": [{"path": "creatures.1.hp"}]}]}
            layers = batch_coverage.trace_coverage_layers(trace, report, spec=spec)
            self.assertEqual(set(layers), {"coverage", "reached_coverage", "verified_coverage"})
            self.assertEqual(layers["verified_coverage"], empty)
            self.assertEqual(layers["reached_coverage"]["cards_played_base"], ["BASH"])
            self.assertEqual(layers["coverage"]["cards_played_base"], ["BASH", "STRIKE_SILENT", "SURVIVOR"])

            # No compared frames => both prefix tiers are empty while Oracle coverage stays full.
            layers = batch_coverage.trace_coverage_layers(trace, {"frames": []}, spec=spec)
            self.assertEqual(layers["reached_coverage"], empty)
            self.assertEqual(layers["verified_coverage"], empty)
            self.assertEqual(layers["coverage"]["encounters_seen"], ["SHRINKER_BEETLE_WEAK"])

    def test_trace_coverage_layers_divergence_then_later_match(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            trace = Path(tmp) / "prefix.full.ndjson"
            spec = self._write_prefix_trace(trace)
            report = {
                "frames": [
                    {"seq": 1, "differences": []},
                    {"seq": 2, "differences": [{"path": "creatures.1.block"}]},
                    {"seq": 3, "differences": []},
                    {"seq": 4, "differences": []},
                ]
            }
            layers = batch_coverage.trace_coverage_layers(trace, report, spec=spec)
            verified = layers["verified_coverage"]
            reached = layers["reached_coverage"]
            oracle = layers["coverage"]
            self.assertEqual(verified["encounters_seen"], ["SHRINKER_BEETLE_WEAK"])
            self.assertEqual(verified["cards_played_base"], [])
            self.assertEqual(verified["unplayed_targets"], ["BASH", "STRIKE_SILENT", "SURVIVOR"])
            # Reached covers through the last compared frame, including matches after the divergence.
            self.assertEqual(reached["cards_played_base"], ["BASH", "STRIKE_SILENT", "SURVIVOR"])
            self.assertEqual(reached["unplayed_targets"], [])
            self.assertEqual(oracle["cards_played_base"], ["BASH", "STRIKE_SILENT", "SURVIVOR"])

    def test_trace_coverage_layers_full_match(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            trace = Path(tmp) / "prefix.full.ndjson"
            spec = self._write_prefix_trace(trace)
            report = {
                "frames": [{"seq": seq, "differences": []} for seq in range(1, 5)],
                "status": "match",
            }
            layers = batch_coverage.trace_coverage_layers(trace, report, spec=spec)
            self.assertEqual(layers["reached_coverage"], layers["coverage"])
            self.assertEqual(layers["verified_coverage"], layers["coverage"])
            self.assertEqual(layers["verified_coverage"]["cards_played_base"], ["BASH", "STRIKE_SILENT", "SURVIVOR"])

    def test_mad_science_generation_and_distinct_draw_requests(self):
        specs = scenario_fuzz.generate_fuzz_specs(
            self.catalog, count=9, natural_ratio=0, fuzz_seed=11,
            coverage_report={"uncovered": {"cards_played_base": ["MAD_SCIENCE"]}},
        )
        riders = {card["tinker_time_rider"] for s in specs for card in s["deck"] if card["entry"] == "MAD_SCIENCE"}
        self.assertEqual(riders, {"SAPPING", "VIOLENCE", "CHOKING", "ENERGIZED", "WISDOM", "CHAOS",
                                  "EXPERTISE", "CURIOUS", "IMPROVEMENT"})
        a = {"entry": "MAD_SCIENCE", "tinker_time_rider": "CURIOUS"}
        b = {**a, "tinker_time_rider": "SAPPING"}
        spec = {**specs[0], "deck": [a, b], "draw_order": [b, a]}
        ok, errors, norm = scenario_spec.validate_scenario_spec(spec, self.catalog)
        self.assertTrue(ok, errors)
        self.assertEqual(norm["draw_order"], [b, a])
        for patch in ({"draw_order": [a, a]}, {"draw_order": ["MAD_SCIENCE"]},
                      {"deck": ["MAD_SCIENCE"]}, {"deck": [{**a, "tinker_time_rider": "NONE"}]},
                      {"deck": [{**a, "entry": "BASH"}]}):
            ok, errors, _ = scenario_spec.validate_scenario_spec({**spec, "draw_order": [], **patch}, self.catalog)
            self.assertFalse(ok, (patch, errors))

    def test_sea_glass_requires_an_explicit_orobas_offer(self):
        spec = dict(schema=scenario_spec.SPEC_SCHEMA, id="sea", character="SILENT", seed="SEA",
                    mode="constructed_combat", encounter="SHRINKER_BEETLE_WEAK", relics=["SEA_GLASS"])
        self.assertFalse(scenario_spec.validate_scenario_spec(spec, self.catalog)[0])
        spec["sea_glass_character"] = "regent"
        ok, errors, normalized = scenario_spec.validate_scenario_spec(spec, self.catalog)
        self.assertTrue(ok, errors)
        self.assertEqual(normalized["sea_glass_character"], "REGENT")

    def test_pickup_constraints_preserve_low_hp_and_potion_targets(self) -> None:
        specs = scenario_fuzz.generate_fuzz_specs(
            self.catalog, natural_ratio=0, count=256, fuzz_seed=42,
            coverage_report={"uncovered": {"relics_present": ["SOZU", "FRAGRANT_MUSHROOM"]}},
        )
        sozu = [s for s in specs if "SOZU" in s.get("relics", [])]
        self.assertTrue(sozu)
        for spec in sozu:
            self.assertNotIn("potions", spec)
            self.assertTrue(set(spec["prefer_entries"]).isdisjoint(self.catalog["potions"]))
        self.assertTrue(any(s.get("potions") for s in specs))
        mushroom_hp = [s["hp"] for s in specs if "hp" in s and "FRAGRANT_MUSHROOM" in s.get("relics", [])]
        self.assertEqual(min(mushroom_hp), 16)
        self.assertTrue(any(s.get("hp") == 12 for s in specs))

    def test_shears_and_mushroom_pickup_damage_stacks_in_either_order(self) -> None:
        shears, mushroom = "PRECARIOUS_SHEARS", "FRAGRANT_MUSHROOM"
        specs = scenario_fuzz.generate_fuzz_specs(
            self.catalog, natural_ratio=0, count=512, fuzz_seed=42,
            coverage_report={"uncovered": {"relics_present": [shears, mushroom]}},
        )
        for relics, floor in [([shears], 17), ([mushroom, shears], 32), ([shears, mushroom], 32)]:
            with self.subTest(relics=relics):
                rolls = [s["hp"] for s in specs if s.get("relics") == relics and "hp" in s]
                self.assertEqual(min(rolls), floor)
        manual = {**next(s for s in specs if s.get("relics") == [shears]), "hp": 16, "max_hp": 80}
        ok, errors, normalized = scenario_spec.validate_scenario_spec(manual, self.catalog)
        self.assertTrue(ok, errors)
        self.assertEqual(normalized["hp"], 16)

    def test_structured_fuzzer_determinism_and_validity(self) -> None:
        s1 = scenario_fuzz.generate_fuzz_specs(self.catalog, count=18, fuzz_seed=42)
        s2 = scenario_fuzz.generate_fuzz_specs(self.catalog, count=18, fuzz_seed=42)
        self.assertEqual(s1, s2)
        self.assertEqual(len(s1), 18)
        chars = {s["character"] for s in s1}
        self.assertEqual(chars, set(headless.ALL_CHARACTERS))
        for spec in s1:
            ok, errs, _ = scenario_spec.validate_scenario_spec(spec, self.catalog)
            self.assertTrue(ok, f"{spec['id']}: {errs}")
            self.assertLess(spec["explore_steps"], spec["max_steps"])

    def test_fuzzer_balances_each_mode_across_characters(self) -> None:
        chars = headless.ALL_CHARACTERS
        acts = scenario_spec.VALID_ACT1
        policies = scenario_spec.BUILTIN_POLICIES
        # Split partway through a character lap, with one extra visit in each mode.
        natural = len(chars) * len(acts) * len(policies) + 1
        count = natural + len(chars) * len(policies) + 1
        specs = scenario_fuzz.generate_fuzz_specs(self.catalog, count=count, natural_ratio=natural / count)
        runs = [s for s in specs if s["mode"] == "natural_run"]
        fights = [s for s in specs if s["mode"] == "constructed_combat"]
        self.assertEqual((len(runs), len(fights)), (natural, count - natural))
        for char in chars:
            starts = [s for s in runs if s["character"] == char]
            self.assertEqual({(s["act1"], s["policy"]) for s in starts},
                             {(act, policy) for act in acts for policy in policies})
            self.assertEqual({s["act1"] for s in starts[:len(acts)]}, set(acts))
            self.assertEqual({s["policy"] for s in starts[:len(policies)]}, set(policies))
            self.assertEqual({s["policy"] for s in fights if s["character"] == char}, set(policies))

    def test_fuzzer_targets_survive_pickup_and_upgrade_constraints(self) -> None:
        # Prioritize cards with non-default upgrade limits, including the repeatable one.
        limits = {
            cid: {ov["name"] for ov in card["overrides"]}
            for cid, card in self.catalog["cards"].items()
            if any(ov["name"] == "MaxUpgradeLevel" for ov in card["overrides"])
        }
        relics = self.catalog["relics"]
        pickups = {rid for rid, relic in relics.items()
                   if any(ov["name"] == "AfterObtained" for ov in relic["overrides"])}
        specs = scenario_fuzz.generate_fuzz_specs(
            self.catalog, natural_ratio=0, count=2 * len(relics), fuzz_seed=42,
            coverage_report={"uncovered": {"cards_played_base": list(limits), "relics_present": list(relics)}},
        )
        self.assertEqual({r for s in specs for r in s.get("relics", [])}, set(relics) - {"MASSIVE_SCROLL"})
        upgraded = set()
        for spec in specs:
            targets = spec["deck"][:-4]
            if "ARCHAIC_TOOTH" in spec.get("relics", []):
                self.assertTrue({"BASH", "NEUTRALIZE", "DUALCAST", "UNLEASH", "FALLING_STAR", "FOOLISH_SHOT"}
                                .intersection(c["entry"] for c in spec["deck"]))
            self.assertEqual(spec["prefer_entries"], spec.get("potions", []) + [c["entry"] for c in targets])
            upgraded.update(c["entry"] for c in targets if c["upgraded"])
            if pickups.intersection(spec.get("relics", [])):
                self.assertNotIn("draw_order", spec)
            else:
                self.assertEqual(spec["draw_order"], spec["deck"][:len(targets) + 1])
        self.assertEqual(upgraded, {cid for cid, names in limits.items() if "OnUpgrade" in names})

        # An explicit request is still binding, even for a pickup scenario.
        pickup = next(s for s in specs if pickups.intersection(s.get("relics", [])))
        order = pickup["deck"][:1]
        ok, errors, normalized = scenario_spec.validate_scenario_spec({**pickup, "draw_order": order}, self.catalog)
        self.assertTrue(ok, errors)
        self.assertEqual(normalized["draw_order"], order)
        ok, errors, _ = scenario_spec.validate_scenario_spec(
            {**pickup, "draw_order": pickup["deck"] + order}, self.catalog,
        )
        self.assertFalse(ok)
        self.assertIn("exceeds count in deck", "; ".join(errors))

    def test_setup_choices_are_not_script_steps_and_script_precedes_finish(self) -> None:
        choice = {"min_select": 1, "max_select": 1, "is_combat_pile_choice": False,
                  "options": [{"entry": "BASH"}, {"entry": "STRIKE_IRONCLAD"}]}
        setup = _reply(active=False, choice=choice)
        client = mock.Mock()
        client.reset.return_value = setup
        client.step.side_effect = [
            *([setup] * 8), _reply(active=False, choice={**choice, "min_select": 0}),
            _reply(choice=choice), _reply({"kind": "end_turn", "turn_number": 1}), _reply(active=False),
        ]
        client.export_trace.return_value = {"event_count": 20}
        spec = {
            "id": "setup", "mode": "constructed_combat", "character": "IRONCLAD", "seed": "S",
            "strict_script": True, "action_script": [{"kind": "answer_choice", "option_indices": [1]}],
            "max_steps": 2, "explore_steps": 0,
        }
        info = scenario_execution.execute_scenario(client, spec, Path("setup.sts2rec"), scenario_timeout_sec=None)
        self.assertEqual(client.step.call_args_list, [
            *([mock.call("answer_choice", option_indices=[0], timeout_sec=None)] * 9),
            mock.call("answer_choice", skip=True, timeout_sec=None),
            mock.call("answer_choice", option_indices=[1], timeout_sec=None),
            mock.call("end_turn", timeout_sec=None),
        ])
        self.assertEqual((info["nav_steps"], info["script_matched"], info["finish_steps"]), (10, 1, 1))
        self.assertTrue(info["combat_finished"])
        client.reset.return_value = _reply({"kind": "end_turn", "turn_number": 1})
        with self.assertRaisesRegex(headless.HeadlessOracleError, "strict action_script"):
            scenario_execution.execute_scenario(client, spec, Path("illegal.sts2rec"))

    def test_strict_script_cannot_shorten_a_choice_or_stop_at_early_lethal(self):
        client = mock.Mock()
        client.reset.return_value = _reply(choice={"min_select": 1, "max_select": 2, "is_combat_pile_choice": False,
                                                 "options": [{"entry": "BASH"}]})
        spec = dict(id="choice", mode="constructed_combat", character="IRONCLAD", seed="C", strict_script=True,
                    action_script=[{"kind": "answer_choice", "option_indices": [0, 1]}], max_steps=3)
        with self.assertRaisesRegex(headless.HeadlessOracleError, "not legal"):
            scenario_execution.execute_scenario(client, spec, Path("choice.sts2rec"))
        client.step.assert_not_called()
        client.reset.return_value = _reply({"kind": "play_card", "entry": "BASH", "combat_card_index": 4,
                                           "valid_targets": [3, 7]})
        client.step.return_value = _reply(active=False)
        spec["action_script"] = [{"kind": "play_card", "entry": "BASH", "target_index": 1}, {"kind": "end_turn"}]
        with self.assertRaisesRegex(headless.HeadlessOracleError, "stopped after 1/2"):
            scenario_execution.execute_scenario(client, spec, Path("short.sts2rec"))
        client.step.assert_called_once()
        self.assertEqual(client.step.call_args.kwargs["target_id"], 7)

    def test_invalid_explicit_target_never_changes_to_first(self):
        client = mock.Mock()
        for kind, key in (("play_card", "combat_card_index"), ("use_potion", "slot")):
            step = {"kind": kind, "entry": "TEST"}
            for targets in ([], [8, 9]):
                reply = _reply({**step, key: 1, "valid_targets": targets})
                for plugin, selector in ((False, {"target_index": 2}), (True, {"target_id": 4}),
                                         (False, {"target_index": True}), (True, {"target_id": False})):
                    self.assertIsNone(scenario_policy.try_execute_action(client, reply, {**step, **selector}, plugin=plugin))
        client.step.assert_not_called()

    def test_plugin_handoff_handles_choice_focus_and_free_card_loop(self) -> None:
        spec = {
            "id": "plugin", "mode": "constructed_combat", "character": "SILENT", "seed": "P",
            "policy": {"mode": "plugin", "plugin": "pilot"}, "max_steps": 10,
        }
        ok, errors, normalized = scenario_spec.validate_scenario_spec(spec, self.catalog)
        self.assertTrue(ok, errors)
        assert normalized is not None
        play = {"kind": "play_card", "entry": "STRIKE_SILENT", "combat_card_index": 4, "valid_targets": [2, 3]}
        turn = _reply({**play, "entry": "DEFEND_SILENT", "combat_card_index": 1, "valid_targets": []},
                      play, {"kind": "end_turn", "turn_number": 1})
        turn["observation"]["state_snapshot"] = {"combat_state": {
            "creatures": [{"combat_id": 2, "current_hp": 20}, {"combat_id": 3, "current_hp": 3}],
            "players": [{"piles": {"Hand": [{"combat_card_index": 1, "type": "Skill"},
                                             {"combat_card_index": 4, "type": "Attack"}]}}],
        }}
        pick = _reply(choice={"min_select": 1, "max_select": 1, "is_combat_pile_choice": True,
                              "options": [{"combat_card_index": 9}]})
        client = mock.Mock()
        client.reset.return_value = turn
        client.step.side_effect = [turn] * 4 + [pick] + [turn] * 4 + [_reply(active=False)]
        client.export_trace.return_value = {"event_count": 12}
        pilot = mock.Mock(return_value={"kind": "play_card", "combat_card_index": 1})
        info = scenario_execution.execute_scenario(
            client, normalized, Path("pilot.sts2rec"), scenario_timeout_sec=None, plugin_cache={"pilot": pilot},
        )
        self.assertEqual(pilot.call_count, 5)
        self.assertEqual(client.step.call_args_list[5:], [
            mock.call("answer_choice", combat_card_indices=[9], timeout_sec=None),
            *([mock.call("play_card", combat_card_index=4, target_id=3, timeout_sec=None)] * 3),
            mock.call("end_turn", timeout_sec=None),
        ])
        self.assertEqual(info["finish_steps"], 5)
        self.assertTrue(info["combat_finished"])

        # With one step after the plugin returns, do not start another attack.
        # A choice already opened by the plugin still gets its required answer.
        for response, last in [(turn, mock.call("end_turn", timeout_sec=None)),
                               (pick, mock.call("answer_choice", combat_card_indices=[9], timeout_sec=None))]:
            client.step.reset_mock()
            client.step.side_effect = [response, _reply(active=False)]
            result = scenario_execution.execute_scenario(
                client, {**normalized, "max_steps": 2, "explore_steps": 1}, Path("pilot.sts2rec"),
                scenario_timeout_sec=None, plugin_cache={"pilot": pilot},
            )
            self.assertEqual(client.step.call_args_list, [
                mock.call("play_card", combat_card_index=1, timeout_sec=None), last,
            ])
            self.assertTrue(result["combat_finished"])

    def test_finish_shares_deadline_without_extra_grace(self) -> None:
        client = mock.Mock()
        turn = _reply({"kind": "end_turn", "turn_number": 1})
        client.reset.return_value = client.step.return_value = turn
        spec = {"id": "deadline", "mode": "natural_run", "character": "IRONCLAD", "seed": "T",
                "explore_steps": 1, "max_steps": 3}
        with mock.patch.object(scenario_execution.time, "monotonic", side_effect=[0, 0, 0.5, 0.875, 1.0]):
            with self.assertRaises(headless.HeadlessOracleTimeoutError):
                scenario_execution.execute_scenario(client, spec, Path("timeout.sts2rec"), scenario_timeout_sec=1)
        self.assertEqual(client.step.call_args_list, [
            mock.call("end_turn", timeout_sec=0.5), mock.call("end_turn", timeout_sec=0.125),
        ])
        client.export_trace.assert_not_called()

    def test_recorded_terminal_at_bound_is_not_just_exiting_combat(self) -> None:
        turn = _reply({"kind": "end_turn", "turn_number": 1})
        choice = {"min_select": 1, "max_select": 1, "is_combat_pile_choice": False, "options": [{}]}
        replies = [_reply(active=False), _reply(active=False), turn, _reply(active=False, choice=choice)]
        reasons = ["terminal", "missing_terminal", "max_steps", "pending_choice"]
        specs = [(sid, {"id": sid, "mode": "natural_run", "character": "SILENT", "seed": sid, "max_steps": 1})
                 for sid in reasons]
        recorded_ends = iter([True, False, False, False])

        def export(*, path: Path, timeout_sec: float) -> dict:
            events = ["combat_setup", "action_before_execute"]
            if next(recorded_ends):
                events.append("combat_ended")
            with path.open("wb") as stream:
                count = recording.write_v2_stream((
                    (json.dumps({"seq": seq, "combat_index": 1, "event_kind": kind}) + "\n").encode()
                    for seq, kind in enumerate(events, start=1)
                ), stream)
            return {"event_count": count}

        with (
            tempfile.TemporaryDirectory() as tmp,
            mock.patch.object(headless, "HeadlessOracleClient") as oracle,
            mock.patch.object(replay_worker, "driver"),
            mock.patch.object(differential, "verifier_identity", return_value={}),
            mock.patch.object(differential, "analyze_with_worker") as analyze,
        ):
            client = oracle.return_value
            client.describe_capabilities.return_value = {}
            client.reset.return_value = turn
            client.step.side_effect = replies
            client.export_trace.side_effect = export
            analyze.side_effect = [({"status": s, "frames": []}, None) for s in ["diverged"] + ["incomplete"] * 3]
            summary, _ = batch_oracle.run_batch(specs, out_dir=Path(tmp), workers=1, catalog=self.catalog)
            rows = [json.loads(line) for line in (Path(tmp) / "results.jsonl").read_text().splitlines()]
            self.assertEqual([r["stop_reason"] for r in rows], reasons)
            self.assertEqual(summary["stop_reason_counts"], dict.fromkeys(reasons, 1))
            self.assertEqual(summary["status_counts"], {"DIVERGED": 1, "INCOMPLETE": 3})
            self.assertEqual([r["combat_finished"] for r in rows], [True, False, False, False])

    def test_omp_make_shards_validate_and_triage(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root_tmp = Path(tmp)
            shard_out = root_tmp / "shards_run"
            manifest = omp_shards.make_shards(
                kind="potions",
                out_dir=shard_out,
                shard_size=20,
                max_shards=2,
                catalog=self.catalog,
            )
            self.assertEqual(manifest["shards_created"], 2)
            p1 = Path(manifest["shards"][0]["prompt_md"])
            self.assertTrue(p1.exists())
            prompt_text = p1.read_text(encoding="utf-8")
            self.assertIn("sts2.scenario-spec.v1", prompt_text)
            self.assertIn("reference/sts2/", prompt_text)

            # Simulate DeepSeek markdown-fenced JSONL output with 1 valid + 1 hallucinated + 1 duplicate
            llm_out = root_tmp / "llm_specs"
            llm_out.mkdir()
            valid_line = json.dumps(
                {
                    "schema": scenario_spec.SPEC_SCHEMA,
                    "id": "ds_test_01",
                    "mode": "constructed_combat",
                    "character": "IRONCLAD",
                    "seed": "DS01",
                    "encounter": "SHRINKER_BEETLE_WEAK",
                    "deck": ["BASH", "STRIKE_IRONCLAD", "DEFEND_IRONCLAD"],
                    "draw_order": ["BASH"],
                    "potions": ["FIRE_POTION"],
                }
            )
            bad_line = json.dumps(
                {
                    "schema": scenario_spec.SPEC_SCHEMA,
                    "id": "ds_bad_02",
                    "mode": "constructed_combat",
                    "character": "IRONCLAD",
                    "seed": "DS02",
                    "deck": ["HALLUCINATED_CARD_XYZ"],
                }
            )
            (llm_out / "shard_001.md").write_text(
                f"Here are the scenarios:\n```jsonl\n{valid_line}\n{valid_line}\n{bad_line}\n```\n",
                encoding="utf-8",
            )
            clean_jsonl = root_tmp / "clean.jsonl"
            vrep = omp_shards.validate_specs_path(llm_out, clean_out=clean_jsonl, catalog=self.catalog)
            self.assertEqual(vrep["valid_count"], 1)
            self.assertEqual(vrep["invalid_count"], 2)
            self.assertEqual(len(clean_jsonl.read_text(encoding="utf-8").strip().splitlines()), 1)

            # Test divergence triage bundle creation
            fake_batch = root_tmp / "batch_out"
            (fake_batch / "divergences").mkdir(parents=True)
            diff_file = fake_batch / "divergences" / "ds_test_01.diff.json"
            diff_file.write_text(
                json.dumps(
                    {
                        "id": "ds_test_01",
                        "status": "DIVERGED",
                        "signature": "DIVERGED:play_card:creatures.*.current_hp",
                        "spec": json.loads(valid_line),
                        "trace_path": "traces/ds_test_01.sts2rec",
                        "first_divergence": {
                            "seq": 22,
                            "label": "play_card",
                            "differences": [{"path": "creatures.1.current_hp", "observed": 30, "predicted": 32}],
                        },
                        "coverage": {
                            "cards_played_base": ["BASH"],
                            "potions_used": ["FIRE_POTION"],
                            "powers_observed": ["VULNERABLE_POWER"],
                            "monsters_encountered": ["SHRINKER_BEETLE"],
                        },
                    }
                ),
                encoding="utf-8",
            )
            (fake_batch / "summary.json").write_text(
                json.dumps(
                    {
                        "divergence_clusters": [
                            {
                                "signature": "DIVERGED:play_card:creatures.*.current_hp",
                                "status": "DIVERGED",
                                "count": 3,
                                "example_ids": ["ds_test_01", "ds_test_02", "ds_test_03"],
                                "example_diff_json": "divergences/ds_test_01.diff.json",
                                "example_trace": "traces/ds_test_01.sts2rec",
                            }
                        ]
                    }
                ),
                encoding="utf-8",
            )
            triage_dir = root_tmp / "triage"
            tidx = omp_shards.triage_divergences(fake_batch, triage_dir, catalog=self.catalog)
            self.assertEqual(tidx["total_clusters"], 1)
            bundle = json.loads(Path(tidx["clusters"][0]["bundle_json"]).read_text(encoding="utf-8"))
            ref_ids = {r["id"] for r in bundle["source_references"]}
            self.assertIn("BASH", ref_ids)
            self.assertIn("FIRE_POTION", ref_ids)
            self.assertIn("VULNERABLE_POWER", ref_ids)


if __name__ == "__main__":
    unittest.main()
