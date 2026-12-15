"""High-signal tests for tools.Sts2Replay. Run after `lake build sts2sim`."""

from __future__ import annotations

import copy
import gzip
import json
import tempfile
import unittest
from contextlib import ExitStack
from pathlib import Path

from . import differential, protocol, recording

RNG = {"counter": 0, "s0": "1", "s1": "2", "s2": "3", "s3": "4"}
STREAM_NAMES = ("Shuffle", "MonsterAi", "CombatTargets", "CombatEnergyCosts", "CombatCardSelection",
                "CombatCardGeneration", "CombatPotionGeneration", "CombatOrbs", "Niche")


def card_snapshot(entry, index, owner, combat_card_index=None, upgrade=0, **over):
    card = {
        "index": index, "instance_id": 1000 + index, "owner_net_id": str(owner),
        "deck_version_id": None, "clone_of_id": None, "combat_card_index": combat_card_index,
        "gains_block": entry.startswith("DEFEND"), "id": f"CARD.{entry}", "entry": entry,
        "type": "Skill" if entry.startswith("DEFEND") or entry == "SURVIVOR" else "Attack",
        "rarity": "Basic", "target_type": "Self" if entry.startswith("DEFEND") or entry == "SURVIVOR" else "AnyEnemy",
        "current_upgrade_level": upgrade, "max_upgrade_level": 1, "is_upgraded": upgrade > 0,
        "base_replay_count": 0, "extra_replay_this_turn": 0, "exhaust_on_next_play": False,
        "should_retain_this_turn": False, "has_single_turn_retain": False, "is_sly_this_turn": False,
        "has_single_turn_sly": False, "is_dupe": False, "floor_added_to_deck": 1,
        "energy_cost": {"canonical": 1, "base": 1, "costs_x": False, "captured_x_value": None,
                        "has_local_modifiers": False, "amount_to_spend": 1, "local_modifiers": []},
        "star_cost": {"canonical": -1, "base": -1, "current": -1, "costs_x": False,
                      "last_stars_spent": 0, "temporary_star_costs": []},
        "keywords": [], "tags": ["Defend"] if entry.startswith("DEFEND") else [],
    }
    card.update(over)
    return card


def creature_snapshot(cid, model_id, side, hp, max_hp, *, is_player=False, player_net_id=None,
                      is_pet=False, pet_owner_net_id=None, powers=None, monster=None):
    return {
        "combat_id": cid, "model_id": model_id, "side": side, "current_hp": hp, "max_hp": max_hp,
        "block": 0, "powers": powers or [], "is_player": is_player, "is_pet": is_pet,
        "is_monster": not is_player and not is_pet, "player_net_id": None if player_net_id is None else str(player_net_id),
        "pet_owner_net_id": None if pet_owner_net_id is None else str(pet_owner_net_id), "monster": monster,
    }


def monster_snapshot():
    return {"move_state_machine": {"performed_first_move": False, "current_state_id": "FIRST_ACID_GOOP",
                                   "state_log": []},
            "next_move": {"id": None}, "intends_to_attack": False, "spawned_this_turn": False}


