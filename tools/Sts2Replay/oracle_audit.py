"""Single-pass evidence checks for one native headless battle, independent of replay."""

from __future__ import annotations

import hashlib
import json
import lzma
import re
import zlib
from pathlib import Path

if __package__:
    from . import protocol, recording
else:
    import protocol
    import recording


_RUN_RNG = ("UpFront", "Shuffle", "UnknownMapPoint", "CombatCardGeneration", "CombatPotionGeneration",
            "CombatCardSelection", "CombatEnergyCosts", "CombatTargets", "MonsterAi", "Niche", "CombatOrbs",
            "TreasureRoomRelics")
_PLAYER_RNG = ("Rewards", "Shops", "Transformations", "NonCombatGeneration")
_PILES = ("Hand", "Draw", "Discard", "Exhaust", "Play")
_POSITIVE = {"scenario": "SATISFIED", "oracle": "VALID", "recording": "COMPLETE"}


def _nat(n: object) -> bool:
    return type(n) is int and n >= 0


def _text(s: object) -> bool:
    return isinstance(s, str) and bool(s.strip())


def _rng(stream: dict) -> bool:
    if not isinstance(stream, dict) or not _nat(stream.get("counter")):
        return False
    nonzero = False
    for key in ("s0", "s1", "s2", "s3"):
        word = stream.get(key)
        if not isinstance(word, str) or not word.isascii() or not word.isdecimal() or len(word) > 20:
            return False
        n = int(word)
        if n >= 2**64:
            return False
        nonzero |= n != 0
    return nonzero


def _matches_cards(request: list, actual: list, *, draw: bool) -> bool:
    if not isinstance(request, list) or not isinstance(actual, list) or len(request) != len(actual):
        return False
    for want, got in zip(request, actual):
        if isinstance(want, str):
            want = {"entry": want}
        if not isinstance(want, dict) or not isinstance(got, dict) or not _text(want.get("entry")):
            return False
        if got.get("entry") != want["entry"].strip().upper() or type(got.get("upgraded")) is not bool:
            return False
        if got["entry"] == "MAD_SCIENCE":
            rider = want.get("tinker_time_rider")
            if (not _text(rider) or rider.upper() not in protocol.TINKER_RIDERS
                    or got.get("tinker_time_rider") != rider.upper()
                    or got.get("tinker_time_type") != protocol.TINKER_RIDERS[rider.upper()]):
                return False
        # An unspecified draw upgrade is a wildcard, unlike constructing a card.
        if (not draw or "upgraded" in want) and got["upgraded"] is not want.get("upgraded", False):
            return False
    return True


def _choice_key(payload: dict) -> tuple[str, int]:
    player, choice = payload["player_net_id"], payload["choice_id"]
    if not _text(player) or not _nat(choice):
        raise ValueError("choice identity")
    return player, choice


_CARD_SOURCES = {"FromHand": "CombatCard", "FromHandForUpgrade": "CombatCard", "FromCombatPile": "CombatCard",
                 "FromDeckGeneric": "DeckCard", "FromDeckForUpgrade": "DeckCard",
                 "FromDeckForEnchantment": "DeckCard", "FromDeckForTransformation": "DeckCard"}
_GRID_SOURCES = {"FromSimpleGrid", "FromSimpleGridForRewards"}


