"""Shared recorder builders and persistent native worker fixture for replay tests."""

from __future__ import annotations

import io
import json
import shutil
import unittest
from pathlib import Path

from . import protocol, protocol_restore, recording, replay_worker

RNG = {"counter": 0, "s0": "1", "s1": "2", "s2": "3", "s3": "4"}
STREAM_NAMES = ("Shuffle", "MonsterAi", "CombatTargets", "CombatEnergyCosts", "CombatCardSelection",
                "CombatCardGeneration", "CombatPotionGeneration", "CombatOrbs", "Niche")


class WorkerTestCase(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.call_worker = staticmethod(cls.enterClassContext(replay_worker.driver()))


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
    return {"entry": "FUZZY_WURM_CRAWLER", "move_state_machine": {"performed_first_move": False, "current_state_id": "FIRST_ACID_GOOP",
                                   "state_log": []},
            "rng": dict(RNG), "next_move": {"id": "UNSET_MOVE", "intents": []}, "intends_to_attack": False, "spawned_this_turn": False}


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
            "is_ending": False, "encounter_id": "ENCOUNTER.FUZZY_WURM_CRAWLER_WEAK", "dominion_id": dominion_id,
            "next_creature_id": max([c["combat_id"] for c in creatures], default=-1) + 1,
            "players": combat_players, "creatures": creatures, "escaped_creatures": [],
        },
        "synchronizer_ids": {"choice_ids": choice_ids if choice_ids is not None else [7] * len(players)},
    }
    return snapshot


def request_from_snapshot(snapshot, steps):
    initial = protocol_restore.initial(snapshot, {"is_weak": False})
    return {"schema": protocol.REPLAY_INPUT_SCHEMA, "mode": "combat", "initial": initial, "steps": steps}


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


ROOT = Path(__file__).resolve().parents[2]


def csharp_test_runner() -> list[str]:
    base = ROOT / "tools" / "Sts2StateRecorderMod.Tests" / "bin" / "Release" / "net9.0"
    executable = base / "Sts2StateRecorderMod.Tests"
    dll = base / "Sts2StateRecorderMod.Tests.dll"
    dotnet = shutil.which("dotnet")
    if dll.exists() and dotnet:
        return [dotnet, str(dll)]
    if executable.exists():
        return [str(executable)]
    raise RuntimeError(
        "C# test project is not built; run `dotnet build tools/Sts2StateRecorderMod.Tests/Sts2StateRecorderMod.Tests.csproj -c Release`"
    )


def v2_record(seq, kind, snapshot=None, payload=None, combat_index=1):
    row = {
        "schema": "sts2_ideal.recorder.v2", "session_id": "TEST", "seq": seq,
        "combat_index": combat_index, "event_kind": kind,
    }
    if payload is not None:
        row["payload"] = payload
    if snapshot is not None:
        row["state_snapshot"] = snapshot
    return (json.dumps(row, separators=(",", ":")) + "\n").encode("utf-8")


def encode_v2_bytes(lines):
    out = io.BytesIO()
    recording.write_v2_stream(iter(lines), out)
    return out.getvalue()


def compact_snapshot(full):
    run = full["run_state"]
    keys = ("current_act_index", "act_floor", "total_floor", "ascension_level", "game_mode",
            "run_models", "run_rng_set")
    dynamic = {key: run[key] for key in keys if key in run}
    dynamic["run_state_mode"] = "combat_dynamic"
    dynamic["players"] = []
    for player in run["players"]:
        keep = ("slot_index", "net_id", "character_id", "current_hp", "max_hp", "gold",
                "master_deck", "player_rng_set", "relics", "potion_slots")
        dynamic["players"].append({key: player[key] for key in keep if key in player})
    result = {"run_state": dynamic, "combat_state": full["combat_state"],
              "synchronizer_ids": full.get("synchronizer_ids")}
    return result