def make_snapshot(*, game_mode="Standard", is_custom=False, players=None, run_models=None,
                  dominion_id=None, choice_ids=None, enemies=None):
    if players is None:
        players = [{"pid": 1, "character": "SILENT", "draw": ["SURVIVOR", "STRIKE_SILENT", "DEFEND_SILENT",
                                                              "DEFEND_SILENT", "STRIKE_SILENT"],
                    "relics": [], "arrows": [], "potions": [], "card_base": 0}]
    if enemies is None:
        enemies = [len(players)]
    run_players = []
    combat_players = []
    creatures = []
    for slot, spec in enumerate(players):
        pid = spec.get("pid", slot + 1)
        character = spec.get("character", "SILENT")
        base = spec.get("card_base", slot * 100)
        draw = [card_snapshot(entry, i, pid, base + i, **spec.get("card_over", {}).get(entry, {}))
                for i, entry in enumerate(spec.get("draw", []))]
        master = [card_snapshot("STRIKE_SILENT", 0, pid, None, 0)]
        relics = []
        for r in spec.get("relics", []):
            relics.append({"index": len(relics), "instance_id": 2000 + len(relics), "id": f"RELIC.{r}",
                           "entry": r, "rarity": "Starter", "status": "Normal", "stack_count": 1,
                           "show_counter": False, "display_amount": 0, "is_used_up": False,
                           "is_wax": False, "is_melted": False})
        potions = spec.get("potions", [])
        slots = [{"slot_index": i, "has_potion": True, "id": f"POTION.{name}"}
                 if name else {"slot_index": i, "has_potion": False, "id": None} for i, name in enumerate(potions)]
        run_players.append({
            "slot_index": slot, "net_id": str(pid), "character_id": f"CHARACTER.{character}",
            "current_hp": spec.get("hp", 60), "max_hp": 70, "gold": 99, "max_energy": 3,
            "master_deck": master, "relics": relics, "potion_slots": slots,
            "player_rng_set": {"NonCombatGeneration": dict(RNG), "Rewards": dict(RNG),
                               "Shops": dict(RNG), "Transformations": dict(RNG)},
            "is_active_for_hooks": True,
        })
        combat_players.append({
            "player_net_id": str(pid), "creature_combat_id": slot, "character_id": f"CHARACTER.{character}",
            "energy": spec.get("energy", 3), "max_energy": 3, "stars": spec.get("stars", 0),
            "turn_number": 1, "phase": "Play",
            "piles": {"Hand": [], "Draw": draw, "Discard": [], "Exhaust": [], "Play": []},
            "orb_queue": {"capacity": spec.get("orb_capacity", 3), "orbs": []},
            "arrows": spec.get("arrows", []), "pets": [],
        })
        monsters = spec.get("pets", [])
        for pet_entry, pet_id in monsters:
            creatures.append(creature_snapshot(pet_id, f"MONSTER.{pet_entry}", "Player", 60, 60,
                                               is_pet=True, pet_owner_net_id=pid, powers=[]))
        creatures.append(creature_snapshot(slot, f"CHARACTER.{character}", "Player", spec.get("hp", 60), 70,
                                           is_player=True, player_net_id=pid))
    for eid in enemies:
        creatures.append(creature_snapshot(eid, "MONSTER.FUZZY_WURM_CRAWLER", "Enemy", 55, 55,
                                           monster=monster_snapshot()))
    rngs = {name: dict(RNG) for name in STREAM_NAMES}
    snapshot = {
        "run_state": {
            "current_act_index": 0, "act_id": "ACT.OVERGROWTH", "act_floor": 1, "total_floor": 1,
            "ascension_level": 0, "game_mode": game_mode, "is_custom_game": is_custom,
            "run_models": run_models or [], "room_stack": [{"room_type": "Monster"}],
            "run_rng_set": {"seed_u64": "1", "string_seed": "TEST", "rngs": rngs},
            "players": run_players,
        },
        "combat_state": {
            "combat_id": 1, "round_number": 1, "current_side": "Player", "is_in_progress": True,
            "is_ending": False, "encounter_id": "ENCOUNTER.TEST", "dominion_id": dominion_id,
            "next_creature_id": max([c["combat_id"] for c in creatures], default=-1) + 1,
            "players": combat_players, "creatures": creatures, "escaped_creatures": [],
        },
        "synchronizer_ids": {"choice_ids": choice_ids if choice_ids is not None else [7] * len(players)},
    }
    return snapshot


def request_from_snapshot(snapshot, steps):
    initial = protocol.initial(snapshot, {"is_weak": False})
    return {"schema": "sts2.replay-input.v2", "mode": "combat", "initial": initial, "steps": steps}