def _selection(payload: dict, evidence: dict) -> int:
    kind, source, options = payload["choice_type"], evidence["source"], evidence["options"]
    selected = evidence["selected"]
    if (not isinstance(selected, list) or any(not _nat(i) or i >= options for i in selected)
            or len(set(selected)) != len(selected)):
        raise ValueError("invalid offer positions")
    if kind == "Index":
        values = payload["indexes"]
        if source == "FromChooseACardScreen":
            # CardSelectCmd.cs:109–111: only this UI uses IndexOf(null).
            expected = selected or [-1]
            if evidence["max"] != 1:
                raise ValueError("choice screen bounds")
        elif source == "FromChooseABundleScreen":
            # ScrollBoxes.cs calls FromChooseABundleScreen with canSkip=false.
            if evidence["min"] != 1 or evidence["max"] != 1 or len(selected) != 1:
                raise ValueError("mandatory bundle selection")
            expected = selected
        elif source == "CardReward" or source in _GRID_SOURCES:
            # Draft.OfferRewards sets CanSkip=false; CardReward defaults to true.
            if source == "CardReward" and (evidence["min"] not in (0, 1) or evidence["max"] != 1):
                raise ValueError("reward bounds")
            expected = selected
        else:
            raise ValueError("unexpected index source")
        if values != expected or any(type(i) is not int for i in values):
            raise ValueError("sync result differs from selection")
    elif _CARD_SOURCES.get(source) == kind:
        field, index = ("deck_cards", "DeckIndex") if kind == "DeckCard" else ("combat_cards", "combat_card_index")
        cards = payload[field]
        if (not isinstance(cards, list) or len(cards) != len(selected)
                or any(not _nat(c["card_instance_id"]) or not _nat(c[index]) for c in cards)
                or len({c["card_instance_id"] for c in cards}) != len(cards)
                or len({c[index] for c in cards}) != len(cards)):
            raise ValueError("choice card identity")
    else:
        raise ValueError("unexpected card source")
    return len(selected)


def _valid_ledger(meta: dict) -> bool:
    ledger = meta["patch_ledger"]
    entries = ledger.get("entries")
    if not isinstance(entries, list) or not entries or ledger.get("total") != len(entries):
        return False
    digest = hashlib.sha256()
    counts = dict.fromkeys(("Plumbing", "Scheduling", "Instrumentation", "Fidelity", "Behaviour"), 0)
    ids = []
    for entry in entries:
        if not isinstance(entry, dict):
            return False
        fields = [entry.get(k) for k in ("id", "target", "kind", "category")]
        if any(not _text(x) or "|" in x or "\n" in x for x in fields) or fields[-1] not in counts:
            return False
        ids.append(fields[0])
        counts[fields[-1]] += 1
        digest.update(("|".join(fields) + "\n").encode())
    return (ids == sorted(set(ids)) == meta.get("applied_harmony_patches")
            and ledger.get("hash") == digest.hexdigest() and ledger.get("by_category") == counts
            and counts["Behaviour"] == 0 and counts["Instrumentation"] > 0
            and any(i.startswith("observer-FromChooseACardScreen-") for i in ids))


def _safe_native_calls(calls: object) -> bool:
    if not isinstance(calls, dict) or not all(_nat(n) for n in calls.values()):
        return False
    string = "godotsharp_string_new_with_utf16_chars"
    name = "godotsharp_string_name_new_from_string"
    return not calls or (calls.keys() == {string, name} and calls[string] == calls[name] > 0)


def terminal_health_issues(audit: dict) -> list[str]:
    """Validate the run-local ledger independently of the worker's success flag."""
    issues = []
    if type(audit.get("version")) is not int or audit["version"] != 2:
        issues.append("missing_combat_ended_evidence")
    if audit.get("healthy") is not True:
        issues.append("healthy")
    health = audit.get("health")
    if not isinstance(health, dict):
        return issues + ["missing_health_counters"]
    for name in ("network_attempts", "off_thread_continuations", "deferred_calls_dropped",
                 "game_errors_logged", "unobserved_task_exceptions"):
        if not _nat(health.get(name)) or health[name] != 0:
            issues.append(name)
    if not _safe_native_calls(health.get("native_godot_calls")):
        issues.append("native_godot_calls")
    if health.get("healthy") is not True:
        issues.append("health_counters")
    return issues