def opening_steps():
    return [
        {"stepId": 1, "kind": "begin", "observe": True, "checkpointSeq": 8},
        {"stepId": 2, "kind": "play_card", "player": 1, "card": 0, "entry": "SURVIVOR",
         "target": None, "observe": False},
        {"stepId": 3, "kind": "answer", "player": 1, "choice": 7,
         "result": {"type": "cards", "ids": [1]}, "observe": True, "checkpointSeq": 15},
        {"stepId": 4, "kind": "play_card", "player": 1, "card": 4, "entry": "STRIKE_SILENT",
         "target": 1, "observe": True, "checkpointSeq": 25},
    ]


def event(seq, kind, payload=None, snapshot=None, combat_index=1, active_id=None, active_class=None):
    row = {"schema": "sts2_ideal.full_recorder.v1", "session_id": "TEST", "seq": seq,
           "combat_index": combat_index, "combat_step_idx": seq, "active_action_id": active_id,
           "active_action_class": active_class, "event_kind": kind}
    if payload is not None:
        row["payload"] = payload
    if snapshot is not None:
        row["state_snapshot"] = snapshot
    return row


def write_tmp_recording(directory: Path, events: list[dict], name="test.full.ndjson") -> Path:
    path = directory / name
    with path.open("w", encoding="utf-8") as out:
        for row in events:
            out.write(json.dumps(row, separators=(",", ":")) + "\n")
    return path


class ReplayTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.stack = ExitStack()
        cls.call_worker = staticmethod(cls.stack.enter_context(differential._driver()))

    @classmethod
    def tearDownClass(cls):
        cls.stack.close()

    def test_selected_instance_not_first_equal_card(self):
        response = self.call_worker(request_from_snapshot(make_snapshot(), opening_steps()))
        self.assertNotIn("error", response)
        states = differential._states(response)
        self.assertEqual(states[15]["players"]["1"]["piles"]["Hand"],
                         [["DEFEND_SILENT", 0], ["DEFEND_SILENT", 0], ["STRIKE_SILENT", 0]])
        self.assertEqual(states[25]["creatures"]["1"]["current_hp"], 49)
        self.assertEqual(states[25]["players"]["1"]["energy"], 1)

    def test_cannot_play_discarded_instance(self):
        steps = opening_steps()
        steps[-1]["card"] = 1
        response = self.call_worker(request_from_snapshot(make_snapshot(), steps))
        self.assertIn("card 1 not in hand", response["error"])
        self.assertEqual(list(differential._states(response)), [8, 15])

    def test_no_fabricated_choice(self):
        steps = opening_steps()
        steps[2]["result"] = {"type": "cards", "ids": [1]}
        steps[2]["choice"] = 8
        response = self.call_worker(request_from_snapshot(make_snapshot(), steps))
        self.assertIn("invalid choice 8", response["error"])
        steps = opening_steps()
        del steps[2]
        response = self.call_worker(request_from_snapshot(make_snapshot(), steps))
        self.assertIn("missing choice 7", response["error"])

    def test_unknown_monster_and_missing_rng_are_not_neutral(self):
        snapshot = make_snapshot()
        initial = protocol.initial(snapshot, {"is_weak": False})
        initial["enemies"][0]["modelEntry"] = "NOT_IN_CATALOG"
        request = {"schema": "sts2.replay-input.v2", "mode": "combat", "initial": initial,
                   "steps": opening_steps()[:1]}
        self.assertIn("unmodeled enemy", self.call_worker(request)["error"])
        initial = protocol.initial(make_snapshot(), {"is_weak": False})
        del initial["combatOrbsRng"]
        request = {"schema": "sts2.replay-input.v2", "mode": "combat", "initial": initial,
                   "steps": opening_steps()[:1]}
        self.assertIn("missing RNG: CombatOrbs", self.call_worker(request)["error"])

    def test_pure_run_relic_and_modeled_enchantments(self):
        snapshot = make_snapshot(players=[{
            "pid": 1, "character": "SILENT",
            "draw": ["STRIKE_SILENT", "DEFEND_SILENT", "SURVIVOR", "STRIKE_SILENT", "DEFEND_SILENT"],
            "relics": ["PHIAL_HOLSTER"],
            "card_over": {"STRIKE_SILENT": {"enchantment": {"id": "ENCHANTMENT.CLONE", "amount": 0, "status": "Normal"}},
                          "DEFEND_SILENT": {"enchantment": {"id": "ENCHANTMENT.NIMBLE", "amount": 2,
                                                            "status": "Normal"}}},
        }])
        initial = protocol.initial(snapshot, {"is_weak": False})
        ench = [c.get("enchantment", {}).get("modelEntry") for c in initial["players"][0]["draw"]]
        self.assertIn("CLONE", ench)
        self.assertIn("NIMBLE", ench)
        request = {"schema": "sts2.replay-input.v2", "mode": "combat", "initial": initial,
                   "steps": [{"stepId": 1, "kind": "begin", "observe": True, "checkpointSeq": 8}]}
        response = self.call_worker(request)
        self.assertNotIn("error", response)
        self.assertEqual(len(response["frames"]), 1)

    def test_multiplayer_interleaved_pause_reverse_resume(self):
        snapshot = make_snapshot(players=[
            {"pid": 1, "character": "SILENT", "card_base": 0,
             "draw": ["SURVIVOR", "STRIKE_SILENT", "DEFEND_SILENT", "DEFEND_SILENT", "STRIKE_SILENT"]},
            {"pid": 2, "character": "SILENT", "card_base": 10,
             "draw": ["STRIKE_SILENT", "DEFEND_SILENT", "DEFEND_SILENT", "STRIKE_SILENT", "SURVIVOR"]},
        ], choice_ids=[0, 0])
        steps = [
            {"stepId": 1, "kind": "begin", "observe": True, "checkpointSeq": 10},
            {"stepId": 2, "kind": "play_card", "player": 1, "card": 0, "entry": "SURVIVOR",
             "target": None, "observe": False},
            {"stepId": 3, "kind": "play_card", "player": 2, "card": 10, "entry": "STRIKE_SILENT",
             "target": 2, "observe": False},
            {"stepId": 4, "kind": "answer", "player": 1, "choice": 0,
             "result": {"type": "cards", "ids": [1]}, "observe": True, "checkpointSeq": 20},
        ]
        response = self.call_worker(request_from_snapshot(snapshot, steps))
        self.assertNotIn("error", response)
        states = differential._states(response)
        self.assertEqual(states[20]["creatures"]["2"]["current_hp"], 49)
        self.assertEqual(states[20]["players"]["1"]["piles"]["Hand"],
                         [["DEFEND_SILENT", 0], ["DEFEND_SILENT", 0], ["STRIKE_SILENT", 0]])
        self.assertEqual(states[20]["players"]["2"]["piles"]["Hand"][0], ["DEFEND_SILENT", 0])

    def test_async_turn_started_and_generic_hook_extraction(self):
        snapshot = make_snapshot()
        with tempfile.TemporaryDirectory() as temp:
            path = write_tmp_recording(Path(temp), [
                event(1, "combat_setup", {"is_weak": False}, snapshot),
                event(2, "turn_started", {}, snapshot),
                event(3, "action_before_execute",
                      {"action": {"action_id": 1, "action_class": "EndPlayerTurnAction", "owner_id": "1",
                                  "state": "WaitingForExecution", "input_kind": "end_turn"}}, snapshot),
                event(4, "action_after_execute",
                      {"action": {"action_id": 1, "action_class": "EndPlayerTurnAction", "owner_id": "1",
                                  "state": "Finished", "input_kind": "end_turn"}}, snapshot),
                event(5, "action_before_execute",
                      {"action": {"action_id": 2, "action_class": "PlayCardAction", "owner_id": "1",
                                  "state": "WaitingForExecution", "combat_card_index": 4,
                                  "card_model_id": "CARD.STRIKE_SILENT", "target_id": 1}},
                      {**copy.deepcopy(snapshot), "combat_state": {**snapshot["combat_state"], "round_number": 2}}),
                event(6, "turn_started", {},
                      {**copy.deepcopy(snapshot), "combat_state": {**snapshot["combat_state"], "round_number": 2}}),
                event(7, "action_after_execute",
                      {"action": {"action_id": 2, "action_class": "PlayCardAction", "owner_id": "1",
                                  "state": "Finished"}},
                      {**copy.deepcopy(snapshot), "combat_state": {**snapshot["combat_state"], "round_number": 2}}),
                event(8, "combat_won", {}, snapshot),
                event(9, "combat_ended", {}, snapshot),
            ])
            context = differential._context(path)
            request = differential._extract(path, 1, context)
            self.assertNotIn(6, context["checkpoints"])
            self.assertIn(7, context["checkpoints"])
            self.assertEqual(request["schema"], "sts2.replay-input.v2")
            # GenericHookGameAction pause/choice/resume is not an unknown action.
            hook_snapshot = make_snapshot()
            hook_path = write_tmp_recording(Path(temp), [
                event(1, "combat_setup", {"is_weak": False}, hook_snapshot),
                event(2, "turn_started", {}, hook_snapshot),
                event(3, "action_before_execute",
                      {"action": {"action_id": 1, "action_class": "GenericHookGameAction", "owner_id": "1",
                                  "state": "WaitingForExecution"}}, hook_snapshot),
                event(4, "action_paused_for_player_choice",
                      {"action": {"action_id": 1, "action_class": "GenericHookGameAction", "owner_id": "1",
                                  "state": "Executing"}}, hook_snapshot),
                event(5, "player_choice_received",
                      {"player_net_id": "1", "choice_id": 0, "choice_type": "Index", "indexes": [0]}, hook_snapshot),
                event(6, "action_resumed_in_queue", {"resumed_action_id": 1, "new_action_id": 2}, hook_snapshot),
                event(7, "action_before_execute",
                      {"action": {"action_id": 2, "action_class": "GenericHookGameAction", "owner_id": "1",
                                  "state": "ReadyToResumeExecuting"}}, hook_snapshot),
                event(8, "action_after_execute",
                      {"action": {"action_id": 2, "action_class": "GenericHookGameAction", "owner_id": "1",
                                  "state": "Finished"}}, hook_snapshot),
            ], name="hook.full.ndjson")
            hook_context = differential._context(hook_path)
            hook_request = differential._extract(hook_path, 1, hook_context)
            self.assertIn("answer", [s["kind"] for s in hook_request["steps"]])
            self.assertTrue(any(s.get("observe") for s in hook_request["steps"]))

    def test_missing_arrow_blitz_and_affliction_rejected(self):
        arrow_snapshot = make_snapshot(players=[{
            "pid": 1, "character": "FOOL", "draw": ["STRIKE_SILENT"],
            "arrows": [{"index": 0, "instance_id": 1, "status": "Retrieved", "is_available": True,
                        "destroy_after_impaled": None}],
        }])
        with self.assertRaisesRegex(ValueError, "destroy_after_impaled"):
            protocol.initial(arrow_snapshot, {"is_weak": False})
        with self.assertRaisesRegex(ValueError, "unsupported game_mode=Blitz"):
            protocol.initial(make_snapshot(game_mode="Blitz"), {"is_weak": False})
        afflict_snapshot = make_snapshot(players=[{
            "pid": 1, "character": "SILENT", "draw": ["STRIKE_SILENT"],
            "card_over": {"STRIKE_SILENT": {"affliction": {"id": "AFFLICTION.BOUND", "amount": 1}}},
        }])
        with self.assertRaisesRegex(ValueError, "unsupported initial affliction"):
            protocol.initial(afflict_snapshot, {"is_weak": False})

    def test_dread_and_orb_capacity_pass_through(self):
        snapshot = make_snapshot(run_models=["RUN.DREAD_RUN_MODEL"],
                                 dominion_id="DOMINION.KIN_DOMINION")
        snapshot["combat_state"]["players"][0]["orb_queue"]["capacity"] = 4
        initial = protocol.initial(snapshot, {"is_weak": True})
        self.assertTrue(initial["isDread"])
        self.assertEqual(initial["dominionEntry"], "KIN_DOMINION")
        self.assertEqual(initial["players"][0]["orbCapacity"], 4)
        self.assertTrue(initial["encounterIsWeak"])
        request = {"schema": "sts2.replay-input.v2", "mode": "combat", "initial": initial,
                   "steps": [{"stepId": 1, "kind": "begin", "observe": True, "checkpointSeq": 8}]}
        response = self.call_worker(request)
        self.assertNotIn("error", response)

    def test_step_mode_prediction(self):
        snapshot = make_snapshot()
        snapshot["combat_state"]["players"][0]["piles"]["Draw"] = []
        snapshot["combat_state"]["players"][0]["piles"]["Hand"] = [
            card_snapshot(entry, i, 1, i) for i, entry in enumerate(
                ["SURVIVOR", "STRIKE_SILENT", "DEFEND_SILENT", "DEFEND_SILENT", "STRIKE_SILENT"])]
        before = event(1, "action_before_execute", {"action": {
            "action_id": 1, "action_class": "PlayCardAction", "owner_id": "1", "combat_card_index": 4,
            "card_model_id": "CARD.STRIKE_SILENT", "target_id": 1, "state": "WaitingForExecution"}}, snapshot)
        after_snapshot = copy.deepcopy(snapshot)
        after_snapshot["combat_state"]["players"][0]["energy"] = 2
        after_snapshot["combat_state"]["players"][0]["piles"]["Hand"] = [
            card_snapshot(entry, i, 1, i)
            for i, entry in enumerate(["SURVIVOR", "STRIKE_SILENT", "DEFEND_SILENT", "DEFEND_SILENT"])]
        after_snapshot["combat_state"]["players"][0]["piles"]["Discard"] = [
            card_snapshot("STRIKE_SILENT", 4, 1, 4)]
        after_snapshot["combat_state"]["creatures"][1]["current_hp"] = 49
        after = event(2, "action_after_execute", {"action": {
            "action_id": 1, "action_class": "PlayCardAction", "owner_id": "1", "combat_card_index": 4,
            "card_model_id": "CARD.STRIKE_SILENT", "target_id": 1, "state": "Finished"}}, after_snapshot)
        request = protocol.step_request(before)
        self.assertEqual(request["schema"], "sts2.step-input.v2")
        response = self.call_worker(request)
        self.assertNotIn("error", response)
        self.assertEqual(response["prediction"]["creatures"]["1"]["hp"], 49)
        with tempfile.TemporaryDirectory() as temp:
            path = write_tmp_recording(Path(temp), [before, after])
            reports, code = differential.run_step_mode(path, 1)
            self.assertEqual(reports[0]["status"], "match")
            self.assertEqual(code, 0)

    def test_recording_index_header_and_seek_growth(self):
        snapshot = make_snapshot()
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "test.delta.ndjson.gz"
            first = event(1, "combat_setup", {"is_weak": False}, snapshot).copy()
            first["seq"] = 1
            line1 = json.dumps(first, separators=(",", ":")).encode() + b"\n"
            path.write_bytes(gzip.compress(line1))
            self.assertEqual(recording.combat_bounds(path, 1), (1, 1))
            header = recording.recording_index(path).header
            self.assertEqual(header["players"], ["SILENT"])
            self.assertEqual(header["combats_meta"][0]["combat_index"], 1)
            second = event(2, "combat_ended", {}, snapshot)
            second["seq"] = 2
            line2 = json.dumps(second, separators=(",", ":")).encode() + b"\n"
            with path.open("ab") as output:
                output.write(gzip.compress(line2))
            self.assertEqual(recording.combat_bounds(path, 1), (1, 2))
            self.assertEqual(list(recording.recording_range(path, 2, 2)), [line2])
            path.write_bytes(path.read_bytes()[:-1])
            with self.assertRaises(EOFError):
                list(recording.recording_range(path, 2, 2))


if __name__ == "__main__":
    unittest.main()