class TraceAudit:
    """Consume original envelopes in order; never infer success from a replay verdict."""

    def __init__(self, spec: dict | None):
        self.spec = spec
        self.status = _POSITIVE.copy()
        self.issues: dict[str, None] = {}
        self.seq = self.step = 0
        self.session = self.player = self.encounter = None
        self.initial: dict | None = None
        self.setup = self.began = self.turn = self.won = self.ended = False
        self.opening_victory = protocol.OpeningVictory()
        self.terminal_action = None
        self.cleanup: set[str] = set()
        self.scenario_checked = False
        # NetCombatCardDb allocates each index once, even across pile moves.
        self.card_instances: dict[int, int] = {}
        self.card_indexes: dict[int, int] = {}
        self.card_cursor = 0
        self.reserved: set[tuple[str, int]] = set()
        self.pending: set[tuple[str, int]] = set()
        self.reward_choices: set[tuple[str, int]] = set()
        if spec is None:
            self._issue("scenario", "missing_spec", unknown=True)

    def _issue(self, axis: str, reason: str, *, unknown: bool = False) -> None:
        if self.status[axis] != "INVALID":
            self.status[axis] = "UNKNOWN" if unknown else "INVALID"
        self.issues[f"{axis}:{reason}"] = None

    def read_error(self, exc: Exception) -> None:
        self._issue("recording", f"read_error:{type(exc).__name__}:{exc}")

    def _health(self, meta: dict) -> None:
        expected = {"oracle_kind": "headless_native_sts2_dll", "disk_il_patched": False,
                    "real_godot_sharp_loaded": True, "test_mode_is_on": True,
                    "failed_harmony_patches": []}
        # CaptureIdentity reports process-wide thunk calls *before* this
        # scenario. String creation in an earlier run is not a game fault.
        calls = meta.get("post_boot_native_godot_calls")
        if not isinstance(calls, dict) or not all(_nat(n) for n in calls.values()):
            self._issue("oracle", "post_boot_native_godot_calls", unknown=calls is None)
        for key in ("network_attempts", "off_thread_continuations", "deferred_calls_dropped"):
            if not _nat(meta.get(key)):
                self._issue("oracle", key, unknown=key not in meta)
        if not _valid_ledger(meta):
            self._issue("oracle", "patch_ledger", unknown="entries" not in meta.get("patch_ledger", {}))
        for source, fields in ((meta, expected), (meta.get("patch_ledger", {}), {"behaviour_count": 0}),
                               (meta.get("schema_health", {}), {"ok": True, "failed_hooks": [],
                                                                "missing_members": [], "missing_types": []})):
            for name, value in fields.items():
                if type(source.get(name)) is not type(value) or source[name] != value:
                    self._issue("oracle", name, unknown=name not in source)
        runtime, ledger = meta.get("runtime", {}), meta.get("patch_ledger", {})
        if not all(_text(runtime.get(key)) for key in ("game_version", "game_commit", "assembly_mvid")):
            self._issue("oracle", "missing_runtime", unknown=True)
        for obj, key in ((runtime, "assembly_sha256"), (ledger, "hash")):
            if not re.fullmatch("[0-9a-fA-F]{64}", str(obj.get(key))):
                self._issue("oracle", key, unknown=key not in obj)

    def _choice(self, row: dict, sync: dict) -> None:
        payload = row["payload"]
        key = _choice_key(payload)
        if key[0] != self.player:
            self._issue("oracle", "choice_player")
        if row["event_kind"] == "player_choice_reserved":
            if key in self.reserved:
                self._issue("oracle", "duplicate_reservation")
            elif key[1] != len(self.reserved):
                self._issue("oracle", "choice_sequence")
            self.reserved.add(key)
            self.pending.add(key)
            # Legacy diagnostics only. A reward cursor does not prove what
            # completed the reservation, nor that the reward was collected.
            if not self.setup and any(sync["reward_ids"]):
                self.reward_choices.add(key)
            return
        if key not in self.pending:
            self._issue("oracle", "duplicate_reply" if key in self.reserved else "unreserved_reply")
        self.pending.discard(key)
        evidence = row.get("oracle_audit")
        if payload.get("choice_type") not in ("Index", "DeckCard", "CombatCard"):
            self._issue("oracle", "unsupported_choice_type", unknown=True)
            return
        if evidence is None:
            self._issue("oracle", "missing_choice_evidence", unknown=True)
            return
        if payload["choice_type"] == "DeckCard":
            deck = row["state_snapshot"]["run_state"]["players"][0]["master_deck"]
            for card in payload["deck_cards"]:
                index = card["DeckIndex"]
                if not _nat(index) or index >= len(deck) or deck[index]["instance_id"] != card["card_instance_id"]:
                    self._issue("recording", "choice_card_identity")
        try:
            if evidence == {"native": True}:
                self._issue("oracle", "missing_choice_bounds", unknown=True)
                return
            lo, hi, count = evidence["min"], evidence["max"], evidence["options"]
            if not all(_nat(n) for n in (lo, hi, count)) or not lo <= _selection(payload, evidence) <= min(hi, count):
                self._issue("oracle", "choice_bounds")
        except (KeyError, TypeError, ValueError, AttributeError):
            self._issue("oracle", "choice_result")

    def _boundary(self, row: dict, sync: dict, setup: bool) -> dict | None:
        audit = row.get("oracle_audit")
        if not isinstance(audit, dict) or type(audit.get("version")) is not int or audit["version"] != 2:
            self._issue("oracle", "missing_" + row["event_kind"] + "_evidence", unknown=True)
            audit = None
        flag = "rewards_complete" if setup else "healthy"
        if audit is not None and audit.get(flag) is not True:
            self._issue("oracle", flag, unknown=flag not in audit)
        if not setup and audit is not None:
            health = audit.get("health")
            for issue in terminal_health_issues(audit):
                if issue == "healthy":  # checked above, separately from the counters
                    continue
                field = "healthy" if issue == "health_counters" else issue
                self._issue("oracle", issue, unknown=not isinstance(health, dict) or field not in health)
        automatic = audit.get("automatic_choices") if audit is not None else None
        if isinstance(automatic, list):
            for entry in automatic:
                key = _choice_key(entry)
                if key not in self.pending:
                    self._issue("oracle", "unexpected_automatic_choice")
                self.pending.discard(key)
        elif audit is not None:
            self._issue("oracle", "missing_automatic_choices", unknown=True)
        for key in self.pending:
            reason = ("unresolved_reward_choice" if key in self.reward_choices else
                      "unresolved_choice" if setup else "unresolved_combat_choice")
            self._issue("oracle", reason, unknown=not isinstance(automatic, list))
        self.pending.clear()  # A late reply cannot retroactively complete initialization.
        if sync["pending_choices"] != []:
            self._issue("oracle", "pending_choices")
        if sync["choice_ids"] != [len(self.reserved)] and not (not self.reserved and sync["choice_ids"] == []):
            self._issue("recording", "choice_cursor")
        return audit

    def _scenario(self, run: dict, p: dict, draw: list, audit: dict | None) -> None:
        if self.spec is None:
            return
        spec = self.spec
        mode = spec.get("mode")
        for name, actual, want in (("character", p["character_id"], "CHARACTER." + spec["character"].strip().upper()),
                                   ("seed", run["run_rng_set"]["string_seed"], spec["seed"]),
                                   ("ascension", run["ascension_level"], spec.get("ascension", 0))):
            if type(want) is not type(actual) or actual != want:
                self._issue("scenario", name)
        if "act1" in spec and run["act_id"] != "ACT." + spec["act1"].strip().upper():
            self._issue("scenario", "act1")
        if "encounter" in spec and self.encounter != "ENCOUNTER." + spec["encounter"].strip().upper():
            self._issue("scenario", "encounter")
        if audit is None or self.initial is None:
            self._issue("scenario", "missing_initialization", unknown=True)
            return
        if mode not in ("natural_run", "constructed_combat") or audit.get("mode") != mode:
            self._issue("scenario", "mode", unknown="mode" not in audit)
        fields = ("deck", "draw_order", "hp", "max_hp", "gold", "relics", "potions")
        if mode != "constructed_combat":
            if any(key in spec for key in (*fields, "encounter")) or spec.get("keep_starting_relics", True) is not True:
                self._issue("scenario", "construction_in_natural_run")
            return
        for name in (*fields, "starting_relics"):
            if name not in audit:
                self._issue("scenario", "missing_" + name, unknown=True)
        for name in ("hp", "max_hp", "gold"):
            if name in audit and (not _nat(audit[name]) or (name != "gold" and audit[name] == 0)
                                  or (name in spec and (not _nat(spec[name]) or audit[name] != spec[name]))):
                self._issue("scenario", name)
        if type(spec.get("keep_starting_relics", True)) is not bool:
            self._issue("scenario", "keep_starting_relics")
        starting = self.initial["relics"] if spec.get("keep_starting_relics", True) else []
        if "starting_relics" in audit and audit["starting_relics"] != starting:
            self._issue("scenario", "starting_relics")
        for name in ("relics", "potions"):
            if name in audit and audit[name] != [entry.strip().upper() for entry in spec.get(name, [])]:
                self._issue("scenario", name)
        if "SEA_GLASS" in audit.get("relics", []):
            offer = spec.get("sea_glass_character")
            if not _text(offer) or audit.get("sea_glass_character") != offer.strip().upper():
                self._issue("scenario", "sea_glass_character")
        # Relic pickup can transform, remove or add cards. Never reconstruct the
        # requested deck from combat_setup's post-pickup master deck.
        if "deck" in audit and not _matches_cards(spec.get("deck", self.initial["deck"]), audit["deck"], draw=False):
            self._issue("scenario", "deck")
        if "draw_order" in audit:
            prefix = audit["draw_order"]
            if not _matches_cards(spec.get("draw_order", []), prefix, draw=True) or len(prefix) > len(draw) or any(
                    card["entry"] != draw[i]["entry"] or card["upgraded"] is not draw[i]["is_upgraded"]
                    or (card["entry"] == "MAD_SCIENCE" and card["tinker_time_rider"] != self._rider(draw[i]))
                    for i, card in enumerate(prefix)):
                self._issue("scenario", "draw_order")

    def _rider(self, card: dict) -> str | None:
        if card["entry"] != "MAD_SCIENCE":
            return None
        try:
            return protocol.tinker_rider(card)
        except ValueError:
            # Preserve independent checks of the request and the rest of the setup.
            self._issue("recording", "tinker_time_rider")
            return None

    def _combat(self, snapshot: dict, kind: str, p: dict) -> list:
        inventory = set()
        for field in ("relics", "potion_slots"):
            if not isinstance(p[field], list):
                self._issue("recording", "inventory")
            for item in p[field]:
                if field == "potion_slots" and item["has_potion"] is False:
                    continue
                instance = item["instance_id"]
                if not _nat(instance) or instance in inventory or not _text(item["entry"]):
                    self._issue("recording", "inventory_identity")
                inventory.add(instance)
        combat = snapshot["combat_state"]
        (player,) = combat["players"]
        if (player["player_net_id"] != self.player or player["character_id"] != p["character_id"]
                or combat["encounter_id"] != self.encounter or not _text(self.encounter)):
            self._issue("recording", "combat_identity")
        if kind == "combat_setup" and combat["is_starting"] is not True:
            self._issue("recording", "setup_state")
        if kind == "combat_setup" and not any(c["is_monster"] for c in combat["creatures"]):
            self._issue("recording", "missing_monsters")
        if kind in ("combat_began", "combat_ended", "combat_won"):
            active = kind == "combat_began"
            if snapshot["is_combat_in_progress"] is not active or combat["is_in_progress"] is not active:
                self._issue("recording", "combat_progress")
        if kind == "combat_ended" and (not _nat(p["current_hp"]) or self.won != (p["current_hp"] > 0)):
            self._issue("recording", "terminal_outcome")
        creatures = set()
        for creature in combat["creatures"]:
            cid = creature["combat_id"]
            if not _nat(cid) or cid in creatures:
                self._issue("recording", "creature_identity")
            if cid == player["creature_combat_id"] and creature["player_net_id"] != self.player:
                self._issue("recording", "player_creature")
            creatures.add(cid)
            if creature["is_monster"] and not _rng(creature["monster"].get("rng")):
                self._issue("recording", "monster_rng")
        if player["creature_combat_id"] not in creatures:
            self._issue("recording", "player_creature")
        cursor = combat["next_combat_card_index"]
        piles = player["piles"]
        indexes, instances = set(), set()
        if not _nat(cursor) or cursor < self.card_cursor:
            self._issue("recording", "card_cursor")
        else:
            self.card_cursor = cursor
        for pile in _PILES:
            for card in piles[pile]:
                index, instance = card["combat_card_index"], card["instance_id"]
                if (not _nat(index) or not _nat(instance) or index in indexes or instance in instances
                        or index >= cursor or card["owner_net_id"] != self.player):
                    self._issue("recording", "card_identity")
                indexes.add(index)
                instances.add(instance)
                if (self.card_instances.setdefault(index, instance) != instance
                        or self.card_indexes.setdefault(instance, index) != index):
                    self._issue("recording", "card_identity")
        if kind == "combat_setup":
            deck = p["master_deck"]
            ids = {card["instance_id"] for card in deck}
            if (len(ids) != len(deck) or not all(_nat(i) for i in ids) or len(indexes) != len(deck) or cursor != len(deck)
                    or {card["deck_version_id"] for card in piles["Draw"]} != ids):
                self._issue("recording", "deck_instances")
            riders = {card["instance_id"]: self._rider(card) for card in deck if card["entry"] == "MAD_SCIENCE"}
            for card in piles["Draw"]:
                if self._rider(card) != riders.get(card["deck_version_id"]):
                    self._issue("recording", "tinker_time_rider")
        return piles["Draw"]

    def observe(self, row: dict) -> None:
        self.seq += 1
        try:
            self._observe(row)
        except (KeyError, TypeError, ValueError, AttributeError, IndexError) as exc:
            self._issue("recording", f"malformed_envelope:{self.seq}:{exc}")

    def _observe(self, row: dict) -> None:
        kind = row["event_kind"]
        # CombatEnded can fire inside the final action or side switch
        # (CombatManager.cs:1370,1450,2019). Only their closing callbacks
        # may follow; keep validating sequence and envelope identity.
        if self.ended:
            closing = (kind == "turn_ended" and self.won or
                       kind == "action_after_execute" and self.terminal_action is not None
                       and row.get("active_action_id") == self.terminal_action)
            if not closing or kind in self.cleanup:
                self._issue("recording", "phase_order")
            self.cleanup.add(kind)
        if (kind == "run_started") != (self.seq == 1):
            self._issue("recording", "phase_order")
        if self.seq == 1:
            self.session = row["session_id"]
            self._health(row.get("version_metadata", {}))
        if (row["schema"] != "sts2_ideal.recorder.v2" or not _text(self.session)
                or row["session_id"] != self.session or not _text(kind)):
            self._issue("recording", "envelope_identity")
        if kind == "combat_setup":
            if row["state_snapshot"]["run_state"]["run_state_mode"] != "full":
                self._issue("recording", "setup_snapshot")
            if self.setup:
                self._issue("recording", "duplicate_setup")
            self.setup = True
            self.encounter = row["payload"]["encounter_id"]
            if not _rng(row["payload"].get("encounter_rng")):
                self._issue("recording", "encounter_rng")
        elif kind == "combat_began":
            if not self.setup or self.began:
                self._issue("recording", "combat_began_order")
            self.began = True
        elif kind == "turn_started":
            if not self.began or self.won:
                self._issue("recording", "turn_order")
            self.turn = True
        elif kind in ("turn_ended", "player_ended_turn", "player_unended_turn", "about_to_switch_to_enemy_turn"):
            if not self.began or (self.won and not self.ended):
                self._issue("recording", "turn_order")
        elif kind in ("combat_won", "combat_ended"):
            if not self.began or (self.won and kind == "combat_won"):
                self._issue("recording", "terminal_order")
            self.won |= kind == "combat_won"
            self.ended = kind == "combat_ended"
            if self.ended:
                self.terminal_action = row.get("active_action_id")
        elif kind == "combat_history_entry":
            self.step += 1
            payload = row["payload"]
            if (not self.setup or payload["combat_step_idx"] != self.step
                    or payload["history_entry"]["history_index"] != self.step - 1):
                self._issue("recording", "history_order")
        for key, expected in (("seq", self.seq), ("combat_index", int(self.setup)), ("combat_step_idx", self.step)):
            if not _nat(row[key]) or row[key] != expected:
                self._issue("recording", key)
        snapshot = row["state_snapshot"]
        if self.setup and not self.turn:
            self.opening_victory.observe(row)
        run, sync = snapshot["run_state"], snapshot["synchronizer_ids"]
        (p,) = run["players"]
        if kind == "run_started":
            if (row.get("oracle_audit") or {}).get("ui_unlock_state"):
                self._issue("scenario", "ui_unlock_state_outside_scenario_spec")
            self.player = p["net_id"]
            self.initial = {"relics": [r["entry"] for r in p["relics"]],
                            "deck": [{"entry": c["entry"], "upgraded": c["is_upgraded"]} for c in p["master_deck"]],
                            "character": p["character_id"], "seed": run["run_rng_set"]["string_seed"],
                            "ascension": run["ascension_level"], "act": run["act_id"]}
        if kind in ("player_choice_reserved", "player_choice_received"):
            self._choice(row, sync)
        if kind in ("combat_setup", "combat_ended"):
            audit = self._boundary(row, sync, kind == "combat_setup")
        if kind not in ("run_started", "combat_setup", "combat_began", "turn_started", "turn_ended",
                        "action_after_execute", "player_choice_received", "combat_won", "combat_ended"):
            return
        rng = run["run_rng_set"]
        if not _nat(run["ascension_level"]) or not _text(rng["string_seed"]) or not _text(p["character_id"]):
            self._issue("recording", "run_identity")
        if (not _text(self.player) or p["net_id"] != self.player or not self.initial
                or p["character_id"] != self.initial["character"] or rng["string_seed"] != self.initial["seed"]
                or run["ascension_level"] != self.initial["ascension"] or run["game_mode"] != "Standard"
                or (kind in ("combat_setup", "combat_ended") and run["act_id"] != self.initial["act"])):
            self._issue("recording", "run_identity")
        if not all(_rng(rng["rngs"].get(name)) for name in _RUN_RNG):
            self._issue("recording", "run_rng")
        if not all(_rng(p["player_rng_set"].get(name)) for name in _PLAYER_RNG):
            self._issue("recording", "player_rng")
        if self.setup:
            draw = self._combat(snapshot, kind, p)
            if kind == "combat_setup":
                self._scenario(run, p, draw, audit)
                self.scenario_checked = True
            elif kind == "player_choice_received":
                for card in row["payload"].get("combat_cards", []):
                    if self.card_instances.get(card["combat_card_index"]) != card["card_instance_id"]:
                        self._issue("recording", "choice_card_identity")

    def finish(self) -> dict:
        if not self.scenario_checked:
            self._issue("scenario", "missing_setup", unknown=True)
        if not self.ended:
            self._issue("oracle", "missing_terminal_health", unknown=True)
        for name, seen in (("run_started", self.initial), ("combat_setup", self.setup), ("combat_began", self.began),
                           ("turn_started", self.turn or self.opening_victory.complete),
                           ("combat_history_entry", self.step), ("combat_ended", self.ended)):
            if not seen:
                self._issue("recording", "missing_" + name)
        return {"version": 2, **self.status, "trusted": self.status == _POSITIVE, "issues": list(self.issues)}


def audit_trace(path: Path, spec: dict | None) -> dict:
    audit = TraceAudit(spec)
    try:
        for line in recording.recording_lines(path):
            if not line.endswith(b"\n"):
                raise EOFError("unterminated recording line")
            audit.observe(json.loads(line))
    except (OSError, EOFError, ValueError, zlib.error, lzma.LZMAError) as exc:
        audit.read_error(exc)
    return audit.finish()
