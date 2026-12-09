#!/usr/bin/env python3
"""
Pure Lean 4 regression runner for Slay the Spire 2 logic model (salvaged from run_diff_test.py).

Generates randomized and fixed edge-case vectors across 18 test families:
  1. RNG_SEQ       (SplitMix64 + Xoshiro256** bit-exact stream & IEEE-754 double bits)
  2. RNG_SHUFFLE   (UnstableShuffle Fisher-Yates child-RNG permutation)
  3. DMG_PIPE      (Hook.ModifyDamageInternal: Strength, Weak, Vulnerable, PaperPhrog, LateMul, Cap)
  4. BLK_PIPE      (Hook.ModifyBlock: Dexterity, Frail, Powered vs Unpowered)
  5. CREATURE_DMG  (CreatureCmd.Damage: Block, Intangible cap+AfterOsty, DieForYou Osty + Overkill)
  6. POWER_STACK   (PowerCmd.Apply: Single/Counter, Clamp +/-999999999, AllowNegative, Artifact)
  7. CARD_COST     (CardEnergyCost local Absolute/Relative + Hook delta + ExcessEnergyWithStars)
  8. RARITY_ODDS   (CardRarityOdds Float32 bit-exact sequences & pity offset reset/clamp)
  9. MOD_SORT      (ModHelper ordinal subscriber registration sort & deduplication)
 10. QUEUE_SET     (Multiplayer ActionQueueSet concurrent queues, pause/choice/resume/cancel)
 11. TIMELINE_SEEK (Multi-player combat replay, FNV-1a 64-bit state checksum, & keyframe seek)
 12. TRACE_JSON    (Versioned external trace JSON codec, 64-bit string seeds/checksums, & interop)
 13. TURN_LIFECYCLE (Round hooks, power durations, damage reactions, and orb passives)
 14. TIER2_EFFECTS (Direct execution and lookup of generated card, potion, and monster programs)
 15. TIER2_CARD    (Runtime operands, actual card payment and piles, and combat-local modifiers)
 16. EXPEDITION    (Explicit two-act route, rewards, and combat persistence)
 17. HAND_DRAW     (Draw, keep energy, and hand cleanup relic/power hooks)
 18. ARROW_TRACE   (Fool arrows, grouped attack receipts and combat hooks in replay)

Run via: `uv run python scripts/run_lean_regressions.py`
"""
from __future__ import annotations

import copy
import json
import pathlib
import random
import subprocess
import tempfile
from collections import Counter

ROOT = pathlib.Path(__file__).resolve().parent.parent
import hashlib
from collections import defaultdict

TEST_BIN = ROOT / ".lake" / "build" / "bin" / "sts2test"
SIM_BIN = ROOT / ".lake" / "build" / "bin" / "sts2sim"

GOLDEN_FAMILY_DIGESTS: dict[str, tuple[int, str]] = {
    "RNG_SEQ": (60, "985ef898266714b1ea4103e59b2820c7f03f0959d28b7d2db4298a8683a21cf5"),
    "RNG_SHUFFLE": (65, "afdb8b6b7371272aeb4ca2446517d3dab201ee32e3906fb541d4d5ca274ac500"),
    "DMG_PIPE": (100, "e6e4f08509e081f3112de353a5ec08da3c8bd08bac5585b5fb6cff42b1ca5e61"),
    "BLK_PIPE": (60, "d31aabe5a3090dee7717ebe3f49c19843482db55ae28b4ebb3feaa96c7138130"),
    "CREATURE_DMG": (100, "5830161e9af8d30d95068c53cc43e0ee44a0f687a696e634449e393a5f738d38"),
    "POWER_STACK": (80, "b9c1bd49a69e5b204ac9ca9174891a549a8f5223258642aaeb70f95780c805ce"),
    "CARD_COST": (80, "d5738e0b17b0481846969d2c8fd2758dac53fd0d5b3c6bb2f4cf1fbb88e2ea07"),
    "RARITY_ODDS": (80, "5feb472370d6d6b02dd4a6f67824cf377acc55052d9ffdd67f4dced95f8023ab"),
    "MOD_SORT": (45, "297e8b941e53c75c9c9ecee5bf56a1ebc0388a6960b0bca73f905d0f0c608efc"),
    "QUEUE_SET": (60, "8300c9058be3d39a16ca0801508e5ff4dfc508632eccee286e2c71e0bd8bd0c0"),
    "TIMELINE_SEEK": (60, "b4c4bc9d93cbe7bd223209d436517a4610403aaf545bfd83a9c46f1b63b6810d"),
    "TRACE_JSON": (91, "69f4cc0f83db0a2ef1ef1cd9e0150033526f3d91faabf23a572ef174d31bc0aa"),
}


def generate_vectors(seed: int = 20260401, expected: dict[str, Expected] | None = None) -> list[str]:
    rng = random.Random(seed)
    rows: list[str] = []

    # 1. RNG_SEQ (edge seeds: 0, 1, max uint64, powers of 2, + random) - 60 vectors
    edge_seeds = [0, 1, 2, 42, (1 << 63), (1 << 64) - 1, 0xDEADBEEFCAFEBABE]
    for s in edge_seeds:
        rows.append(f"RNG_SEQ\t{s}\t12")
    for _ in range(53):
        s = rng.randrange(0, 1 << 64)
        cnt = rng.randint(1, 15)
        rows.append(f"RNG_SEQ\t{s}\t{cnt}")

    # 2. RNG_SHUFFLE (empty, singleton, 2-elem, 10-elem, 40-elem) - 65 vectors
    for n in [0, 1, 2, 3, 5, 10, 20]:
        xs = ",".join(str(i * 3 - 5) for i in range(n))
        rows.append(f"RNG_SHUFFLE\t{n + 100}\t{xs}")
    for _ in range(58):
        s = rng.randrange(0, 1 << 64)
        n = rng.randint(2, 30)
        xs = ",".join(str(rng.randint(-50, 50)) for _ in range(n))
        rows.append(f"RNG_SHUFFLE\t{s}\t{xs}")

    # 3. DMG_PIPE (powered/unpowered/move/non-move, neg strength, phrog, late mul, cap) - 100 vectors
    dmg_edges = [
        (6, 8, 3, 1, 1, 1, 100, -1),    # Move+Str+Weak+Vuln+Phrog
        (6, 12, 3, 1, 1, 1, 200, 10),   # Move+Unpowered -> unpowered bypasses everything + cap
        (0, 8, -5, 1, 0, 0, 100, -1),   # negative clamps at 0
        (10, 8, 2, 1, 0, 1, 150, 12),   # capped at 12
        (100, 8, 50, 1, 1, 0, 200, 0),  # capped at 0
        (7, 0, 5, 1, 0, 1, 100, -1),    # non-Move -> IsPoweredAttack=false
    ]
    for b, m, st, v, ph, w, lm, cp in dmg_edges:
        rows.append(f"DMG_PIPE\t{b}\t{m}\t{st}\t{v}\t{ph}\t{w}\t{lm}\t{cp}")
    for _ in range(94):
        b = rng.choice([0, 1, 3, 6, 8, 12, 25, 99])
        m = rng.choice([0, 2, 4, 8, 10, 12, 14])
        st = rng.randint(-10, 15)
        v = rng.randint(0, 1)
        ph = rng.randint(0, 1)
        w = rng.randint(0, 1)
        lm = rng.choice([50, 75, 100, 125, 150, 200])
        cp = rng.choice([-1, -1, -1, 0, 1, 10, 30])
        rows.append(f"DMG_PIPE\t{b}\t{m}\t{st}\t{v}\t{ph}\t{w}\t{lm}\t{cp}")

    # 4. BLK_PIPE - 60 vectors
    for m in [0, 4, 8, 12]:
        rows.append(f"BLK_PIPE\t8\t{m}\t3\t1")
        rows.append(f"BLK_PIPE\t2\t{m}\t-5\t1")
    for _ in range(52):
        b = rng.randint(0, 30)
        m = rng.choice([0, 4, 8, 12])
        dx = rng.randint(-8, 12)
        fr = rng.randint(0, 1)
        rows.append(f"BLK_PIPE\t{b}\t{m}\t{dx}\t{fr}")

    # 5. CREATURE_DMG (Block, Unblockable, Osty DieForYou, Overkill spill, Intangible, dead target) - 100 vectors
    cdmg_edges = [
        (0, 10, 5, 8, 15, 0),    # Dead target
        (80, 10, 0, 8, 25, 1),   # Intangible caps ModifyDamage at 1 -> 1 blocked, 0 hp loss
        (80, 5, 10, 8, 20, 0),   # 20-5=15 unblocked -> Osty 10 dies, overkill 5 hits owner -> 75 HP
        (80, 5, 10, 8, 20, 1),   # Intangible + Osty: cap=1 -> blocked by 5 block -> 0 unblocked
        (80, 5, 10, 12, 20, 0),  # Unpowered ignores Osty -> hits owner after 5 block -> 65 HP
        (80, 5, 10, 10, 20, 0),  # Move + Unblockable (8|2=10): skips 5 blk, Osty takes 10, 10 spills to owner
    ]
    for a, b, c, m, r, i in cdmg_edges:
        rows.append(f"CREATURE_DMG\t{a}\t{b}\t{c}\t{m}\t{r}\t{i}")
    for _ in range(94):
        thp = rng.choice([0, 1, 5, 20, 50, 80])
        tblk = rng.choice([0, 3, 10, 25])
        osty = rng.choice([0, 0, 5, 12, 30])
        mask = rng.choice([8, 10, 12, 14, 2, 4, 0])
        raw = rng.choice([0, 1, 4, 15, 35, 120])
        intang = rng.randint(0, 1)
        rows.append(f"CREATURE_DMG\t{thp}\t{tblk}\t{osty}\t{mask}\t{raw}\t{intang}")

    # 6. POWER_STACK (clamp, zero removal, single stack, AllowNegative, Artifact) - 80 vectors
    pstack_edges = [
        (0, 5, 0, 0, 1, 1),            # Artifact blocks visible debuff -> 0, removed=1, art=0
        (0, 5, 0, 0, 2, 0),            # Buff ignores Artifact -> 5, art=2
        (999999990, 50, 0, 0, 0, 0),   # Clamps at 999999999
        (3, -3, 0, 1, 0, 0),           # AllowNegative reaches 0 -> removed=1
        (3, -5, 0, 1, 0, 0),           # AllowNegative reaches -2 -> kept
        (1, 5, 1, 0, 0, 0),            # Single stack stays 1
        (0, 5, 1, 0, 0, 0),            # New Single applied with 5 -> clamped to 1
    ]
    for e, ap, sg, an, ar, db in pstack_edges:
        rows.append(f"POWER_STACK\t{e}\t{ap}\t{sg}\t{an}\t{ar}\t{db}")
    for _ in range(73):
        ex = rng.choice([0, 0, 1, 3, -4, 999999995, -999999995])
        ap = rng.choice([0, 1, 3, -3, -5, 50])
        sg = rng.randint(0, 1)
        an = rng.randint(0, 1)
        ar = rng.choice([0, 0, 1, 3])
        db = rng.randint(0, 1)
        rows.append(f"POWER_STACK\t{ex}\t{ap}\t{sg}\t{an}\t{ar}\t{db}")

    # 7. CARD_COST - 80 vectors
    cost_edges = [
        (-1, 0, 3, 4, 0, 0, 0, 1, 0),  # Uncosted (-1) stays -1
        (2, 1, 4, 0, 0, 1, 0, 0, 0),   # X-cost pays current energy 4
        (3, 0, 1, 4, 0, 0, 0, 1, 0),   # Excess energy (2) paid with 4 stars -> playable!
        (3, 0, 1, 3, 0, 0, 0, 1, 0),   # Only 3 stars -> unplayable!
        (2, 0, 2, 2, 1, 2, -1, 1, 0),  # Relative -1 + starCost 1
        (1, 0, 1, 0, 0, 0, 0, 0, -5),  # Hook delta -5 clamps to 0
    ]
    for row in cost_edges:
        rows.append("CARD_COST\t" + "\t".join(str(x) for x in row))
    for _ in range(74):
        bc = rng.choice([-1, 0, 1, 2, 3, 4])
        cx = 1 if (bc == 0 and rng.random() < 0.25) else 0
        en = rng.randint(0, 6)
        st = rng.randint(0, 6)
        sc = rng.choice([0, 0, 1, 2, 3])
        mt = rng.choice([0, 1, 2])
        ma = rng.randint(-2, 3)
        ex = rng.randint(0, 1)
        hd = rng.randint(-2, 2)
        rows.append(f"CARD_COST\t{bc}\t{cx}\t{en}\t{st}\t{sc}\t{mt}\t{ma}\t{ex}\t{hd}")

    # 8. RARITY_ODDS (Float32 bit-exact verification across all 7 types, scarcity 0/1) - 80 vectors
    for tcode in range(7):
        for scar in [0, 1]:
            rows.append(f"RARITY_ODDS\t{1000 + tcode * 10 + scar}\t{scar}\t{tcode}\t25")
    for _ in range(66):
        s = rng.randrange(0, 1 << 64)
        scar = rng.randint(0, 1)
        tc = rng.randint(0, 6)
        nr = rng.randint(1, 40)
        rows.append(f"RARITY_ODDS\t{s}\t{scar}\t{tc}\t{nr}")

    # 9. MOD_SORT (ordinal comparison, case sensitivity, duplicates, empty) - 45 vectors
    mod_edges = [
        "",
        "mod_a",
        "zeta,Alpha,beta,alpha,Zeta,mod_a,mod_a",
        "com.b,com.A,com.1,com.a",
    ]
    for m in mod_edges:
        rows.append(f"MOD_SORT\t{m}")
    alphabet = ["alpha", "Beta", "gamma_1", "gamma_2", "Delta", "mod.core", "mod.ui", "Zeta", "a9", "A9"]
    for _ in range(41):
        picks = [rng.choice(alphabet) for _ in range(rng.randint(1, 10))]
        rows.append("MOD_SORT\t" + ",".join(picks))

    # 10. QUEUE_SET (concurrent ActionQueueSet pause, early resume, cancel, combat end) - 60 vectors
    q_edges = [
        "1,2\tENQ,1,2,1,1;ENQ,2,2,1,1;PICK;PAUSE,0,1;ENQ,1,2,1,1;PICK;POP,1;RESUME,0;PICK;POP,3;PICK",
        "1,2\tENQ,1,2,1,1;EXEC,0;RESUME,0;PAUSE,0,0;PICK;POP,1;PICK",
        "1,2\tENQ,1,2,1,1;ENQ,2,1,0,0;ENQ,1,3,1,0;CANCELPD;PICK;CEND;ENQ,1,2,1,1;CSTART;PICK",
        "1,2,3\tENQ,3,2,1,1;ENQ,1,2,1,1;PPAUSED,1;PICK;PPAUSED,0;PICK;POP,1;PICK",
    ]
    for qe in q_edges:
        rows.append(f"QUEUE_SET\t{qe}")
    for _ in range(56):
        pids = "1,2" if rng.random() < 0.7 else "1,2,3"
        num_p = len(pids.split(","))
        ops: list[str] = []
        est_max_id = 0
        for _ in range(rng.randint(5, 18)):
            kind = rng.choice(["ENQ", "ENQ", "ENQ", "PICK", "EXEC", "PAUSE", "RESUME", "POP", "CANCELPD", "CEND", "CSTART", "PPAUSED"])
            if kind == "ENQ":
                pid = rng.randint(1, num_p)
                tc = rng.choice([1, 2, 2, 3, 4])
                pd = rng.randint(0, 1)
                ip = rng.randint(0, 1)
                ops.append(f"ENQ,{pid},{tc},{pd},{ip}")
                est_max_id += 1
            elif kind == "PICK":
                ops.append("PICK")
            elif kind == "EXEC":
                aid = rng.randint(0, max(0, est_max_id - 1))
                ops.append(f"EXEC,{aid}")
            elif kind == "PAUSE":
                aid = rng.randint(0, max(0, est_max_id - 1))
                cpc = rng.randint(0, 1)
                ops.append(f"PAUSE,{aid},{cpc}")
            elif kind == "RESUME":
                aid = rng.randint(0, max(0, est_max_id - 1))
                ops.append(f"RESUME,{aid}")
                est_max_id += 1
            elif kind == "POP":
                aid = rng.randint(0, max(0, est_max_id - 1))
                ops.append(f"POP,{aid}")
            elif kind == "PPAUSED":
                ops.append(f"PPAUSED,{rng.randint(0, 1)}")
            else:
                ops.append(kind)
        rows.append(f"QUEUE_SET\t{pids}\t{';'.join(ops)}")

    # 11. TIMELINE_SEEK (multiplayer combat replay, keyframe seek, & FNV-1a 64-bit checksum) - 60 vectors
    tl_edges = [
        "42\t34\t1\tP1_TWIN;P2_STRIKEP;P1_BASH",
        "42\t34\t2\tP1_BASH;P1_TWIN;P2_STRIKEP",
        "99\t65\t2\tP1_FPOT;P2_DEF;END_ROUND;P1_BASH;P2_UPPER;END_ROUND;P1_STRIKE",
        "777\t120\t3\tP2_UPPER;P1_TWIN;END_ROUND;P1_STRIKE;P2_STRIKEP;END_ROUND;P2_DEF;P1_BASH",
    ]
    for te in tl_edges:
        rows.append(f"TIMELINE_SEEK\t{te}")
    act_pool = ["P1_BASH", "P1_STRIKE", "P1_TWIN", "P1_FPOT", "P2_DEF", "P2_STRIKEP", "P2_UPPER", "END_ROUND"]
    for _ in range(56):
        seed = rng.randrange(0, 1 << 64)
        ehp = rng.choice([12, 25, 34, 55, 80, 120])
        stride = rng.randint(1, 5)
        n_acts = rng.randint(1, 12)
        seq = [rng.choice(act_pool) for _ in range(n_acts)]
        rows.append(f"TIMELINE_SEEK\t{seed}\t{ehp}\t{stride}\t{';'.join(seq)}")

    # 12. TRACE_JSON (External Trace JSON Wire Protocol interop, 64-bit seeds, mixed events) - 60 vectors
    def mk_wire_card(inst_id: int, entry: str, owner_id: int, cost: int, upg: int = 0) -> dict:
        ctype = "power" if entry in ("INFLAME", "FOOTWORK") else ("skill" if entry in ("DEFEND_IRONCLAD", "SHRUG_IT_OFF") else "attack")
        return {
            "instanceId": inst_id,
            "modelEntry": entry,
            "ownerId": owner_id,
            "cardType": ctype,
            "rarity": "common",
            "targetType": "self" if ctype in ("power", "skill") else "anyEnemy",
            "baseCost": cost,
            "upgradeLevel": upg,
            "gainsBlock": entry in ("DEFEND_IRONCLAD", "SHRUG_IT_OFF", "IRON_WAVE"),
        }

    def mk_wire_bundle(
        run_seed: int,
        rng_seed: int,
        enemy_entry: str,
        enemy_hp: int,
        enemy_blk: int,
        enemy_pows: list[dict],
        p1_potions: list[str | None],
        events: list[dict],
        stride: int = 2,
        include_combat: bool = True,
        gold: int = 99,
    ) -> dict:
        init_state: dict = {
            "run": {
                "runSeed": str(run_seed),
                "currentActIndex": 0,
                "ascensionLevel": 5,
                "gold": gold,
                "totalFloors": 1,
                "currentRoom": "monster" if include_combat else "shop",
            },
            "playerIds": [1, 2],
            "nextActionId": 0,
            "nextHookId": 0,
            "nextChecksumId": 0,
            "isInCombat": include_combat,
        }
        if include_combat:
            move_id = "INCANT" if enemy_entry == "CULTIST" else "SLAM"
            init_state["combat"] = {
                "combatId": 1,
                "roundNumber": 1,
                "currentSide": "player",
                "isInProgress": True,
                "isEnding": False,
                "nextInstanceId": 500,
                "rng": {"counter": 0, "seed": str(rng_seed)},
                "allies": [
                    {"id": 101, "modelEntry": "IRONCLAD", "modelCategory": "CHARACTER", "side": "player", "playerId": 1, "currentHp": 80, "maxHp": 80, "block": 0, "powers": []},
                    {"id": 102, "modelEntry": "SILENT", "modelCategory": "CHARACTER", "side": "player", "playerId": 2, "currentHp": 70, "maxHp": 70, "block": 0, "powers": []},
                ],
                "enemies": [
                    {"id": 200, "modelEntry": enemy_entry, "modelCategory": "MONSTER", "side": "enemy", "currentHp": enemy_hp, "maxHp": enemy_hp, "block": enemy_blk, "powers": enemy_pows, "monsterMoveId": move_id}
                ],
                "players": [
                    {
                        "playerId": 1, "creatureId": 101, "characterEntry": "IRONCLAD", "energy": 5, "baseMaxEnergy": 3, "stars": 0, "turnNumber": 1,
                        "hand": [
                            mk_wire_card(1001, "BASH", 1, 2),
                            mk_wire_card(1002, "POMMEL_STRIKE", 1, 1),
                            mk_wire_card(1003, "INFLAME", 1, 1),
                            mk_wire_card(1004, "IRON_WAVE", 1, 1),
                        ],
                        "draw": [mk_wire_card(1010, "STRIKE_IRONCLAD", 1, 1), mk_wire_card(1011, "CLEAVE", 1, 1)],
                        "discard": [mk_wire_card(1020, "TWIN_STRIKE", 1, 1)],
                        "potions": [{"modelEntry": p} for p in p1_potions],
                    },
                    {
                        "playerId": 2, "creatureId": 102, "characterEntry": "SILENT", "energy": 5, "baseMaxEnergy": 3, "stars": 0, "turnNumber": 1,
                        "hand": [
                            mk_wire_card(2001, "TWIN_STRIKE", 2, 1),
                            mk_wire_card(2002, "SHRUG_IT_OFF", 2, 1),
                            mk_wire_card(2003, "UPPERCUT", 2, 2),
                            mk_wire_card(2004, "STRIKE_IRONCLAD", 2, 1, 1),
                        ],
                        "draw": [mk_wire_card(2010, "NEUTRALIZE", 2, 0)],
                        "discard": [mk_wire_card(2020, "DEFEND_IRONCLAD", 2, 1)],
                        "potions": [],
                    },
                ],
            }
        return {
            "schemaVersion": 1,
            "viewerPlayerId": 1,
            "keyframeStride": stride,
            "initialState": init_state,
            "events": events,
            "expectedChecksums": [],
        }

    # Edge 1: Co-op Guardian multi-round with potions, powers, draw, opaqueStep
    tj_edge_1 = mk_wire_bundle(
        run_seed=(1 << 63) + 777,
        rng_seed=42,
        enemy_entry="COOP_GUARDIAN",
        enemy_hp=60,
        enemy_blk=5,
        enemy_pows=[{"instanceId": 10, "modelEntry": "ARTIFACT_POWER", "powerType": "buff", "stackType": "counter", "allowNegative": False, "amount": 1}],
        p1_potions=["STRENGTH_POTION", "FIRE_POTION"],
        events=[
            {"seqIdx": 0, "actorPlayerId": 1, "kind": "combat", "combat": {"eventType": "gameAction", "playerId": 1, "payload": {"type": "usePotion", "slotIdx": 0, "targetId": None}}},
            {"seqIdx": 1, "actorPlayerId": 1, "kind": "combat", "combat": {"eventType": "gameAction", "playerId": 1, "payload": {"type": "playCard", "cardId": 1001, "targetId": 200}}},
            {"seqIdx": 2, "actorPlayerId": 2, "kind": "combat", "combat": {"eventType": "gameAction", "playerId": 2, "payload": {"type": "playCard", "cardId": 2001, "targetId": 200}}},
            {"seqIdx": 3, "actorPlayerId": 1, "kind": "endRoundAndRunEnemies"},
            {"seqIdx": 4, "actorPlayerId": 1, "kind": "opaqueStep", "opaque": {"label": "RELIC", "hpDeltas": [{"id": 200, "delta": -4}], "powerDeltas": [{"creatureId": 200, "category": "POWER", "entry": "VULNERABLE_POWER", "delta": 2}], "energyDeltas": [{"id": 1, "delta": 1}]}},
        ],
        stride=2,
    )
    tj_edge_1["initialState"]["combat"]["players"][0]["relics"] = [{"modelEntry": "REPTILE_TRINKET"}]
    # Edge 2: Non-combat RunSync chain + max uint64 runSeed (> 2^53)
    tj_edge_2 = mk_wire_bundle(
        run_seed=(1 << 64) - 1,
        rng_seed=1,
        enemy_entry="COOP_GUARDIAN",
        enemy_hp=10,
        enemy_blk=0,
        enemy_pows=[],
        p1_potions=[],
        include_combat=False,
        gold=150,
        events=[
            {"seqIdx": 0, "actorPlayerId": 1, "kind": "runSync", "runSync": {"type": "mapMove", "row": 1, "col": 2, "pointType": "monster", "roomType": "monster"}},
            {"seqIdx": 1, "actorPlayerId": 1, "kind": "runSync", "runSync": {"type": "eventChoice", "optionKey": "TAKE_GOLD", "goldDelta": 75, "hpDelta": -5}},
            {"seqIdx": 2, "actorPlayerId": 1, "kind": "runSync", "runSync": {"type": "merchantBuy", "cardModel": {"category": "CARD", "entry": "BASH"}, "goldCost": 60}},
            {"seqIdx": 3, "actorPlayerId": 1, "kind": "runSync", "runSync": {"type": "rewardPick", "goldGain": 25}},
            {"seqIdx": 4, "actorPlayerId": 1, "kind": "runSync", "runSync": {"type": "actAdvance"}},
        ],
        stride=1,
    )
    # Edge 3: Cultist AI multi-round + Shrug/Pommel draw + Swift Potion
    tj_edge_3 = mk_wire_bundle(
        run_seed=98765432101234567,
        rng_seed=999,
        enemy_entry="CULTIST",
        enemy_hp=52,
        enemy_blk=0,
        enemy_pows=[],
        p1_potions=["SWIFT_POTION", "BLOCK_POTION"],
        events=[
            {"seqIdx": 0, "actorPlayerId": 1, "kind": "combat", "combat": {"eventType": "gameAction", "playerId": 1, "payload": {"type": "usePotion", "slotIdx": 0, "targetId": None}}},
            {"seqIdx": 1, "actorPlayerId": 2, "kind": "combat", "combat": {"eventType": "gameAction", "playerId": 2, "payload": {"type": "playCard", "cardId": 2002, "targetId": None}}},
            {"seqIdx": 2, "actorPlayerId": 1, "kind": "endRoundAndRunEnemies"},
            {"seqIdx": 3, "actorPlayerId": 1, "kind": "endRoundAndRunEnemies"},
        ],
        stride=2,
    )
    # Edge 4: Artifact + Power card removal + Hook action
    tj_edge_4 = mk_wire_bundle(
        run_seed=1234567890123456789,
        rng_seed=777,
        enemy_entry="COOP_GUARDIAN",
        enemy_hp=40,
        enemy_blk=10,
        enemy_pows=[{"instanceId": 20, "modelEntry": "ARTIFACT_POWER", "powerType": "buff", "stackType": "counter", "allowNegative": False, "amount": 2}],
        p1_potions=["VULNERABLE_POTION"],
        events=[
            {"seqIdx": 0, "actorPlayerId": 1, "kind": "combat", "combat": {"eventType": "hookAction", "playerId": 1, "hookId": 5}},
            {"seqIdx": 1, "actorPlayerId": 1, "kind": "combat", "combat": {"eventType": "gameAction", "playerId": 1, "payload": {"type": "playCard", "cardId": 1003, "targetId": None}}},
            {"seqIdx": 2, "actorPlayerId": 1, "kind": "combat", "combat": {"eventType": "gameAction", "playerId": 1, "payload": {"type": "usePotion", "slotIdx": 0, "targetId": 200}}},
            {"seqIdx": 3, "actorPlayerId": 2, "kind": "combat", "combat": {"eventType": "gameAction", "playerId": 2, "payload": {"type": "playCard", "cardId": 2003, "targetId": 200}}},
        ],
        stride=1,
    )
    # P1 gives resources to P2, but P1 gets the Trinket buff. A Fire Potion
    # illegally aimed at P2 stays in its pocket until used on an enemy.
    tj_edge_5 = mk_wire_bundle(
        run_seed=987865432101234567, rng_seed=57, enemy_entry="COOP_GUARDIAN",
        enemy_hp=60, enemy_blk=0, enemy_pows=[],
        p1_potions=["RADIANT_TINCTURE", "FIRE_POTION", "FOCUS_POTION"],
        events=[
            {"seqIdx": idx, "actorPlayerId": 1, "kind": "combat", "combat": {
                "eventType": "gameAction", "playerId": 1,
                "payload": {"type": "usePotion", "slotIdx": slot, "targetId": target},
            }}
            for idx, (slot, target) in enumerate([(0, 102), (1, 102), (2, 102), (1, 200)])
        ],
    )
    tj_edge_5["initialState"]["combat"]["players"][0]["relics"] = [{"modelEntry": "REPTILE_TRINKET"}]
    for b in (tj_edge_1, tj_edge_2, tj_edge_3, tj_edge_4, tj_edge_5):
        rows.append("TRACE_JSON\t" + json.dumps(b, separators=(",", ":")))

    # Same six source cards at both upgrade levels; P2's hand caps at ten and
    # Joy overflows to discard. Repeat with P2 dead and a living non-player ally.
    team_cards = [("HUDDLE_UP", 1, True), ("ENERGY_SURGE", 1, True), ("RALLY", 2, False),
                  ("PLOT", 1, False), ("SELF_DEPRECATE", 1, False), ("GLIMPSE_BEYOND", 1, True)]
    for upgraded, dead in ((0, False), (1, False), (1, True)):
        team = mk_wire_bundle(
            run_seed=987865432101234568, rng_seed=57, enemy_entry="COOP_GUARDIAN",
            enemy_hp=60, enemy_blk=0, enemy_pows=[], p1_potions=[],
            events=[{"seqIdx": i, "actorPlayerId": 1, "kind": "combat", "combat": {
                "eventType": "gameAction", "playerId": 1,
                "payload": {"type": "playCard", "cardId": 1001 + i},
            }} for i in range(len(team_cards))],
        )
        combat = team["initialState"]["combat"]
        combat["allies"].append({"id": 103, "modelEntry": "OSTY", "modelCategory": "MONSTER",
                                 "side": "player", "currentHp": 8, "maxHp": 8})
        combat["allies"][0]["powers"] = [{"instanceId": 25, "modelEntry": "DEXTERITY_POWER",
                                          "powerType": "buff", "stackType": "counter", "allowNegative": True, "amount": 2}]
        if dead:
            combat["allies"][1]["currentHp"] = 0
        p1, p2 = combat["players"]
        p1["energy"] = 9
        p1["hand"] = [dict(mk_wire_card(1001 + i, card, 1, cost, upgraded),
                           cardType="skill", targetType="allAllies", keywords=["exhaust"] if exhaust else [])
                      for i, (card, cost, exhaust) in enumerate(team_cards)]
        for p, start in ((p1, 1011), (p2, 2011)):
            p["draw"] = [mk_wire_card(start + i, "DEFEND_IRONCLAD", p["playerId"], 1) for i in range(3)]
        p2["hand"] = [mk_wire_card(2100 + i, "DEFEND_IRONCLAD", 2, 1) for i in range(8)]
        rows.append("TRACE_JSON\t" + json.dumps(team, separators=(",", ":")))

    for upgrade, lethal in ((0, False), (1, False), (1, True)):
        actions = [
            {"type": "usePotion", "slotIdx": 0, "targetId": 102},
            {"type": "usePotion", "slotIdx": 1, "targetId": 102},
            {"type": "playCard", "cardId": 1001},
        ]
        health = mk_wire_bundle(
            run_seed=987865432101234569, rng_seed=57, enemy_entry="COOP_GUARDIAN",
            enemy_hp=60, enemy_blk=0, enemy_pows=[], p1_potions=["FRUIT_JUICE", "BLOOD_POTION"],
            events=[{"seqIdx": i, "actorPlayerId": 1, "kind": "combat", "combat": {
                "eventType": "gameAction", "playerId": 1, "payload": action,
            }} for i, action in enumerate(actions)],
        )
        combat = health["initialState"]["combat"]
        combat["players"][0]["hand"][0] = dict(mk_wire_card(1001, "BRIGHTEST_FLAME", 1, 0, upgrade),
                                              cardType="skill", targetType="self")
        combat["allies"][1].update(currentHp=50, maxHp=72)
        if lethal:
            combat["allies"][0].update(currentHp=2, maxHp=2)
        else:
            combat["allies"][0].update(block=9, powers=[{"instanceId": 25, "modelEntry": "BUFFER_POWER",
                                                        "powerType": "buff", "stackType": "counter", "amount": 1}])
        rows.append("TRACE_JSON\t" + json.dumps(health, separators=(",", ":")))
    # The newest star override and reduce-only cap let this player spend one energy and no stars.
    delayed_payment = mk_wire_bundle(71, 43, "COOP_GUARDIAN", 80, 0, [], [], [{
        "seqIdx": 0, "actorPlayerId": 1, "kind": "combat", "combat": {
            "eventType": "gameAction", "playerId": 1, "payload": {"type": "playCard", "cardId": 1001, "targetId": 200}
        },
    }])
    payer = delayed_payment["initialState"]["combat"]["players"][0]
    payer.update(energy=1, stars=0)
    payer["hand"][0] = dict(mk_wire_card(1001, "STRIKE_IRONCLAD", 1, 4), starCost=5,
        energyCostModifiers=[{"amount": 3, "type": "absolute"}, {"amount": -1, "type": "relative"},
                             {"amount": 1, "type": "absolute", "reduceOnly": True, "whenPlayed": True}],
        temporaryStarCosts=[{"cost": 0, "endOfTurn": True, "whenPlayed": True}, {"cost": 2}])
    rows.append("TRACE_JSON\t" + json.dumps(delayed_payment, separators=(",", ":")))

    # Auto-play from a restored temporary Sly flag, including a card drawn by its own discard batch.
    sly_batch = mk_wire_bundle(71, 43, "COOP_GUARDIAN", 80, 0, [], [], [{
        "seqIdx": 0, "actorPlayerId": 1, "kind": "combat", "combat": {
            "eventType": "gameAction", "playerId": 1, "payload": {"type": "playCard", "cardId": 1001}
        },
    }])
    owner = sly_batch["initialState"]["combat"]["players"][0]
    gamble = dict(mk_wire_card(1001, "CALCULATED_GAMBLE", 1, 0),
                  cardType="skill", targetType="self", keywords=["exhaust"])
    tactician = dict(mk_wire_card(1002, "TACTICIAN", 1, 3),
                     cardType="skill", targetType="self", singleTurnSly=True)
    owner.update(energy=0, hand=[gamble, tactician], draw=[], discard=[])
    rows.append("TRACE_JSON\t" + json.dumps(sly_batch, separators=(",", ":")))
    owner["hand"][1] = dict(tactician, modelEntry="UNMODELED_SLY_CARD")
    blocked = "TRACE_JSON\t" + json.dumps(sly_batch, separators=(",", ":"))
    rows.append(blocked)
    if expected is not None:
        expected[blocked] = "ERR:step 0: unmodeled card: UNMODELED_SLY_CARD"

    # Master Planner must mark the completed instance before it enters discard. An ally's
    # Sneaky triggers for each foreign attack (including the nested Strike), not its own.
    plays = [(2, 2001, None), (1, 1001, None), (1, 1002, None), (2, 2002, 200),
             (1, 1003, 200), (1, 1004, None)]
    hooks = mk_wire_bundle(71, 43, "COOP_GUARDIAN", 80, 0, [], [], [
        {"seqIdx": i, "actorPlayerId": pid, "kind": "combat", "combat": {
            "eventType": "gameAction", "playerId": pid, "payload": {
                "type": "playCard", "cardId": cid, "targetId": target,
            },
        }} for i, (pid, cid, target) in enumerate(plays)
    ], stride=1)
    p1, p2 = hooks["initialState"]["combat"]["players"]
    p1.update(hand=[
        dict(mk_wire_card(1001, "MASTER_PLANNER", 1, 1, 1), cardType="power", targetType="self"),
        dict(mk_wire_card(1002, "DEFEND_IRONCLAD", 1, 1), cardType="skill", targetType="self"),
        mk_wire_card(1003, "FLASH_OF_STEEL", 1, 0),
        dict(mk_wire_card(1004, "SHADOW_STEP", 1, 1), cardType="skill", targetType="self"),
        dict(mk_wire_card(1005, "STRIKE_IRONCLAD", 1, 1), singleTurnSly=True),
    ], draw=[], discard=[])
    p2["hand"] = [
        dict(mk_wire_card(2001, "SNEAKY", 2, 2, 1), cardType="power", targetType="self", keywords=["sly"]),
        mk_wire_card(2002, "STRIKE_IRONCLAD", 2, 1),
    ]
    rows.append("TRACE_JSON\t" + json.dumps(hooks, separators=(",", ":")))

    # A v1 initial combat omits the prior history; a history attack must not spend its modified cost.
    missing = mk_wire_bundle(71, 43, "COOP_GUARDIAN", 80, 0, [], [], [{
        "seqIdx": 0, "actorPlayerId": 1, "kind": "combat", "combat": {
            "eventType": "gameAction", "playerId": 1, "payload": {"type": "playCard", "cardId": 1001, "targetId": 200}
        },
    }])
    missing["initialState"]["combat"]["players"][0]["hand"][0] = mk_wire_card(1001, "HELIX_DRILL", 1, 2)
    rejection = "TRACE_JSON\t" + json.dumps(missing, separators=(",", ":"))
    rows.append(rejection)
    if expected is not None:
        expected[rejection] = "ERR:step 0: missing combat history for card: HELIX_DRILL"
    for applier, stack in ((None, "single"), (101, "counter")):
        shrink = {"instanceId": 22, "modelEntry": "SHRINK_POWER", "applierId": applier,
                  "powerType": "debuff", "stackType": stack, "allowNegative": True, "amount": -1}
        trial = mk_wire_bundle(71, 43, "COOP_GUARDIAN", 80, 0, [shrink], [], [])
        row = "TRACE_JSON\t" + json.dumps(trial, separators=(",", ":"))
        rows.append(row)
        if expected is not None:
            expected[row] = "ERR:invalid Shrink state for power 22"

    for history_card in ("FTL", "SPITE", "HARMONIC_SHIELD", "EVIL_EYE", "FORGOTTEN_RITUAL", "DEATHS_DOOR",
                         "GANG_UP", "BEAT_INTO_SHAPE"):
        trial = copy.deepcopy(missing)
        attack = history_card in ("FTL", "SPITE", "GANG_UP", "BEAT_INTO_SHAPE")
        card = mk_wire_card(1001, history_card, 1, int(not attack))
        if not attack:
            card.update(cardType="skill", targetType="self")
            trial["events"][0]["combat"]["payload"].pop("targetId")
        trial["initialState"]["combat"]["players"][0]["hand"][0] = card
        row = "TRACE_JSON\t" + json.dumps(trial, separators=(",", ":"))
        rows.append(row)
        if expected is not None:
            expected[row] = f"ERR:step 0: missing combat history for card: {history_card}"

    for entry, hp, owner, failure in (
        ("POKE", 3, 1, None),
        ("POKE", 3, 2, None),
        ("RATTLE", 3, 1, "step 0: missing combat history for card: RATTLE"),
        ("RATTLE", 0, 1, None),
        ("RATTLE", 3, None, "missing petOwnerId for Osty 190"),
        ("RATTLE", 3, 9, "invalid petOwnerId for creature 190"),
    ):
        trial = copy.deepcopy(missing)
        combat = trial["initialState"]["combat"]
        combat["players"][0]["hand"][0] = dict(
            mk_wire_card(1001, entry, 1, int(entry == "RATTLE")), tags=["ostyAttack"])
        pet = {"id": 190, "modelEntry": "OSTY", "side": "player", "currentHp": hp, "maxHp": 7,
               "powers": [{"instanceId": 191, "modelEntry": "DIE_FOR_YOU_POWER",
                           "powerType": "buff", "stackType": "single", "amount": 1}]}
        if owner is not None:
            pet["petOwnerId"] = owner
        combat["allies"].append(pet)
        row = "TRACE_JSON\t" + json.dumps(trial, separators=(",", ":"))
        rows.append(row)
        if expected is not None and failure is not None:
            expected[row] = f"ERR:{failure}"

    for applier in (101, 102, None):
        trial = copy.deepcopy(missing)
        combat = trial["initialState"]["combat"]
        combat["players"][0]["hand"][0] = mk_wire_card(1001, "POKE", 1, 0)
        combat["allies"].append({"id": 190, "modelEntry": "OSTY", "side": "player", "petOwnerId": 1,
                                 "currentHp": 3, "maxHp": 7})
        mark = {"instanceId": 192, "modelEntry": "SIC_EM_POWER", "powerType": "debuff", "amount": 3}
        if applier is not None:
            mark["applierId"] = applier
        combat["enemies"][0]["powers"].append(mark)
        row = "TRACE_JSON\t" + json.dumps(trial, separators=(",", ":"))
        rows.append(row)
        if expected is not None and applier is None:
            expected[row] = "ERR:missing applierId for Sic 'Em power 192"

    def arrow_fixture(plays: list[tuple[int, int]], *, hp: int = 80, block: int = 0) -> tuple[dict, dict]:
        bundle = mk_wire_bundle(71, 43, "DAMP_CULTIST", hp, block, [], [], [
            {"seqIdx": i, "actorPlayerId": pid, "kind": "combat", "combat": {
                "eventType": "gameAction", "playerId": pid,
                "payload": {"type": "playCard", "cardId": cid, "targetId": 200},
            }} for i, (pid, cid) in enumerate(plays)
        ], stride=1)
        combat = bundle["initialState"]["combat"]
        combat["enemies"][0]["monsterMoveId"] = "INCANTATION_MOVE"
        for player, ally in zip(combat["players"], combat["allies"]):
            player.update(characterEntry="FOOL", energy=5, hand=[], draw=[], discard=[], relics=[], arrows=[])
            ally.update(modelEntry="FOOL", powers=[])
        return bundle, combat

    def arrow_slots(*statuses: str) -> list[dict]:
        return [{"status": status, "destroyAfterImpaled": False} for status in statuses]

    def arrow_power(instance_id: int, entry: str, amount: int, **fields) -> dict:
        return {"instanceId": instance_id, "modelEntry": entry, "amount": amount,
                "powerType": "buff", "stackType": "counter", **fields}

    def impaled(instance_id: int, applier: int, hits: int, *slots: int) -> dict:
        return arrow_power(instance_id, "IMPALED_POWER", 1, powerType="none", applierId=applier,
                           impaled={"slots": list(slots), "hitCounter": hits})

    def add_arrow_trace(bundle: dict, result: str) -> None:
        row = "ARROW_TRACE\t" + json.dumps(bundle, separators=(",", ":"))
        rows.append(row)
        if expected is not None:
            expected[row] = result

    def add_attack_trace(bundle: dict, result: str) -> None:
        row = "ATTACK_TRACE\t" + json.dumps(bundle, separators=(",", ":"))
        rows.append(row)
        if expected is not None:
            expected[row] = result

    def add_attack_trace_vectors() -> None:
        def attack_fixture(*, blocks: tuple[int, int] = (0, 0),
                           pet_hp: int | None = None) -> tuple[dict, dict]:
            bundle, combat = arrow_fixture([])
            bundle["events"].append({"seqIdx": 0, "actorPlayerId": 1, "kind": "endRoundAndRunEnemies"})
            combat["enemies"][0].update(
                modelEntry="VINE_SHAMBLER", monsterMoveId="SWIPE_MOVE",
                powers=[arrow_power(25, "SUCK_POWER", 2), arrow_power(26, "PAINFUL_STABS_POWER", 1)],
            )
            for instance_id, (ally, block) in enumerate(zip(combat["allies"], blocks), 27):
                if block:
                    ally.update(block=block, powers=[arrow_power(instance_id, "BARRICADE_POWER", 1,
                                                                  stackType="single")])
            if pet_hp is not None:
                combat["allies"].append({
                    "id": 190, "modelEntry": "OSTY", "side": "player", "petOwnerId": 1,
                    "currentHp": pet_hp, "maxHp": max(7, pet_hp),
                    "powers": [arrow_power(191, "DIE_FOR_YOU_POWER", 1, stackType="single")],
                })
            return bundle, combat

        bundle, _ = attack_fixture()
        add_attack_trace(bundle, "1|1:68:2;2:58:2|200:80:4:2:1|-")

        bundle, _ = attack_fixture(blocks=(12, 12))
        add_attack_trace(bundle, "1|1:80:0;2:70:0|200:80:0:2:1|-")

        # Stabs sees the redirected owner's receipt only if it runs before Suck.
        bundle, combat = attack_fixture(pet_hp=1)
        add_attack_trace(bundle, "1|1:69:1;2:58:2|200:80:4:2:1|190:0")
        combat["enemies"][0]["powers"].reverse()
        add_attack_trace(bundle, "1|1:69:2;2:58:2|200:80:4:2:1|190:0")

        bundle, _ = attack_fixture(blocks=(0, 12), pet_hp=20)
        add_attack_trace(bundle, "1|1:80:0;2:70:0|200:80:4:2:1|190:8")

        bundle, _ = attack_fixture(blocks=(6, 6))
        add_attack_trace(bundle, "1|1:74:1;2:64:1|200:80:2:2:1|-")

        bundle, combat = attack_fixture(blocks=(0, 12))
        combat["allies"][0]["powers"] = [arrow_power(27, "BUFFER_POWER", 1)]
        add_attack_trace(bundle, "1|1:74:1;2:70:0|200:80:2:2:1|-")

        # Thorns kills the attacker mid-move, but the backup keeps combat going.
        bundle, combat = attack_fixture()
        combat["allies"][0]["powers"] = [arrow_power(27, "THORNS_POWER", 4)]
        enemy = combat["enemies"][0]
        enemy["currentHp"] = 4
        combat["enemies"].append(dict(enemy, id=201, modelEntry="DAMP_CULTIST", currentHp=80,
                                      monsterMoveId="INCANTATION_MOVE", powers=[]))
        add_attack_trace(bundle, "1|1:74:1;2:64:1|200:0:0:0:1;201:80:0:0:0|-")

        # Slam does direct damage without dispatching AfterAttack.
        bundle, combat = attack_fixture()
        combat["enemies"][0].update(modelEntry="COOP_GUARDIAN", monsterMoveId="SLAM")
        add_attack_trace(bundle, "1|1:73:0;2:63:0|200:80:0:2:1|-")

    add_attack_trace_vectors()

    def add_damage_relic_vectors() -> None:
        tongue, remnant = "DEMON_TONGUE", "BEATING_REMNANT"
        rod = "TUNGSTEN_ROD"

        def relic(entry: str, counter: int | None = None, **fields) -> dict:
            return dict(modelEntry=entry, rarity="rare", **fields,
                        **({} if counter is None else {"counter": counter}))

        def self_damage(bundle: dict, combat: dict, player: int, *cards: int, pile: str = "hand") -> None:
            combat["players"][player - 1][pile] = [
                dict(mk_wire_card(cid, "BLOODLETTING", player, 0),
                     targetType="self", cardType="skill", rarity="uncommon") for cid in cards
            ]
            for event in bundle["events"]:
                if event["kind"] == "combat" and event["actorPlayerId"] == player:
                    payload = event["combat"]["payload"]
                    if payload.get("cardId") in cards:
                        payload.pop("targetId", None)

        def end_round(bundle: dict) -> None:
            bundle["events"].insert(0, {"seqIdx": 0, "actorPlayerId": 1, "kind": "endRoundAndRunEnemies"})
            for i, event in enumerate(bundle["events"]):
                event["seqIdx"] = i

        bundle, combat = arrow_fixture([(1, 1001), (2, 2001), (1, 1002), (2, 2002)])
        combat["historyStartsAtCombatStart"] = True
        self_damage(bundle, combat, 1, 1001, 1002)
        self_damage(bundle, combat, 2, 2001, 2002)
        combat["players"][0]["relics"] = [relic(tongue, 0)]
        combat["players"][1]["relics"] = [relic(tongue)]
        add_attack_trace(bundle, "1|1:77:0;2:67:0|200:80:0:0:0|-|1:DEMON_TONGUE:1;2:DEMON_TONGUE:1")

        # The enemy's attack doesn't heal; the next owner turn resets the spent charge.
        bundle, combat = arrow_fixture([(1, 1001)])
        end_round(bundle)
        combat["enemies"][0]["monsterMoveId"] = "DARK_STRIKE_MOVE"
        self_damage(bundle, combat, 1, 1001, pile="draw")
        combat["players"][0]["relics"] = [relic(tongue, 1)]
        add_attack_trace(bundle, "1|1:79:0;2:69:0|200:80:0:0:0|-|1:DEMON_TONGUE:1")

        bundle, combat = arrow_fixture([(1, 1001)])
        self_damage(bundle, combat, 1, 1001)
        combat["allies"][0]["currentHp"] = 3
        combat["players"][0]["relics"] = [relic(tongue, 0)]
        add_attack_trace(bundle, "1|1:0:0;2:70:0|200:80:0:0:0|-|1:DEMON_TONGUE:0")

        bundle, combat = arrow_fixture([])
        end_round(bundle)
        combat["enemies"][0].update(modelEntry="VINE_SHAMBLER", monsterMoveId="SWIPE_MOVE")
        combat["players"][0]["relics"] = [relic(remnant, 18)]
        add_attack_trace(bundle, "1|1:78:0;2:58:0|200:80:0:0:0|-|1:BEATING_REMNANT:0")

        bundle, combat = arrow_fixture([])
        end_round(bundle)
        combat["enemies"][0].update(modelEntry="VINE_SHAMBLER", monsterMoveId="SWIPE_MOVE")
        combat["players"][0]["relics"] = [relic(remnant, 18)]
        combat["players"][1]["relics"] = [relic(remnant, 19)]
        combat["allies"].append({
            "id": 190, "modelEntry": "OSTY", "side": "player", "petOwnerId": 1,
            "currentHp": 1, "maxHp": 7, "powers": [arrow_power(191, "DIE_FOR_YOU_POWER", 1)],
        })
        add_attack_trace(bundle, "1|1:78:0;2:69:0|200:80:0:0:0|190:0|1:BEATING_REMNANT:0;2:BEATING_REMNANT:0")

        for after_rod, hp in ((True, 78), (False, 79)):
            bundle, combat = arrow_fixture([(1, 1001)])
            self_damage(bundle, combat, 1, 1001)
            relics = [relic(rod), relic(remnant, 18)] if after_rod else [relic(remnant, 18), relic(rod)]
            combat["players"][0]["relics"] = relics
            add_attack_trace(bundle, f"1|1:{hp}:0;2:70:0|200:80:0:0:0|-|1:BEATING_REMNANT:{98 - hp}")

        bundle, combat = arrow_fixture([(1, 1001), (1, 1002)])
        self_damage(bundle, combat, 1, 1001, 1002)
        combat["allies"][0]["powers"] = [arrow_power(27, "BUFFER_POWER", 1)]
        combat["players"][0]["relics"] = [relic(remnant, 19)]
        add_attack_trace(bundle, "1|1:79:0;2:70:0|200:80:0:0:0|-|1:BEATING_REMNANT:20")

        bundle, combat = arrow_fixture([(1, 1001), (1, 1002)])
        self_damage(bundle, combat, 1, 1001, 1002)
        combat["players"][0]["relics"] = [relic(tongue, 0), relic(remnant, 18)]
        add_attack_trace(bundle, "1|1:80:0;2:70:0|200:80:0:0:0|-|1:DEMON_TONGUE:1;1:BEATING_REMNANT:20")

        for entry in (tongue, remnant):
            bundle, combat = arrow_fixture([])
            combat["players"][0]["relics"] = [relic(entry)]
            add_attack_trace(bundle, f"ERR:missing {entry} counter for player 1")

        bundle, combat = arrow_fixture([(1, 1001)])
        self_damage(bundle, combat, 1, 1001)
        combat["players"][0]["relics"] = [relic(tongue, isMelted=True), relic(remnant, isMelted=True)]
        add_attack_trace(bundle, "1|1:77:0;2:70:0|200:80:0:0:0|-|1:DEMON_TONGUE:-1;1:BEATING_REMNANT:-1")

    add_damage_relic_vectors()

    def add_emotion_chip_vectors() -> None:
        def card(cid: int, entry: str, cost: int) -> dict:
            return dict(mk_wire_card(cid, entry, 1, cost), cardType="skill", targetType="self")

        def fixture(*, hp: int = 80, complete: bool = True,
                    entries: tuple[str, ...] = ("ZAP",), melted: bool = False) -> tuple[dict, dict]:
            bundle, combat = arrow_fixture([(1, 1001 + i) for i in range(len(entries))], hp=hp)
            for event in bundle["events"]:
                del event["combat"]["payload"]["targetId"]
            bundle["events"].append({"seqIdx": len(entries), "actorPlayerId": 1, "kind": "endRoundAndRunEnemies"})
            combat["enemies"][0]["monsterMoveId"] = "DARK_STRIKE_MOVE"
            combat["historyStartsAtCombatStart"] = complete
            combat["allies"][0]["modelEntry"] = "DEFECT"
            combat["players"][0].update(characterEntry="DEFECT", hand=[
                card(1001 + i, name, 0 if name == "BLOODLETTING" else 1) for i, name in enumerate(entries)],
                relics=[dict(modelEntry="EMOTION_CHIP", rarity="rare", isMelted=melted)])
            return bundle, combat

        bundle, combat = fixture()
        combat["players"][0]["relics"].append(dict(modelEntry="GOLD_PLATED_CABLES", rarity="uncommon"))
        add_attack_trace(bundle, "1|1:79:0;2:69:0|200:68:0:0:0|-|1:chipBlock:0")

        bundle, combat = fixture()
        combat["allies"][0]["block"] = 1
        add_attack_trace(bundle, "1|1:80:0;2:69:0|200:77:0:0:0|-|1:chipBlock:0")

        bundle, combat = fixture()
        combat["allies"][0]["powers"] = [arrow_power(27, "BUFFER_POWER", 1)]
        add_attack_trace(bundle, "1|1:80:0;2:69:0|200:74:0:0:0|-|1:chipBlock:0")

        bundle, combat = fixture()
        combat["allies"][0].update(block=1, powers=[arrow_power(27, "BUFFER_POWER", 1)])
        combat["enemies"][0]["powers"] = [arrow_power(28, "STRENGTH_POWER", 1, allowNegative=True)]
        add_attack_trace(bundle, "1|1:80:0;2:68:0|200:77:1:0:0|-|1:chipBlock:0")

        bundle, _ = fixture(melted=True)
        add_attack_trace(bundle, "1|1:79:0;2:69:0|200:77:0:0:0|-|1:chipBlock:0")

        bundle, combat = fixture(complete=False)
        combat["allies"][0]["block"] = 1
        add_attack_trace(bundle, "ERR:step 1: missing previous player turn damage history for Emotion Chip (player 1)")

        bundle, _ = fixture(complete=False)
        add_attack_trace(bundle, "1|1:79:0;2:69:0|200:74:0:0:0|-|1:chipBlock:0")

        bundle, combat = fixture(complete=False)
        p = combat["players"][0]
        p["draw"], p["hand"] = p["hand"], []
        combat["allies"][0].update(block=10, powers=[arrow_power(27, "BARRICADE_POWER", 1)])
        play, end = bundle["events"]
        bundle["events"] = [dict(end, seqIdx=0), dict(play, seqIdx=1), dict(end, seqIdx=2)]
        add_attack_trace(bundle, "1|1:80:0;2:68:0|200:77:0:0:0|-|1:chipBlock:8")

        bundle, combat = fixture()
        combat["allies"].append({
            "id": 190, "modelEntry": "OSTY", "side": "player", "petOwnerId": 1,
            "currentHp": 7, "maxHp": 7, "powers": [arrow_power(191, "DIE_FOR_YOU_POWER", 1)],
        })
        add_attack_trace(bundle, "1|1:80:0;2:69:0|200:74:0:0:0|190:6|1:chipBlock:0")

        bundle, _ = fixture(hp=6, entries=("ZAP", "COOLHEADED", "BLOODLETTING"))
        add_attack_trace(bundle, "0|1:77:0;2:69:0|200:0:0:0:0|-|1:chipBlock:0")

        # Without native slots, the second channel evokes the first orb immediately.
        bundle, combat = fixture(hp=6, entries=("ZAP", "COOLHEADED", "BLOODLETTING"))
        combat["players"][0]["characterEntry"] = "IRONCLAD"
        combat["allies"][0]["modelEntry"] = "IRONCLAD"
        add_attack_trace(bundle, "0|1:80:0;2:70:0|200:0:0:0:0|-|1:chipBlock:0")

        # Loop resolves in the same opening phase before the relic. No history is needed after it wins.
        bundle, combat = fixture(hp=6, complete=False)
        combat["allies"][0].update(block=1, powers=[arrow_power(27, "LOOP_POWER", 1)])
        add_attack_trace(bundle, "0|1:80:0;2:69:0|200:0:0:0:0|-|1:chipBlock:0")

    add_emotion_chip_vectors()

    def add_card_draw_vectors() -> None:
        def action(player: int, **payload) -> dict:
            return {"actorPlayerId": player, "kind": "combat", "combat": {
                "eventType": "gameAction", "playerId": player, "payload": payload,
            }}

        def play(card_id: int) -> dict:
            return action(1, type="playCard", cardId=card_id)

        def swift(slot: int = 0, player: int = 1) -> dict:
            return action(player, type="usePotion", slotIdx=slot, targetId=100 + player)

        def fixture(*events: dict, hp: int = 80, block: int = 0) -> tuple[dict, dict]:
            bundle = mk_wire_bundle(71, 43, "CULTIST", hp, block, [], [],
                                    [dict(event, seqIdx=i) for i, event in enumerate(events)])
            combat = bundle["initialState"]["combat"]
            for player in combat["players"]:
                player.update(hand=[], draw=[], discard=[])
            return bundle, combat

        def pile(player: int, count: int) -> list[dict]:
            start = player * 1000 + 10
            return [mk_wire_card(cid, "STRIKE_IRONCLAD", player, 1) for cid in range(start, start + count)]

        def ids(start: int, stop: int) -> str:
            return ",".join(map(str, range(start, stop)))

        end_round = {"actorPlayerId": 1, "kind": "endRoundAndRunEnemies"}
        swift_potion = {"modelEntry": "SWIFT_POTION"}
        automation = dict(mk_wire_card(1001, "AUTOMATION", 1, 1),
                          cardType="power", targetType="self", rarity="uncommon")
        automation_plus = dict(automation, instanceId=1002, baseCost=0, upgradeLevel=1)
        automation_ready = arrow_power(25, "AUTOMATION_POWER", 1, applierId=101, drawsUntilTrigger=1)
        cacophony = dict(mk_wire_card(1001, "CACOPHONY", 1, 2),
                         cardType="power", targetType="self", rarity="rare")
        cacophony_ready = arrow_power(26, "CACOPHONY_POWER", 66, applierId=101, drawsUntilTrigger=1)

        # Same-applier copies start three draws apart. The base copy pays on the
        # opening draw, not on play; the teammate's five draws don't advance either.
        # Three more own draws then pay for the upgraded copy only.
        for tail, energy, hand_stop in (((), 4, 1021), ((swift(2),), 5, 1024)):
            bundle, combat = fixture(play(1001), swift(), play(1002), swift(1), end_round, *tail)
            p1, p2 = combat["players"]
            p1.update(hand=[automation, automation_plus], draw=pile(1, 14), potions=[swift_potion] * 3)
            p2["draw"] = pile(2, 5)
            add_arrow_trace(bundle, f"1|1:{energy}:0:-:{ids(1016, hand_stop)}:{ids(1010, 1016)};"
                                    f"2:3:0:-:{ids(2010, 2015)}:-|200:80:0:-")

        # No Energy Gain leaves the drawn Defend unaffordable (otherwise it
        # discards first). The blocked tenth draw still resets the counter, so
        # the next opening five don't immediately pay out after the debuff ends.
        bundle, combat = fixture(swift(), play(1012), end_round)
        cards = pile(1, 8)
        cards[2] = mk_wire_card(1012, "DEFEND_IRONCLAD", 1, 1)
        combat["players"][0].update(energy=0, draw=cards, potions=[swift_potion])
        combat["allies"][0]["powers"] = [
            automation_ready, arrow_power(27, "NO_ENERGY_GAIN_POWER", 1, powerType="debuff", stackType="single"),
        ]
        add_arrow_trace(bundle, f"1|1:3:0:-:{ids(1013, 1018)}:1010,1011,1012;2:3:0:-:-:-|200:80:0:-")

        # P2's potion triggers a restored Cacophony+ (99 minus 4 Block;
        # Strength and Vulnerable don't apply). Three openings for each player
        # add 30 actual draws: the fresh base copy pays exactly once.
        bundle, combat = fixture(play(1001), swift(player=2), end_round, end_round, end_round, hp=200, block=4)
        p1, p2 = combat["players"]
        p1.update(hand=[cacophony], draw=pile(1, 15))
        p2.update(draw=pile(2, 18), potions=[swift_potion])
        combat["allies"][0]["powers"] = [
            dict(cacophony_ready, amount=99), arrow_power(27, "STRENGTH_POWER", 10, allowNegative=True),
        ]
        combat["enemies"][0]["powers"] = [
            arrow_power(28, "VULNERABLE_POWER", 2, powerType="debuff"),
        ]
        add_arrow_trace(bundle, f"1|1:3:0:-:{ids(1020, 1025)}:{ids(1010, 1020)};"
                                f"2:3:0:-:{ids(2023, 2028)}:{ids(2010, 2023)}|200:39:0:-")

        # The first actual draw kills the last enemy; the two remaining draws
        # don't land in P2's hand.
        bundle, combat = fixture(swift(player=2), hp=5, block=2)
        combat["players"][1].update(draw=pile(2, 3), potions=[swift_potion])
        combat["allies"][0]["powers"] = [cacophony_ready]
        add_arrow_trace(bundle, "0|1:5:0:-:-:-;2:5:0:-:2010:-|200:0:0:-")

        # None of a Fiddle-rejected draw, a Havoc reservation, or Shivs created
        # directly in hand advances either near-threshold power.
        fiddle = {"modelEntry": "FIDDLE", "rarity": "ancient"}
        havoc = dict(mk_wire_card(1001, "HAVOC", 1, 1), cardType="skill", targetType="self")
        dance = dict(mk_wire_card(1002, "BLADE_DANCE", 1, 1), cardType="skill", targetType="self")
        bundle, combat = fixture(swift(), play(1001), play(1002))
        combat["players"][0].update(hand=[havoc, dance], potions=[swift_potion], relics=[fiddle],
                                    draw=[mk_wire_card(1010, "DEFEND_IRONCLAD", 1, 1), *pile(1, 3)[1:]])
        combat["allies"][0]["powers"] = [automation_ready, cacophony_ready]
        add_arrow_trace(bundle, "1|1:3:5:-:500,501,502:1001,1002;2:5:0:-:-:-|200:80:0:-")

        # The same potion can draw offside through Fiddle, and Automation pays
        # even though it isn't the owner's side.
        bundle, combat = fixture(swift())
        combat["currentSide"] = "enemy"
        combat["players"][0].update(draw=pile(1, 3), potions=[swift_potion], relics=[fiddle])
        combat["allies"][0]["powers"] = [automation_ready]
        add_arrow_trace(bundle, "1|1:6:0:-:1010,1011,1012:-;2:5:0:-:-:-|200:80:0:-")

        watch = {"modelEntry": "POCKETWATCH", "rarity": "rare"}
        playable = dict(mk_wire_card(1002, "STRIKE_IRONCLAD", 1, 1), baseDamage=6)
        unplayable = dict(mk_wire_card(1002, "VOID", 1, -1), cardType="status", targetType="none",
                          rarity="status", keywords=["unplayable", "ethereal"])
        # Both start mid-combat, without full history. P1 starts on two plays:
        # Havoc makes three, and its nested play makes four only for a playable
        # card. The stale last-turn value doesn't decide the next opening.
        # P2's own count stays at three regardless of the teammate's plays.
        for top, previous, melted, next_draw_stop, hp in (
            (unplayable, 4, False, 1018, 80),
            (playable, 2, False, 1015, 74),
            (unplayable, 4, True, 1015, 80),
        ):
            bundle, combat = fixture(play(1001), end_round)
            p1, p2 = combat["players"]
            p1.update(hand=[havoc], draw=[top, *pile(1, 16)],
                      relics=[dict(watch, counter=2, pocketwatchPlayedLastTurn=previous, isMelted=melted)])
            p2.update(draw=pile(2, 16), relics=[dict(watch, counter=3, pocketwatchPlayedLastTurn=4)])
            add_arrow_trace(bundle, f"1|1:3:0:-:{ids(1010, next_draw_stop)}:1001;"
                                    f"2:3:0:-:{ids(2010, 2018)}:-|200:{hp}:0:-")

            if top is playable:
                # A quiet turn after the blocked opening earns the bonus again:
                # four was moved to last turn, not kept as the running count.
                bundle["events"].append(dict(end_round, seqIdx=2))
                add_arrow_trace(bundle, f"1|1:3:0:-:{ids(1015, 1023)}:1001,{ids(1010, 1015)};"
                                        f"2:3:0:-:{ids(2018, 2026)}:{ids(2010, 2018)}|200:74:0:-")

        # Independent SplitMix64/xoshiro256** calculation: NextInt(4) takes
        # the two high bits, so seed 43 starts 2, 3, 2, 0. The legacy stream
        # deliberately has a different seed (57 starts with 0).
        def snecko_fixture(*events: dict) -> tuple[dict, dict]:
            bundle, combat = fixture(*events)
            combat["rng"]["seed"] = "57"
            combat["combatEnergyCostsRng"] = {"counter": 0, "seed": "43"}
            return bundle, combat

        def strike_card(cid: int, owner: int) -> dict:
            return dict(mk_wire_card(cid, "STRIKE_IRONCLAD", owner, 1), baseDamage=6)

        def attack(player: int, cid: int) -> dict:
            return action(player, type="playCard", cardId=cid, targetId=200)

        confused = arrow_power(25, "CONFUSED_POWER", 1, powerType="debuff", stackType="single")
        no_draw = arrow_power(26, "NO_DRAW_POWER", 1, powerType="debuff", stackType="single")
        oil = {"modelEntry": "SNECKO_OIL"}
        repeat = dict(mk_wire_card(1010, "REPEAT_SHOT", 1, 0, 1),
                      rarity="rare", costsX=True, baseDamage=20, tags=["shoot"])

        # The teammate's draw does not use the first roll. Neither player's
        # preexisting hand is affected; only P1's drawn Strike costs 2.
        bundle, combat = snecko_fixture(swift(player=2), attack(2, 2010),
                                        swift(), attack(1, 1010), attack(1, 1001))
        p1, p2 = combat["players"]
        p1.update(hand=[strike_card(1001, 1)], draw=[strike_card(1010, 1)], potions=[swift_potion])
        p2.update(draw=[strike_card(2010, 2)], potions=[swift_potion])
        combat["allies"][0]["powers"] = [confused]
        add_arrow_trace(bundle, "1|1:2:0:-:-:1010,1001;2:4:0:-:-:2010|200:62:0:-")

        # The blocked Swift draw does not roll. The same card does get the
        # first roll on the next opening draw, leaving 1 out of 3 energy.
        bundle, combat = snecko_fixture(swift(), end_round, attack(1, 1010))
        combat["players"][0].update(draw=[strike_card(1010, 1)], potions=[swift_potion])
        combat["allies"][0]["powers"] = [confused, no_draw]
        add_arrow_trace(bundle, "1|1:1:0:-:-:1010;2:3:0:-:-:-|200:74:0:-")

        # X still spends all five energy, not its rolled cost of 2. After an
        # Energy Potion the second roll (3) leaves the drawn Strike unaffordable.
        bundle, combat = snecko_fixture(swift(), attack(1, 1010),
                                        action(1, type="usePotion", slotIdx=1, targetId=101),
                                        attack(1, 1011))
        combat["players"][0].update(draw=[repeat, strike_card(1011, 1)],
                                    potions=[swift_potion, {"modelEntry": "ENERGY_POTION"}])
        combat["allies"][0]["powers"] = [confused]
        add_arrow_trace(dict(bundle, events=bundle["events"][:2]),
                        "1|1:0:0:-:1011:1010;2:5:0:-:-:-|200:80:0:-")
        add_arrow_trace(bundle, "1|1:2:0:-:1011:1010;2:5:0:-:-:-|200:80:0:-")

        give_oil = action(1, type="usePotion", slotIdx=0, targetId=102)
        # Oil draws seven for P2. In hand order it skips X and a negative
        # BASE cost even with a nonnegative canonical/local cost, then rolls
        # 2 and 3 for the first two drawn cards, even with canonicalCost=-1.
        bundle, combat = snecko_fixture(give_oil, attack(2, 2011), attack(2, 2010), attack(1, 1001))
        p1, p2 = combat["players"]
        p1.update(hand=[strike_card(1001, 1)], potions=[oil])
        p2.update(hand=[dict(repeat, instanceId=2001, ownerId=2),
                        dict(strike_card(2002, 2), baseCost=-1, canonicalCost=1,
                             energyCostModifiers=[{"amount": 0, "type": "absolute"}])],
                  draw=[dict(strike_card(2010, 2), canonicalCost=-1),
                        *(strike_card(cid, 2) for cid in range(2011, 2018))])
        add_arrow_trace(bundle, "1|1:4:0:-:-:1001;2:0:0:-:2001,2002,2012,2013,2014,2015,2016:"
                                "2011,2010|200:62:0:-")

        # A blocked draw still rolls for the teammate's existing hand.
        bundle, combat = snecko_fixture(give_oil, attack(2, 2001))
        p1, p2 = combat["players"]
        p1["potions"] = [oil]
        p2.update(hand=[strike_card(2001, 2)], draw=[strike_card(2010, 2)])
        combat["allies"][1]["powers"] = [no_draw]
        add_arrow_trace(bundle, "1|1:5:0:-:-:-;2:3:0:-:-:2001|200:74:0:-")

        # Legacy traces must fail before either feature can silently borrow
        # the target RNG, even if no actions have used the feature yet.
        for missing_power in (True, False):
            bundle, combat = fixture()
            if missing_power:
                combat["allies"][0]["powers"] = [confused]
            else:
                combat["players"][0]["potions"] = [oil]
            add_arrow_trace(bundle, "ERR:missing combat energy cost RNG")

    add_card_draw_vectors()

    quick = dict(mk_wire_card(1001, "QUICK_SHOT", 1, 0), baseDamage=10, tags=["shoot"])
    strike = dict(mk_wire_card(1002, "STRIKE_FOOL", 1, 1), rarity="basic", baseDamage=6, tags=["strike"])
    twine = {"modelEntry": "TWINE", "rarity": "rare"}

    def add_replay_series_vectors() -> None:
        def self_target(event: dict) -> None:
            del event["combat"]["payload"]["targetId"]

        defend = dict(mk_wire_card(1001, "DEFEND_FOOL", 1, 1), rarity="basic",
                      cardType="skill", targetType="self", baseBlock=5, gainsBlock=True)
        p2_strike = dict(strike, instanceId=2001, ownerId=2)

        # The two Defend resolutions gain five Block each for one energy and one pile move.
        bundle, combat = arrow_fixture([(1, 1001)])
        self_target(bundle["events"][0])
        combat["players"][0]["hand"] = [defend]
        combat["allies"][0]["powers"] = [arrow_power(25, "BURST_POWER", 1)]
        add_arrow_trace(bundle, "1|1:4:10:-:-:1001;2:5:0:-:-:-|200:80:0:-")

        # Razor Tooth upgrades the live card after the first six-damage hit.
        # The second resolution reads the upgraded nine damage without paying again.
        bundle, combat = arrow_fixture([(1, 1002)])
        combat["players"][0].update(hand=[strike], relics=[{"modelEntry": "RAZOR_TOOTH", "rarity": "rare"}])
        combat["allies"][0]["powers"] = [arrow_power(25, "DUPLICATION_POWER", 1)]
        add_arrow_trace(bundle, "1|1:4:0:-:-:1002;2:5:0:-:-:-|200:65:0:-")

        # Fan starts at one of three Attacks; both Quick Shot resolutions must
        # count, even with no arrows, and a single arrow can only hit once.
        for slots, p1_slots, enemy in (
            ([], "-", "200:80:0:-"),
            (arrow_slots("retrieved"), "a", "200:70:0:101@3@0"),
        ):
            bundle, combat = arrow_fixture([(1, 1001)])
            combat["players"][0].update(
                hand=[quick], arrows=slots,
                relics=[{"modelEntry": "ORNAMENTAL_FAN", "rarity": "uncommon", "counter": 1}],
            )
            combat["allies"][0]["powers"] = [arrow_power(25, "ONE_TWO_PUNCH_POWER", 1)]
            add_arrow_trace(bundle, f"1|1:5:4:{p1_slots}:-:1001;2:5:0:-:-:-|{enemy}")

        # The teammate's Strike doesn't spend the owner's Throwing Axe. Only
        # the first of the owner's two Strikes is doubled; a melted Axe never fires.
        bundle, combat = arrow_fixture([(2, 2001), (1, 1002), (1, 1003)])
        p1, p2 = combat["players"]
        axe = {"modelEntry": "THROWING_AXE", "rarity": "ancient"}
        p1.update(hand=[strike, dict(strike, instanceId=1003)], relics=[axe])
        p2["hand"] = [p2_strike]
        add_arrow_trace(dict(bundle, events=bundle["events"][:2]),
                        "1|1:4:0:-:1003:1002;2:4:0:-:-:2001|200:62:0:-")
        add_arrow_trace(bundle, "1|1:3:0:-:-:1002,1003;2:4:0:-:-:2001|200:56:0:-")
        p1["relics"] = [dict(axe, isMelted=True)]
        add_arrow_trace(bundle, "1|1:3:0:-:-:1002,1003;2:4:0:-:-:2001|200:62:0:-")

        # Echo Form at two uses first-in-series starts for its own player, not
        # the teammate's start or the owner's second segment. Partial history
        # is rejected at the first qualifying action, even though Strike itself
        # doesn't require history.
        bundle, combat = arrow_fixture([(2, 2001), (1, 1002), (1, 1003), (1, 1004)])
        p1, p2 = combat["players"]
        p1["hand"] = [dict(strike, instanceId=cid) for cid in (1002, 1003, 1004)]
        p2["hand"] = [p2_strike]
        combat["allies"][0]["powers"] = [arrow_power(25, "ECHO_FORM_POWER", 2)]
        combat["historyStartsAtCombatStart"] = True
        add_arrow_trace(bundle, "1|1:2:0:-:-:1002,1003,1004;2:4:0:-:-:2001|200:44:0:-")
        del combat["historyStartsAtCombatStart"]
        add_arrow_trace(bundle, "ERR:step 1: missing combat history for card: STRIKE_FOOL")

        # Iron Wave's first five Block land before its lethal five damage.
        # The fight ends without a second resolution or a discard.
        bundle, combat = arrow_fixture([(1, 1001)], hp=5)
        combat["players"][0]["hand"] = [
            dict(mk_wire_card(1001, "IRON_WAVE", 1, 1), baseBlock=5, baseDamage=5),
        ]
        combat["allies"][0]["powers"] = [arrow_power(25, "DUPLICATION_POWER", 1)]
        add_arrow_trace(bundle, "0|1:4:5:-:-:-;2:5:0:-:-:-|200:0:0:-")

        # The applier doesn't consume its own marks. Two instances on the
        # chosen target each add a play for the teammate, leaving the off-target
        # mark untouched; a second attack on the original target is ordinary.
        bundle, combat = arrow_fixture([(1, 1002), (2, 2001), (2, 2002), (2, 2003)])
        bundle["events"][-1]["combat"]["payload"]["targetId"] = 201
        p1, p2 = combat["players"]
        p1["hand"] = [strike]
        p2["hand"] = [dict(p2_strike, instanceId=cid) for cid in (2001, 2002, 2003)]
        marks = [arrow_power(i, "TAG_TEAM_POWER", 1, powerType="debuff", applierId=101)
                 for i in (25, 26, 27)]
        enemy = combat["enemies"][0]
        enemy["powers"] = marks[:2]
        combat["enemies"].append(dict(enemy, id=201, powers=marks[2:]))
        add_arrow_trace(bundle, "1|1:4:0:-:-:1002;2:2:0:-:-:2001,2002,2003|200:50:0:-;201:68:0:-")

        # Signal Boost spends one stack per Power action, not per segment,
        # and the remaining stack survives the owner's end of turn. The first
        # two Inflames give four Strength each; the third gives two.
        bundle, combat = arrow_fixture([(1, 1001), (1, 1003), (1, 1004), (1, 1002)])
        for event in bundle["events"][:3]:
            self_target(event)
        for event in bundle["events"][1:]:
            event["seqIdx"] += 1
        bundle["events"].insert(1, {"seqIdx": 1, "actorPlayerId": 1, "kind": "endRoundAndRunEnemies"})
        inflame = dict(mk_wire_card(1001, "INFLAME", 1, 1), rarity="uncommon")
        combat["players"][0].update(
            hand=[inflame], draw=[dict(inflame, instanceId=1003), dict(inflame, instanceId=1004), strike],
        )
        combat["allies"][0]["powers"] = [arrow_power(25, "SIGNAL_BOOST_POWER", 2)]
        add_arrow_trace(bundle, "1|1:0:0:-:-:1002;2:3:0:-:-:-|200:64:0:-")

        # Ki Verse is one extra segment, not one per Melody tag on Cho Ki.
        bundle, combat = arrow_fixture([(1, 1001)])
        self_target(bundle["events"][0])
        combat["players"][0]["hand"] = [
            dict(defend, modelEntry="CHO_KI", rarity="uncommon", baseBlock=8, tags=["cho", "ki"]),
        ]
        combat["allies"][0]["powers"] = [arrow_power(25, "KI_VERSE_POWER", 1)]
        add_arrow_trace(bundle, "1|1:4:16:-:-:1001;2:5:0:-:-:-|200:80:0:-")

        # Both segments get Block, but the same two-star payment triggers
        # Child of the Stars once and Black Hole only after the final segment.
        bundle, combat = arrow_fixture([(1, 1001)])
        self_target(bundle["events"][0])
        combat["players"][0].update(stars=2, hand=[
            dict(defend, modelEntry="PARTICLE_WALL", rarity="uncommon", baseCost=0, starCost=2, baseBlock=9),
        ])
        combat["allies"][0]["powers"] = [arrow_power(25, "BURST_POWER", 1),
            arrow_power(26, "BLACK_HOLE_POWER", 3), arrow_power(27, "CHILD_OF_THE_STARS_POWER", 2)]
        add_arrow_trace(bundle, "1|1:5:22:-:1001:-;2:5:0:-:-:-|200:77:0:-")

        # An automatically played X attack has a nonzero EnergyValue without
        # a payment. Its repeated segment shares that value; Right Hand Hand returns.
        bundle, combat = arrow_fixture([(1, 1001)])
        self_target(bundle["events"][0])
        combat["players"][0].update(
            hand=[dict(defend, modelEntry="HAVOC", rarity="common", gainsBlock=False)],
            draw=[dict(strike, modelEntry="WHIRLWIND", baseCost=0, costsX=True, targetType="allEnemies", baseDamage=5)],
            discard=[dict(strike, instanceId=1003, modelEntry="RIGHT_HAND_HAND", baseCost=0, tags=["ostyAttack"])],
        )
        combat["allies"][0]["powers"] = [arrow_power(25, "ONE_TWO_PUNCH_POWER", 1)]
        add_arrow_trace(bundle, "1|1:4:0:-:1003:1001;2:5:0:-:-:-|200:40:0:-")

        def insert_events(bundle: dict, index: int, *inserted: dict) -> None:
            events = bundle["events"]
            bundle["events"] = [
                dict(event, seqIdx=i)
                for i, event in enumerate([*events[:index], *inserted, *events[index:]])
            ]

        end_round = {"actorPlayerId": 1, "kind": "endRoundAndRunEnemies"}
        resume = {"actorPlayerId": 1, "kind": "combat",
                  "combat": {"eventType": "resumeAction", "actionId": 0}}
        rebound = arrow_power(25, "REBOUND_POWER", 1)

        # Spiral stacks with both counters even when restored on a non-Basic
        # card with disabled set. Rebound puts it in draw for cleanup, while
        # the teammate has temporary counts on a retained and a discarded card.
        bundle, combat = arrow_fixture([(1, 1002), (1, 1002), (2, 2001), (2, 2002)])
        insert_events(bundle, 1, end_round)
        p1, p2 = combat["players"]
        p1["hand"] = [dict(strike, rarity="common", baseReplayCount=2, extraReplayThisTurn=1,
                           replayEnchantment={"modelEntry": "SPIRAL", "disabled": True})]
        p2.update(hand=[dict(p2_strike, keywords=["retain"], extraReplayThisTurn=1)],
                  discard=[dict(p2_strike, instanceId=2002, extraReplayThisTurn=1)])
        combat["allies"][0]["powers"] = [rebound]
        add_arrow_trace(dict(bundle, events=bundle["events"][:1]),
                        "1|1:4:0:-:-:-;2:5:0:-:2001:2002|200:50:0:-")
        add_arrow_trace(bundle, "1|1:2:0:-:-:1002;2:1:0:-:-:2001,2002|200:14:0:-")

        # Both signed fields can cancel a positive contribution from the other.
        bundle, combat = arrow_fixture([(1, 1002), (1, 1003)])
        combat["players"][0]["hand"] = [
            dict(strike, baseReplayCount=-1, extraReplayThisTurn=2),
            dict(strike, instanceId=1003, baseReplayCount=2, extraReplayThisTurn=-1),
        ]
        add_arrow_trace(bundle, "1|1:3:0:-:-:1002,1003;2:5:0:-:-:-|200:56:0:-")

        # The first instance gets its whole series, then stays disabled across
        # the round. Its untouched sibling still gets two hits; a restored
        # disabled sibling gets one.
        glam = {"modelEntry": "GLAM"}
        bundle, combat = arrow_fixture([(1, 1002), (1, 1002), (1, 1003), (1, 1004)])
        insert_events(bundle, 1, end_round)
        combat["players"][0]["hand"] = [
            dict(strike, replayEnchantment=glam),
            dict(strike, instanceId=1003, replayEnchantment=glam, keywords=["retain"]),
            dict(strike, instanceId=1004, replayEnchantment=dict(glam, disabled=True), keywords=["retain"]),
        ]
        combat["allies"][0]["powers"] = [rebound]
        add_arrow_trace(dict(bundle, events=bundle["events"][:1]),
                        "1|1:4:0:-:1003,1004:-;2:5:0:-:-:-|200:68:0:-")
        add_arrow_trace(bundle, "1|1:0:0:-:-:1002,1003,1004;2:3:0:-:-:-|200:44:0:-")

        # Gamble auto-plays the Sly Strike after drawing it back. The following
        # turn's manual play must see the Glam consumed by that auto-play.
        bundle, combat = arrow_fixture([(1, 1001), (1, 1002)])
        self_target(bundle["events"][0])
        insert_events(bundle, 1, end_round)
        gamble = dict(mk_wire_card(1001, "CALCULATED_GAMBLE", 1, 0),
                      rarity="uncommon", cardType="skill", targetType="self", keywords=["exhaust"])
        combat["players"][0]["hand"] = [gamble, dict(strike, singleTurnSly=True, replayEnchantment=glam)]
        add_arrow_trace(bundle, "1|1:2:0:-:-:1002;2:3:0:-:-:-|200:62:0:-")

        bundle, combat = arrow_fixture([])
        combat["players"][0]["hand"] = [dict(strike, replayEnchantment={"modelEntry": "ADROIT"})]
        add_arrow_trace(bundle, "ERR:unsupported replay enchantment: ADROIT")

        # A singleton choice resumes automatically. Transfigure exhausts, and
        # the same Strike costs two and hits twice both now and next turn.
        transfigure = dict(mk_wire_card(1001, "TRANSFIGURE", 1, 1),
                           rarity="rare", cardType="skill", targetType="self", keywords=["exhaust"])
        bundle, combat = arrow_fixture([(1, 1001), (1, 1002), (1, 1002)])
        self_target(bundle["events"][0])
        insert_events(bundle, 2, end_round)
        insert_events(bundle, 1, resume)
        combat["players"][0]["hand"] = [transfigure, strike]
        combat["allies"][0]["powers"] = [rebound]
        add_arrow_trace(dict(bundle, events=bundle["events"][:3]),
                        "1|1:2:0:-:-:-;2:5:0:-:-:-|200:68:0:-")
        add_arrow_trace(bundle, "1|1:1:0:-:-:1002;2:3:0:-:-:-|200:56:0:-")

        # Transfigure+ goes to discard. Its singleton X-cost target spends the
        # remaining four energy once and uses all four hits in each segment.
        bundle, combat = arrow_fixture([(1, 1001), (1, 1002)])
        for event in bundle["events"]:
            self_target(event)
        insert_events(bundle, 1, resume)
        combat["players"][0]["hand"] = [
            dict(transfigure, upgradeLevel=1, keywords=[]),
            dict(mk_wire_card(1002, "WHIRLWIND", 1, 0), rarity="uncommon", costsX=True,
                 targetType="allEnemies", baseDamage=5),
        ]
        add_arrow_trace(bundle, "1|1:0:0:-:-:1001,1002;2:5:0:-:-:-|200:40:0:-")

        # P1 gives Stew to P2. The three Strikes keep Replay after cleanup;
        # a Strike-tagged Blade recovered from exhaust does too, but its
        # temporary bonus expires. The giver's Strike and P2's Defend don't gain it.
        bundle, combat = arrow_fixture(
            [(1, 1002), (2, 2001), (2, 2002), (2, 2003), (2, 2004), (2, 2006), (2, 2005)], hp=100,
        )
        for event in bundle["events"][4:6]:
            self_target(event)
        stew = {"actorPlayerId": 1, "kind": "combat", "combat": {
            "eventType": "gameAction", "playerId": 1,
            "payload": {"type": "usePotion", "slotIdx": 0, "targetId": 102},
        }}
        insert_events(bundle, 0, stew, end_round)
        p1, p2 = combat["players"]
        p1.update(potions=[{"modelEntry": "SOLDIERS_STEW"}], hand=[dict(strike, keywords=["retain"])])
        p2.update(baseMaxEnergy=7, hand=[
            dict(p2_strike, keywords=["retain"]),
            dict(defend, instanceId=2004, ownerId=2, keywords=["retain"]),
            dict(mk_wire_card(2006, "SUMMON_FORTH", 2, 1), rarity="uncommon", cardType="skill",
                 targetType="self", keywords=["retain"]),
        ], draw=[dict(p2_strike, instanceId=2002)], discard=[dict(p2_strike, instanceId=2003)],
            exhaust=[dict(mk_wire_card(2005, "SOVEREIGN_BLADE", 2, 2), rarity="token",
                          baseDamage=10, keywords=["retain"], tags=["strike"], extraReplayThisTurn=2)])
        add_arrow_trace(bundle, "1|1:2:0:-:-:1002;2:0:5:-:-:2001,2002,2003,2004,2006,2005|200:22:0:-")

    add_replay_series_vectors()

    def add_energy_value_relic_vectors() -> None:
        def fixture(player: int = 1, card_id: int = 1002, *, melted: bool = False) -> tuple[dict, dict]:
            bundle, combat = arrow_fixture([(player, card_id)])
            combat["players"][0]["relics"] = [
                {"modelEntry": entry, "rarity": "rare", "isMelted": melted}
                for entry in ("INTIMIDATING_HELMET", "IVORY_TILE")
            ]
            return bundle, combat

        bundle, combat = fixture()
        combat["players"][0]["hand"] = [dict(strike)]
        add_arrow_trace(bundle, "1|1:4:0:-:-:1002;2:5:0:-:-:-|200:74:0:-")

        # Only Helmet triggers at two, and its non-card Block ignores Dexterity and Frail.
        bundle, combat = fixture()
        combat["players"][0]["hand"] = [dict(strike, baseCost=2)]
        combat["allies"][0]["powers"] = [
            arrow_power(25, "DEXTERITY_POWER", 3, allowNegative=True),
            arrow_power(26, "FRAIL_POWER", 1, powerType="debuff"),
        ]
        add_arrow_trace(bundle, "1|1:3:4:-:-:1002;2:5:0:-:-:-|200:74:0:-")

        bundle, combat = fixture()
        combat["players"][0]["hand"] = [
            dict(strike, baseCost=3, energyCostModifiers=[{"amount": 1, "type": "absolute", "endOfTurn": True}]),
        ]
        add_arrow_trace(bundle, "1|1:4:0:-:-:1002;2:5:0:-:-:-|200:74:0:-")

        # Replay keeps EnergyValue for both hooks without a second payment or discard.
        bundle, combat = fixture()
        combat["players"][0]["hand"] = [dict(strike, baseCost=3)]
        combat["allies"][0]["powers"] = [arrow_power(25, "DUPLICATION_POWER", 1)]
        add_arrow_trace(bundle, "1|1:4:8:-:-:1002;2:5:0:-:-:-|200:68:0:-")

        bundle, combat = fixture()
        combat["players"][0]["hand"] = [dict(strike, baseCost=3)]
        combat["allies"][0]["powers"] = [
            arrow_power(25, "NO_ENERGY_GAIN_POWER", 1, powerType="debuff", stackType="single"),
        ]
        add_arrow_trace(bundle, "1|1:2:4:-:-:1002;2:5:0:-:-:-|200:74:0:-")

        bundle, combat = fixture(2, 2001)
        combat["players"][1]["hand"] = [dict(strike, instanceId=2001, ownerId=2, baseCost=3)]
        add_arrow_trace(bundle, "1|1:5:0:-:-:-;2:2:0:-:-:2001|200:74:0:-")

        bundle, combat = fixture(melted=True)
        combat["players"][0]["hand"] = [dict(strike, baseCost=3)]
        add_arrow_trace(bundle, "1|1:2:0:-:-:1002;2:5:0:-:-:-|200:74:0:-")

        # Havoc exhausts the top Strike; its unpaid cost still triggers both relics.
        bundle, combat = fixture(card_id=1001)
        del bundle["events"][0]["combat"]["payload"]["targetId"]
        havoc = dict(mk_wire_card(1001, "HAVOC", 1, 1), cardType="skill", targetType="self")
        combat["players"][0].update(hand=[havoc], draw=[dict(strike, baseCost=3)])
        add_arrow_trace(bundle, "1|1:5:4:-:-:1001;2:5:0:-:-:-|200:74:0:-")

        # Havoc pays one; Whirlwind captures four, twice. Tile's first gain
        # changes live energy but cannot change the second segment's X damage.
        bundle, combat = fixture(card_id=1001)
        del bundle["events"][0]["combat"]["payload"]["targetId"]
        combat["players"][0].update(hand=[havoc], draw=[
            dict(strike, modelEntry="WHIRLWIND", baseCost=0, costsX=True, targetType="allEnemies", baseDamage=5),
        ])
        combat["allies"][0]["powers"] = [arrow_power(25, "ONE_TWO_PUNCH_POWER", 1)]
        add_arrow_trace(bundle, "1|1:6:8:-:-:1001;2:5:0:-:-:-|200:40:0:-")

        # Terminal damage still follows the starting Block. The gain command
        # declines Tile's refund while combat is ending.
        bundle, combat = fixture()
        combat["enemies"][0].update(currentHp=6, maxHp=6)
        combat["players"][0]["hand"] = [dict(strike, baseCost=3)]
        combat["allies"][0]["powers"] = [arrow_power(25, "DUPLICATION_POWER", 1)]
        add_arrow_trace(bundle, "0|1:2:4:-:-:-;2:5:0:-:-:-|200:0:0:-")

    add_energy_value_relic_vectors()

    def add_bone_flute_vectors() -> None:
        def fixture(plays: list[tuple[int, int]], *, hp: int = 80, block: int = 0) -> tuple[dict, dict]:
            bundle, combat = arrow_fixture(plays, hp=hp, block=block)
            for player, body in zip(combat["players"], combat["allies"], strict=True):
                player.update(characterEntry="NECROBINDER", relics=[{"modelEntry": "BONE_FLUTE", "rarity": "common"}])
                body["modelEntry"] = "NECROBINDER"
            combat["allies"].extend([
                {"id": 189 + i, "modelEntry": "OSTY", "side": "player", "petOwnerId": i,
                 "currentHp": 3, "maxHp": 7,
                 "powers": [arrow_power(24 + i, "DIE_FOR_YOU_POWER", 1, stackType="single")]}
                for i in (1, 2)
            ])
            return bundle, combat

        poke = dict(mk_wire_card(1001, "POKE", 1, 0), rarity="common", tags=["ostyAttack"])
        rattle = dict(poke, instanceId=1003, modelEntry="RATTLE", rarity="uncommon", baseCost=1)

        # Poke is fully blocked; the ensuing two-hit Rattle awards Block once.
        # P2's Osty benefits its own summoner, and a body attack does not qualify.
        bundle, combat = fixture([(1, 1001), (1, 1003), (2, 2001), (1, 1002)], block=6)
        combat["historyStartsAtCombatStart"] = True
        p1, p2 = combat["players"]
        p1["hand"] = [poke, rattle, dict(strike, modelEntry="STRIKE_NECROBINDER")]
        p2["hand"] = [dict(poke, instanceId=2001, ownerId=2)]
        combat["allies"][0]["powers"] = [
            arrow_power(31, "DEXTERITY_POWER", 2),
            arrow_power(32, "FRAIL_POWER", 3, powerType="debuff"),
        ]
        for n, result in enumerate((
            "1|1:5:2:-:1003,1002:1001;2:5:0:-:2001:-|200:80:0:-",
            "1|1:4:4:-:1002:1001,1003;2:5:0:-:2001:-|200:66:0:-",
            "1|1:4:4:-:1002:1001,1003;2:5:2:-:-:2001|200:60:0:-",
            "1|1:3:4:-:-:1001,1003,1002;2:5:2:-:-:2001|200:54:0:-",
        ), 1):
            add_arrow_trace(dict(bundle, events=bundle["events"][:n]), result)

        for attribute in ("absent", "dead", "melted"):
            bundle, combat = fixture([(1, 1001)])
            combat["players"][0]["hand"] = [poke]
            if attribute == "absent":
                del combat["allies"][2]
            elif attribute == "dead":
                combat["allies"][2]["currentHp"] = 0
            else:
                combat["players"][0]["relics"][0]["isMelted"] = True
            hp = 74 if attribute == "melted" else 80
            add_arrow_trace(bundle, f"1|1:5:0:-:-:1001;2:5:0:-:-:-|200:{hp}:0:-")

        bundle, combat = fixture([(1, 1001)], hp=6)
        combat["players"][0]["hand"] = [poke]
        add_arrow_trace(bundle, "0|1:5:0:-:-:-;2:5:0:-:-:-|200:0:0:-")
        combat["enemies"].append(dict(combat["enemies"][0], id=201))
        add_arrow_trace(bundle, "1|1:5:2:-:-:1001;2:5:0:-:-:-|200:0:0:-;201:6:0:-")

        # Thorns kills the already attacking Osty, not its owner. The command
        # still completes and retains its attacker/owner relationship.
        bundle, combat = fixture([(1, 1001)])
        combat["players"][0]["hand"] = [poke]
        combat["enemies"][0]["powers"] = [arrow_power(33, "THORNS_POWER", 4)]
        add_arrow_trace(bundle, "1|1:5:2:-:-:1001;2:5:0:-:-:-|200:74:0:-")

    add_bone_flute_vectors()

    def add_combat_card_selection_vectors() -> None:
        hidden_gem = dict(mk_wire_card(1001, "HIDDEN_GEM", 1, 1), cardType="skill", targetType="self")
        grit = dict(hidden_gem, modelEntry="TRUE_GRIT", rarity="common", gainsBlock=True)
        rng = {"seed": "43", "counter": 0}

        def fixture(plays: list[tuple[int, int]], use_rng: bool = True) -> tuple[dict, dict]:
            bundle, combat = arrow_fixture(plays)
            bundle["events"][0]["combat"]["payload"]["targetId"] = None
            if use_rng:
                combat["combatCardSelectionRng"] = rng
            return bundle, combat

        # Status is eligible but not preferred; an already-enchanted Attack
        # is ineligible. Disabled Glam contributes no Replay, so Strike gets it.
        for upgraded, hp in ((0, 62), (1, 56)):
            bundle, combat = fixture([(1, 1001), (1, 1002)])
            bundle["events"].insert(1, {"seqIdx": 1, "kind": "endRoundAndRunEnemies", "actorPlayerId": 1})
            bundle["events"][-1]["seqIdx"] = 2
            combat["players"][0].update(
                hand=[dict(hidden_gem, upgradeLevel=upgraded)],
                draw=[dict(strike, instanceId=1003, cardType="status"),
                      dict(strike, instanceId=1004, replayEnchantment={"modelEntry": "SPIRAL"}),
                      dict(strike, replayEnchantment={"modelEntry": "GLAM", "disabled": True})],
            )
            add_arrow_trace(bundle, f"1|1:2:0:-:1003,1004,1001:1002;2:3:0:-:-:-|200:{hp}:0:-|selection:1")

        for use_rng in (True, False):
            bundle, combat = fixture([(1, 1001)], use_rng)
            combat["players"][0].update(
                hand=[hidden_gem],
                draw=[dict(strike, keywords=["unplayable"]), dict(strike, instanceId=1003, cardType="quest"),
                      dict(strike, instanceId=1004, cardType="curse"),
                      dict(strike, instanceId=1005, replayEnchantment={"modelEntry": "GLAM"})],
            )
            suffix = "|selection:0" if use_rng else ""
            add_arrow_trace(bundle, f"1|1:4:0:-:-:1001;2:5:0:-:-:-|200:80:0:-{suffix}")

        bundle, combat = fixture([(1, 1001)], use_rng=False)
        combat["players"][0].update(hand=[hidden_gem], draw=[strike])
        add_arrow_trace(bundle, "ERR:step 0: missing combat card selection RNG")

        # Seed 43 samples the second card of two, including Unplayable.
        bundle, combat = fixture([(1, 1001)])
        combat["players"][0]["hand"] = [
            grit, strike, dict(strike, instanceId=1003, modelEntry="DAZED", cardType="status", keywords=["unplayable"]),
        ]
        combat["allies"][0]["powers"] = [arrow_power(25, "FEEL_NO_PAIN_POWER", 3)]
        add_arrow_trace(bundle, "1|1:4:10:-:1002:1001;2:5:0:-:-:-|200:80:0:-|selection:1")
        del combat["combatCardSelectionRng"]
        add_arrow_trace(bundle, "ERR:step 0: missing combat card selection RNG")

        # The upgraded Skill uses a choice instead of the random stream.
        bundle, combat = fixture([(1, 1001)], use_rng=False)
        bundle["events"].append({"seqIdx": 1, "kind": "combat", "actorPlayerId": 1,
                                 "combat": {"eventType": "resumeAction", "actionId": 0}})
        combat["players"][0]["hand"] = [dict(grit, upgradeLevel=1), strike]
        add_arrow_trace(bundle, "1|1:4:9:-:-:1001;2:5:0:-:-:-|200:80:0:-")

        bundle, combat = fixture([(1, 1001)])
        combat["players"][0]["hand"] = [grit]
        add_arrow_trace(bundle, "1|1:4:7:-:-:1001;2:5:0:-:-:-|200:80:0:-|selection:0")

    add_combat_card_selection_vectors()

    def add_reused_card_mechanism_vectors() -> None:
        cinder = mk_wire_card(1001, "CINDER", 1, 2)
        dazed = dict(strike, instanceId=1003, modelEntry="DAZED", cardType="status",
                     keywords=["ethereal", "unplayable"])
        for upgrade, block, hp in ((0, 0, 62), (1, 24, 80)):
            bundle, combat = arrow_fixture([(1, 1001)], block=block)
            combat["combatCardSelectionRng"] = {"seed": "43", "counter": 0}
            combat["players"][0]["hand"] = [dict(cinder, upgradeLevel=upgrade), strike, dazed]
            combat["allies"][0]["powers"] = [arrow_power(25, "FEEL_NO_PAIN_POWER", 3)]
            add_arrow_trace(bundle, f"1|1:3:3:-:1002:1001;2:5:0:-:-:-|200:{hp}:0:-|selection:1")

        bundle, combat = arrow_fixture([(1, 1001)])
        combat["players"][0]["hand"] = [cinder, dazed]
        add_arrow_trace(bundle, "ERR:step 0: missing combat card selection RNG")
        combat["players"][0]["hand"] = [cinder]
        add_arrow_trace(bundle, "1|1:3:0:-:-:1001;2:5:0:-:-:-|200:62:0:-")

        # A lethal attack still samples the hand, but Exhaust does not run its hooks.
        bundle, combat = arrow_fixture([(1, 1001)], hp=18)
        combat["combatCardSelectionRng"] = {"seed": "43", "counter": 0}
        combat["players"][0]["hand"] = [cinder, dazed]
        combat["allies"][0]["powers"] = [arrow_power(25, "FEEL_NO_PAIN_POWER", 3)]
        add_arrow_trace(bundle, "0|1:3:0:-:1003:-;2:5:0:-:-:-|200:0:0:-|selection:1")

        for upgraded, dead in ((0, False), (1, False), (1, True)):
            plays = [(1, 1001), (1, 1003)] + ([] if dead else [(2, 2001)])
            bundle, combat = arrow_fixture(plays)
            for event in bundle["events"]:
                event["combat"]["payload"]["targetId"] = None
            p1, p2 = combat["players"]
            p1["hand"] = [dict(mk_wire_card(1001, "YOGA", 1, 1, upgraded),
                               cardType="skill", rarity="uncommon", targetType="allAllies"),
                          mk_wire_card(1003, "DEFEND_IRONCLAD", 1, 1)]
            p2["hand"] = [] if dead else [mk_wire_card(2001, "DEFEND_IRONCLAD", 2, 1)]
            combat["allies"].append({"id": 103, "modelEntry": "OSTY", "side": "player",
                                     "petOwnerId": 1, "currentHp": 8, "maxHp": 8})
            if dead:
                combat["allies"][1]["currentHp"] = 0
            blocked = 5 + (8 if upgraded else 6)
            player_two = "2:5:0:-:-:-" if dead else f"2:4:{blocked}:-:-:2001"
            add_arrow_trace(bundle, f"1|1:3:{blocked}:-:-:1001,1003;{player_two}|200:80:0:-")

        for upgraded, dead in ((0, False), (1, False), (1, True)):
            plays = [(1, 1001), (1, 1004)] + ([] if dead else [(2, 2001)])
            bundle, combat = arrow_fixture(plays)
            bundle["events"][0]["combat"]["payload"]["targetId"] = None
            combat["historyStartsAtCombatStart"] = True
            p1, p2 = combat["players"]
            p1["hand"] = [dict(mk_wire_card(1001, "BLADE_SYMPHONY", 1, 2 - upgraded, upgraded),
                               cardType="skill", rarity="uncommon", targetType="allAllies"),
                          dict(mk_wire_card(1004, "SUPERMASSIVE", 1, 1), rarity="uncommon")]
            # One free hand slot for the teammate; its second Shiv goes to Discard.
            fillers = [mk_wire_card(i, "DEFEND_IRONCLAD", 2, 1) for i in range(2100, 2108)]
            p2["hand"] = [] if dead else [dict(mk_wire_card(2001, "SUPERMASSIVE", 2, 1),
                                               rarity="uncommon"), *fillers]
            combat["allies"].append({"id": 103, "modelEntry": "OSTY", "side": "player",
                                     "petOwnerId": 1, "currentHp": 8, "maxHp": 8})
            if dead:
                combat["allies"][1]["currentHp"] = 0
            # Each player's Supermassive sees two generations attributed to that player, not the caster.
            player_two = ("2:5:0:-:-:-" if dead else
                          "2:4:0:-:2100,2101,2102,2103,2104,2105,2106,2107,502:503,2001")
            hp = 69 if dead else 58
            add_arrow_trace(bundle, f"1|1:{2 + upgraded}:0:-:500,501:1001,1004;{player_two}|200:{hp}:0:-")

    add_reused_card_mechanism_vectors()

    def add_combat_upgrade_vectors() -> None:
        strike_card = dict(mk_wire_card(1002, "STRIKE_IRONCLAD", 1, 1), rarity="basic", baseDamage=6)
        bane = dict(mk_wire_card(1003, "ASCENDERS_BANE", 1, -1), cardType="curse", targetType="none",
                    rarity="curse", keywords=["ethereal", "eternal", "unplayable"])
        for upgraded in (0, 1):
            bundle, combat = arrow_fixture([(1, 1001), (1, 1002), (2, 2001)])
            bundle["events"][0]["combat"]["payload"]["targetId"] = None
            p1, p2 = combat["players"]
            apo = dict(mk_wire_card(1001, "APOTHEOSIS", 1, 2 - upgraded, upgraded),
                       cardType="skill", targetType="self", rarity="ancient", keywords=["innate", "exhaust"],
                       baseReplayCount=1)
            p1.update(
                hand=[apo, dict(strike_card, deckVersionId=9), bane],
                draw=[dict(mk_wire_card(1004, "APOTHEOSIS", 1, 2), cardType="skill", targetType="self",
                           rarity="ancient", keywords=["innate", "exhaust"],
                           energyCostModifiers=[{"type": "absolute", "amount": 3}])],
                discard=[dict(strike_card, instanceId=1005, upgradeLevel=1, baseDamage=9)],
                exhaust=[dict(mk_wire_card(1006, "HOLOGRAM", 1, 1), cardType="skill", targetType="self",
                              gainsBlock=True, baseBlock=3, keywords=["exhaust"])],
                deck=[dict(strike_card, instanceId=9)],
            )
            p2["hand"] = [dict(strike_card, instanceId=2001, ownerId=2)]
            add_arrow_trace(bundle, f"1|1:{2 + upgraded}:0:-:1003:1005,1002;2:4:0:-:-:2001|200:65:0:-")

        # Unknown instance upgrades reject the whole card action rather than skipping that candidate.
        bundle, combat = arrow_fixture([(1, 1001)])
        bundle["events"][0]["combat"]["payload"]["targetId"] = None
        p1 = combat["players"][0]
        p1["hand"] = [apo, strike_card]
        p1["exhaust"] = [dict(strike_card, instanceId=1005, modelEntry="DINGY_DAGGER", baseCost=0, baseDamage=7)]
        add_arrow_trace(bundle, "ERR:step 0: unmodeled card upgrade: DINGY_DAGGER")

        for upgraded, has_targets in ((0, False), (0, True), (1, True)):
            second = [1002, 1004] if upgraded else [1002] if has_targets else []
            bundle, combat = arrow_fixture([(1, 1001), *((1, cid) for cid in second)])
            bundle["events"][0]["combat"]["payload"]["targetId"] = None
            if not upgraded:
                bundle["events"].insert(1, {"seqIdx": 1, "actorPlayerId": 1, "kind": "combat",
                                           "combat": {"eventType": "resumeAction", "actionId": 0}})
                for seq, event in enumerate(bundle["events"]):
                    event["seqIdx"] = seq
            p1 = combat["players"][0]
            arm = dict(mk_wire_card(1001, "ARMAMENTS", 1, 1, upgraded),
                       cardType="skill", targetType="self", gainsBlock=True, baseBlock=5)
            p1["hand"] = [arm, bane, *[dict(strike_card, instanceId=cid) for cid in second]]
            p1["draw"] = [dict(strike_card, instanceId=1005)]
            ids = ",".join(map(str, [1001, *second]))
            add_arrow_trace(bundle, f"1|1:{4 - len(second)}:5:-:1003:{ids};2:5:0:-:-:-|200:{80 - 9 * len(second)}:0:-")

    add_combat_upgrade_vectors()

    def add_combat_replacement_vectors() -> None:
        def skill(cid: int, entry: str, cost: int, up: int = 0, **fields) -> dict:
            return dict(mk_wire_card(cid, entry, 1, cost, up), cardType="skill", targetType="self", **fields)

        def with_resume(bundle: dict) -> None:
            bundle["events"][0]["combat"]["payload"]["targetId"] = None
            bundle["events"].insert(1, {"seqIdx": 1, "actorPlayerId": 1, "kind": "combat",
                                       "combat": {"eventType": "resumeAction", "actionId": 0}})
            for i, event in enumerate(bundle["events"]):
                event["seqIdx"] = i

        bane = dict(mk_wire_card(1011, "ASCENDERS_BANE", 1, -1), cardType="curse", targetType="none",
                    rarity="curse", keywords=["eternal", "ethereal", "unplayable"])
        pillar = arrow_power(26, "PILLAR_OF_CREATION_POWER", 3)
        minion = {"modelEntry": "VITRUVIAN_MINION"}
        # A two-entry Draw selection is automatic, includes Eternal, and creates two fresh IDs.
        # Charge+ upgrades both replacements after their generation callbacks.
        bundle, combat = arrow_fixture([(1, 1001), (1, 1002), (1, 500), (1, 501)])
        with_resume(bundle)
        bundle["events"][2]["combat"]["payload"]["targetId"] = None
        p1, p2 = combat["players"]
        p1.update(hand=[skill(1001, "CHARGE", 1, 1, rarity="uncommon"),
                        skill(1002, "ADRENALINE", 0, rarity="rare", keywords=["exhaust"])],
                  draw=[bane, dict(strike, instanceId=1012, upgradeLevel=1, baseDamage=9)],
                  relics=[minion, {"modelEntry": "REGALITE", "counter": 0}])
        p2["relics"] = [minion]
        combat["allies"][0]["powers"] = [pillar]
        add_arrow_trace(bundle, "1|1:5:10:-:-:1001;2:5:0:-:-:-|200:28:0:-")

        # Begone+ discards itself normally, and the generated Strike deals (9 + 3) × 2
        # only once. The original's Replay and enchantment do not carry.
        bundle, combat = arrow_fixture([(1, 1001), (1, 500)])
        with_resume(bundle)
        p1, p2 = combat["players"]
        p1.update(hand=[skill(1001, "BEGONE", 1, 1),
                        dict(strike, baseReplayCount=2, enchantment={"modelEntry": "SHARP", "amount": 5})],
                  draw=[mk_wire_card(1011, "DEFEND_IRONCLAD", 1, 1)], relics=[minion, {"modelEntry": "STRIKE_DUMMY"}])
        p2["relics"] = [minion]
        add_arrow_trace(bundle, "1|1:4:0:-:1011:1001;2:5:0:-:-:-|200:56:0:-")

        # Seance+ costs zero, does not draw, and its Soul generates exactly one history entry,
        # a single Pillar activation, and one source player's Supermassive increment.
        bundle, combat = arrow_fixture([(1, 1001), (1, 1004)])
        with_resume(bundle)
        combat["historyStartsAtCombatStart"] = True
        combat["players"][0].update(hand=[skill(1001, "SEANCE", 0, 1, rarity="rare", keywords=["ethereal"]),
                                        mk_wire_card(1004, "SUPERMASSIVE", 1, 1)], draw=[bane])
        combat["allies"][0]["powers"] = [pillar]
        add_arrow_trace(bundle, "1|1:4:3:-:-:1001,1004;2:5:0:-:-:-|200:72:0:-")

        # Vitruvian Minion uses card ownership and applies after additive Block, before truncation.
        bundle, combat = arrow_fixture([(1, 1001), (2, 2001)])
        for event in bundle["events"]:
            event["combat"]["payload"]["targetId"] = None
        sacrifice = skill(1001, "MINION_SACRIFICE", 0, 1, rarity="token", gainsBlock=True,
                          tags=["minion"], keywords=["exhaust"])
        p1, p2 = combat["players"]
        p1.update(hand=[sacrifice], relics=[minion])
        p2["hand"] = [dict(sacrifice, ownerId=2, instanceId=2001, upgradeLevel=0)]
        combat["allies"][0]["powers"] = [arrow_power(28, "DEXTERITY_POWER", 2),
                                         arrow_power(29, "FRAIL_POWER", 1, powerType="debuff")]
        add_arrow_trace(bundle, "1|1:5:18:-:-:-;2:5:7:-:-:-|200:80:0:-")

    add_combat_replacement_vectors()

    def add_sword_sage_vectors() -> None:
        sage = dict(mk_wire_card(1001, "SWORD_SAGE", 1, 2), cardType="power", targetType="self", rarity="rare")
        blade = dict(mk_wire_card(1002, "SOVEREIGN_BLADE", 1, 2), baseDamage=10,
                     keywords=["retain"], rarity="token")

        # Two applications, including the one-energy upgrade, affect only the caster's blades.
        bundle, combat = arrow_fixture([(1, 1001), (1, 1003), (1, 1002), (2, 2002)])
        for event in bundle["events"][:2]:
            event["combat"]["payload"]["targetId"] = None
        combat["players"][0].update(
            hand=[sage, dict(sage, instanceId=1003, baseCost=1, upgradeLevel=1), blade],
            draw=[dict(blade, instanceId=1004)], exhaust=[dict(blade, instanceId=1005, baseReplayCount=2)],
        )
        combat["players"][1]["hand"] = [dict(blade, instanceId=2002, ownerId=2)]
        add_arrow_trace(bundle, "1|1:0:0:-:-:1002;2:3:0:-:-:2002|200:40:0:-")

        # Forge allocates a new blade after applying Sword Sage; its attack repeats at the forged damage.
        bundle, combat = arrow_fixture([(1, 1001), (1, 1006), (1, 501)])
        bundle["events"][0]["combat"]["payload"]["targetId"] = None
        combat["players"][0]["hand"] = [sage, mk_wire_card(1006, "WROUGHT_IN_WAR", 1, 1)]
        add_arrow_trace(bundle, "1|1:0:0:-:-:1006,501;2:5:0:-:-:-|200:39:0:-")

        # A combat clone inherits its existing Replay but must not get the power's bonus again.
        bundle, combat = arrow_fixture([(1, 1007), (1, 500), (1, 1002)])
        bundle["events"][0]["combat"]["payload"]["targetId"] = None
        bundle["events"].insert(1, {"seqIdx": 1, "kind": "combat", "actorPlayerId": 1,
                                    "combat": {"eventType": "resumeAction", "actionId": 0}})
        for i, event in enumerate(bundle["events"]):
            event["seqIdx"] = i
        combat["players"][0]["hand"] = [
            dict(mk_wire_card(1007, "DUAL_WIELD", 1, 1), cardType="skill", targetType="self", rarity="event"),
            dict(blade, baseReplayCount=2),
        ]
        combat["allies"][0]["powers"] = [arrow_power(25, "SWORD_SAGE_POWER", 1)]
        add_arrow_trace(bundle, "1|1:0:0:-:-:1007,500,1002;2:5:0:-:-:-|200:20:0:-")

    add_sword_sage_vectors()

    def add_forge_listener_vectors() -> None:
        wrought = mk_wire_card(1006, "WROUGHT_IN_WAR", 1, 1)
        hammer_card = dict(mk_wire_card(1001, "HAMMER_TIME", 1, 1, 1), cardType="power",
                           targetType="self", rarity="rare")
        p1_hammer = arrow_power(20, "HAMMER_TIME_POWER", 1)
        p2_hammer = arrow_power(21, "HAMMER_TIME_POWER", 1)

        # Both players have Hammer Time. Exactly one Forge per player, in original forger order.
        bundle, combat = arrow_fixture([(1, 1001), (1, 1006), (2, 502), (1, 501)])
        bundle["events"][0]["combat"]["payload"]["targetId"] = None
        combat["players"][0]["hand"] = [hammer_card, wrought]
        combat["allies"][1]["powers"] = [p2_hammer]
        add_arrow_trace(bundle, "1|1:1:0:-:-:1006,501;2:3:0:-:-:502|200:39:0:-")

        # The target of King's Courage (not its drink action's player) is the forger.
        bundle, combat = arrow_fixture([(1, 1000), (2, 500), (1, 501)])
        bundle["events"][0]["combat"]["payload"] = {"type": "usePotion", "slotIdx": 0, "targetId": 102}
        combat["players"][0]["potions"] = [{"modelEntry": "KINGS_COURAGE"}]
        combat["allies"][1]["powers"] = [p2_hammer]
        add_arrow_trace(bundle, "1|1:3:0:-:-:501;2:3:0:-:-:500|200:30:0:-")

        # Side start comes after the draw phase. An exhausted sword cannot prevent
        # fresh generation, and a full hand routes the teammate's new sword to discard.
        # The cultist allocates its Ritual power (500) before either player forges.
        bundle, combat = arrow_fixture([(1, 501)])
        bundle["events"][0]["seqIdx"] = 1
        bundle["events"].insert(0, {"seqIdx": 0, "kind": "endRoundAndRunEnemies", "actorPlayerId": 1})
        combat["allies"][0]["powers"] = [p1_hammer, arrow_power(22, "FURNACE_POWER", 7)]
        full_hand = [dict(mk_wire_card(i, "STRIKE_SILENT", 2, 1), keywords=["retain"])
                     for i in range(2001, 2011)]
        combat["players"][1].update(
            hand=full_hand, exhaust=[dict(mk_wire_card(2020, "SOVEREIGN_BLADE", 2, 2), baseDamage=32,
                                          rarity="token", keywords=["retain"])])
        ids = ",".join(str(c["instanceId"]) for c in full_hand)
        add_arrow_trace(bundle, f"1|1:1:0:-:-:501;2:3:0:-:{ids}:502|200:63:0:-")

        bundle, combat = arrow_fixture([(1, 1006)])
        combat["players"][0]["hand"] = [wrought]
        combat["allies"][0]["powers"] = [p1_hammer]
        combat["allies"][1]["currentHp"] = 0
        add_arrow_trace(bundle, "1|1:4:0:-:500:1006;2:5:0:-:-:-|200:73:0:-")

        bundle, combat = arrow_fixture([(1, 1006)], hp=7)
        combat["players"][0]["hand"] = [wrought]
        combat["allies"][0]["powers"] = [p1_hammer]
        add_arrow_trace(bundle, "0|1:4:0:-:-:-;2:5:0:-:-:-|200:0:0:-")

    add_forge_listener_vectors()

    def add_bookmark_vectors() -> None:
        bookmark = {"modelEntry": "BOOKMARK", "rarity": "rare"}
        retained_strike = dict(strike, keywords=["retain"])
        p2_strike = dict(strike, instanceId=2001, ownerId=2)

        def fixture(*plays: tuple[int, int], use_rng: bool = True) -> tuple[dict, dict]:
            bundle, combat = arrow_fixture([])
            bundle["events"].append({"seqIdx": 0, "kind": "endRoundAndRunEnemies", "actorPlayerId": 1})
            for i, (pid, cid) in enumerate(plays, start=1):
                bundle["events"].append({"seqIdx": i, "actorPlayerId": pid, "kind": "combat", "combat": {
                    "eventType": "gameAction", "playerId": pid,
                    "payload": {"type": "playCard", "cardId": cid, "targetId": 200},
                }})
            combat["players"][0].update(hand=[retained_strike], relics=[bookmark])
            if use_rng:
                combat["combatCardSelectionRng"] = {"seed": "43", "counter": 0}
            return bundle, combat

        # Even a singleton costs one roll; the teammate's flushed Strike is redrawn.
        bundle, combat = fixture((1, 1002))
        combat["players"][1]["hand"] = [p2_strike]
        add_arrow_trace(bundle, "1|1:3:0:-:-:1002;2:3:0:-:2001:-|200:74:0:-|selection:1")
        del combat["combatCardSelectionRng"]
        add_arrow_trace(bundle, "ERR:step 0: missing combat card selection RNG")

        bundle, combat = fixture(use_rng=False)
        combat["players"][0]["relics"] = [dict(bookmark, isMelted=True)]
        combat["players"][1]["hand"] = [p2_strike]
        add_arrow_trace(bundle, "1|1:3:0:-:1002:-;2:3:0:-:2001:-|200:80:0:-")

        # The local zero still applies during selection. The ordinary Strike is
        # flushed before selection and joins the three retained cards on draw.
        for use_rng in (True, False):
            bundle, combat = fixture(use_rng=use_rng)
            combat["players"][0]["hand"] = [
                dict(retained_strike, energyCostModifiers=[{"amount": 0, "type": "absolute", "endOfTurn": True}]),
                dict(strike, instanceId=1003),
                dict(retained_strike, instanceId=1004, costsX=True),
                dict(mk_wire_card(1005, "STRIKE_FOOL", 1, -1), rarity="basic", baseDamage=6,
                     tags=["strike"], keywords=["retain"]),
            ]
            suffix = "|selection:0" if use_rng else ""
            add_arrow_trace(bundle, f"1|1:3:0:-:1002,1004,1005,1003:-;2:3:0:-:-:-|200:80:0:-{suffix}")

        # Well-Laid Plans keeps a Strike without Retain in hand for Bookmark.
        bundle, combat = fixture((1, 1002))
        combat["players"][0]["hand"] = [strike]
        combat["allies"][0]["powers"] = [arrow_power(25, "WELL_LAID_PLANS_POWER", 1, stackType="single")]
        add_arrow_trace(bundle, "1|1:3:0:-:-:1002;2:3:0:-:-:-|200:74:0:-|selection:1")

        # Seed 43 selects P1's second Strike, then P2's singleton on the shared stream.
        bundle, combat = fixture((1, 1003), (2, 2001))
        p1, p2 = combat["players"]
        p1["hand"] = [retained_strike, dict(retained_strike, instanceId=1003)]
        p2.update(hand=[dict(p2_strike, keywords=["retain"])], relics=[bookmark])
        add_arrow_trace(bundle, "1|1:3:0:-:1002:1003;2:3:0:-:-:2001|200:68:0:-|selection:2")

    add_bookmark_vectors()

    def add_slumbering_essence_vectors() -> None:
        enchanted_strike = dict(strike, enchantment={"modelEntry": "SLUMBERING_ESSENCE"})

        def fixture(play: int | None = None, *, end_rounds: int = 1) -> tuple[dict, dict]:
            bundle, combat = arrow_fixture([] if play is None else [(1, play)])
            if play is not None:
                bundle["events"][0]["seqIdx"] = end_rounds
            bundle["events"][:0] = [
                {"seqIdx": i, "kind": "endRoundAndRunEnemies", "actorPlayerId": 1}
                for i in range(end_rounds)
            ]
            combat["players"][0]["hand"] = [enchanted_strike]
            return bundle, combat

        # The discount survives flushing the Strike and drawing it again.
        free_strike = "1|1:3:0:-:-:1002;2:3:0:-:-:-|200:74:0:-"
        bundle, _ = fixture(1002)
        add_arrow_trace(bundle, free_strike)

        # Even a disabled enchantment makes the retained Strike free before Bookmark,
        # leaving no candidate and therefore no need for selection RNG.
        bundle, combat = fixture(1002)
        combat["players"][0].update(
            hand=[dict(enchanted_strike, keywords=["retain"],
                       enchantment=dict(enchanted_strike["enchantment"], disabled=True))],
            relics=[{"modelEntry": "BOOKMARK", "rarity": "rare"}],
        )
        add_arrow_trace(bundle, free_strike)

        # The Ethereal Strike exhausts first; its enchanted replacement in draw pays full cost.
        bundle, combat = fixture(1003)
        combat["players"][0].update(
            hand=[dict(enchanted_strike, keywords=["ethereal"])],
            draw=[dict(enchanted_strike, instanceId=1003)],
        )
        add_arrow_trace(bundle, "1|1:2:0:-:-:1003;2:3:0:-:-:-|200:74:0:-")

        bundle, combat = fixture()
        combat["players"][0]["hand"] = [dict(enchanted_strike, replayEnchantment={"modelEntry": "GLAM"})]
        add_arrow_trace(bundle, "ERR:card has both enchantment and replayEnchantment")

        # Retaining a three-cost Strike for two rounds leaves one energy to pay.
        bundle, combat = fixture(1002, end_rounds=2)
        combat["players"][0]["hand"] = [dict(enchanted_strike, baseCost=3, keywords=["retain"])]
        add_arrow_trace(bundle, "1|1:2:0:-:-:1002;2:3:0:-:-:-|200:74:0:-")

    add_slumbering_essence_vectors()

    def add_goopy_vectors() -> None:
        def fixture(*plays: tuple[int, int]) -> tuple[dict, dict]:
            bundle, combat = arrow_fixture(list(plays))
            for event in bundle["events"]:
                del event["combat"]["payload"]["targetId"]
            return bundle, combat

        def defend(card_id: int, owner_id: int, deck_id: int | None, **fields) -> dict:
            return dict(mk_wire_card(card_id, "DEFEND_FOOL", owner_id, 1), rarity="basic",
                        cardType="skill", targetType="self", baseBlock=5, gainsBlock=True,
                        tags=["defend"], keywords=["exhaust"], deckVersionId=deck_id, **fields)

        def goopy(amount: int) -> dict:
            return {"modelEntry": "GOOPY", "amount": amount}

        bundle, combat = arrow_fixture([])
        combat["players"][0]["hand"] = [dict(strike, enchantment=goopy(1), keywords=["exhaust"])]
        add_arrow_trace(bundle, "ERR:missing deckVersionId for Goopy card 1002")

        # Both resolutions grow the live card and only its linked deck copy.
        linked_deck = [defend(41, 1, None, enchantment=goopy(2)),
                       defend(42, 1, None, enchantment=goopy(7))]
        bundle, combat = fixture((1, 1001))
        combat["players"][0].update(
            hand=[defend(1001, 1, 41, enchantment=goopy(2), baseReplayCount=1)],
            deck=linked_deck,
        )
        add_arrow_trace(bundle, "1|1:4:13:-:-:-;2:5:0:-:-:-|200:80:0:-|goopy:1001@4/41@4,42@7")

        # A generated copy with an explicit null link grows only in combat.
        bundle, combat = fixture((1, 1001))
        combat["players"][0].update(
            hand=[defend(1001, 1, None, enchantment=goopy(3))],
            deck=linked_deck,
        )
        add_arrow_trace(bundle, "1|1:4:7:-:-:-;2:5:0:-:-:-|200:80:0:-|goopy:1001@4/41@2,42@7")

        # Sticks copies the grown combat amount, but not the persistent link.
        bundle, combat = fixture((1, 1001), (1, 500))
        combat["players"][0].update(
            hand=[defend(1001, 1, 41, enchantment=goopy(2))],
            deck=[linked_deck[0]],
            relics=[{"modelEntry": "BURNING_STICKS", "rarity": "shop"}],
        )
        add_arrow_trace(bundle, "1|1:3:13:-:-:-;2:5:0:-:-:-|200:80:0:-|goopy:1001@3,500@4/41@3")

        # P2's play leaves P1's identical combat card and deck copy unchanged.
        bundle, combat = fixture((2, 2001))
        p1, p2 = combat["players"]
        p1.update(hand=[defend(1001, 1, 41, enchantment=goopy(1))],
                  deck=[defend(41, 1, None, enchantment=goopy(1))])
        p2.update(hand=[defend(2001, 2, 51, enchantment=goopy(1))],
                  deck=[defend(51, 2, None, enchantment=goopy(1))])
        add_arrow_trace(bundle, "1|1:5:0:-:1001:-;2:4:5:-:-:-|200:80:0:-|goopy:1001@1,2001@2/41@1,51@2")

        # Neither a dangling link nor a matching but unenchanted deck card is valid.
        for deck in ([], [defend(41, 1, None)]):
            bundle, combat = fixture((1, 1001))
            combat["players"][0].update(
                hand=[defend(1001, 1, 41, enchantment=goopy(2))], deck=deck,
            )
            add_arrow_trace(bundle, "ERR:invalid deckVersionId for card 1001")

    add_goopy_vectors()

    def add_stateful_enchantment_vectors() -> None:
        def corrupted_fixture(*, hp: int = 80) -> tuple[dict, dict]:
            bundle, combat = arrow_fixture([(1, 1002)], hp=hp)
            combat["players"][0]["hand"] = [dict(strike, enchantment={"modelEntry": "CORRUPTED"})]
            return bundle, combat

        # Corrupted multiplies before Strength; its self-hit bypasses Block.
        bundle, combat = corrupted_fixture()
        combat["allies"][0].update(block=10, powers=[arrow_power(25, "STRENGTH_POWER", 2,
                                                                allowNegative=True)])
        add_attack_trace(bundle, "1|1:78:0;2:70:0|200:69:0:0:0|-")

        # Each resolution deals self-damage, and Buffer only prevents the first.
        bundle, combat = corrupted_fixture()
        combat["allies"][0]["powers"] = [arrow_power(25, "DUPLICATION_POWER", 1),
                                        arrow_power(26, "BUFFER_POWER", 1)]
        add_attack_trace(bundle, "1|1:78:0;2:70:0|200:62:0:0:0|-")

        bundle, combat = corrupted_fixture()
        combat["players"][0]["relics"] = [{"modelEntry": "TUNGSTEN_ROD", "rarity": "rare"}]
        add_attack_trace(bundle, "1|1:79:0;2:70:0|200:71:0:0:0|-")

        # A surviving teammate keeps combat going after the owner dies.
        bundle, combat = corrupted_fixture()
        combat["allies"][0]["currentHp"] = 2
        add_attack_trace(bundle, "1|1:0:0;2:70:0|200:71:0:0:0|-")

        # Killing the last enemy does not skip the self-hit.
        bundle, _ = corrupted_fixture(hp=9)
        add_attack_trace(bundle, "0|1:78:0;2:70:0|200:0:0:0:0|-")

        bundle, combat = corrupted_fixture(hp=9)
        bundle["initialState"]["playerIds"].pop()
        combat["players"].pop()
        combat["allies"].pop()
        combat["allies"][0]["currentHp"] = 2
        add_attack_trace(bundle, "0|1:0:0|200:0:0:0:0|-")

        # The replay sees Momentum from the first resolution; a different card does not.
        bundle, combat = arrow_fixture([(1, 1002), (1, 1003)])
        combat["players"][0]["hand"] = [
            dict(strike, enchantment={"modelEntry": "MOMENTUM", "amount": 3}),
            dict(strike, instanceId=1003),
        ]
        combat["allies"][0]["powers"] = [arrow_power(25, "DUPLICATION_POWER", 1)]
        add_arrow_trace(bundle, "1|1:3:0:-:-:1002,1003;2:5:0:-:-:-|200:59:0:-")

        # Both hits use the same bonus, but a Vigorous replay sees the enchantment disabled.
        twin = dict(mk_wire_card(1002, "TWIN_STRIKE", 1, 1), baseDamage=5, tags=["strike"])
        for card, enchantment, duplicate, hp in (
            (strike, {"modelEntry": "MOMENTUM", "amount": 3, "momentumDamage": 4}, False, 70),
            (twin, {"modelEntry": "MOMENTUM", "amount": 2, "momentumDamage": 5}, False, 60),
            (strike, {"modelEntry": "VIGOROUS", "amount": 3}, True, 65),
            (strike, {"modelEntry": "VIGOROUS", "amount": 3, "disabled": True}, False, 74),
            (twin, {"modelEntry": "VIGOROUS", "amount": 3}, False, 64),
        ):
            bundle, combat = arrow_fixture([(1, 1002)])
            combat["players"][0]["hand"] = [dict(card, enchantment=enchantment)]
            if duplicate:
                combat["allies"][0]["powers"] = [arrow_power(25, "DUPLICATION_POWER", 1)]
            add_arrow_trace(bundle, f"1|1:4:0:-:-:1002;2:5:0:-:-:-|200:{hp}:0:-")

        draw_strikes = [dict(strike, instanceId=iid) for iid in (1010, 1011)]
        duplicate = arrow_power(25, "DUPLICATION_POWER", 1)
        no_draw = arrow_power(25, "NO_DRAW_POWER", 1, powerType="debuff", stackType="single")
        no_energy_gain = arrow_power(25, "NO_ENERGY_GAIN_POWER", 1, powerType="debuff", stackType="single")

        # A replay gets no second draw; No Draw and a disabled enchantment both leave the hand empty.
        for amount, disabled, powers, result in (
            (1, False, [duplicate], "1|1:4:0:-:1010:1002;2:5:0:-:-:-|200:68:0:-"),
            (2, False, [no_draw], "1|1:4:0:-:-:1002;2:5:0:-:-:-|200:74:0:-"),
            (2, True, [], "1|1:4:0:-:-:1002;2:5:0:-:-:-|200:74:0:-"),
        ):
            bundle, combat = arrow_fixture([(1, 1002)])
            combat["players"][0].update(
                hand=[dict(strike, enchantment={"modelEntry": "SWIFT", "amount": amount, "disabled": disabled})],
                draw=draw_strikes,
            )
            combat["allies"][0]["powers"] = powers
            add_arrow_trace(bundle, result)

        # The second draw recycles the sole discarded Strike and triggers Abacus once.
        bundle, combat = arrow_fixture([(1, 1002)])
        combat["players"][0].update(
            hand=[dict(strike, enchantment={"modelEntry": "SWIFT", "amount": 2})],
            draw=draw_strikes[:1], discard=draw_strikes[1:],
            relics=[{"modelEntry": "THE_ABACUS", "rarity": "shop"}],
        )
        add_arrow_trace(bundle, "1|1:4:6:-:1010,1011:1002;2:5:0:-:-:-|200:74:0:-")

        # Sown pays once, obeys No Energy Gain, rewards the owner, and skips a lethal play.
        for owner, iid, hp, powers, result in (
            (1, 1002, 80, [duplicate], "1|1:6:0:-:-:1002;2:5:0:-:-:-|200:68:0:-"),
            (1, 1002, 80, [no_energy_gain], "1|1:4:0:-:-:1002;2:5:0:-:-:-|200:74:0:-"),
            (2, 2001, 80, [], "1|1:5:0:-:-:-;2:6:0:-:-:2001|200:74:0:-"),
            (1, 1002, 6, [], "0|1:4:0:-:-:-;2:5:0:-:-:-|200:0:0:-"),
        ):
            bundle, combat = arrow_fixture([(owner, iid)], hp=hp)
            combat["players"][owner - 1]["hand"] = [
                dict(strike, ownerId=owner, instanceId=iid, enchantment={"modelEntry": "SOWN", "amount": 2}),
            ]
            combat["allies"][owner - 1]["powers"] = powers
            add_arrow_trace(bundle, result)

    add_stateful_enchantment_vectors()

    # A shot attempt with no slot still calls Covering Fire. A zero-X Repeat does not attempt a shot.
    bundle, combat = arrow_fixture([(1, 1001)])
    p1 = combat["players"][0]
    p1["hand"] = [quick]
    combat["allies"][0]["powers"] = [arrow_power(25, "COVERING_FIRE_POWER", 4)]
    add_arrow_trace(bundle, "1|1:5:0:-:-:1001;2:5:4:-:-:-|200:80:0:-")
    p1.update(energy=0, hand=[dict(mk_wire_card(1001, "REPEAT_SHOT", 1, 0, 1),
                                  rarity="rare", costsX=True, baseDamage=20, tags=["shoot"])])
    add_arrow_trace(bundle, "1|1:0:0:-:-:1001;2:5:0:-:-:-|200:80:0:-")

    # Rapid+ hits four times while only the old attachment can count hits.
    rapid = dict(mk_wire_card(1001, "RAPID_SHOT", 1, 1, 1), rarity="uncommon", baseDamage=3, tags=["shoot"])
    bundle, combat = arrow_fixture([(1, 1001)], block=20)
    combat["players"][0].update(
        hand=[rapid],
        arrows=arrow_slots("away", "retrieved"), relics=[twine],
    )
    combat["enemies"][0]["powers"] = [impaled(25, 101, 3, 0)]
    add_arrow_trace(bundle, "1|1:4:4:ra:-:1001;2:5:0:-:-:-|200:80:8:101@3@1")

    def add_play_counter_vectors() -> None:
        def target_self(bundle: dict, *card_ids: int) -> None:
            for event in bundle["events"]:
                payload = event["combat"]["payload"]
                if payload["cardId"] in card_ids:
                    del payload["targetId"]

        def insert_round(bundle: dict, index: int) -> None:
            events = bundle["events"]
            for event in events[index:]:
                event["seqIdx"] += 1
            events.insert(index, {"seqIdx": index, "actorPlayerId": 1, "kind": "endRoundAndRunEnemies"})

        panache = dict(mk_wire_card(1001, "PANACHE", 1, 0),
                       cardType="power", targetType="self", rarity="uncommon")
        nock = dict(mk_wire_card(1003, "NOCK", 1, 0), cardType="skill", targetType="self")
        defend = dict(mk_wire_card(1003, "DEFEND_FOOL", 1, 1), cardType="skill",
                      targetType="self", rarity="basic", gainsBlock=True)

        # Panache+ counts for the base copy but doesn't tick itself; P2's play
        # counts for neither. The two payouts ignore Strength and Vulnerable,
        # absorb Block normally, and don't advance the second enemy's Impaled.
        bundle, combat = arrow_fixture(
            [(1, 1001), (1, 1002), (1, 1003), (2, 2001), *((1, cid) for cid in range(1004, 1008))],
            block=4,
        )
        target_self(bundle, *range(1001, 1008), 2001)
        p1, p2 = combat["players"]
        p1.update(hand=[panache, dict(panache, instanceId=1002, upgradeLevel=1),
                        *(dict(nock, instanceId=cid) for cid in range(1003, 1008))],
                  arrows=arrow_slots("away"))
        p2["hand"] = [dict(nock, instanceId=2001, ownerId=2)]
        combat["allies"][0]["powers"] = [arrow_power(25, "STRENGTH_POWER", 8, allowNegative=True)]
        enemy = combat["enemies"][0]
        combat["enemies"].append(dict(enemy, id=201, block=0, powers=[impaled(26, 101, 3, 0)]))
        enemy["powers"] = [arrow_power(27, "VULNERABLE_POWER", 2, powerType="debuff")]
        events = bundle["events"]
        for steps, result in (
            (6, "1|1:5:0:a:1006,1007:1003,1004,1005;2:5:0:-:-:2001|200:80:4:-;201:80:0:101@3@0"),
            (7, "1|1:5:0:a:1007:1003,1004,1005,1006;2:5:0:-:-:2001|200:74:0:-;201:70:0:101@3@0"),
            (8, "1|1:5:0:a:-:1003,1004,1005,1006,1007;2:5:0:-:-:2001|200:60:0:-;201:56:0:101@3@0"),
        ):
            bundle["events"] = events[:steps]
            add_arrow_trace(bundle, result)

        # Ending the owner's side resets the armed copy from one to five,
        # but must not arm either restored copy with missing/null state.
        bundle, combat = arrow_fixture([(1, cid) for cid in range(1003, 1008)])
        target_self(bundle, *range(1003, 1008))
        insert_round(bundle, 0)
        combat["players"][0]["draw"] = [dict(nock, instanceId=cid) for cid in range(1003, 1008)]
        combat["allies"][0]["powers"] = [
            arrow_power(25, "PANACHE_POWER", 10, applierId=101, playsUntilTrigger=1),
            arrow_power(26, "PANACHE_POWER", 14, applierId=101),
            arrow_power(27, "PANACHE_POWER", 14, applierId=101, playsUntilTrigger=None),
        ]
        events = bundle["events"]
        bundle["events"] = events[:2]
        add_arrow_trace(bundle, "1|1:3:0:-:1004,1005,1006,1007:1003;2:3:0:-:-:-|200:80:0:-")
        bundle["events"] = events
        add_arrow_trace(bundle, "1|1:3:0:-:-:1003,1004,1005,1006,1007;2:3:0:-:-:-|200:70:0:-")

        trio = [{"modelEntry": "SHURIKEN", "rarity": "rare"}, {"modelEntry": "KUNAI", "rarity": "rare"},
                {"modelEntry": "ORNAMENTAL_FAN", "rarity": "uncommon"}]
        nunchaku = {"modelEntry": "NUNCHAKU", "rarity": "uncommon"}
        # Four hits from Rapid+ and zero from Quick are exactly two plays.
        # Neither P2's Strike nor P1's Defend pays out. After the third own
        # Attack, test Strength on a Strike and Dexterity on a Frail Defend;
        # Fan's four unpowered Block bypasses Frail and Dexterity altogether.
        bundle, combat = arrow_fixture([(1, 1001), (1, 1002), (2, 2001), (1, 1003),
                                        (1, 1004), (1, 1005), (1, 1006)])
        target_self(bundle, 1003, 1006)
        for index in (2, 4, 5):
            bundle["events"][index]["combat"]["payload"]["targetId"] = 201
        combat["enemies"].append(dict(combat["enemies"][0], id=201, powers=[]))
        p1, p2 = combat["players"]
        p1.update(hand=[rapid, dict(quick, instanceId=1002), defend, dict(strike, instanceId=1004),
                        dict(strike, instanceId=1005), dict(defend, instanceId=1006)],
                  arrows=arrow_slots("retrieved"), relics=[*trio, dict(nunchaku, counter=7)])
        p2["hand"] = [dict(strike, instanceId=2001, ownerId=2)]
        combat["allies"][0]["powers"] = [arrow_power(25, "FRAIL_POWER", 1, powerType="debuff")]
        events = bundle["events"]
        bundle["events"] = events[:4]
        add_arrow_trace(bundle, "1|1:3:3:a:1004,1005,1006:1001,1002,1003;2:4:0:-:-:2001|200:68:0:101@3@0;201:74:0:-")
        bundle["events"] = events
        add_arrow_trace(bundle, "1|1:1:11:a:-:1001,1002,1003,1004,1005,1006;2:4:0:-:-:2001|200:68:0:101@3@0;201:61:0:-")

        # At the next player-side start the trio clears its preseeded counts;
        # Nunchaku keeps nine and pays on the first Strike.
        bundle, combat = arrow_fixture([(1, 1001), (1, 1002), (1, 1003)])
        target_self(bundle, 1003)
        insert_round(bundle, 0)
        combat["players"][0].update(
            draw=[dict(strike, instanceId=1001), strike, defend],
            relics=[*(dict(relic, counter=2) for relic in trio), dict(nunchaku, counter=9)],
        )
        add_arrow_trace(bundle, "1|1:1:5:-:-:1001,1002,1003;2:3:0:-:-:-|200:68:0:-")

        # The tenth Attack gains nothing through No Energy Gain, but still
        # counts. Ice Cream would retain any leak through the round; after
        # the debuff expires drawing and replaying Quick cannot pay again.
        bundle, combat = arrow_fixture([(1, 1001), (1, 1001)])
        insert_round(bundle, 1)
        combat["players"][0].update(energy=0, hand=[quick],
                                    relics=[dict(nunchaku, counter=9), {"modelEntry": "ICE_CREAM", "rarity": "rare"}])
        combat["allies"][0]["powers"] = [
            arrow_power(25, "NO_ENERGY_GAIN_POWER", 1, powerType="debuff", stackType="single"),
        ]
        add_arrow_trace(bundle, "1|1:3:0:-:-:1001;2:3:0:-:-:-|200:80:0:-")

        kusarigama = {"modelEntry": "KUSARIGAMA", "rarity": "uncommon"}
        letter_opener = {"modelEntry": "LETTER_OPENER", "rarity": "uncommon"}
        armed = [dict(relic, counter=2) for relic in (kusarigama, letter_opener)]

        # Quick Shot completes without shooting. Its third Attack still spends
        # six enemy Block, without counting as a hit for the old arrow.
        bundle, combat = arrow_fixture([(1, 1001)], block=9)
        combat["players"][0].update(hand=[quick], relics=[armed[0]], arrows=arrow_slots("away"))
        combat["enemies"][0]["powers"] = [impaled(25, 101, 1, 0)]
        add_arrow_trace(bundle, "1|1:5:0:a:-:1001;2:5:0:-:-:-|200:80:3:101@1@0")

        # An omitted count starts at zero. The third and sixth plays use the
        # first two CombatTargets samples (seed 43: NextInt(4) = 2, then 3).
        bundle, combat = arrow_fixture([(1, cid) for cid in range(1001, 1007)])
        enemy = combat["enemies"][0]
        combat["enemies"].extend(dict(enemy, id=cid) for cid in range(201, 204))
        combat["players"][0].update(
            hand=[dict(quick, instanceId=cid) for cid in range(1001, 1007)],
            relics=[kusarigama],
        )
        add_arrow_trace(bundle, "1|1:5:0:-:-:1001,1002,1003,1004,1005,1006;2:5:0:-:-:-|"
                                "200:80:0:-;201:80:0:-;202:74:0:-;203:74:0:-")

        # The teammate's Attack and Skill pay neither relic. The owner's
        # Defend pays only Letter Opener (both targets); the subsequent Quick
        # Shot pays only Kusarigama (seed 43 still selects the second target).
        # Strength and Vulnerable don't scale the direct damage.
        bundle, combat = arrow_fixture([(2, 2001), (2, 2002), (1, 1003), (1, 1001)], block=3)
        target_self(bundle, 1003, 2002)
        p1, p2 = combat["players"]
        p1.update(hand=[defend, quick], relics=armed, arrows=arrow_slots("away"))
        p2["hand"] = [dict(quick, instanceId=2001, ownerId=2), dict(defend, instanceId=2002, ownerId=2)]
        combat["allies"][0]["powers"] = [arrow_power(25, "STRENGTH_POWER", 9, allowNegative=True)]
        enemy = combat["enemies"][0]
        enemy["powers"] = [arrow_power(26, "VULNERABLE_POWER", 2, powerType="debuff")]
        combat["enemies"].append(dict(enemy, id=201, block=7, powers=[impaled(27, 101, 3, 0)]))
        events = bundle["events"]
        for steps, result in (
            (2, "1|1:5:0:a:1003,1001:-;2:4:5:-:-:2001,2002|200:80:3:-;201:80:7:101@3@0"),
            (3, "1|1:4:5:a:1001:1003;2:4:5:-:-:2001,2002|200:78:0:-;201:80:2:101@3@0"),
            (4, "1|1:4:5:a:-:1003,1001;2:4:5:-:-:2001,2002|200:78:0:-;201:76:0:101@3@0"),
        ):
            bundle["events"] = events[:steps]
            add_arrow_trace(bundle, result)

        # Havoc really plays the nested Attack before completing its own
        # Skill: Strike deals six, Kusarigama six, then Letter Opener five.
        bundle, combat = arrow_fixture([(1, 1001)])
        target_self(bundle, 1001)
        havoc = dict(mk_wire_card(1001, "HAVOC", 1, 1), cardType="skill", targetType="self")
        combat["players"][0].update(hand=[havoc], draw=[strike], relics=armed)
        add_arrow_trace(bundle, "1|1:4:0:-:-:1001;2:5:0:-:-:-|200:63:0:-")

        # The last primary's death kills remaining secondary enemies before
        # AfterCardPlayed; Kusarigama no longer has a candidate to sample.
        bundle, combat = arrow_fixture([(1, 1002)], hp=6)
        combat["players"][0].update(hand=[strike], relics=[armed[0]])
        combat["enemies"].append(dict(combat["enemies"][0], id=201, currentHp=80, maxHp=80,
                                      powers=[arrow_power(25, "MINION_POWER", 1, stackType="single")]))
        add_arrow_trace(bundle, "0|1:4:0:-:-:-;2:5:0:-:-:-|200:0:0:-;201:0:0:-")

        # Across the round transition Kusarigama clears on the owner's side
        # end, and Letter Opener clears at the next opening. Neither procs
        # when only one Attack and one Skill are played on that new turn.
        bundle, combat = arrow_fixture([(1, 1001), (1, 1003)])
        target_self(bundle, 1003)
        insert_round(bundle, 0)
        combat["players"][0].update(draw=[quick, defend], relics=armed)
        add_arrow_trace(bundle, "1|1:2:5:-:-:1001,1003;2:3:0:-:-:-|200:80:0:-")

        # The teammate's Power does not use Permafrost. The owner's first
        # Power gains seven even with Dexterity, and a new turn does not rearm it.
        bundle, combat = arrow_fixture([(2, 2001), (1, 1001), (1, 1002)])
        target_self(bundle, 2001, 1001, 1002)
        insert_round(bundle, 2)
        p1, p2 = combat["players"]
        p1.update(hand=[panache], draw=[dict(panache, instanceId=1002)],
                  relics=[{"modelEntry": "PERMAFROST", "rarity": "uncommon"}])
        p2["hand"] = [dict(panache, instanceId=2001, ownerId=2)]
        combat["allies"][0]["powers"] = [arrow_power(25, "DEXTERITY_POWER", 3, allowNegative=True)]
        events = bundle["events"]
        for steps, result in (
            (1, "1|1:5:0:-:1001:-;2:5:0:-:-:-|200:80:0:-"),
            (2, "1|1:5:7:-:-:-;2:5:0:-:-:-|200:80:0:-"),
            (4, "1|1:3:0:-:-:-;2:3:0:-:-:-|200:80:0:-"),
        ):
            bundle["events"] = events[:steps]
            add_arrow_trace(bundle, result)

        fork = {"modelEntry": "TUNING_FORK", "rarity": "uncommon", "counter": 8}
        # Only the owner's Defends count: the first brings the counter to nine
        # and the recycled Defend pays out on the next turn.
        bundle, combat = arrow_fixture([(2, 2001), (1, 1003), (1, 1003)])
        target_self(bundle, 2001, 1003)
        insert_round(bundle, 2)
        p1, p2 = combat["players"]
        p1.update(hand=[defend], relics=[fork])
        p2["hand"] = [dict(defend, instanceId=2001, ownerId=2)]
        add_arrow_trace(bundle, "1|1:2:12:-:-:1003;2:3:0:-:2001:-|200:80:0:-")

        # Havoc completes two Skills, including the auto-played Defend.
        bundle, combat = arrow_fixture([(1, 1001)])
        target_self(bundle, 1001)
        combat["players"][0].update(hand=[havoc], draw=[defend], relics=[fork])
        add_arrow_trace(bundle, "1|1:4:12:-:-:1001;2:5:0:-:-:-|200:80:0:-")

        def ripple_fixture(plays: list[tuple[int, int]], *, history: bool = True) -> tuple[dict, dict]:
            bundle, combat = arrow_fixture(plays)
            if history:
                combat["historyStartsAtCombatStart"] = True
            combat["enemies"][0].update(modelEntry="COOP_GUARDIAN", monsterMoveId="SLAM")
            combat["allies"][0].update(
                block=4, powers=[arrow_power(25, "BARRICADE_POWER", 1, stackType="single")],
            )
            combat["players"][0]["relics"] = [{"modelEntry": "RIPPLE_BASIN", "rarity": "uncommon"}]
            return bundle, combat

        # The teammate's Shot does not count for the owner. Seven-point Slam
        # leaves one of the eight Block, proving the relic ran before the enemy.
        bundle, combat = ripple_fixture([(2, 2001)])
        combat["players"][1]["hand"] = [dict(quick, instanceId=2001, ownerId=2)]
        insert_round(bundle, 1)
        add_arrow_trace(bundle, "1|1:3:1:-:-:-;2:3:0:-:2001:-|200:80:0:-")
        del combat["historyStartsAtCombatStart"]
        add_arrow_trace(bundle, "ERR:step 1: missing combat history for turn-end Ripple Basin")

        # A completed no-arrow Attack proves the condition is false even in a
        # partial replay. Missing hits do not make the owner eligible for Block.
        bundle, combat = ripple_fixture([(1, 1001)], history=False)
        combat["players"][0]["hand"] = [quick]
        insert_round(bundle, 1)
        add_arrow_trace(bundle, "1|1:3:0:-:1001:-;2:3:0:-:-:-|200:80:0:-")

        # A nested, auto-played no-arrow Attack counts too, even when exhausted.
        bundle, combat = ripple_fixture([(1, 1003)])
        target_self(bundle, 1003)
        combat["players"][0].update(hand=[dict(havoc, instanceId=1003)], draw=[quick])
        insert_round(bundle, 1)
        add_arrow_trace(bundle, "1|1:3:0:-:1003:-;2:3:0:-:-:-|200:80:0:-")

        # Once the owner gets a new turn, that same finished Attack is stale.
        # The enemy uses Fortify, so the new four Block all survive.
        bundle, combat = ripple_fixture([(1, 1001)])
        combat["players"][0]["hand"] = [quick]
        insert_round(bundle, 1)
        insert_round(bundle, 2)
        add_arrow_trace(bundle, "1|1:3:4:-:1001:-;2:3:0:-:-:-|200:80:8:-")

    add_play_counter_vectors()

    # All four Rapid+ hits get Vigor, but the subsequent Strike does not.
    # Without a slot, there is no attack to claim Vigor, so Strike gets it.
    for has_slot, result in (
        (True, "1|1:3:0:a:-:1001,1002;2:5:0:-:-:-|200:48:0:101@3@0;201:74:0:-"),
        (False, "1|1:3:0:-:-:1001,1002;2:5:0:-:-:-|200:80:0:-;201:69:0:-"),
    ):
        bundle, combat = arrow_fixture([(1, 1001), (1, 1002)])
        bundle["events"][1]["combat"]["payload"]["targetId"] = 201
        combat["enemies"].append(dict(combat["enemies"][0], id=201, powers=[]))
        combat["players"][0].update(hand=[rapid, strike], arrows=arrow_slots("retrieved") if has_slot else [])
        combat["allies"][0]["powers"] = [arrow_power(25, "VIGOR_POWER", 5)]
        add_arrow_trace(bundle, result)

    # The hit is priced before Thorns kills the shooter. The committed
    # hit and attachment complete, and the dead shooter loses Vigor.
    bundle, combat = arrow_fixture([(1, 1001)])
    combat["players"][0].update(hand=[quick], arrows=arrow_slots("retrieved"))
    combat["allies"][0].update(currentHp=1, powers=[arrow_power(25, "VIGOR_POWER", 5)])
    combat["enemies"][0]["powers"] = [arrow_power(26, "THORNS_POWER", 2)]
    add_arrow_trace(bundle, "1|1:0:0:a:-:-;2:5:0:-:-:-|200:65:0:101@3@0")

    # The player's Gigantification triples Osty's Poke and spends one stack.
    # The player's Vigor ignores Poke, so the first Strike gets both modifiers
    # and the second gets neither. Separate targets expose each hit's damage.
    bundle, combat = arrow_fixture([(1, 1001), (1, 1002), (1, 1003)])
    bundle["events"][0]["combat"]["payload"]["targetId"] = 201
    bundle["events"][2]["combat"]["payload"]["targetId"] = 202
    enemy = combat["enemies"][0]
    combat["enemies"].extend([dict(enemy, id=201, powers=[]), dict(enemy, id=202, powers=[])])
    necrobinder_strike = dict(strike, modelEntry="STRIKE_NECROBINDER")
    combat["players"][0].update(
        characterEntry="NECROBINDER",
        hand=[dict(mk_wire_card(1001, "POKE", 1, 0), tags=["ostyAttack"]),
              necrobinder_strike, dict(necrobinder_strike, instanceId=1003)],
    )
    combat["allies"][0].update(modelEntry="NECROBINDER", powers=[
        arrow_power(25, "GIGANTIFICATION_POWER", 2), arrow_power(26, "VIGOR_POWER", 4),
    ])
    combat["allies"].append({
        "id": 190, "modelEntry": "OSTY", "modelCategory": "MONSTER", "side": "player",
        "petOwnerId": 1, "currentHp": 3, "maxHp": 7,
        "powers": [arrow_power(27, "DIE_FOR_YOU_POWER", 1, stackType="single")],
    })
    add_arrow_trace(bundle, "1|1:3:0:-:-:1001,1002,1003;2:5:0:-:-:-|200:50:0:-;201:62:0:-;202:74:0:-")

    # Each player creates a separate attachment; only P1's subsequent Strike counts for P1.
    bundle, combat = arrow_fixture([(1, 1001), (2, 2001), (1, 1002)], block=25)
    p1, p2 = combat["players"]
    p1.update(hand=[quick, strike], arrows=arrow_slots("retrieved"))
    p2.update(hand=[dict(quick, instanceId=2001, ownerId=2)], arrows=arrow_slots("retrieved"))
    add_arrow_trace(bundle, "1|1:4:0:a:-:1001,1002;2:5:0:a:-:2001|200:79:0:101@2@0,102@3@0")

    # Death retrieves both old arrows, then the lethal shot itself. A living enemy keeps Twine enabled.
    bundle, combat = arrow_fixture([(1, 1001)], hp=5)
    p1, p2 = combat["players"]
    p1.update(hand=[quick], arrows=arrow_slots("away", "retrieved"), relics=[twine])
    p2.update(arrows=arrow_slots("away"), relics=[twine])
    enemy = combat["enemies"][0]
    enemy["powers"] = [impaled(25, 101, 3, 0), impaled(26, 102, 3, 0)]
    combat["enemies"].append(dict(enemy, id=201, currentHp=80, maxHp=80, powers=[]))
    add_arrow_trace(bundle, "1|1:5:8:rr:-:1001;2:5:4:r:-:-|200:0:0:-;201:80:0:-")

    # Heavy doubles Aim before Quietus multiplies damage; destroying an arrow does not trigger Twine.
    bundle, combat = arrow_fixture([(1, 1001)], hp=100)
    combat["players"][0].update(
        hand=[dict(mk_wire_card(1001, "HEAVY_SHOT", 1, 2), baseDamage=20, tags=["shoot"])],
        arrows=arrow_slots("retrieved"), relics=[twine],
    )
    combat["allies"][0]["powers"] = [arrow_power(25, "QUIETUS_POWER", 2), arrow_power(26, "AIM_POWER", 3)]
    add_arrow_trace(bundle, "1|1:3:0:D:-:1001;2:5:0:-:-:-|200:48:0:-")

    # A fully blocked hit can retrieve the arrow. Only the played Epic instance grants energy,
    # not another copy or an Epic sitting in hand while Strike triggers the same retrieval.
    epic = dict(mk_wire_card(1001, "EPIC_RETRIEVAL", 1, 2), rarity="uncommon", baseDamage=15)
    epic_plus = dict(epic, instanceId=1003, upgradeLevel=1, baseDamage=20)
    for cid, result in (
        (1001, "1|1:6:4:r:1002,1003:1001;2:5:0:-:-:-|200:80:5:-"),
        (1002, "1|1:4:4:r:1001,1003:1002;2:5:0:-:-:-|200:80:14:-"),
    ):
        bundle, combat = arrow_fixture([(1, cid)], block=20)
        combat["players"][0].update(hand=[epic, strike, epic_plus], arrows=arrow_slots("away"), relics=[twine])
        combat["enemies"][0]["powers"] = [impaled(25, 101, 1, 0)]
        add_arrow_trace(bundle, result)

    # The wire state must identify unique away slots; neither Amount nor a slot guess restores it.
    bundle, combat = arrow_fixture([])
    combat["players"][0]["arrows"] = arrow_slots("away", "retrieved")
    attachment = impaled(25, 101, 3, 0)
    combat["enemies"][0]["powers"] = [attachment]
    attachment.pop("impaled")
    add_arrow_trace(bundle, "ERR:invalid Impaled state for power 25")
    for slots in ([0, 0], [1]):
        attachment["impaled"] = {"slots": slots, "hitCounter": 3}
        add_arrow_trace(bundle, "ERR:invalid Impaled state for power 25")

    # Both old arrows return during the attack. Yah pays only for the first;
    # Whistling Arrows returns on shot, before either arrow is dislodged.
    bundle, combat = arrow_fixture([(1, 1001)], block=20)
    rapid = dict(mk_wire_card(1001, "RAPID_SHOT", 1, 1, 1), rarity="uncommon", baseDamage=3, tags=["shoot"])
    whistling = dict(mk_wire_card(1005, "WHISTLING_ARROWS", 1, 0),
                     cardType="skill", targetType="self", gainsBlock=True)
    combat["players"][0].update(hand=[rapid], discard=[whistling],
                                arrows=arrow_slots("away", "away", "retrieved"), relics=[twine])
    combat["allies"][0]["powers"] = [arrow_power(26, "YAH_POWER", 2)]
    combat["enemies"][0]["powers"] = [impaled(25, 101, 1, 0, 1)]
    add_arrow_trace(bundle, "1|1:6:8:rra:1005:1001;2:5:0:-:-:-|200:80:8:101@3@2")
    combat["allies"][0]["powers"][0]["yahTriggered"] = True
    add_arrow_trace(bundle, "1|1:4:8:rra:1005:1001;2:5:0:-:-:-|200:80:8:101@3@2")

    # Escape drains both Impaled queues before removing the last primary. A
    # destroyed slot at the head of each queue cannot pay Twine or consume Yah.
    # Epic is listening from discard but cannot pay without a card source.
    escape_round = {"seqIdx": 0, "actorPlayerId": 1, "kind": "endRoundAndRunEnemies"}
    bundle, combat = arrow_fixture([], hp=15)
    bundle["events"].append(escape_round)
    gremlin = combat["enemies"][0]
    gremlin.update(modelEntry="FAT_GREMLIN", monsterMoveId="FLEE_MOVE",
                   powers=[impaled(25, 102, 2, 0, 1), impaled(26, 101, 3, 1, 2, 0)])
    p1, p2 = combat["players"]
    p1.update(hand=[epic], arrows=arrow_slots("away", "away", "away"), relics=[twine])
    p2.update(arrows=arrow_slots("away", "away"), relics=[twine])
    p1["arrows"][1]["destroyAfterImpaled"] = True
    p2["arrows"][0]["destroyAfterImpaled"] = True
    for i, ally in enumerate(combat["allies"], 27):
        ally["powers"] = [arrow_power(i, "YAH_POWER", 2)]
    add_arrow_trace(bundle, "0|1:7:8:rDr:-:1001;2:7:4:Dr:-:-||escaped:200:15")

    # Only a secondary enemy remains. The win check after Flee must stop
    # the secondary's Fortify before it can add Block or Strength.
    combat["enemies"].append(dict(gremlin, id=201, modelEntry="COOP_GUARDIAN",
                                  currentHp=40, maxHp=40, monsterMoveId="FORTIFY",
                                  powers=[arrow_power(29, "MINION_POWER", 1, stackType="single")]))
    add_arrow_trace(bundle, "0|1:7:8:rDr:-:1001;2:7:4:Dr:-:-|201:40:0:-|escaped:200:15")
    combat["enemies"].pop()

    # A remaining primary still moves. Its Slam consumes the escape Block
    # before side-end Doom, which cannot kill an archived creature. If the
    # Gremlin only wakes up, Doom does kill it, and the arrows return after Slam.
    combat["enemies"].append(dict(gremlin, id=201, modelEntry="COOP_GUARDIAN",
                                  currentHp=40, maxHp=40, monsterMoveId="SLAM", powers=[]))
    gremlin["powers"].append(arrow_power(29, "DOOM_POWER", 15, powerType="debuff"))
    for i, ally in enumerate(combat["allies"], 30):
        ally["powers"].append(arrow_power(i, "BARRICADE_POWER", 1, stackType="single"))
    p1["relics"].append({"modelEntry": "ICE_CREAM", "rarity": "rare"})
    add_arrow_trace(bundle, "1|1:10:1:rDr:1001:-;2:3:0:Dr:-:-|201:40:0:-|escaped:200:15")
    gremlin["monsterMoveId"] = "SPAWNED_MOVE"
    add_arrow_trace(bundle, "1|1:10:8:rDr:1001:-;2:3:4:Dr:-:-|200:0:0:-;201:40:0:-")

    # Waking up itself leaves the attachment alone. On the following round,
    # escape returns even the dead shooter's arrow, unlike death cleanup.
    bundle, combat = arrow_fixture([], hp=15)
    bundle["events"].append(escape_round)
    gremlin = combat["enemies"][0]
    gremlin.update(modelEntry="FAT_GREMLIN", monsterMoveId="SPAWNED_MOVE",
                   powers=[impaled(25, 102, 3, 0)])
    combat["allies"][1]["currentHp"] = 0
    combat["players"][1]["arrows"] = arrow_slots("away")
    add_arrow_trace(bundle, "1|1:3:0:-:-:-;2:5:0:a:-:-|200:15:0:102@3@0")
    bundle["events"].append(dict(escape_round, seqIdx=1))
    add_arrow_trace(bundle, "0|1:3:0:-:-:-;2:5:0:r:-:-||escaped:200:15")

    # Restored escape archives stay separate from active creatures and keep
    # insertion order when the next Gremlin flees. Reject either kind of ID collision.
    archived = dict(gremlin, id=205, currentHp=14, powers=[],
                    monsterMoveId="", monsterStateLog=["SPAWNED_MOVE", "FLEE_MOVE"])
    combat["escapedCreatures"] = [archived]
    add_arrow_trace(bundle, "0|1:3:0:-:-:-;2:5:0:r:-:-||escaped:205:14;200:15")
    combat["escapedCreatures"].append(dict(archived, currentHp=15))
    add_arrow_trace(bundle, "ERR:invalid escaped creature 205")
    combat["escapedCreatures"][1] = dict(archived, id=200)
    add_arrow_trace(bundle, "ERR:invalid escaped creature 200")

    # The old arrow's Twine resolves while a second enemy lives. The new arrow
    # returns after Explosive Arrows kills that enemy, when GainBlock rejects the gain.
    bundle, combat = arrow_fixture([(1, 1001)], hp=5)
    combat["players"][0].update(hand=[quick], arrows=arrow_slots("away", "retrieved"), relics=[twine])
    combat["allies"][0]["powers"] = [arrow_power(26, "EXPLOSIVE_ARROWS_POWER", 3)]
    enemy = combat["enemies"][0]
    enemy["powers"] = [impaled(25, 101, 3, 0)]
    combat["enemies"].append(dict(enemy, id=201, currentHp=3, maxHp=3, powers=[]))
    add_arrow_trace(bundle, "0|1:5:4:rr:-:-;2:5:0:-:-:-|200:0:0:-;201:0:0:-")

    bundle, combat = arrow_fixture([(1, 1001), (1, 1002)])
    combat["players"][0].update(hand=[quick, dict(quick, instanceId=1002)],
                                arrows=arrow_slots("retrieved", "retrieved"))
    add_arrow_trace(bundle, "1|1:5:0:aa:-:1001,1002;2:5:0:-:-:-|200:60:0:101@2@1+0")

    # Nock+ charges the first shot only. Quiver+ appends two ready slots while
    # the first attachment survives; the second shot takes the last new slot.
    bundle, combat = arrow_fixture([(1, 1001), (1, 1002), (1, 1003), (1, 1004)])
    for i in (0, 2):
        del bundle["events"][i]["combat"]["payload"]["targetId"]
    combat["players"][0].update(
        arrows=arrow_slots("retrieved"),
        hand=[
            dict(mk_wire_card(1001, "NOCK", 1, 0, 1), cardType="skill", targetType="self"),
            dict(quick, instanceId=1002),
            dict(mk_wire_card(1003, "QUIVER", 1, 1, 1), cardType="power", targetType="self"),
            dict(quick, instanceId=1004),
        ],
    )
    add_arrow_trace(bundle, "1|1:4:0:ara:-:1001,1002,1004;2:5:0:-:-:-|200:53:0:101@2@0+2")

    rain = dict(mk_wire_card(1001, "RAIN_SHOT", 1, 1), baseDamage=12, tags=["shoot"])

    def add_stat_enchantment_vectors() -> None:
        defend = dict(mk_wire_card(1001, "DEFEND_FOOL", 1, 1), rarity="basic",
                      cardType="skill", targetType="self", baseBlock=5, gainsBlock=True)
        sharp = {"modelEntry": "SHARP", "amount": 3}
        adroit = {"modelEntry": "ADROIT", "amount": 3}
        enchanted_strike = dict(strike, enchantment=adroit)
        stretch = arrow_power(25, "STRETCH_POWER", 5)
        frail = arrow_power(26, "FRAIL_POWER", 1, powerType="debuff")

        # Disabled Sharp still adds damage before Weak and Vulnerable scale the hit.
        bundle, combat = arrow_fixture([(1, 1002)])
        combat["players"][0]["hand"] = [dict(strike, enchantment=dict(sharp, disabled=True))]
        combat["allies"][0]["powers"] = [
            arrow_power(25, "STRENGTH_POWER", 2, allowNegative=True),
            arrow_power(26, "WEAK_POWER", 1, powerType="debuff"),
        ]
        combat["enemies"][0]["powers"] = [arrow_power(27, "VULNERABLE_POWER", 1, powerType="debuff")]
        add_arrow_trace(bundle, "1|1:4:0:-:-:1002;2:5:0:-:-:-|200:68:0:-")

        # Rain's cap-only splash carries the Sharp bonus without adding it again.
        bundle, combat = arrow_fixture([(1, 1001)])
        combat["players"][0].update(hand=[dict(rain, enchantment=sharp)], arrows=arrow_slots("retrieved"))
        combat["enemies"].append(dict(combat["enemies"][0], id=201, powers=[]))
        add_arrow_trace(bundle, "1|1:4:0:a:-:1001;2:5:0:-:-:-|200:65:0:101@3@0;201:65:0:-")

        # Instinct doubles base damage, not Strength.
        bundle, combat = arrow_fixture([(1, 1002)])
        combat["players"][0]["hand"] = [dict(strike, enchantment={"modelEntry": "INSTINCT"})]
        combat["allies"][0]["powers"] = [arrow_power(25, "STRENGTH_POWER", 3, allowNegative=True)]
        add_arrow_trace(bundle, "1|1:4:0:-:-:1002;2:5:0:-:-:-|200:65:0:-")

        # Nimble and Stretch both add Block before Frail.
        bundle, combat = arrow_fixture([(1, 1001)])
        del bundle["events"][0]["combat"]["payload"]["targetId"]
        combat["players"][0]["hand"] = [dict(defend, enchantment={"modelEntry": "NIMBLE", "amount": 2})]
        combat["allies"][0]["powers"] = [dict(stretch, amount=3), frail]
        add_arrow_trace(bundle, "1|1:4:7:-:-:1001;2:5:0:-:-:-|200:80:0:-")

        # Disabled Adroit still qualifies for Stretch, leaving none for the following Defend.
        bundle, combat = arrow_fixture([(1, 1002), (1, 1001)])
        del bundle["events"][1]["combat"]["payload"]["targetId"]
        combat["players"][0]["hand"] = [dict(strike, enchantment=dict(adroit, disabled=True)), defend]
        combat["allies"][0]["powers"] = [
            stretch, frail, arrow_power(27, "DEXTERITY_POWER", 2, allowNegative=True),
        ]
        add_arrow_trace(bundle, "1|1:3:12:-:-:1002,1001;2:5:0:-:-:-|200:74:0:-")

        # Duplication repeats Adroit, but both Block gains in only the first segment get Stretch.
        bundle, combat = arrow_fixture([(1, 1001)])
        del bundle["events"][0]["combat"]["payload"]["targetId"]
        combat["players"][0]["hand"] = [dict(defend, enchantment=dict(adroit, amount=2))]
        combat["allies"][0]["powers"] = [stretch, arrow_power(27, "DUPLICATION_POWER", 1)]
        add_arrow_trace(bundle, "1|1:4:24:-:-:1001;2:5:0:-:-:-|200:80:0:-")

        # A lethal hit ends combat before Adroit grants Block.
        bundle, combat = arrow_fixture([(1, 1002)], hp=6)
        combat["players"][0]["hand"] = [enchanted_strike]
        add_arrow_trace(bundle, "0|1:4:0:-:-:-;2:5:0:-:-:-|200:0:0:-")

        # Havoc's nested Strike gets both Adroit and Stretch before it exhausts.
        bundle, combat = arrow_fixture([(1, 1001)])
        del bundle["events"][0]["combat"]["payload"]["targetId"]
        havoc = dict(mk_wire_card(1001, "HAVOC", 1, 1), cardType="skill", targetType="self")
        combat["players"][0].update(hand=[havoc], draw=[enchanted_strike])
        combat["allies"][0]["powers"] = [stretch]
        add_arrow_trace(bundle, "1|1:4:8:-:-:1001;2:5:0:-:-:-|200:74:0:-")

        # An omitted amount still gives Stretch a powered Block gain to modify.
        bundle, combat = arrow_fixture([(1, 1002)])
        combat["players"][0]["hand"] = [dict(strike, enchantment={"modelEntry": "ADROIT"})]
        combat["allies"][0]["powers"] = [stretch]
        add_arrow_trace(bundle, "1|1:4:5:-:-:1002;2:5:0:-:-:-|200:74:0:-")

    add_stat_enchantment_vectors()

    # Rain still pays for a shot without a slot, and the attempt triggers Covering Fire.
    bundle, combat = arrow_fixture([(1, 1001)])
    combat["players"][0]["hand"] = [rain]
    combat["allies"][0]["powers"] = [arrow_power(25, "COVERING_FIRE_POWER", 4)]
    add_arrow_trace(bundle, "1|1:4:0:-:-:1001;2:5:4:-:-:-|200:80:0:-")

    # Splash reuses the full primary hit, skips further Vulnerable scaling, and respects damage caps.
    bundle, combat = arrow_fixture([(1, 1001)], block=8)
    combat["players"][0].update(hand=[dict(rain, upgradeLevel=1, baseDamage=15)],
                                arrows=arrow_slots("retrieved"))
    combat["allies"][0]["powers"] = [
        arrow_power(25, "STRENGTH_POWER", 3), arrow_power(26, "AIM_POWER", 2),
    ]
    enemy = combat["enemies"][0]
    enemy["powers"] = [arrow_power(27, "VULNERABLE_POWER", 2, powerType="debuff")]
    combat["enemies"].extend([
        dict(enemy, id=201, block=4, powers=[arrow_power(28, "VULNERABLE_POWER", 1, powerType="debuff")]),
        dict(enemy, id=202, block=2, powers=[arrow_power(29, "INTANGIBLE_POWER", 1)]),
    ])
    add_arrow_trace(bundle, "1|1:4:0:a:-:1001;2:5:0:-:-:-|200:58:0:101@3@0;201:54:0:-;202:80:1:-")

    # Rain's grouped attack spends Vigor once: both primary and splash deal
    # 17 before block or caps, and the following Strike is unboosted.
    bundle, combat = arrow_fixture([(1, 1001), (1, 1002)])
    combat["players"][0].update(hand=[rain, strike], arrows=arrow_slots("retrieved"))
    combat["allies"][0]["powers"] = [arrow_power(25, "VIGOR_POWER", 5)]
    enemy = combat["enemies"][0]
    combat["enemies"].extend([
        dict(enemy, id=201, powers=[]),
        dict(enemy, id=202, block=2, powers=[arrow_power(26, "INTANGIBLE_POWER", 1)]),
    ])
    add_arrow_trace(bundle, "1|1:3:0:a:-:1001,1002;2:5:0:-:-:-|200:57:0:101@2@0;201:63:0:-;202:80:1:-")
    combat["players"][0]["arrows"] = []
    add_arrow_trace(bundle, "1|1:3:0:-:-:1001,1002;2:5:0:-:-:-|200:69:0:-;201:80:0:-;202:80:2:-")

    # The main hit is fully blocked. Its receipt still splashes, and the splash is
    # powered: it returns the old arrow from the other enemy before Quietus's new
    # slot is destroyed. The next shot observes both arrow powers already gone.
    bundle, combat = arrow_fixture([(1, 1001), (1, 1002)], block=35)
    combat["players"][0].update(hand=[rain, dict(quick, instanceId=1002)],
                                arrows=arrow_slots("away", "retrieved"), relics=[twine])
    combat["allies"][0]["powers"] = [
        arrow_power(25, "AIM_POWER", 3), arrow_power(26, "QUIETUS_POWER", 2),
    ]
    combat["enemies"].append(dict(combat["enemies"][0], id=201, block=10, powers=[impaled(27, 101, 1, 0)]))
    add_arrow_trace(bundle, "1|1:4:4:aD:-:1001,1002;2:5:0:-:-:-|200:75:0:101@3@0;201:60:0:-")

    # Buffer prevents the unblocked part, so the receipt contains only the 5
    # absorbed by Block; the nominal 12 must not be used as the splash amount.
    bundle, combat = arrow_fixture([(1, 1001)], block=5)
    combat["players"][0].update(hand=[rain], arrows=arrow_slots("retrieved"))
    enemy = combat["enemies"][0]
    enemy["powers"] = [arrow_power(25, "BUFFER_POWER", 1)]
    combat["enemies"].append(dict(enemy, id=201, block=2, powers=[]))
    add_arrow_trace(bundle, "1|1:4:0:a:-:1001;2:5:0:-:-:-|200:80:0:101@3@0;201:77:0:-")

    # Splash includes primary overkill. If it ends combat, only the old arrow's Twine grants block.
    for second_hp, result in (
        (80, "1|1:4:8:rr:-:1001;2:5:0:-:-:-|200:0:0:-;201:70:0:-"),
        (10, "0|1:4:4:rr:-:-;2:5:0:-:-:-|200:0:0:-;201:0:0:-"),
    ):
        bundle, combat = arrow_fixture([(1, 1001)], hp=5)
        combat["players"][0].update(hand=[rain], arrows=arrow_slots("away", "retrieved"), relics=[twine])
        enemy = combat["enemies"][0]
        enemy["powers"] = [impaled(25, 101, 3, 0)]
        combat["enemies"].append(dict(enemy, id=201, currentHp=second_hp, maxHp=second_hp, block=2, powers=[]))
        add_arrow_trace(bundle, result)

    # Omnislice+ spends Vigor on a 24-damage primary. The splash includes
    # both Block and overkill, skips Vigor and Vulnerable scaling, and caps at
    # 1 against Intangible. Quick Shot still gets Aim and Quietus, not Vigor.
    omnislice = dict(mk_wire_card(1001, "OMNISLICE", 1, 0, 1), rarity="uncommon", baseDamage=11)
    bundle, combat = arrow_fixture([(1, 1001), (1, 1002)], hp=5, block=4)
    bundle["events"][1]["combat"]["payload"]["targetId"] = 201
    combat["players"][0].update(hand=[omnislice, dict(quick, instanceId=1002)],
                                arrows=arrow_slots("retrieved"))
    combat["allies"][0]["powers"] = [
        arrow_power(25, "VIGOR_POWER", 5), arrow_power(26, "AIM_POWER", 2),
        arrow_power(27, "QUIETUS_POWER", 2),
    ]
    enemy = combat["enemies"][0]
    enemy["powers"] = [arrow_power(28, "VULNERABLE_POWER", 1, powerType="debuff")]
    combat["enemies"].extend([
        dict(enemy, id=201, currentHp=80, maxHp=80,
             powers=[arrow_power(29, "VULNERABLE_POWER", 1, powerType="debuff")]),
        dict(enemy, id=202, currentHp=80, maxHp=80, block=2,
             powers=[arrow_power(30, "INTANGIBLE_POWER", 1)]),
    ])
    add_arrow_trace(bundle, "1|1:5:0:D:-:1001,1002;2:5:0:-:-:-|200:0:0:-;201:24:0:-;202:80:1:-")

    # Two kills in the initial wave queue two extra waves, not just one.
    # All three deal 18 to the survivor despite Thumbscrew adding no hits,
    # and the follow-up Strike deals 6 without Vigor.
    echoing = dict(mk_wire_card(1001, "ECHOING_SLASH", 1, 1), rarity="uncommon",
                   targetType="allEnemies", baseDamage=10)
    bundle, combat = arrow_fixture([(1, 1001), (1, 1002)], hp=17)
    del bundle["events"][0]["combat"]["payload"]["targetId"]
    bundle["events"][1]["combat"]["payload"]["targetId"] = 202
    combat["players"][0].update(hand=[dict(echoing, upgradeLevel=1, baseDamage=13), strike],
                                relics=[{"modelEntry": "THUMBSCREW", "rarity": "event"}])
    combat["allies"][0]["powers"] = [arrow_power(25, "VIGOR_POWER", 5)]
    enemy = combat["enemies"][0]
    combat["enemies"].extend([
        dict(enemy, id=201, currentHp=16, maxHp=16, block=2, powers=[]),
        dict(enemy, id=202, currentHp=80, maxHp=80, powers=[]),
    ])
    add_arrow_trace(bundle, "1|1:3:0:-:-:1001,1002;2:5:0:-:-:-|200:0:0:-;201:0:0:-;202:20:0:-")

    # The survivor fully blocks its initial Echoing Slash receipt. Its HP
    # loss in the second wave must not trigger Skittish.
    bundle, combat = arrow_fixture([(1, 1001)], hp=10)
    del bundle["events"][0]["combat"]["payload"]["targetId"]
    combat["players"][0]["hand"] = [echoing]
    combat["enemies"].append(dict(combat["enemies"][0], id=201, currentHp=80, maxHp=80, block=10,
                                  powers=[arrow_power(25, "SKITTISH_POWER", 7)]))
    add_arrow_trace(bundle, "1|1:4:0:-:-:1001;2:5:0:-:-:-|200:0:0:-;201:70:0:-")

    # An ordinary multi-hit attack also uses the first receipt for Skittish.
    # When it qualifies, the granted Block comes after both hits.
    twin = dict(mk_wire_card(1001, "TWIN_STRIKE", 1, 1), baseDamage=5, tags=["strike"])
    for block, hp, gained in ((5, 75, 0), (4, 74, 7)):
        bundle, combat = arrow_fixture([(1, 1001)], block=block)
        combat["players"][0]["hand"] = [twin]
        combat["enemies"][0]["powers"] = [arrow_power(25, "SKITTISH_POWER", 7)]
        add_arrow_trace(bundle, f"1|1:4:0:-:-:1001;2:5:0:-:-:-|200:{hp}:{gained}:-")

    # Rain's fully blocked primary does not mask the splash target's receipt.
    # Restored amounts are not multiplayer-scaled; an already-triggered
    # snapshot does not grant Block a second time.
    for flags, gained in (({}, 7), ({"skittishTriggered": True}, 0)):
        bundle, combat = arrow_fixture([(1, 1001)], block=12)
        combat["players"][0].update(hand=[rain], arrows=arrow_slots("retrieved"))
        combat["enemies"].append(dict(combat["enemies"][0], id=201, block=2,
                                      powers=[arrow_power(25, "SKITTISH_POWER", 7, **flags)]))
        add_arrow_trace(bundle, f"1|1:4:0:a:-:1001;2:5:0:-:-:-|200:80:0:101@3@0;201:70:{gained}:-")

    # Both players share the same Skittish trigger: their Strikes deal 6 and 2.
    # After the player's side ends and the Cultist buffs, the recycled Strike
    # deals another 6 and triggers Skittish again.
    bundle, combat = arrow_fixture([(1, 1002), (2, 2001)])
    combat["enemies"][0].update(modelEntry="CULTIST", monsterMoveId="INCANT",
                                powers=[arrow_power(25, "SKITTISH_POWER", 4)])
    p1, p2 = combat["players"]
    p1["hand"] = [strike]
    p2["hand"] = [dict(strike, instanceId=2001, ownerId=2)]
    add_arrow_trace(bundle, "1|1:4:0:-:-:1002;2:4:0:-:-:2001|200:72:0:-")
    bundle["events"].append({"seqIdx": 2, "actorPlayerId": 1, "kind": "endRoundAndRunEnemies"})
    bundle["events"].append(dict(bundle["events"][0], seqIdx=3))
    add_arrow_trace(bundle, "1|1:2:0:-:-:1002;2:3:0:-:2001:-|200:66:4:-")

    skill = {"cardType": "skill", "targetType": "self"}
    def melody_fixture(plays: list[tuple[int, int]], *, hp: int = 80) -> tuple[dict, dict]:
        bundle, combat = arrow_fixture(plays, hp=hp)
        combat["historyStartsAtCombatStart"] = True
        for event in bundle["events"]:
            event["combat"]["payload"].pop("targetId")
        return bundle, combat

    cho_ki = dict(mk_wire_card(1001, "CHO_KI", 1, 1), **skill,
                  rarity="uncommon", tags=["cho", "ki"], baseBlock=8, gainsBlock=True)
    cho_ready = dict(mk_wire_card(1001, "CHO_READY", 1, 1), **skill,
                     rarity="common", tags=["cho"], baseBlock=8, gainsBlock=True)
    melody_defend = dict(mk_wire_card(1002, "DEFEND_FOOL", 1, 1), **skill,
                        rarity="basic", tags=["defend"], baseBlock=5, gainsBlock=True)
    shrug = dict(mk_wire_card(1010, "SHRUG_IT_OFF", 1, 1), **skill,
                 rarity="common", baseBlock=8, gainsBlock=True)
    lute_power = arrow_power(25, "LOST_LUTE_POWER", 1)

    # Cho Ki spends its Stretch normally, but before the ordinary after-play
    # hooks it re-applies the starting amount. The follow-up Defend sees it.
    for upgraded, stretch, total in ((False, 0, 13), (False, 5, 23), (True, 5, 26)):
        bundle, combat = melody_fixture([(1, 1001), (1, 1002)])
        combat["players"][0]["hand"] = [
            dict(cho_ki, upgradeLevel=int(upgraded), baseBlock=11 if upgraded else 8), melody_defend]
        if stretch:
            combat["allies"][0]["powers"] = [arrow_power(26, "STRETCH_POWER", stretch)]
        add_arrow_trace(bundle, f"1|1:3:{total}:-:-:1001,1002;2:5:0:-:-:-|200:80:0:-")

    # Reserve both top cards before Shrug draws: the third card goes to hand,
    # the second is already in Play. The two nested plays pay nothing.
    bundle, combat = melody_fixture([(1, 1001)])
    combat["allies"][0]["powers"] = [lute_power]
    combat["players"][0].update(hand=[cho_ki],
                                draw=[shrug, dict(melody_defend, instanceId=1011), dict(strike, instanceId=1012)])
    add_arrow_trace(bundle, "1|1:4:21:-:1012:1010,1011,1001;2:5:0:-:-:-|200:80:0:-")
    del combat["historyStartsAtCombatStart"]
    add_arrow_trace(bundle, "ERR:step 0: missing combat history for card: CHO_KI")

    # Both listeners run in power order. A nested Defend can claim Stretch
    # only if the outer Cho Ki's Stretch listener has already completed.
    stretch_power = arrow_power(26, "STRETCH_POWER", 5)
    for powers, total in (([lute_power, stretch_power], 18), ([stretch_power, lute_power], 23)):
        bundle, combat = melody_fixture([(1, 1001)])
        combat["allies"][0]["powers"] = powers
        combat["players"][0].update(hand=[cho_ki], draw=[melody_defend])
        add_arrow_trace(bundle, f"1|1:4:{total}:-:-:1002,1001;2:5:0:-:-:-|200:80:0:-")

    # Lost Lute+ is a two-cost Power. A teammate's Cho neither uses nor counts
    # toward the holder's trigger. The holder's second Cho also does not trigger.
    lute_card = dict(mk_wire_card(1004, "LOST_LUTE", 1, 2, 1),
                     cardType="power", targetType="self", rarity="ancient")
    bundle, combat = melody_fixture([(1, 1004), (2, 2001), (1, 1001), (1, 1003)])
    combat["players"][0].update(hand=[lute_card, cho_ready, dict(cho_ready, instanceId=1003)],
                                draw=[strike, dict(strike, instanceId=1012)])
    combat["players"][1]["hand"] = [dict(cho_ready, ownerId=2, instanceId=2001)]
    add_arrow_trace(bundle, "1|1:1:16:-:-:1002,1001,1003;2:4:8:-:-:2001|200:74:0:-")

    # Nested Wah Cho Ki repeats Cho/Ki, but its new Wah autoplays a Strike.
    # Its own Draw still hits the first unreserved instance.
    wah_cho_ki = dict(mk_wire_card(1010, "WAH_CHO_KI", 1, 1), rarity="rare",
                      tags=["wah", "cho", "ki"], baseBlock=9, baseDamage=9, gainsBlock=True)
    bundle, combat = melody_fixture([(1, 1001)])
    combat["allies"][0]["powers"] = [lute_power]
    combat["players"][0].update(hand=[cho_ki], draw=[wah_cho_ki, dict(melody_defend, instanceId=1011),
                                dict(strike, instanceId=1012), dict(strike, instanceId=1013)])
    add_arrow_trace(bundle, "1|1:4:22:-:1012:1013,1010,1011,1001;2:5:0:-:-:-|200:65:0:-")

    # Lost Lute can reserve a reshuffled Void despite NO_DRAW; moving it to
    # Play is not a draw and its unplayable keyword sends it back to Discard.
    void = dict(mk_wire_card(1010, "VOID", 1, -1), cardType="status", targetType="none",
                rarity="status", keywords=["unplayable", "ethereal"])
    bundle, combat = melody_fixture([(1, 1001)])
    combat["allies"][0]["powers"] = [lute_power, {"instanceId": 26, "modelEntry": "NO_DRAW_POWER",
                                   "amount": 1, "powerType": "debuff", "stackType": "single"}]
    combat["players"][0].update(hand=[cho_ready], discard=[void])
    add_arrow_trace(bundle, "1|1:4:8:-:-:1010,1001;2:5:0:-:-:-|200:80:0:-")

    # Havoc uses the same reservation with forceExhaust, even for a card
    # that cannot be played. A playable Strike costs nothing and hits once.
    havoc = dict(mk_wire_card(1001, "HAVOC", 1, 1), **skill, rarity="common")
    for top, hp in ((strike, 74), (void, 80)):
        bundle, combat = melody_fixture([(1, 1001)])
        combat["players"][0].update(hand=[havoc], draw=[top])
        add_arrow_trace(bundle, f"1|1:4:0:-:-:1001;2:5:0:-:-:-|200:{hp}:0:-")

    def add_pen_nib_vectors() -> None:
        def nib(counter: int, **fields) -> dict:
            return {"modelEntry": "PEN_NIB", "rarity": "uncommon", "counter": counter, **fields}

        def fixture(*plays: tuple[int, int, int]) -> tuple[dict, dict]:
            bundle, combat = arrow_fixture([(pid, cid) for pid, cid, _ in plays])
            for event, (_, _, target) in zip(bundle["events"], plays, strict=True):
                event["combat"]["payload"]["targetId"] = target
            enemy = combat["enemies"][0]
            combat["enemies"].extend(dict(enemy, id=target, powers=[])
                                     for target in sorted({target for _, _, target in plays} - {200}))
            return bundle, combat

        # BeforeCardPlayed counts Quick Shot even when TryShootArrow finds
        # no slot. At nine it spends the bonus; at eight it readies Strike.
        for counter, strike_hp in ((8, 68), (9, 74)):
            bundle, combat = fixture((1, 1001, 200), (1, 1002, 201))
            combat["players"][0].update(hand=[quick, strike], relics=[nib(counter)])
            add_arrow_trace(bundle, f"1|1:4:0:-:-:1001,1002;2:5:0:-:-:-|200:80:0:-;201:{strike_hp}:0:-")

        # Twin Strike deals 10 on both hits, not just the first; Strike is
        # a separate play and gets its usual 6.
        bundle, combat = fixture((1, 1001, 200), (1, 1002, 201))
        combat["players"][0].update(hand=[twin, strike], relics=[nib(9)])
        add_arrow_trace(bundle, "1|1:3:0:-:-:1001,1002;2:5:0:-:-:-|200:60:0:-;201:74:0:-")

        # Neither relic counts the other player's plays. A melted relic
        # doesn't double even its owner's tenth attack.
        for melted, owner_hp in ((False, 68), (True, 74)):
            bundle, combat = fixture((2, 2001, 200), (1, 1002, 201), (2, 2002, 202))
            p1, p2 = combat["players"]
            p1.update(hand=[strike], relics=[nib(9, isMelted=melted)])
            p2.update(hand=[dict(strike, instanceId=cid, ownerId=2) for cid in (2001, 2002)],
                      relics=[nib(8)])
            add_arrow_trace(bundle, f"1|1:4:0:-:-:1002;2:3:0:-:-:2001,2002|200:74:0:-;201:{owner_hp}:0:-;202:68:0:-")

        # Poke's dealer is the owner's Osty rather than the body.
        bundle, combat = arrow_fixture([(1, 1001)])
        combat["players"][0].update(
            characterEntry="NECROBINDER",
            hand=[dict(mk_wire_card(1001, "POKE", 1, 0), tags=["ostyAttack"])],
            relics=[nib(9)],
        )
        combat["allies"][0]["modelEntry"] = "NECROBINDER"
        combat["allies"].append({
            "id": 190, "modelEntry": "OSTY", "modelCategory": "MONSTER", "side": "player",
            "petOwnerId": 1, "currentHp": 3, "maxHp": 7,
        })
        add_arrow_trace(bundle, "1|1:5:0:-:-:1001;2:5:0:-:-:-|200:68:0:-")

        # Rain copies all 24 primary damage (including 8 blocked); its
        # cap-only splash pays 4 Block but must not double again.
        bundle, combat = arrow_fixture([(1, 1001)], block=8)
        combat["players"][0].update(hand=[rain], arrows=arrow_slots("retrieved"), relics=[nib(9)])
        combat["enemies"].append(dict(combat["enemies"][0], id=201, block=4, powers=[]))
        add_arrow_trace(bundle, "1|1:4:0:a:-:1001;2:5:0:-:-:-|200:64:0:101@3@0;201:60:0:-")

        # Havoc is a skill; the Strike it auto-plays and exhausts is the tenth attack.
        bundle, combat = melody_fixture([(1, 1001)])
        combat["players"][0].update(hand=[havoc], draw=[strike], relics=[nib(9)])
        add_arrow_trace(bundle, "1|1:4:0:-:-:1001;2:5:0:-:-:-|200:68:0:-")

    add_pen_nib_vectors()

    # Cascade+ at zero X still reserves exactly one card. A lethal first play
    # in a larger batch leaves the second reserved card unplayed.
    cascade = dict(mk_wire_card(1001, "CASCADE", 1, -1, 1), **skill, rarity="rare", costsX=True)
    bundle, combat = melody_fixture([(1, 1001)])
    combat["players"][0].update(energy=0, hand=[cascade], draw=[strike, shrug])
    add_arrow_trace(bundle, "1|1:0:0:-:-:1002,1001;2:5:0:-:-:-|200:74:0:-")
    bundle, combat = melody_fixture([(1, 1001)], hp=5)
    combat["players"][0].update(energy=2, hand=[dict(cascade, upgradeLevel=0)], draw=[strike, shrug])
    add_arrow_trace(bundle, "0|1:0:0:-:-:-;2:5:0:-:-:-|200:0:0:-")

    bundle, combat = melody_fixture([(1, 1001)])
    combat["allies"][0]["powers"] = [lute_power]
    combat["players"][0].update(hand=[cho_ready], draw=[dict(strike, modelEntry="UNMODELED_NESTED_CARD")])
    add_arrow_trace(bundle, "ERR:step 0: unmodeled card: UNMODELED_NESTED_CARD")

    # Wrest+ clears both of the shooter's arrows, including the destroy-marked
    # slot, before drawing. Another shooter's attachment alone does not trigger it.
    wrest = dict(mk_wire_card(1001, "WREST", 1, 0, 1), cardType="skill", rarity="uncommon",
                 targetType="anyEnemy")
    defend = dict(mk_wire_card(1003, "DEFEND_FOOL", 1, 1), cardType="skill", rarity="basic",
                  targetType="self", baseBlock=5, gainsBlock=True, tags=["defend"])
    for own_attachment, result in (
        (True, "1|1:7:4:rDa:1002,1003,1004:1001;2:5:0:a:-:-|200:80:0:102@2@0;201:80:0:101@3@2"),
        (False, "1|1:5:0:-:-:1001;2:5:0:a:-:-|200:80:0:102@2@0"),
    ):
        bundle, combat = arrow_fixture([(1, 1001)])
        p1, p2 = combat["players"]
        p1.update(hand=[wrest], draw=[strike, defend, dict(strike, instanceId=1004)], relics=[twine])
        p2["arrows"] = arrow_slots("away")
        combat["allies"][0]["powers"] = [arrow_power(27, "YAH_POWER", 2)]
        powers = combat["enemies"][0]["powers"] = [impaled(26, 102, 2, 0)]
        if own_attachment:
            p1["arrows"] = arrow_slots("away", "away", "away")
            p1["arrows"][1]["destroyAfterImpaled"] = True
            powers.insert(0, impaled(25, 101, 1, 0, 1))
            combat["enemies"].append(dict(combat["enemies"][0], id=201, powers=[impaled(28, 101, 3, 2)]))
        add_arrow_trace(bundle, result)

    # Quick Shot can spend the returned slot and benefits from Uproot+'s
    # Vulnerable only if Artifact did not block it.
    uproot = dict(mk_wire_card(1001, "UPROOT", 1, 1, 1), cardType="skill", rarity="uncommon",
                  targetType="anyEnemy")
    for artifact, hp in ((False, 65), (True, 70)):
        bundle, combat = arrow_fixture([(1, 1001), (1, 1002)])
        combat["players"][0].update(hand=[uproot, dict(quick, instanceId=1002)],
                                    arrows=arrow_slots("away"), relics=[twine])
        powers = combat["enemies"][0]["powers"] = [impaled(25, 101, 3, 0)]
        if artifact:
            powers.append(arrow_power(26, "ARTIFACT_POWER", 1))
        add_arrow_trace(bundle, f"1|1:4:4:a:-:1001,1002;2:5:0:-:-:-|200:{hp}:0:101@3@0")

    # Hobbling+ still costs energy and triggers Covering Fire when no slot is available.
    hobbling = dict(mk_wire_card(1001, "HOBBLING_SHOT", 1, 1, 1), rarity="uncommon",
                    baseDamage=14, tags=["shoot"])
    bundle, combat = arrow_fixture([(1, 1001)])
    combat["players"][0]["hand"] = [hobbling]
    combat["allies"][0]["powers"] = [arrow_power(25, "COVERING_FIRE_POWER", 4)]
    add_arrow_trace(bundle, "1|1:4:0:-:-:1001;2:5:4:-:-:-|200:80:0:-")

    # Quietus destroys the reserved slot, but Weak still consumes Artifact
    # before Vulnerable. Quick Shot uses the remaining slot to probe Vulnerable.
    for artifact, hp in ((1, 37), (2, 42)):
        bundle, combat = arrow_fixture([(1, 1001), (1, 1002)])
        combat["players"][0].update(hand=[hobbling, dict(quick, instanceId=1002)],
                                    arrows=arrow_slots("retrieved", "retrieved"))
        combat["allies"][0]["powers"] = [arrow_power(25, "QUIETUS_POWER", 2)]
        combat["enemies"][0]["powers"] = [arrow_power(26, "ARTIFACT_POWER", artifact)]
        add_arrow_trace(bundle, f"1|1:4:0:aD:-:1001,1002;2:5:0:-:-:-|200:{hp}:0:101@3@0")

    # Explosion can kill the freshly impaled target before Hobbling's follow-up.
    bundle, combat = arrow_fixture([(1, 1001)], hp=15)
    combat["players"][0].update(hand=[hobbling], arrows=arrow_slots("retrieved"), relics=[twine])
    combat["allies"][0]["powers"] = [arrow_power(25, "EXPLOSIVE_ARROWS_POWER", 2)]
    combat["enemies"].append(dict(combat["enemies"][0], id=201, currentHp=80, maxHp=80))
    add_arrow_trace(bundle, "1|1:4:4:r:-:1001;2:5:0:-:-:-|200:0:0:-;201:78:0:-")

    # Trick+ returns to hand based on the slot before shooting; the second
    # play pays again but has no arrow, so it deals no damage and discards.
    bundle, combat = arrow_fixture([(1, 1001), (1, 1001)])
    combat["players"][0].update(
        hand=[dict(mk_wire_card(1001, "TRICK_SHOT", 1, 1, 1), rarity="uncommon", baseDamage=15, tags=["shoot"])],
        arrows=arrow_slots("retrieved"),
    )
    add_arrow_trace(bundle, "1|1:3:0:a:-:1001;2:5:0:-:-:-|200:65:0:101@3@0")

    # Rebound sees Hand on the first play and remains for the second.
    trick = combat["players"][0]["hand"][0]
    bundle, combat = arrow_fixture([(1, 1001), (1, 1001), (1, 1002)])
    probe = dict(mk_wire_card(1002, "POMMEL_STRIKE", 1, 1), baseDamage=9)
    combat["players"][0].update(hand=[trick, probe], arrows=arrow_slots("retrieved"))
    combat["allies"][0]["powers"] = [arrow_power(25, "REBOUND_POWER", 1)]
    add_arrow_trace(bundle, "1|1:2:0:a:1001:1002;2:5:0:-:-:-|200:56:0:101@2@0")

    bundle, combat = arrow_fixture([(1, 1001)], hp=100)
    combat["players"][0].update(
        hand=[dict(mk_wire_card(1001, "DIVINE_SHOT", 1, 0, 1), rarity="ancient",
                   baseDamage=50, tags=["shoot"], keywords=["retain"])],
        arrows=arrow_slots("retrieved", "retrieved"),
    )
    add_arrow_trace(bundle, "1|1:5:0:ra:-:1001;2:5:0:-:-:-|200:50:0:101@3@1")

    bundle, combat = arrow_fixture([(1, 1001)])
    combat["players"][0].update(
        hand=[dict(mk_wire_card(1001, "SKY_SHOT", 1, 1, 1), rarity="rare",
                   baseDamage=40, tags=["shoot"], keywords=["exhaust", "innate"])],
        arrows=arrow_slots("retrieved"),
    )
    add_arrow_trace(bundle, "1|1:4:0:a:-:-;2:5:0:-:-:-|200:40:0:101@3@0")

    # With one discard card, the selector resumes automatically without a
    # player-choice payload. Pommel Strike then draws that card first.
    bundle, combat = arrow_fixture([(1, 1001), (1, 1002)])
    bundle["events"].insert(1, {"seqIdx": 1, "actorPlayerId": 1, "kind": "combat",
                                "combat": {"eventType": "resumeAction", "actionId": 0}})
    bundle["events"][2]["seqIdx"] = 2
    recall = dict(mk_wire_card(1001, "RECALL", 1, 1), cardType="skill", targetType="anyEnemy")
    pommel = dict(mk_wire_card(1002, "POMMEL_STRIKE", 1, 1), baseDamage=9, tags=["strike"])
    combat["players"][0].update(hand=[recall, pommel], draw=[dict(strike, instanceId=1004)],
                                discard=[defend], arrows=arrow_slots("away"), relics=[twine])
    combat["enemies"][0]["powers"] = [impaled(25, 101, 3, 0)]
    add_arrow_trace(bundle, "1|1:3:4:r:1003:1001,1002;2:5:0:-:-:-|200:71:0:-")

    # Blossom+ grants Stretch even when its damage is fully blocked; only the first Defend uses it.
    blossom = dict(mk_wire_card(1001, "BLOSSOM_SHOT", 1, 2), rarity="uncommon",
                   baseDamage=11, tags=["shoot"])
    defend_1002 = dict(defend, instanceId=1002)
    bundle, combat = arrow_fixture([(1, 1001), (1, 1002), (1, 1003)], block=30)
    for event in bundle["events"][1:]:
        del event["combat"]["payload"]["targetId"]
    combat["players"][0].update(
        hand=[dict(blossom, upgradeLevel=1, baseDamage=14), defend_1002, defend],
        arrows=arrow_slots("retrieved"),
    )
    add_arrow_trace(bundle, "1|1:1:24:a:-:1001,1002,1003;2:5:0:-:-:-|200:80:16:101@3@0")

    # A lethal shot includes overkill in Stretch and retrieves its own arrow for Twine.
    bundle, combat = arrow_fixture([(1, 1001), (1, 1002)], hp=4)
    del bundle["events"][1]["combat"]["payload"]["targetId"]
    combat["players"][0].update(hand=[blossom, defend_1002], arrows=arrow_slots("retrieved"), relics=[twine])
    combat["enemies"].append(dict(combat["enemies"][0], id=201, currentHp=80, maxHp=80))
    add_arrow_trace(bundle, "1|1:2:20:r:-:1001,1002;2:5:0:-:-:-|200:0:0:-;201:80:0:-")

    # A final kill ends combat before the receipt can apply a new power.
    bundle, combat = arrow_fixture([(1, 1001)], hp=4)
    combat["players"][0].update(hand=[blossom], arrows=arrow_slots("retrieved"), relics=[twine])
    add_arrow_trace(bundle, "0|1:3:0:r:-:-;2:5:0:-:-:-|200:0:0:-")

    # Thorns can kill the shooter after the hit commits. The teammate keeps
    # combat live and the committed arrow hit and attachment still settle.
    bundle, combat = arrow_fixture([(1, 1001)])
    combat["allies"][0]["currentHp"] = 1
    combat["players"][0].update(hand=[blossom], arrows=arrow_slots("retrieved"))
    combat["enemies"][0]["powers"] = [arrow_power(25, "THORNS_POWER", 3)]
    add_arrow_trace(bundle, "1|1:0:0:a:-:-;2:5:0:-:-:-|200:69:0:101@3@0")

    # Without an arrow, Blossom triggers Covering Fire but grants no Stretch.
    bundle, combat = arrow_fixture([(1, 1001), (1, 1002)])
    del bundle["events"][1]["combat"]["payload"]["targetId"]
    combat["players"][0]["hand"] = [blossom, defend_1002]
    combat["allies"][0]["powers"] = [arrow_power(25, "COVERING_FIRE_POWER", 4)]
    add_arrow_trace(bundle, "1|1:2:5:-:-:1001,1002;2:5:4:-:-:-|200:80:0:-")

    # Both Second Wind gains are powered by the same play, so both receive Stretch.
    second_wind = dict(mk_wire_card(1001, "SECOND_WIND", 1, 1), cardType="skill", rarity="uncommon",
                       targetType="self", baseBlock=5, gainsBlock=True)
    bundle, combat = arrow_fixture([(1, 1001)])
    del bundle["events"][0]["combat"]["payload"]["targetId"]
    combat["players"][0]["hand"] = [second_wind, defend_1002, defend, dict(strike, instanceId=1004)]
    combat["allies"][0]["powers"] = [arrow_power(25, "STRETCH_POWER", 5)]
    add_arrow_trace(bundle, "1|1:4:20:-:1004:1001;2:5:0:-:-:-|200:80:0:-")

    # With no skill in hand, Second Wind never gains Block; the drawn Defend still gets Stretch.
    bundle, combat = arrow_fixture([(1, 1001), (1, 1002), (1, 1003)])
    for i in (0, 2):
        del bundle["events"][i]["combat"]["payload"]["targetId"]
    combat["players"][0].update(hand=[second_wind, pommel], draw=[defend])
    combat["allies"][0]["powers"] = [arrow_power(25, "STRETCH_POWER", 5)]
    add_arrow_trace(bundle, "1|1:2:10:-:-:1001,1002,1003;2:5:0:-:-:-|200:71:0:-")

    # Rally uses the source owner's Stretch for both targets. The ally's
    # independent Stretch survives until that ally plays a qualifying card.
    bundle, combat = arrow_fixture([(1, 1001), (2, 2001)])
    for event in bundle["events"]:
        del event["combat"]["payload"]["targetId"]
    p1, p2 = combat["players"]
    p1["hand"] = [dict(mk_wire_card(1001, "RALLY", 1, 2), cardType="skill", rarity="rare",
                       targetType="allAllies", gainsBlock=True, baseBlock=12)]
    p2["hand"] = [dict(defend, ownerId=2, instanceId=2001)]
    combat["allies"][0]["powers"] = [arrow_power(25, "STRETCH_POWER", 5)]
    combat["allies"][1]["powers"] = [arrow_power(26, "STRETCH_POWER", 7)]
    add_arrow_trace(bundle, "1|1:3:17:-:-:1001;2:4:29:-:-:2001|200:80:0:-")

    # Glitterstream calculates its delayed amount with the same play before
    # gaining immediate Block. Both calls see Stretch, then the play consumes it.
    bundle, combat = arrow_fixture([(1, 1001), (1, 1003)])
    for event in bundle["events"]:
        del event["combat"]["payload"]["targetId"]
    glitter = dict(mk_wire_card(1001, "GLITTERSTREAM", 1, 2), cardType="skill",
                   targetType="self", baseBlock=11, gainsBlock=True)
    combat["players"][0]["hand"] = [glitter, defend]
    combat["allies"][0]["powers"] = [arrow_power(25, "STRETCH_POWER", 5)]
    add_arrow_trace(bundle, "1|1:2:21:-:-:1001,1003;2:5:0:-:-:-|200:80:0:-")

    # A nested Sly shot adds Stretch while Survivor is paused with the starting
    # amount claimed. A later Defend must be able to use the newly added 11.
    bundle, combat = arrow_fixture([(1, 1001), (2, 1004), (1, 1003)])
    for i, event in enumerate(bundle["events"]):
        del event["combat"]["payload"]["targetId"]
        event["seqIdx"] = i if i == 0 else i + 1
    bundle["events"].insert(1, {"seqIdx": 1, "actorPlayerId": 1, "kind": "combat",
                                "combat": {"eventType": "resumeAction", "actionId": 0}})
    survivor = dict(mk_wire_card(1001, "SURVIVOR", 1, 1), cardType="skill", rarity="basic",
                    targetType="self", baseBlock=8, gainsBlock=True)
    # A teammate's Huddle Up draws the probe after the nested play without
    # adding another candidate to Survivor's original discard choice.
    combat["players"][1]["hand"] = [
        dict(mk_wire_card(1004, "HUDDLE_UP", 2, 1), cardType="skill", rarity="uncommon",
             targetType="allAllies", keywords=["exhaust"]),
    ]
    combat["players"][0].update(hand=[survivor, dict(blossom, instanceId=1002, singleTurnSly=True)],
                                draw=[defend, dict(strike, instanceId=1005)], arrows=arrow_slots("retrieved"))
    combat["allies"][0]["powers"] = [arrow_power(25, "STRETCH_POWER", 5)]
    add_arrow_trace(bundle, "1|1:3:29:a:1005:1002,1001,1003;2:4:0:-:-:-|200:69:0:101@3@0")

    # No melodies means one 12-damage hit; a known-history shot with no slot
    # still spends energy and triggers Covering Fire.
    melodic = dict(mk_wire_card(1001, "MELODIC_SHOT", 1, 1), rarity="rare",
                   baseDamage=12, tags=["shoot"])
    bundle, combat = arrow_fixture([(1, 1001)])
    combat["historyStartsAtCombatStart"] = True
    combat["players"][0].update(hand=[melodic], arrows=arrow_slots("retrieved"))
    add_arrow_trace(bundle, "1|1:4:0:a:-:1001;2:5:0:-:-:-|200:68:0:101@3@0")
    combat["players"][0]["arrows"] = []
    combat["allies"][0]["powers"] = [arrow_power(25, "COVERING_FIRE_POWER", 4)]
    add_arrow_trace(bundle, "1|1:4:0:-:-:1001;2:5:4:-:-:-|200:80:0:-")

    # Quick Shot attaches the old slot. Two own Cho plays count once, and a
    # teammate's Wah does not count. With own Wah+Ki, four hits retrieve that
    # old slot for Twine before the new arrow attaches with a fresh counter.
    cho = dict(mk_wire_card(1002, "CHO_BARBS", 1, 1), cardType="skill", targetType="self",
               gainsBlock=True, baseBlock=7, tags=["cho"])
    wah = dict(mk_wire_card(2001, "WAH_TOUCH", 2, 1), baseDamage=6, tags=["wah"])
    wah_ki = dict(mk_wire_card(1005, "WAH_KI", 1, 1), rarity="uncommon", baseDamage=2,
                  tags=["wah", "ki"])
    for combo, result in (
        (False, "1|1:2:14:aa:-:1001,1002,1003,1004;2:4:0:-:-:2001|200:46:0:101@1@1+0;201:74:0:-"),
        (True, "1|1:2:18:ar:-:1001,1002,1005,1003,1004;2:4:0:-:-:2001|200:18:0:101@3@0;201:68:0:-"),
    ):
        plays = [(1, 1001), (1, 1002), (2, 2001)]
        if combo:
            plays.append((1, 1005))
        plays.extend([(1, 1003), (1, 1004)])
        bundle, combat = arrow_fixture(plays)
        combat["historyStartsAtCombatStart"] = True
        combat["enemies"].append(dict(combat["enemies"][0], id=201, powers=[]))
        for event, (_, cid) in zip(bundle["events"], plays):
            payload = event["combat"]["payload"]
            if cid in (1002, 1003):
                del payload["targetId"]
            elif cid in (2001, 1005):
                payload["targetId"] = 201
        shot = dict(melodic, instanceId=1004)
        if combo:
            shot.update(upgradeLevel=1, baseCost=0, baseDamage=13)
        p1, p2 = combat["players"]
        p1.update(hand=[quick, cho, dict(cho, instanceId=1003), shot],
                  arrows=arrow_slots("retrieved", "retrieved"), relics=[twine])
        if combo:
            p1["hand"].append(wah_ki)
        p2["hand"] = [wah]
        add_arrow_trace(bundle, result)

    coda = dict(mk_wire_card(1001, "CODA", 1, 6), rarity="rare", baseDamage=40)
    cho_limbs = dict(mk_wire_card(1002, "CHO_LIMBS", 1, 2), cardType="skill", targetType="self",
                     rarity="uncommon", baseBlock=5, gainsBlock=True, tags=["cho"])
    wah_blast = dict(mk_wire_card(1004, "WAH_BLAST", 1, 2), targetType="allEnemies",
                     rarity="uncommon", baseDamage=14, tags=["wah"])
    ki_rest = dict(mk_wire_card(1006, "KI_REST", 1, 2), cardType="skill", targetType="self",
                   rarity="uncommon", tags=["ki"])
    cadence = dict(mk_wire_card(1007, "STEADY_CADENCE", 1, 1), rarity="uncommon", baseDamage=10)
    all_for_one = dict(mk_wire_card(1008, "ALL_FOR_ONE", 1, 2), rarity="rare", baseDamage=10)
    own_wah = dict(wah, instanceId=1009, ownerId=1)

    # With no melodies Coda needs all six energy. Missing history rejects even
    # an unaffordable positive cost, but not a cost already reduced to zero locally.
    bundle, combat = arrow_fixture([(1, 1001)])
    p1 = combat["players"][0]
    combat["historyStartsAtCombatStart"] = True
    p1.update(energy=6, hand=[coda])
    add_arrow_trace(bundle, "1|1:0:0:-:-:1001;2:5:0:-:-:-|200:40:0:-")
    p1["energy"] = 5
    add_arrow_trace(bundle, "1|1:5:0:-:1001:-;2:5:0:-:-:-|200:80:0:-")
    del combat["historyStartsAtCombatStart"]
    add_arrow_trace(bundle, "ERR:step 0: missing combat history for card: CODA")
    p1.update(energy=0, hand=[dict(coda, energyCostModifiers=[{"amount": 0, "type": "absolute"}])])
    add_arrow_trace(bundle, "1|1:0:0:-:-:1001;2:5:0:-:-:-|200:40:0:-")

    # Two Wah plays discount Coda only once; the upgraded attack pays four.
    bundle, combat = arrow_fixture([(1, 1009), (1, 1010), (1, 1001)])
    combat["historyStartsAtCombatStart"] = True
    combat["enemies"].append(dict(combat["enemies"][0], id=201, powers=[]))
    for event in bundle["events"][:2]:
        event["combat"]["payload"]["targetId"] = 201
    combat["players"][0].update(energy=6, hand=[
        own_wah, dict(own_wah, instanceId=1010), dict(coda, upgradeLevel=1, baseDamage=55),
    ])
    add_arrow_trace(bundle, "1|1:0:0:-:-:1009,1010,1001;2:5:0:-:-:-|200:25:0:-;201:65:0:-")

    # Wah Ki and Cho supply all three tags. Apply the relative modifier before
    # the melody discount and floor at zero; All for One sees the same cost in discard.
    bundle, combat = arrow_fixture([(1, 1005), (1, 1002), (1, 1001), (1, 1008)])
    combat["historyStartsAtCombatStart"] = True
    del bundle["events"][1]["combat"]["payload"]["targetId"]
    combat["players"][0].update(energy=4, hand=[
        wah_ki, cho, dict(coda, energyCostModifiers=[{"amount": -1, "type": "relative"}]), all_for_one,
    ])
    add_arrow_trace(bundle, "1|1:0:7:-:1001:1005,1002,1008;2:5:0:-:-:-|200:26:0:-")

    # Both Cho Limbs gains receive Stretch; the following Defend does not.
    # Only own Wah Ki discounts the local cost of three, and it does so just once.
    for owner, result in (
        (1, "1|1:0:29:-:-:1005,1002,1003;2:5:0:-:-:-|200:80:0:-;201:76:0:-"),
        (2, "1|1:1:25:-:-:1002,1003;2:4:0:-:-:1005|200:80:0:-;201:76:0:-"),
    ):
        bundle, combat = arrow_fixture([(owner, 1005), (1, 1002), (1, 1003)])
        combat["historyStartsAtCombatStart"] = True
        bundle["events"][0]["combat"]["payload"]["targetId"] = 201
        for event in bundle["events"][1:]:
            del event["combat"]["payload"]["targetId"]
        combat["enemies"].append(dict(combat["enemies"][0], id=201, powers=[]))
        combat["allies"][0]["powers"] = [arrow_power(25, "STRETCH_POWER", 5)]
        p1, p2 = combat["players"]
        p1["hand"] = [dict(cho_limbs, energyCostModifiers=[{"amount": 3, "type": "absolute"}]), defend]
        if owner == 1:
            p1["hand"][0].update(upgradeLevel=1, baseBlock=7)
            p1.update(energy=3, hand=[wah_ki, *p1["hand"]])
        else:
            p2["hand"] = [dict(wah_ki, ownerId=2)]
        add_arrow_trace(bundle, result)

    # Intangible caps each hit separately, distinguishing two hits from one doubled hit.
    for combo, result in (
        (False, "1|1:3:0:-:-:1004;2:5:0:-:-:-|200:71:0:-;201:79:0:-"),
        (True, "1|1:2:0:-:-:1005,1004;2:5:0:-:-:-|200:45:0:-;201:78:0:-"),
    ):
        plays = [(1, 1005), (1, 1004)] if combo else [(1, 1004)]
        bundle, combat = arrow_fixture(plays, block=5)
        combat["historyStartsAtCombatStart"] = True
        del bundle["events"][-1]["combat"]["payload"]["targetId"]
        combat["enemies"].append(dict(combat["enemies"][0], id=201, block=0,
                                      powers=[arrow_power(25, "INTANGIBLE_POWER", 1)]))
        combat["players"][0]["hand"] = (
            [wah_ki, dict(wah_blast, upgradeLevel=1, baseDamage=18)] if combo else [wah_blast])
        add_arrow_trace(bundle, result)

    # Ki Rest supplies energy only at the reset. Prior Cho retains Wah Blast,
    # but that Cho no longer makes it double-hit after the new round starts.
    for combo, result in (
        (False, "1|1:8:0:-:1010,1011,1012,1013,1014:1006,1004;2:3:0:-:-:-|200:80:0:-"),
        (True, "1|1:7:0:-:1010,1011,1012,1013,1014:1002,1006,1004;2:3:0:-:-:-|200:66:0:-"),
    ):
        plays = [(1, 1002), (1, 1006)] if combo else [(1, 1006)]
        bundle, combat = arrow_fixture(plays)
        combat["historyStartsAtCombatStart"] = True
        combat["enemies"][0].update(modelEntry="CULTIST", monsterMoveId="INCANT")
        for event in bundle["events"]:
            del event["combat"]["payload"]["targetId"]
        p1 = combat["players"][0]
        p1.update(hand=[ki_rest, wah_blast], draw=[dict(strike, instanceId=i) for i in range(1010, 1015)])
        if combo:
            p1["hand"] = [cho, dict(ki_rest, upgradeLevel=1), wah_blast]
        bundle["events"].append({"seqIdx": len(plays), "actorPlayerId": 1, "kind": "endRoundAndRunEnemies"})
        if combo:
            bundle["events"].append({"seqIdx": len(plays) + 1, "actorPlayerId": 1, "kind": "combat",
                                     "combat": {"eventType": "gameAction", "playerId": 1,
                                                "payload": {"type": "playCard", "cardId": 1004}}})
        add_arrow_trace(bundle, result)

    # Two Wah plays and one Wah Ki give two distinct tags, not three cards or four tags.
    bundle, combat = arrow_fixture([(1, 1005), (1, 1009), (1, 1010), (1, 1007)])
    combat["historyStartsAtCombatStart"] = True
    combat["enemies"].append(dict(combat["enemies"][0], id=201, powers=[]))
    for event in bundle["events"][:-1]:
        event["combat"]["payload"]["targetId"] = 201
    combat["players"][0].update(
        hand=[own_wah, dict(own_wah, instanceId=1010), wah_ki, dict(cadence, upgradeLevel=1, baseDamage=13)],
        draw=[dict(strike, instanceId=i) for i in range(1011, 1014)],
    )
    add_arrow_trace(bundle, "1|1:1:0:-:1011,1012:1005,1009,1010,1007;2:5:0:-:-:-|200:67:0:-;201:61:0:-")

    for card in (cho_limbs, wah_blast, ki_rest, cadence):
        bundle, combat = arrow_fixture([(1, card["instanceId"])])
        if card["targetType"] != "anyEnemy":
            del bundle["events"][0]["combat"]["payload"]["targetId"]
        combat["players"][0].update(energy=0 if card is cho_limbs else card["baseCost"], hand=[card])
        add_arrow_trace(bundle, f"ERR:step 0: missing combat history for card: {card['modelEntry']}")

    # A discarded melody-dependent cost also requires history when queried by All for One.
    for card in (coda, cho_limbs):
        bundle, combat = arrow_fixture([(1, 1008)])
        combat["players"][0].update(hand=[all_for_one], discard=[card])
        add_arrow_trace(bundle, "ERR:step 0: missing combat history for card: ALL_FOR_ONE")

    violent_chord = dict(mk_wire_card(2002, "VIOLENT_CHORD", 2, 1),
                         cardType="power", targetType="self", rarity="uncommon")
    chord_power = arrow_power(26, "VIOLENT_CHORD_POWER", 9)
    lullaby = dict(mk_wire_card(1001, "LULLABY", 1, 0),
                   cardType="power", targetType="self", rarity="rare")
    lullaby_power = arrow_power(27, "LULLABY_POWER", 20)

    # Lost Lute runs first. The nested Wah Touch leaves the enemy at 5 HP,
    # but cannot claim Chord: the reserved Defend must play before the kill.
    bundle, combat = arrow_fixture([(1, 1009)], hp=20)
    combat["historyStartsAtCombatStart"] = True
    combat["allies"][0]["powers"] = [dict(lute_power, amount=2), chord_power]
    combat["players"][0].update(
        hand=[own_wah], draw=[dict(own_wah, instanceId=1010), melody_defend])
    add_arrow_trace(bundle, "0|1:4:5:-:-:1010,1002;2:5:0:-:-:-|200:0:0:-")

    # The non-viewer owns Chord. The viewer's Wah cannot claim it; the
    # owner's hit is weak and vulnerable, but Chord is flat, blockable AoE.
    # Only the powered hit ticks the owner's Impaled counter.
    for upgrade, hp1, hp2 in ((0, 73, 75), (1, 70, 72)):
        bundle, combat = arrow_fixture([(2, 2002), (1, 1009), (2, 2001)], block=8)
        combat["historyStartsAtCombatStart"] = True
        del bundle["events"][0]["combat"]["payload"]["targetId"]
        bundle["events"][1]["combat"]["payload"]["targetId"] = 201
        p1, p2 = combat["players"]
        p1["hand"] = [own_wah]
        p2.update(hand=[dict(violent_chord, upgradeLevel=upgrade), wah], arrows=arrow_slots("away"))
        combat["allies"][1]["powers"] = [arrow_power(28, "WEAK_POWER", 1, powerType="debuff")]
        enemy = combat["enemies"][0]
        combat["enemies"].append(dict(enemy, id=201, block=10, powers=[]))
        enemy["powers"] = [arrow_power(29, "VULNERABLE_POWER", 1, powerType="debuff"),
                           impaled(30, 102, 3, 0)]
        add_arrow_trace(bundle, f"1|1:4:0:-:-:1009;2:3:0:a:-:2001|200:{hp1}:0:102@2@0;201:{hp2}:0:-")

    # Rebound and Shrug let the exact same card instance play twice in one
    # turn. Only the first play, not every play of the first card, gets Chord.
    bundle, combat = arrow_fixture([(1, 1009), (1, 1010), (1, 1009)])
    combat["historyStartsAtCombatStart"] = True
    del bundle["events"][1]["combat"]["payload"]["targetId"]
    combat["players"][0]["hand"] = [own_wah, shrug]
    combat["allies"][0]["powers"] = [chord_power, arrow_power(28, "REBOUND_POWER", 1)]
    add_arrow_trace(bundle, "1|1:2:8:-:-:1010,1009;2:5:0:-:-:-|200:56:0:-")

    # Cho Ki gives two distinct tags, but a teammate cannot supply the missing
    # Wah. The owner's Wah then grants 20 ignoring Frail; Defend sees Frail
    # normally and cannot trigger Lullaby again.
    bundle, combat = melody_fixture([(1, 1001), (1, 1002), (2, 2001), (1, 1009), (1, 1003)])
    combat["enemies"].append(dict(combat["enemies"][0], id=201, powers=[]))
    bundle["events"][2]["combat"]["payload"]["targetId"] = 201
    bundle["events"][3]["combat"]["payload"]["targetId"] = 200
    p1, p2 = combat["players"]
    p1["hand"] = [lullaby, dict(cho_ki, instanceId=1002), own_wah, dict(melody_defend, instanceId=1003)]
    p2["hand"] = [wah]
    combat["allies"][0]["powers"] = [arrow_power(28, "FRAIL_POWER", 1, powerType="debuff")]
    add_arrow_trace(dict(bundle, events=bundle["events"][:3]),
                    "1|1:4:6:-:1009,1003:1002;2:4:0:-:-:2001|200:80:0:-;201:74:0:-")
    add_arrow_trace(bundle, "1|1:2:29:-:-:1002,1009,1003;2:4:0:-:-:2001|200:74:0:-;201:74:0:-")

    # Applying Lullaby after all three tags records the trigger without
    # retroactive Block, even on the next ordinary after-play hook.
    bundle, combat = melody_fixture([(1, 1010), (1, 1001), (1, 1002)])
    bundle["events"][0]["combat"]["payload"]["targetId"] = 200
    combat["players"][0].update(
        hand=[wah_cho_ki, dict(lullaby, upgradeLevel=1, keywords=["innate"]), melody_defend],
        draw=[dict(strike, instanceId=1011)],
    )
    add_arrow_trace(bundle, "1|1:3:14:-:1011:1010,1002;2:5:0:-:-:-|200:71:0:-")

    # All three tags have finished when Lost Lute autoplays another Lullaby.
    # Stacking is not a first application, so the nested after-play still
    # awards 40 and the remaining Defends cannot award it again.
    bundle, combat = arrow_fixture([(1, 1010)])
    combat["historyStartsAtCombatStart"] = True
    combat["allies"][0]["powers"] = [lute_power, lullaby_power]
    combat["players"][0].update(
        hand=[wah_cho_ki],
        draw=[dict(strike, instanceId=1011), lullaby, melody_defend, dict(melody_defend, instanceId=1003)],
    )
    add_arrow_trace(bundle, "1|1:4:59:-:1011:1002,1003,1010;2:5:0:-:-:-|200:71:0:-")

    # The owner's next turn clears the Lullaby flag and starts a fresh Chord
    # window. Draw a full new hand without shuffling.
    bundle, combat = melody_fixture([(1, 1001), (1, 1010), (1, 1012)])
    combat["enemies"][0].update(modelEntry="CULTIST", monsterMoveId="INCANT")
    for event in bundle["events"][1:]:
        event["combat"]["payload"]["targetId"] = 200
    bundle["events"][2]["seqIdx"] = 3
    bundle["events"].insert(2, {"seqIdx": 2, "actorPlayerId": 1, "kind": "endRoundAndRunEnemies"})
    combat["allies"][0]["powers"] = [chord_power]
    combat["players"][0].update(
        hand=[lullaby, wah_cho_ki],
        draw=[dict(strike, instanceId=1011), dict(wah_cho_ki, instanceId=1012),
              *(dict(strike, instanceId=i) for i in range(1013, 1018))],
    )
    add_arrow_trace(bundle, "1|1:2:29:-:1013,1014,1015,1016,1017:1010,1011,1012;2:3:0:-:-:-|200:44:0:-")

    # The restored flag bypasses the Lullaby history query; a non-Wah play
    # also bypasses Chord's. With no flag, the same owner play must reject.
    bundle, combat = melody_fixture([(1, 1002)])
    combat["historyStartsAtCombatStart"] = False
    combat["players"][0]["hand"] = [melody_defend]
    combat["allies"][0]["powers"] = [chord_power, dict(lullaby_power, lullabyTriggered=True)]
    add_arrow_trace(bundle, "1|1:4:5:-:-:1002;2:5:0:-:-:-|200:80:0:-")
    combat["allies"][0]["powers"][1] = lullaby_power
    add_arrow_trace(bundle, "ERR:step 0: missing combat history for card: DEFEND_FOOL")

    # Neither listener queries the owner's history on a teammate's Wah.
    bundle, combat = arrow_fixture([(2, 2001)])
    combat["allies"][0]["powers"] = [chord_power, lullaby_power]
    combat["players"][1]["hand"] = [wah]
    add_arrow_trace(bundle, "1|1:5:0:-:-:-;2:4:0:-:-:2001|200:74:0:-")

    bundle, combat = arrow_fixture([(1, 1009)])
    combat["allies"][0]["powers"] = [chord_power]
    combat["players"][0]["hand"] = [own_wah]
    add_arrow_trace(bundle, "ERR:step 0: missing combat history for card: WAH_TOUCH")

    bundle, combat = melody_fixture([(1, 1001)])
    del combat["historyStartsAtCombatStart"]
    combat["players"][0]["hand"] = [lullaby]
    add_arrow_trace(bundle, "ERR:step 0: missing combat history for card: LULLABY")

    tune = dict(mk_wire_card(1001, "TUNE", 1, 2), cardType="power", targetType="self", rarity="uncommon")
    tune_plus = dict(tune, baseCost=1, canonicalCost=2, upgradeLevel=1)
    tune_power = arrow_power(25, "TUNE_POWER", 1)
    free_card = arrow_power(26, "FREE_CARD_POWER", 1)

    # Both levels can be cast without a history baseline; the upgrade only lowers the cost.
    for card, result in (
        (tune, "1|1:3:0:-:-:-;2:5:0:-:-:-|200:80:0:-"),
        (tune_plus, "1|1:4:0:-:-:-;2:5:0:-:-:-|200:80:0:-"),
    ):
        bundle, combat = arrow_fixture([(1, 1001)])
        del bundle["events"][0]["combat"]["payload"]["targetId"]
        combat["players"][0]["hand"] = [card]
        add_arrow_trace(bundle, result)

    def tune_round_fixture(plays: list[tuple[int, int]], probes: int = 2) -> tuple[dict, dict]:
        next_hand = range(1011, 1016)
        bundle, combat = arrow_fixture(plays + [(1, cid) for cid in next_hand[:probes]])
        combat["historyStartsAtCombatStart"] = True
        combat["enemies"][0].update(modelEntry="CULTIST", monsterMoveId="INCANT")
        combat["players"][0]["draw"] = [dict(strike, instanceId=cid) for cid in next_hand]
        for event in bundle["events"][:len(plays)]:
            del event["combat"]["payload"]["targetId"]
        bundle["events"].insert(len(plays), {"actorPlayerId": 1, "kind": "endRoundAndRunEnemies"})
        for i, event in enumerate(bundle["events"]):
            event["seqIdx"] = i
        return bundle, combat

    # A completed Cho Ki before Tune+ still grants exactly one free play next turn.
    bundle, combat = tune_round_fixture([(1, 1002), (1, 1001)])
    combat["players"][0]["hand"] = [tune_plus, dict(cho_ki, instanceId=1002)]
    add_arrow_trace(bundle, "1|1:2:0:-:1013,1014,1015:1002,1011,1012;2:3:0:-:-:-|200:68:0:-")

    # Cho alone is not Ki, and another player's completed Ki cannot supply it.
    for plays, result in (
        ([(1, 1001), (1, 1002)],
         "1|1:1:0:-:1013,1014,1015:1002,1011,1012;2:3:0:-:-:-|200:68:0:-"),
        ([(1, 1001), (1, 1002), (2, 2001)],
         "1|1:1:0:-:1013,1014,1015:1002,1011,1012;2:3:0:-:2001:-|200:68:0:-"),
    ):
        bundle, combat = tune_round_fixture(plays)
        combat["players"][0]["hand"] = [tune, dict(cho_ready, instanceId=1002)]
        if len(plays) == 3:
            combat["players"][1]["hand"] = [dict(cho_ki, instanceId=2001, ownerId=2)]
        add_arrow_trace(bundle, result)

    # Casting base Tune stacks with the restored layer. Two Ki plays grant two
    # FreeCard stacks total, on top of the one left after three actual plays.
    bundle, combat = tune_round_fixture([(1, 1001), (1, 1002), (1, 1003)], probes=4)
    combat["players"][0]["hand"] = [tune, dict(cho_ki, instanceId=1002), dict(cho_ki, instanceId=1003)]
    combat["allies"][0]["powers"] = [tune_power, dict(free_card, amount=4)]
    add_arrow_trace(bundle, "1|1:2:0:-:1015:1002,1003,1011,1012,1013,1014;2:3:0:-:-:-|200:56:0:-")

    bundle, combat = tune_round_fixture([(1, 1001)], probes=0)
    del combat["historyStartsAtCombatStart"]
    combat["players"][0]["hand"] = [tune]
    add_arrow_trace(bundle, "ERR:step 1: missing combat history for turn-end Tune")

    # All for One itself is free, but the remaining stack cannot make a discarded Strike free.
    bundle, combat = arrow_fixture([(1, 1008)])
    combat["players"][0].update(hand=[all_for_one], discard=[strike, quick])
    combat["allies"][0]["powers"] = [dict(free_card, amount=2)]
    add_arrow_trace(bundle, "1|1:5:0:-:1001:1002,1008;2:5:0:-:-:-|200:70:0:-")

    # The first Falling Star pays all two stars and consumes a stack. The second
    # is rejected, leaving one free Strike and then a paid Strike.
    bundle, combat = arrow_fixture([(1, 1001), (1, 1003), (1, 1002), (1, 1004)])
    combat["enemies"].append(dict(combat["enemies"][0], id=201, powers=[]))
    for event in bundle["events"][2:]:
        event["combat"]["payload"]["targetId"] = 201
    falling_star = dict(mk_wire_card(1001, "FALLING_STAR", 1, 0), rarity="basic", starCost=2, baseDamage=8)
    combat["players"][0].update(
        stars=2, hand=[falling_star, dict(falling_star, instanceId=1003), strike, dict(strike, instanceId=1004)])
    combat["allies"][0]["powers"] = [dict(free_card, amount=2)]
    add_arrow_trace(bundle, "1|1:4:0:-:1003:1001,1002,1004;2:5:0:-:-:-|200:72:0:-;201:68:0:-")

    # X still pays all energy and consumes the stack, so the next Strike cannot play.
    bundle, combat = arrow_fixture([(1, 1001), (1, 1002)])
    del bundle["events"][0]["combat"]["payload"]["targetId"]
    whirlwind = dict(mk_wire_card(1001, "WHIRLWIND", 1, 0), rarity="uncommon",
                     targetType="allEnemies", costsX=True, baseDamage=5)
    combat["players"][0].update(energy=3, hand=[whirlwind, strike])
    combat["allies"][0]["powers"] = [free_card]
    add_arrow_trace(bundle, "1|1:0:0:-:1002:1001;2:5:0:-:-:-|200:65:0:-")

    # The teammate pays normally. The zero-cost Gamble, Sly Havoc and its
    # reserved Strike each spend a stack, so the Strike drawn by Gamble pays.
    bundle, combat = arrow_fixture([(2, 2001), (1, 1001), (1, 1002)])
    del bundle["events"][1]["combat"]["payload"]["targetId"]
    gamble = dict(mk_wire_card(1001, "CALCULATED_GAMBLE", 1, 0), **skill,
                  rarity="uncommon", keywords=["exhaust"])
    p1, p2 = combat["players"]
    p1.update(hand=[gamble, dict(havoc, instanceId=1010, singleTurnSly=True)],
              draw=[strike, dict(strike, instanceId=1011)])
    p2["hand"] = [dict(strike, instanceId=2001, ownerId=2)]
    combat["allies"][0]["powers"] = [dict(free_card, amount=3)]
    add_arrow_trace(bundle, "1|1:4:0:-:-:1010,1002;2:4:0:-:-:2001|200:62:0:-")

    # Havoc consumes one stack, but the reserved Unplayable Void does not consume the other.
    bundle, combat = arrow_fixture([(1, 1001), (1, 1002)])
    del bundle["events"][0]["combat"]["payload"]["targetId"]
    combat["players"][0].update(hand=[havoc, strike], draw=[void])
    combat["allies"][0]["powers"] = [dict(free_card, amount=2)]
    add_arrow_trace(bundle, "1|1:5:0:-:-:1001,1002;2:5:0:-:-:-|200:74:0:-")

    # Florescence takes only own Shoot cards, across piles, and each exhaust
    # grants Feel No Pain block. The generated token gets ID 500 and discards
    # normally, even when the exhaustion count (and damage) is zero.
    florescence = dict(mk_wire_card(1001, "FLORESCENCE", 1, 0), cardType="skill",
                       targetType="self", rarity="rare", keywords=["exhaust"])
    for upgrade, with_shots, result in (
        (0, True, "1|1:4:12:a:1005:500;2:5:0:-:2001:-|200:50:0:101@3@0"),
        (1, True, "1|1:4:12:a:1005:500;2:5:0:-:2001:-|200:41:0:101@3@0"),
        (0, False, "1|1:4:3:a:1005:500;2:5:0:-:2001:-|200:80:0:101@3@0"),
    ):
        bundle, combat = arrow_fixture([(1, 1001), (1, 500)])
        del bundle["events"][0]["combat"]["payload"]["targetId"]
        p1, p2 = combat["players"]
        p1.update(hand=[dict(florescence, upgradeLevel=upgrade), dict(strike, instanceId=1005)],
                  exhaust=[dict(quick, instanceId=1006)], arrows=arrow_slots("retrieved"))
        if with_shots:
            p1["hand"].append(dict(quick, instanceId=1002))
            p1["draw"] = [dict(quick, instanceId=1003)]
            p1["discard"] = [dict(quick, instanceId=1004)]
        p2["hand"] = [dict(quick, instanceId=2001, ownerId=2)]
        combat["allies"][0]["powers"] = [arrow_power(25, "FEEL_NO_PAIN_POWER", 3)]
        add_arrow_trace(bundle, result)

    # Restored copies each carry their own count: base 10*2 and upgraded 13*3.
    the_shot = dict(mk_wire_card(1001, "THE_SHOT", 1, 1), rarity="token", tags=["shoot"])
    bundle, combat = arrow_fixture([(1, 1001), (1, 1002)])
    combat["players"][0].update(
        hand=[dict(the_shot, florescenceExhausted=2),
              dict(the_shot, instanceId=1002, upgradeLevel=1, florescenceExhausted=3)],
        arrows=arrow_slots("retrieved", "retrieved"),
    )
    add_arrow_trace(bundle, "1|1:3:0:aa:-:1001,1002;2:5:0:-:-:-|200:21:0:101@2@1+0")

    bundle, combat = arrow_fixture([(1, 1001)])
    combat["players"][0].update(hand=[the_shot], arrows=arrow_slots("retrieved"))
    add_arrow_trace(bundle, "ERR:step 0: missing Florescence count for card: THE_SHOT")

    # A mid-combat snapshot cannot supply the owner's finished plays, even
    # when there are no arrow slots and the shot would not deal damage.
    bundle, combat = arrow_fixture([(1, 1001)])
    combat["roundNumber"] = 2
    for player in combat["players"]:
        player["turnNumber"] = 2
    combat["players"][0]["hand"] = [melodic]
    add_arrow_trace(bundle, "ERR:step 0: missing combat history for card: MELODIC_SHOT")
    combat["historyStartsAtCombatStart"] = True
    add_arrow_trace(bundle, "ERR:combat history baseline is not at the start of combat")

    bundle, combat = arrow_fixture([(1, 1001)])
    del bundle["events"][0]["combat"]["payload"]["targetId"]
    devil = dict(mk_wire_card(1001, "THE_DEVIL", 1, 0), **skill, rarity="token", keywords=["exhaust"])
    p1, p2 = combat["players"]
    p1.update(hand=[devil], draw=[quick], arrows=arrow_slots("retrieved"))
    combat["allies"][0]["powers"] = [arrow_power(31, "FEEL_NO_PAIN_POWER", 3)]
    add_arrow_trace(bundle, "1|1:5:3:r:-:-;2:5:0:-:-:-|200:80:0:-")

    # The snapshot exhausts only player 1's old hand. The third reservation
    # reshuffles in Dazed; its native max-upgrade level is zero, so it is
    # skipped by Upgrade, then discarded by AutoPlay's Unplayable branch.
    # Upgraded Prolong loses Exhaust; Quick Shot+ hits for 13 without paying.
    prolong = dict(mk_wire_card(1006, "PROLONG", 1, 0), **skill, rarity="uncommon", keywords=["exhaust"])
    dazed = dict(void, modelEntry="DAZED", instanceId=1007)
    fodder = [dict(strike, instanceId=i) for i in (1008, 1009, 1010)]
    p2["hand"] = [dict(quick, instanceId=2001, ownerId=2)]
    combat["allies"][1]["powers"] = [arrow_power(32, "FEEL_NO_PAIN_POWER", 9)]
    p1.update(hand=[devil, *fodder], draw=[dict(quick, instanceId=1005), prolong], discard=[dazed])
    add_arrow_trace(bundle, "1|1:5:15:a:-:1005,1007;2:5:0:-:2001:-|200:70:0:101@3@0")
    p1["hand"][0] = dict(devil, upgradeLevel=1)
    add_arrow_trace(bundle, "1|1:5:12:a:-:1005,1006,1007;2:5:0:-:2001:-|200:67:0:101@3@0")

    # Thinking Ahead may draw only the unreserved third card. Its one-card
    # automatic selection resumes before the already upgraded Quick Shot.
    nested, nested_combat = arrow_fixture([(1, 1001)])
    del nested["events"][0]["combat"]["payload"]["targetId"]
    nested["events"].append({"seqIdx": 1, "actorPlayerId": 1, "kind": "combat",
                             "combat": {"eventType": "resumeAction", "actionId": 0}})
    nested_combat["players"][0].update(
        hand=[dict(devil, upgradeLevel=1), *fodder[:2]],
        draw=[dict(prolong, modelEntry="THINKING_AHEAD"), dict(quick, instanceId=1005), fodder[2]],
        arrows=arrow_slots("retrieved"),
    )
    nested_combat["allies"][0]["powers"] = [arrow_power(31, "FEEL_NO_PAIN_POWER", 3)]
    add_arrow_trace(nested, "1|1:5:9:a:-:1006,1005;2:5:0:-:-:-|200:67:0:101@3@0")

    # If the second slot has an unsupported upgrade, reject even if a
    # lethal first attack would never play it. Base Devil does not upgrade it.
    p1.update(hand=[devil, *fodder[:2]], draw=[dict(strike, baseDamage=6),
              dict(strike, modelEntry="DINGY_DAGGER", instanceId=1007, baseCost=0, baseDamage=7)],
              discard=[])
    combat["enemies"][0].update(currentHp=5, maxHp=5)
    add_arrow_trace(bundle, "0|1:5:6:r:-:-;2:5:0:-:2001:-|200:0:0:-")
    p1["hand"][0] = dict(devil, upgradeLevel=1)
    add_arrow_trace(bundle, "ERR:step 0: unmodeled card upgrade: DINGY_DAGGER")

    # The first hand exhaust can end the fight through Charon's Ashes.
    # No draw reservation (or upgrade) occurs after that.
    p1["relics"] = [{"modelEntry": "CHARONS_ASHES", "rarity": "rare"}]
    p1["draw"].reverse()
    combat["allies"][0]["powers"] = []
    combat["enemies"][0].update(currentHp=3, maxHp=3)
    add_arrow_trace(bundle, "0|1:5:0:r:1009:-;2:5:0:-:2001:-|200:0:0:-")
    bundle["events"] = [{"seqIdx": 0, "kind": "opaqueStep", "opaque": {
        "powerDeltas": [{"creatureId": 200, "entry": "IMPALED_POWER", "delta": 1}],
    }}]
    add_arrow_trace(bundle, "ERR:opaque delta cannot change IMPALED_POWER")

    # Playing Dark Embrace installs the listener. Second Wind explicitly
    # exhausts Dazed despite its Ethereal keyword, so Void is drawn and costs
    # energy immediately; Feel No Pain also sees the one exhaust.
    dark_embrace = dict(mk_wire_card(1001, "DARK_EMBRACE", 1, 2),
                        cardType="power", targetType="self", rarity="rare")
    embrace_power = arrow_power(33, "DARK_EMBRACE_POWER", 1)
    bundle, combat = arrow_fixture([(1, 1001), (1, 1002)])
    for event in bundle["events"]:
        del event["combat"]["payload"]["targetId"]
    combat["players"][0].update(hand=[dark_embrace, dict(second_wind, instanceId=1002), dazed], draw=[void])
    combat["allies"][0]["powers"] = [arrow_power(31, "FEEL_NO_PAIN_POWER", 3)]
    add_arrow_trace(bundle, "1|1:1:8:-:1010:1002;2:5:0:-:-:-|200:80:0:-")

    # An exhaust by player 2 triggers their power but not player 1's.
    bundle, combat = arrow_fixture([(2, 2001)])
    del bundle["events"][0]["combat"]["payload"]["targetId"]
    p1, p2 = combat["players"]
    p1["draw"] = [strike]
    p2.update(hand=[dict(second_wind, instanceId=2001, ownerId=2),
                    dict(dazed, instanceId=2007, ownerId=2)],
              draw=[dict(strike, instanceId=2010, ownerId=2)])
    combat["allies"][0]["powers"] = [embrace_power]
    combat["allies"][1]["powers"] = [dict(embrace_power, instanceId=34)]
    add_arrow_trace(bundle, "1|1:5:0:-:-:-;2:4:5:-:2010:2001|200:80:0:-")

    # Devil exhausts only the two original cards. Their draws take the first
    # two Strikes out of the batch; Devil autoplays the next two, then its own
    # Exhaust draws the fifth Strike.
    bundle, combat = arrow_fixture([(1, 1001)])
    del bundle["events"][0]["combat"]["payload"]["targetId"]
    combat["players"][0].update(hand=[devil, *fodder[:2]],
                                draw=[dict(strike, instanceId=i) for i in range(1010, 1015)])
    combat["allies"][0]["powers"] = [embrace_power, arrow_power(31, "FEEL_NO_PAIN_POWER", 3)]
    add_arrow_trace(bundle, "1|1:5:9:-:1010,1011,1014:1012,1013;2:5:0:-:-:-|200:68:0:-")

    # Flak Cannon's status snapshot holds instances, not their old piles.
    # The first exhaust draws Void; the second still exhausts that Void in Hand.
    bundle, combat = arrow_fixture([(1, 1001)])
    del bundle["events"][0]["combat"]["payload"]["targetId"]
    flak = dict(mk_wire_card(1001, "FLAK_CANNON", 1, 2), rarity="rare", targetType="randomEnemy", baseDamage=8)
    combat["players"][0].update(hand=[flak, dazed], draw=[void, dict(strike, instanceId=1011)])
    combat["allies"][0]["powers"] = [embrace_power, arrow_power(31, "FEEL_NO_PAIN_POWER", 3)]
    add_arrow_trace(bundle, "1|1:2:6:-:1011:1001;2:5:0:-:-:-|200:64:0:-")

    def embrace_round_fixture(rounds: int = 1) -> tuple[dict, dict]:
        bundle, combat = arrow_fixture([])
        combat["enemies"][0].update(modelEntry="CULTIST", monsterMoveId="INCANT")
        bundle["events"] = [{"seqIdx": i, "actorPlayerId": 1, "kind": "endRoundAndRunEnemies"}
                            for i in range(rounds)]
        p1, p2 = combat["players"]
        p1.update(hand=[dazed, dict(dazed, instanceId=1006), fodder[0]],
                  draw=[dict(strike, instanceId=i) for i in range(1010, 1026)])
        p2["hand"] = [dict(dazed, instanceId=2007, ownerId=2)]
        combat["allies"][0]["powers"] = [dict(embrace_power, amount=2)]
        return bundle, combat

    # Two Dazed exhausts at two stacks give four after-flush draws, then the
    # next-turn five. The Strike flushes and the teammate's Dazed doesn't count.
    bundle, combat = embrace_round_fixture()
    after_four = "1|1:3:0:-:1010,1011,1012,1013,1014,1015,1016,1017,1018:1008;2:3:0:-:-:-|200:80:0:-"
    add_arrow_trace(bundle, after_four)

    # The next round flushes all nine and draws only its usual five.
    bundle, combat = embrace_round_fixture(2)
    add_arrow_trace(bundle, "1|1:3:0:-:1019,1020,1021,1022,1023:1008,1010,1011,1012,1013,1014,1015,1016,1017,1018;"
                            "2:3:0:-:-:-|200:80:0:-")

    # One Dazed in hand plus one pending exhaust restored from the snapshot
    # gives the same four draws at the live power amount.
    bundle, combat = embrace_round_fixture()
    del combat["players"][0]["hand"][1]
    combat["allies"][0]["powers"][0]["darkEmbraceEtherealCount"] = 1
    add_arrow_trace(bundle, after_four)

    no_draw = {"instanceId": 35, "modelEntry": "NO_DRAW_POWER", "amount": 1,
               "powerType": "debuff", "stackType": "single"}
    bundle, combat = embrace_round_fixture()
    combat["allies"][0]["powers"].insert(0, no_draw)
    add_arrow_trace(bundle, after_four)

    # If Dark Embrace goes first, No Draw blocks the deferred draw, not the
    # ordinary turn-start five seen in Discard. The blocked count doesn't repeat.
    bundle, combat = embrace_round_fixture(2)
    combat["allies"][0]["powers"].append(no_draw)
    add_arrow_trace(bundle, "1|1:3:0:-:1015,1016,1017,1018,1019:1008,1010,1011,1012,1013,1014;2:3:0:-:-:-|200:80:0:-")

    burning_sticks = {"modelEntry": "BURNING_STICKS", "rarity": "shop"}
    joss_paper = {"modelEntry": "JOSS_PAPER", "rarity": "uncommon"}
    forgotten_soul = {"modelEntry": "FORGOTTEN_SOUL", "rarity": "event"}
    impervious = dict(mk_wire_card(1001, "IMPERVIOUS", 1, 2), **skill,
                      rarity="rare", keywords=["exhaust"], baseBlock=30, gainsBlock=True)

    # Backstab does not consume Sticks. Only the first Havoc's Defend is
    # copied; the discounted Defend+ clone still gives 8 Block and discards.
    bundle, combat = arrow_fixture([(1, 1001), (1, 1002), (1, 1003), (1, 500)])
    for event in bundle["events"][1:]:
        del event["combat"]["payload"]["targetId"]
    combat["players"][0].update(
        relics=[burning_sticks],
        hand=[
            dict(mk_wire_card(1001, "BACKSTAB", 1, 0), rarity="uncommon",
                 baseDamage=11, keywords=["exhaust", "innate"]),
            dict(havoc, instanceId=1002),
            dict(havoc, instanceId=1003),
        ],
        draw=[
            dict(defend, instanceId=1010, upgradeLevel=1, baseBlock=8,
                 energyCostModifiers=[{"type": "relative", "amount": -1}]),
            dict(defend, instanceId=1011),
        ],
    )
    add_arrow_trace(bundle, "1|1:3:21:-:-:1002,1003,500;2:5:0:-:-:-|200:69:0:-")

    # A teammate's exhaust must neither trigger their melted relics nor
    # spend the active owner's relics before that owner's own exhaust.
    bundle, combat = melody_fixture([(2, 2001), (1, 1001)])
    p1, p2 = combat["players"]
    exhaust_relics = [dict(joss_paper, counter=4), burning_sticks, forgotten_soul]
    p1.update(hand=[impervious], draw=[strike], relics=exhaust_relics)
    p2.update(hand=[dict(impervious, instanceId=2001, ownerId=2)],
              draw=[dict(strike, instanceId=2002, ownerId=2)],
              relics=[dict(relic, isMelted=True) for relic in exhaust_relics])
    add_arrow_trace(bundle, "1|1:3:30:-:1002,500:-;2:3:30:-:-:-|200:79:0:-")

    # Joss Paper fills the last hand slot before Burning Sticks generates
    # the copy. The generated-card hook still pays Regalite on overflow.
    bundle, combat = melody_fixture([(1, 1001)])
    combat["players"][0].update(
        hand=[impervious, *(dict(strike, instanceId=i) for i in range(1002, 1011))],
        draw=[dict(strike, instanceId=1011)],
        relics=[dict(joss_paper, counter=4), burning_sticks,
                {"modelEntry": "REGALITE", "rarity": "uncommon"}],
    )
    add_arrow_trace(bundle, "1|1:3:34:-:1002,1003,1004,1005,1006,1007,1008,1009,1010,1011:500;"
                            "2:5:0:-:-:-|200:80:0:-")

    # On v1 replay, a restored used latch survives the round and keyframe.
    # Second Wind exhausts Dazed ordinarily, despite its keyword. No Draw
    # blocks that threshold but doesn't leave it owed on the next exhaust.
    bundle, combat = arrow_fixture([(1, 1001), (1, 1010)])
    bundle["keyframeStride"] = 2
    for event in bundle["events"]:
        del event["combat"]["payload"]["targetId"]
    bundle["events"][1]["seqIdx"] = 2
    bundle["events"].insert(1, dict(escape_round, seqIdx=1))
    combat["enemies"][0].update(modelEntry="CULTIST", monsterMoveId="INCANT")
    combat["players"][0].update(
        hand=[second_wind, dazed],
        draw=[dict(impervious, instanceId=1010), *(dict(strike, instanceId=i) for i in range(1011, 1016))],
        relics=[dict(burning_sticks, counter=1), dict(joss_paper, counter=4)],
    )
    combat["allies"][0]["powers"] = [no_draw]
    add_arrow_trace(bundle, "1|1:1:30:-:1011,1012,1013,1014:1001;2:3:0:-:-:-|200:80:0:-")

    # Two new Ethereal exhausts compound the restored pending count (8)
    # and remainder (1). After No Draw expires, two draws survive the
    # flush and precede the usual five. The pending count doesn't repeat.
    bundle, combat = embrace_round_fixture()
    combat["players"][0]["relics"] = [dict(joss_paper, counter=1, jossPaperEtherealCount=8)]
    combat["allies"][0]["powers"] = [no_draw]
    add_arrow_trace(bundle, "1|1:3:0:-:1010,1011,1012,1013,1014,1015,1016:1008;2:3:0:-:-:-|200:80:0:-")
    bundle["events"].append(dict(escape_round, seqIdx=1))
    add_arrow_trace(bundle, "1|1:3:0:-:1017,1018,1019,1020,1021:1008,1010,1011,1012,1013,1014,1015,1016;"
                            "2:3:0:-:-:-|200:80:0:-")

    # Ethereal Dazed is not a Skill. Defy's Ethereal exhaust does create
    # a copy before flush, while Forgotten Soul hits for both exhausts.
    bundle, combat = embrace_round_fixture()
    defy = dict(mk_wire_card(1006, "DEFY", 1, 1), cardType="skill",
                keywords=["ethereal"], baseBlock=6, gainsBlock=True)
    combat["players"][0].update(hand=[dazed, defy], relics=[burning_sticks, forgotten_soul])
    combat["allies"][0]["powers"] = []
    add_arrow_trace(bundle, "1|1:3:0:-:1010,1011,1012,1013,1014:500;2:3:0:-:-:-|200:78:0:-")

    # Seed 43 selects the second enemy when both are alive. If Charon goes
    # first, that enemy is dead and Soul instead hits the surviving enemy.
    charons_ashes = {"modelEntry": "CHARONS_ASHES", "rarity": "rare"}
    bundle, combat = melody_fixture([(1, 1001)])
    combat["players"][0].update(hand=[impervious], relics=[forgotten_soul, charons_ashes])
    combat["allies"][0]["powers"] = [arrow_power(25, "STRENGTH_POWER", 9)]
    enemy = combat["enemies"][0]
    combat["enemies"].append(dict(enemy, id=201, currentHp=3, maxHp=3, powers=[]))
    add_arrow_trace(bundle, "1|1:3:30:-:-:-;2:5:0:-:-:-|200:77:0:-;201:0:0:-")
    combat["players"][0]["relics"] = [charons_ashes, forgotten_soul]
    add_arrow_trace(bundle, "1|1:3:30:-:-:-;2:5:0:-:-:-|200:76:0:-;201:0:0:-")

    # A dispatch already in progress survives the killing blow. Once the
    # last primary enemy dies, a later threshold draw cannot take a card.
    bundle, combat = melody_fixture([(1, 1001)], hp=3)
    p1 = combat["players"][0]
    paper_ready = dict(joss_paper, counter=4)
    p1.update(hand=[impervious], draw=[strike], relics=[paper_ready, charons_ashes])
    add_arrow_trace(bundle, "0|1:3:30:-:1002:-;2:5:0:-:-:-|200:0:0:-")
    p1["relics"] = [charons_ashes, paper_ready]
    add_arrow_trace(bundle, "0|1:3:30:-:-:-;2:5:0:-:-:-|200:0:0:-")

    abacus = {"modelEntry": "THE_ABACUS", "rarity": "shop"}
    knife = {"modelEntry": "WHITTLING_KNIFE", "rarity": "uncommon"}
    hug = {"modelEntry": "BIIIG_HUG", "rarity": "ancient"}
    trance = dict(mk_wire_card(1003, "BATTLE_TRANCE", 1, 0), **skill, rarity="uncommon")
    shrug = dict(shrug, instanceId=1001)

    # An ordinary draw from a nonempty pile does not start a recycle.
    bundle, combat = melody_fixture([(1, 1001)])
    p1, p2 = combat["players"]
    p1.update(hand=[shrug], draw=[strike], discard=[defend], relics=[abacus, knife, hug])
    add_arrow_trace(bundle, "1|1:4:8:-:1002:1003,1001;2:5:0:-:-:-|200:80:0:-")

    # Recycle grants its owner's unpowered block and Aim before the next shot.
    # A teammate's copies don't fire. Melted copies don't fire either.
    bundle, combat = melody_fixture([(1, 1001), (1, 1003)])
    bundle["events"][1]["combat"]["payload"]["targetId"] = 200
    p1, p2 = combat["players"]
    p1.update(hand=[shrug, dict(quick, instanceId=1003)], discard=[strike],
              arrows=arrow_slots("retrieved"), relics=[abacus, knife])
    p2["relics"] = [abacus, knife, hug]
    add_arrow_trace(bundle, "1|1:4:14:a:1002:1001,1003;2:5:0:-:-:-|200:65:0:101@3@0")
    p1["relics"] = [dict(relic, isMelted=True) for relic in p1["relics"]]
    add_arrow_trace(bundle, "1|1:4:8:a:1002:1001,1003;2:5:0:-:-:-|200:70:0:101@3@0")

    # Recycle creates a real Soot through the general generation hook.
    # Seed 43 puts its instance after the sole recycled card.
    bundle, combat = melody_fixture([(1, 1003)])
    combat["players"][0].update(hand=[trance], discard=[strike],
                                relics=[hug, {"modelEntry": "REGALITE", "rarity": "uncommon"}])
    add_arrow_trace(bundle, "1|1:5:4:-:1002,500:1003;2:5:0:-:-:-|200:80:0:-")

    # An autoplay reserve still recycles under No Draw, without counting as a draw.
    bundle, combat = melody_fixture([(1, 1001)])
    combat["players"][0].update(hand=[havoc], discard=[defend], relics=[abacus])
    combat["allies"][0]["powers"] = [no_draw, arrow_power(36, "SPEEDSTER_POWER", 3)]
    add_arrow_trace(bundle, "1|1:4:11:-:-:1001;2:5:0:-:-:-|200:80:0:-")

    # Soot increases the batch beyond the two cards available before recycling.
    bundle, combat = melody_fixture([(1, 1001)])
    combat["players"][0].update(hand=[devil, *fodder], draw=[strike],
                                discard=[dict(strike, instanceId=1004)], relics=[hug])
    add_arrow_trace(bundle, "1|1:5:0:-:-:1002,1004,500;2:5:0:-:-:-|200:68:0:-")

    # Actual Speedster play, then two draws kill both targets. Strength is
    # irrelevant; the first target blocks one point and the third card stays put.
    speedster = dict(mk_wire_card(1001, "SPEEDSTER", 1, 2), cardType="power",
                     rarity="uncommon", targetType="self")
    bundle, combat = melody_fixture([(1, 1001), (1, 1003)], hp=5)
    combat["enemies"][0]["block"] = 1
    combat["enemies"].append(dict(combat["enemies"][0], id=201, currentHp=3, maxHp=3, block=0))
    combat["players"][0].update(hand=[speedster, trance],
                                draw=[dict(strike, instanceId=i) for i in range(1010, 1013)])
    combat["allies"][0]["powers"] = [arrow_power(31, "STRENGTH_POWER", 9)]
    add_arrow_trace(bundle, "0|1:3:0:-:1010,1011:-;2:5:0:-:-:-|200:0:0:-;201:0:0:-")

    # An ordinary opening-hand draw does not fire Speedster.
    bundle, combat = melody_fixture([(1, 1001)])
    bundle["events"].append(dict(escape_round, seqIdx=1))
    combat["enemies"][0].update(modelEntry="CULTIST", monsterMoveId="INCANT")
    combat["players"][0].update(hand=[speedster], draw=[dict(strike, instanceId=1010)])
    add_arrow_trace(bundle, "1|1:3:0:-:1010:-;2:3:0:-:-:-|200:80:0:-")

    snecko = {"modelEntry": "SNECKO_SKULL", "rarity": "common"}
    accelerant = dict(mk_wire_card(1001, "ACCELERANT", 1, 1, 1), cardType="power",
                      targetType="self", rarity="uncommon")

    # Accelerant+ and a living teammate contribute three extra ticks: 10+9+8+7.
    # The poisoned Cultist's own Accelerant is not an opposing contribution.
    bundle, combat = melody_fixture([(1, 1001)])
    bundle["events"].append(dict(escape_round, seqIdx=1))
    combat["players"][0]["hand"] = [accelerant]
    combat["allies"][1]["powers"] = [arrow_power(36, "ACCELERANT_POWER", 1)]
    combat["enemies"][0].update(modelEntry="CULTIST", monsterMoveId="INCANT", powers=[
        arrow_power(34, "POISON_POWER", 10, powerType="debuff"),
        arrow_power(35, "ACCELERANT_POWER", 9),
    ])
    add_arrow_trace(bundle, "1|1:3:0:-:-:-;2:3:0:-:-:-|200:46:0:-")

    # A living pet counts in place of the teammate; the dead teammate's seven
    # stacks do not count even when present in a restored snapshot.
    combat["allies"][1].update(currentHp=0, powers=[arrow_power(36, "ACCELERANT_POWER", 7)])
    combat["allies"].append({
        "id": 190, "modelEntry": "OSTY", "modelCategory": "MONSTER", "side": "player",
        "petOwnerId": 1, "currentHp": 3, "maxHp": 7,
        "powers": [arrow_power(37, "ACCELERANT_POWER", 1)],
    })
    add_arrow_trace(bundle, "1|1:3:0:-:-:-;2:5:0:-:-:-|200:46:0:-")

    # Envenom+ gives two Poison on a real Strike; Snecko increases it to three.
    envenom = dict(mk_wire_card(1001, "ENVENOM", 1, 2, 1), cardType="power",
                   targetType="self", rarity="rare")
    bundle, combat = melody_fixture([(1, 1001), (1, 1002)])
    bundle["events"][1]["combat"]["payload"]["targetId"] = 200
    bundle["events"].append(dict(escape_round, seqIdx=2))
    combat["enemies"][0].update(modelEntry="CULTIST", monsterMoveId="INCANT")
    combat["players"][0].update(hand=[envenom, strike], relics=[snecko])
    add_arrow_trace(bundle, "1|1:3:0:-:1002:-;2:3:0:-:-:-|200:71:0:-")

    # Concoct+ gives the teammate four Poison on their first Strike. The
    # caster's Snecko is irrelevant, and the recycled Strike adds no Poison
    # after the opposing side has ended: 80 - 6 - 4 - 6 - 3 = 61.
    concoct = dict(mk_wire_card(1001, "CONCOCT", 1, 0, 1), cardType="skill",
                   targetType="anyAlly", rarity="uncommon")
    bundle, combat = arrow_fixture([(1, 1001), (2, 2001)])
    bundle["events"][0]["combat"]["payload"]["targetId"] = 102
    bundle["events"].extend([dict(escape_round, seqIdx=2),
                             dict(bundle["events"][1], seqIdx=3), dict(escape_round, seqIdx=4)])
    combat["enemies"][0].update(modelEntry="CULTIST", monsterMoveId="INCANT")
    p1, p2 = combat["players"]
    p1.update(hand=[concoct], relics=[snecko])
    p2["hand"] = [dict(strike, instanceId=2001, ownerId=2)]
    add_arrow_trace(bundle, "1|1:3:0:-:1001:-;2:3:0:-:2001:-|200:61:0:-")

    # Fumes+ first applies three Poison at the owner's next start; with Snecko
    # the second enemy takes four at its next start. Artifact protects the first.
    fumes = dict(mk_wire_card(1001, "NOXIOUS_FUMES", 1, 1, 1), cardType="power",
                 targetType="self", rarity="uncommon")
    bundle, combat = melody_fixture([(1, 1001)])
    bundle["events"].extend([dict(escape_round, seqIdx=1), dict(escape_round, seqIdx=2)])
    enemy = combat["enemies"][0]
    enemy.update(modelEntry="CULTIST", monsterMoveId="INCANT", powers=[arrow_power(35, "ARTIFACT_POWER", 1)])
    combat["enemies"].append(dict(enemy, id=201, powers=[]))
    combat["players"][0].update(hand=[fumes], relics=[snecko])
    add_arrow_trace(bundle, "1|1:3:0:-:-:-;2:3:0:-:-:-|200:80:0:-;201:76:0:-")

    # Corrosive Wave+ applies 3 Poison per actual draw, boosted to 4 by Snecko
    # through the shared command. Artifact blocks one target's application.
    wave = dict(mk_wire_card(1001, "CORROSIVE_WAVE", 1, 1, 1), **skill, rarity="rare")
    bundle, combat = melody_fixture([(1, 1001), (1, 1003)])
    bundle["events"].append(dict(escape_round, seqIdx=2))
    enemy = combat["enemies"][0]
    enemy.update(modelEntry="CULTIST", monsterMoveId="INCANT")
    combat["enemies"].append(dict(enemy, id=201, powers=[]))
    enemy["powers"] = [arrow_power(35, "ARTIFACT_POWER", 1)]
    combat["players"][0].update(hand=[wave, dict(shrug, instanceId=1003)], relics=[snecko],
                                draw=[dict(strike, instanceId=i) for i in range(1010, 1016)])
    add_arrow_trace(bundle, "1|1:3:0:-:1011,1012,1013,1014,1015:1001,1003,1010;"
                            "2:3:0:-:-:-|200:80:0:-;201:76:0:-")

    # Soot generation can end combat through Smokestack before the requested
    # draw or a subsequent relic's block gain. Moving Abacus first gains it.
    bundle, combat = melody_fixture([(1, 1001)], hp=3)
    p1 = combat["players"][0]
    p1.update(hand=[shrug], discard=[strike], relics=[hug, abacus])
    combat["allies"][0]["powers"] = [arrow_power(31, "SMOKESTACK_POWER", 3)]
    add_arrow_trace(bundle, "0|1:4:8:-:-:-;2:5:0:-:-:-|200:0:0:-")
    p1["relics"] = [abacus, hug]
    add_arrow_trace(bundle, "0|1:4:14:-:-:-;2:5:0:-:-:-|200:0:0:-")

    def add_razor_tooth_vectors() -> None:
        razor = {"modelEntry": "RAZOR_TOOTH", "rarity": "rare"}
        ironclad_strike = dict(mk_wire_card(1002, "STRIKE_IRONCLAD", 1, 1),
                               rarity="basic", baseDamage=6, tags=["strike"])

        def fixture(plays: list[tuple[int, int]], *, hp: int = 80) -> tuple[dict, dict]:
            bundle, combat = arrow_fixture(plays, hp=hp)
            combat["enemies"][0].update(modelEntry="CULTIST", monsterMoveId="INCANT")
            combat["players"][0]["relics"] = [razor]
            return bundle, combat

        def replay_next_round(bundle: dict) -> None:
            events = bundle["events"]
            events.extend([dict(escape_round, seqIdx=len(events)),
                           dict(events[0], seqIdx=len(events) + 1)])

        # Upgrade only after the six-damage hit. On redraw, that exact
        # instance hits for nine; the other copy of the same card still hits for six.
        bundle, combat = fixture([(1, 1002)])
        combat["players"][0].update(hand=[ironclad_strike], draw=[dict(ironclad_strike, instanceId=1003)])
        add_arrow_trace(bundle, "1|1:4:0:-:-:1002;2:5:0:-:-:-|200:74:0:-")
        replay_next_round(bundle)
        add_arrow_trace(bundle, "1|1:2:0:-:1003:1002;2:3:0:-:-:-|200:65:0:-")
        separate_copy = copy.deepcopy(bundle["events"][0])
        separate_copy["seqIdx"] = 3
        separate_copy["combat"]["payload"]["cardId"] = 1003
        bundle["events"].append(separate_copy)
        add_arrow_trace(bundle, "1|1:1:0:-:-:1002,1003;2:3:0:-:-:-|200:59:0:-")

        # The first base Strike can also end combat before an upgrade is applied.
        bundle, combat = fixture([(1, 1002)], hp=6)
        combat["players"][0]["hand"] = [ironclad_strike]
        add_arrow_trace(bundle, "0|1:4:0:-:-:-;2:5:0:-:-:-|200:0:0:-")

        # A melted relic and a card already at max level leave both hits unchanged.
        for card, melted, hp in ((ironclad_strike, True, 68),
                                 (dict(ironclad_strike, upgradeLevel=1, baseDamage=9), False, 62)):
            bundle, combat = fixture([(1, 1002)])
            combat["players"][0].update(hand=[card], relics=[dict(razor, isMelted=melted)])
            replay_next_round(bundle)
            add_arrow_trace(bundle, f"1|1:2:0:-:-:1002;2:3:0:-:-:-|200:{hp}:0:-")

        bundle, combat = fixture([(2, 2001)])
        combat["players"][1]["hand"] = [dict(ironclad_strike, instanceId=2001, ownerId=2)]
        replay_next_round(bundle)
        add_arrow_trace(bundle, "1|1:3:0:-:-:-;2:2:0:-:-:2001|200:68:0:-")

        # Inflame remains a Power: it applies two Strength and leaves no card
        # in discard. The following base Strike therefore hits for eight.
        bundle, combat = fixture([(1, 1001), (1, 1002)])
        del bundle["events"][0]["combat"]["payload"]["targetId"]
        combat["players"][0]["hand"] = [
            dict(mk_wire_card(1001, "INFLAME", 1, 1), rarity="uncommon"), ironclad_strike]
        add_arrow_trace(bundle, "1|1:3:0:-:-:1002;2:5:0:-:-:-|200:72:0:-")

        # A Skill also changes only its later play: Defend goes from five to eight Block.
        bundle, combat = fixture([(1, 1001)])
        del bundle["events"][0]["combat"]["payload"]["targetId"]
        combat["players"][0]["hand"] = [
            dict(mk_wire_card(1001, "DEFEND_IRONCLAD", 1, 1), rarity="basic", baseBlock=5)]
        add_arrow_trace(bundle, "1|1:4:5:-:-:1001;2:5:0:-:-:-|200:80:0:-")
        replay_next_round(bundle)
        add_arrow_trace(bundle, "1|1:2:8:-:-:1001;2:3:0:-:-:-|200:80:0:-")

        # Lost Lute auto-plays Strike without exhausting it. That nested play
        # hits for six but upgrades the card, so its next manual play hits for nine.
        bundle, combat = fixture([(1, 1001), (1, 1002)])
        del bundle["events"][0]["combat"]["payload"]["targetId"]
        bundle["events"][1]["seqIdx"] = 2
        bundle["events"].insert(1, dict(escape_round, seqIdx=1))
        combat["historyStartsAtCombatStart"] = True
        combat["allies"][0]["powers"] = [lute_power]
        combat["players"][0].update(hand=[cho_ki], draw=[ironclad_strike])
        add_arrow_trace(bundle, "1|1:2:0:-:1001:1002;2:3:0:-:-:-|200:65:0:-")

    add_razor_tooth_vectors()

    wire_event_templates = [
        lambda idx: {"seqIdx": idx, "actorPlayerId": 1, "kind": "combat", "combat": {"eventType": "gameAction", "playerId": 1, "payload": {"type": "playCard", "cardId": 1001, "targetId": 200}}},
        lambda idx: {"seqIdx": idx, "actorPlayerId": 1, "kind": "combat", "combat": {"eventType": "gameAction", "playerId": 1, "payload": {"type": "playCard", "cardId": 1002, "targetId": 200}}},
        lambda idx: {"seqIdx": idx, "actorPlayerId": 1, "kind": "combat", "combat": {"eventType": "gameAction", "playerId": 1, "payload": {"type": "playCard", "cardId": 1003, "targetId": None}}},
        lambda idx: {"seqIdx": idx, "actorPlayerId": 1, "kind": "combat", "combat": {"eventType": "gameAction", "playerId": 1, "payload": {"type": "playCard", "cardId": 1004, "targetId": 200}}},
        lambda idx: {"seqIdx": idx, "actorPlayerId": 2, "kind": "combat", "combat": {"eventType": "gameAction", "playerId": 2, "payload": {"type": "playCard", "cardId": 2001, "targetId": 200}}},
        lambda idx: {"seqIdx": idx, "actorPlayerId": 2, "kind": "combat", "combat": {"eventType": "gameAction", "playerId": 2, "payload": {"type": "playCard", "cardId": 2002, "targetId": None}}},
        lambda idx: {"seqIdx": idx, "actorPlayerId": 2, "kind": "combat", "combat": {"eventType": "gameAction", "playerId": 2, "payload": {"type": "playCard", "cardId": 2003, "targetId": 200}}},
        lambda idx: {"seqIdx": idx, "actorPlayerId": 2, "kind": "combat", "combat": {"eventType": "gameAction", "playerId": 2, "payload": {"type": "playCard", "cardId": 2004, "targetId": 200}}},
        lambda idx: {"seqIdx": idx, "actorPlayerId": 1, "kind": "combat", "combat": {"eventType": "gameAction", "playerId": 1, "payload": {"type": "usePotion", "slotIdx": 0, "targetId": 200}}},
        lambda idx: {"seqIdx": idx, "actorPlayerId": 1, "kind": "combat", "combat": {"eventType": "gameAction", "playerId": 1, "payload": {"type": "discardPotion", "slotIdx": 1}}},
        lambda idx: {"seqIdx": idx, "actorPlayerId": 1, "kind": "endRoundAndRunEnemies"},
        lambda idx: {"seqIdx": idx, "actorPlayerId": 1, "kind": "opaqueStep", "opaque": {"label": "RAND", "hpDeltas": [{"id": 200, "delta": -3}], "blockDeltas": [{"id": 101, "delta": 4}], "energyDeltas": [{"id": 1, "delta": 1}], "starsDeltas": [{"id": 2, "delta": 2}]}},
        lambda idx: {"seqIdx": idx, "actorPlayerId": 1, "kind": "runSync", "runSync": {"type": "rewardPick", "goldGain": 15}},
    ]
    for _ in range(56):
        rseed = rng.randrange(1 << 54, 1 << 64)  # Always test 64-bit string precision (> 2^53)
        cseed = rng.randrange(0, 1 << 64)
        enemy = rng.choice(["COOP_GUARDIAN", "CULTIST"])
        ehp = rng.choice([24, 34, 55, 80, 110])
        eblk = rng.choice([0, 0, 5, 10])
        art_amt = rng.choice([0, 0, 1, 2])
        pows = [{"instanceId": 15, "modelEntry": "ARTIFACT_POWER", "powerType": "buff", "stackType": "counter", "allowNegative": False, "amount": art_amt}] if art_amt > 0 else []
        pots = rng.sample(["FIRE_POTION", "BLOCK_POTION", "STRENGTH_POTION", "ENERGY_POTION", "VULNERABLE_POTION"], k=2)
        stride = rng.randint(1, 4)
        n_ev = rng.randint(1, 8)
        evs = [rng.choice(wire_event_templates)(idx) for idx in range(n_ev)]
        b = mk_wire_bundle(rseed, cseed, enemy, ehp, eblk, pows, pots, evs, stride=stride)
        rows.append("TRACE_JSON\t" + json.dumps(b, separators=(",", ":")))

    rows.extend(vector for vector, _ in FIXED_VECTORS)
    return rows


Expected = str | dict[str, int | str]


def lifecycle_vectors() -> list[tuple[str, Expected]]:
    rows: list[tuple[str, Expected]] = []

    def add(expected: str, *, mode=0, p_hp=80, p_block=0, p_powers="", orbs="",
            e_hp=40, e_block=0, e_powers="", actions="", relics="", capacity=None, osty=False,
            hand=None, second_hp=None) -> None:
        fields = ("TURN_LIFECYCLE", mode, p_hp, p_block, p_powers, orbs,
                  e_hp, e_block, e_powers, actions)
        if hand is not None:
            fields += (relics, 3 if capacity is None else capacity, "osty" if osty else "-",
                       hand, "-" if second_hp is None else second_hp, "phase")
        elif capacity is not None:
            fields += (relics, capacity)
        if osty and hand is None:
            fields += ("osty",)
        rows.append(("\t".join(map(str, fields)), expected))

    def rounds(n: int) -> str:
        return ";".join(["END_ROUND"] * n)

    # 10 duration cases: PowerCmd applies a skip to newly inflicted player debuffs
    # on the enemy turn, but stacking does not reapply the skip.
    for initial, hp_by_round in (("", (75, 68)), ("VULNERABLE_POWER:1", (73, 66))):
        for n, hp in enumerate(hp_by_round, 1):
            add(f"{hp},0,3,VULNERABLE_POWER:1:0|40,0,1,-|-", mode=1,
                p_powers=initial, actions=rounds(n))
    for initial in ("", "WEAK_POWER:1,FRAIL_POWER:1"):
        for n in (1, 2):
            add("80,0,3,WEAK_POWER:1:0;FRAIL_POWER:1:0|40,0,1,-|-", mode=3,
                p_powers=initial, actions=rounds(n))
    add("80,0,3,-|40,0,1,VULNERABLE_POWER:1:0|-", actions="P_VULN:2;END_ROUND")
    # PowerModel.GetTypeForAmount treats removing a debuff as a buff.
    add("80,0,3,-|40,0,1,VULNERABLE_POWER:1:0;ARTIFACT_POWER:1:0|-",
        e_powers="VULNERABLE_POWER:2,ARTIFACT_POWER:1", actions="P_VULN:-1")

    # 8 Poison cases: PoisonPower.Trigger bypasses block and only decrements on survival.
    # Ordinary death cleanup removes Poison instead of leaving the last count.
    poison = "POISON_POWER:3"
    retained_block = poison + ",BARRICADE_POWER:1"
    add("80,0,3,POISON_POWER:3:0|40,0,1,-|-", p_powers=poison)
    add("80,0,3,-|40,0,1,POISON_POWER:3:0|-", e_powers=poison)
    for n, p_hp, e_hp, amount in ((1, 77, 37, 2), (2, 75, 35, 1)):
        powers = f"POISON_POWER:{amount}:0;BARRICADE_POWER:1:0"
        add(f"{p_hp},5,3,{powers}|40,0,1,-|-",
            p_block=5, p_powers=retained_block, actions=rounds(n))
        add(f"80,0,3,-|{e_hp},5,1,{powers}|-",
            e_block=5, e_powers=retained_block, actions=rounds(n))
    add("0,0,3,-|40,0,0,-|-", p_hp=3, p_powers=poison, actions=rounds(1))
    add("80,0,3,-|0,0,0,-|-", mode=1, e_hp=3, e_powers=poison, actions=rounds(1))

    # Cap at two ticks despite four extra triggers. Buffer cancels the first HP
    # loss without preventing the Poison decrement; the second hit bypasses Block.
    add("80,0,3,ACCELERANT_POWER:4:0|39,7,1,-|-", e_block=7,
        p_powers="ACCELERANT_POWER:4", e_powers="POISON_POWER:2,BUFFER_POWER:1", actions="E_START")
    # The first of the frozen ticks kills; Block stays and death cleans up powers.
    add("80,0,3,ACCELERANT_POWER:4:0|0,7,0,-|-", e_hp=3, e_block=7,
        p_powers="ACCELERANT_POWER:4", e_powers=poison + ",ENVENOM_POWER:2", actions="E_START")

    # Neither a fully blocked attack nor unpowered HP loss triggers Envenom.
    add("80,0,3,ENVENOM_POWER:2:0|34,0,1,-|-", p_powers="ENVENOM_POWER:2",
        e_block=6, actions="P_STRIKE;P_UNPOW")
    # Envenom follows the HP loss to Osty, not the initially targeted player.
    # Osty starts at 7, takes 6, grows by 2, then loses 1 to Poison.
    add("80,0,3,-|40,0,1,ENVENOM_POWER:1:0|-|3|2:9", e_powers="ENVENOM_POWER:1",
        relics="PHYLACTERY_UNBOUND", capacity=3, osty=True, actions="OPEN;E_STRIKE;P_START")
    # Artifact absorbs the first application; the second stacks on existing
    # Poison and gets the same Snecko bonus as a new application.
    add("80,0,3,ENVENOM_POWER:2:0|28,0,1,POISON_POWER:6:0|-|3", p_powers="ENVENOM_POWER:2",
        e_powers=poison + ",ARTIFACT_POWER:1", relics="SNECKO_SKULL", capacity=3, actions="P_STRIKE;P_STRIKE")
    # Fumes waits for the owner to participate. It adds three to the two
    # remaining Poison stacks, with no bonus from a melted Snecko.
    add("80,0,3,NOXIOUS_FUMES_POWER:3:0|37,0,1,POISON_POWER:5:0|-|3", p_powers="NOXIOUS_FUMES_POWER:3",
        e_powers=poison, relics="melted:SNECKO_SKULL", capacity=3, actions="E_START;P_START")
    # Earlier lethal Poison removes its owner's Fumes before that listener's slot.
    add("0,0,3,-|40,0,0,-|-", p_hp=3, p_powers=poison + ",NOXIOUS_FUMES_POWER:3", actions="P_START")

    # 8 Doom cases: DoomPower.BeforeSideTurnEnd executes after the attack, at HP <=
    # stacks. CreatureCmd.Kill removes ordinary powers without consuming block.
    doom = "DOOM_POWER:10:0;BARRICADE_POWER:1:0"
    for e_hp, final_enemy, vuln_skip in (
        (9, "0,7,0,-", 1), (10, "0,7,0,-", 1),
        (11, f"11,7,1,{doom}", 0), (12, f"12,7,1,{doom}", 0),
    ):
        setup = dict(e_hp=e_hp, e_block=7, e_powers="DOOM_POWER:10,BARRICADE_POWER:1")
        add(f"80,0,3,-|{e_hp},7,1,{doom}|-", **setup)
        add(f"75,0,3,VULNERABLE_POWER:1:{vuln_skip}|{final_enemy}|-",
            **setup, mode=1, actions=rounds(1))

    # 8 Thorns cases: BeforeDamageReceived retaliates against powered attacks only,
    # and its Unpowered damage does not bypass block.
    thorns = "THORNS_POWER:4"
    for block, struck_hp in ((0, 76), (3, 79), (4, 80)):
        add(f"{struck_hp},0,3,-|34,0,1,THORNS_POWER:4:0|-",
            p_block=block, e_powers=thorns, actions="P_STRIKE")
        add(f"80,{block},3,-|34,0,1,THORNS_POWER:4:0|-",
            p_block=block, e_powers=thorns, actions="P_UNPOW")
    # Thorns can kill the attacker before block/HP loss, but the damage already
    # computed for that hit still resolves.
    add("0,0,3,-|34,0,0,THORNS_POWER:4:0|-", p_hp=3, e_powers=thorns, actions="P_STRIKE")
    # The enemy's move continues after the lethal reflection, but PowerCmd.Apply
    # refuses its follow-up Vulnerable once no enemies are left.
    add("75,0,3,THORNS_POWER:4:0|0,0,0,-|-", mode=1, p_powers=thorns, e_hp=4, actions=rounds(1))

    # 8 Plating cases: end-of-own-turn block is Unpowered; own-turn-start decay
    # skips round 1. The headless fixture starts at the first player action.
    for n, hp, powers in (
        (0, 80, "PLATING_POWER:3:0;DEXTERITY_POWER:5:0;FRAIL_POWER:1:0"),
        (1, 78, "PLATING_POWER:2:0;DEXTERITY_POWER:5:0;VULNERABLE_POWER:1:0"),
        (2, 73, "PLATING_POWER:1:0;DEXTERITY_POWER:5:0;VULNERABLE_POWER:1:0"),
        (3, 67, "DEXTERITY_POWER:5:0;VULNERABLE_POWER:1:0"),
    ):
        add(f"{hp},0,3,{powers}|40,0,1,-|-", mode=1,
            p_powers="PLATING_POWER:3,DEXTERITY_POWER:5,FRAIL_POWER:1", actions=rounds(n))
    for n, block, amount in ((0, 0, 3), (1, 3, 3), (2, 2, 2), (3, 1, 1)):
        add(f"80,0,3,-|40,{block},1,PLATING_POWER:{amount}:0|-",
            e_powers="PLATING_POWER:3", actions=rounds(n))

    # 6 Ritual cases: RitualPower.AfterApplied only marks a new enemy application.
    for n, hp, powers in (
        (0, 80, "-"),
        (1, 80, "RITUAL_POWER:2:0"),
        (2, 76, "RITUAL_POWER:2:0;STRENGTH_POWER:2:0"),
        (3, 70, "RITUAL_POWER:2:0;STRENGTH_POWER:4:0"),
    ):
        add(f"{hp},0,3,-|40,0,1,{powers}|-", mode=2, actions=rounds(n))
    for n, hp, strength in ((1, 80, 3), (2, 73, 6)):
        add(f"{hp},0,3,-|40,0,1,RITUAL_POWER:3:0;STRENGTH_POWER:{strength}:0|-",
            mode=2, e_powers="RITUAL_POWER:1", actions=rounds(n))

    # 12 orb cases: Dark accumulates into base evoke; Plasma ignores Focus and
    # cannot trigger after a lethal player-end passive prevents a new round.
    add("80,0,3,-|40,0,1,-|dark:6:6", orbs="dark")
    add("80,0,3,-|40,0,1,-|dark:6:12", orbs="dark", actions=rounds(1))
    add("80,0,3,FOCUS_POWER:2:0|40,0,1,-|dark:3:20",
        orbs="dark:3:10", p_powers="FOCUS_POWER:2", actions=rounds(2))
    add("80,0,3,FOCUS_POWER:-9:0|40,0,1,-|dark:6:6",
        orbs="dark", p_powers="FOCUS_POWER:-9", actions=rounds(2))
    add("80,0,3,-|40,0,1,-|plasma:1:2", orbs="plasma")
    add("80,0,4,FOCUS_POWER:2:0|40,0,1,-|plasma:1:2",
        orbs="plasma", p_powers="FOCUS_POWER:2", actions=rounds(2))
    add("80,0,6,FOCUS_POWER:-9:0|40,0,1,-|plasma:3:9",
        orbs="plasma:3:9", p_powers="FOCUS_POWER:-9", actions=rounds(1))
    add("80,0,3,FOCUS_POWER:2:0|39,0,1,-|lightning:3:8",
        orbs="lightning", p_powers="FOCUS_POWER:2", e_block=4, actions=rounds(1))
    add("79,0,3,FOCUS_POWER:2:0;VULNERABLE_POWER:1:0|40,0,1,-|frost:2:5",
        mode=1, orbs="frost", p_powers="FOCUS_POWER:2", actions=rounds(1))
    add("80,0,3,-|33,0,1,-|glass:2:8", orbs="glass", actions=rounds(2))
    add("80,0,3,FOCUS_POWER:-4:0|40,0,1,-|glass:4:8",
        orbs="glass", p_powers="FOCUS_POWER:-4", actions=rounds(1))
    add("80,2,3,-|0,0,0,-|plasma:1:2;dark:6:12;frost:2:5;lightning:3:8;glass:3:8",
        mode=1, orbs="plasma,dark,frost,lightning,glass", e_hp=3, actions=rounds(1))

    # First player-side turn only: relic acquisition order affects overflow.
    lightning = ";".join(["lightning:3:8"] * 3)
    add(f"80,0,4,-|40,0,1,-|{lightning}|6", actions="E_START;P_START",
        relics="LANTERN,RUNIC_CAPACITOR,INFUSED_CORE", capacity=3)
    add(f"80,0,3,-|28,0,1,-|{lightning}|6", actions="P_START;END_ROUND",
        relics="LANTERN,RUNIC_CAPACITOR,INFUSED_CORE", capacity=3)
    add("80,0,3,-|40,0,1,-|-|10", actions="P_START", capacity=9,
        relics="melted:LANTERN,RUNIC_CAPACITOR,melted:INFUSED_CORE")
    add(f"80,5,5,-|31,0,1,-|{lightning}|6", actions="P_START", capacity=3,
        orbs="lightning,plasma,frost", relics="INFUSED_CORE,RUNIC_CAPACITOR")
    add(f"80,0,4,-|40,0,1,-|plasma:1:2;{lightning}|6", actions="P_START", capacity=3,
        orbs="plasma", relics="RUNIC_CAPACITOR,INFUSED_CORE")
    add("80,0,3,FOCUS_POWER:-20:0|37,0,1,-|lightning:3:8;lightning:3:8|3",
        actions="P_START;P_EVOKE;END_ROUND", capacity=3, p_powers="FOCUS_POWER:-20", relics="INFUSED_CORE")
    add("80,0,3,NO_ENERGY_GAIN_POWER:1:0|40,0,1,-|plasma:1:2|3",
        actions="P_START", capacity=3, orbs="plasma", p_powers="NO_ENERGY_GAIN_POWER:1", relics="LANTERN")
    add("80,0,4,-|40,0,1,-|plasma:1:2|3",
        actions="P_START;END_ROUND", capacity=3, orbs="plasma", p_powers="NO_ENERGY_GAIN_POWER:1", relics="LANTERN")
    add("80,0,4,-|40,0,1,NO_ENERGY_GAIN_POWER:1:0|-|3",
        actions="P_START", capacity=3, e_powers="NO_ENERGY_GAIN_POWER:1", relics="LANTERN")
    # Akabeko applies eight Vigor only at the owner's first turn start.
    add("80,0,3,VIGOR_POWER:8:0|40,0,1,-|-|3", actions="E_START;P_START", relics="AKABEKO", capacity=3)
    add("80,0,3,VIGOR_POWER:10:0|40,0,1,-|-|3", actions="OPEN", p_powers="VIGOR_POWER:2",
        relics="AKABEKO", capacity=3)
    add("80,0,3,VIGOR_POWER:8:0|40,0,1,-|-|3", actions="OPEN;END_ROUND", relics="AKABEKO", capacity=3)
    add("80,0,3,-|40,0,1,-|-|3", actions="OPEN", relics="melted:AKABEKO", capacity=3)
    # The physical first slot, not the first orb eligible for the current phase.
    add("80,0,3,-|30,0,1,-|glass:2:8;lightning:3:8|3",
        orbs="glass,lightning", actions=rounds(1), relics="GOLD_PLATED_CABLES", capacity=3)
    add("80,0,5,-|36,0,1,-|plasma:1:2;glass:3:8|3",
        orbs="plasma,glass", actions=rounds(1), relics="GOLD_PLATED_CABLES", capacity=3)
    add("80,0,3,-|36,0,1,-|glass:3:8|3",
        orbs="glass", actions=rounds(1), relics="melted:GOLD_PLATED_CABLES", capacity=3)
    add("80,0,3,FOCUS_POWER:-3:0|39,0,1,-|glass:3:8|3",
        orbs="glass", p_powers="FOCUS_POWER:-3", actions=rounds(1), relics="GOLD_PLATED_CABLES", capacity=3)
    # Real room entry and before-combat callbacks, not damage modifiers or replay of preloaded state.
    add("80,10,3,STRENGTH_POWER:1:0;DEXTERITY_POWER:1:0|30,0,1,VULNERABLE_POWER:1:0|-|3",
        actions="OPEN;P_STRIKE", relics="VAJRA,ODDLY_SMOOTH_STONE,ANCHOR,BAG_OF_MARBLES", capacity=3)
    add("80,0,3,-|34,0,1,-|-|3", actions="P_STRIKE", relics="VAJRA", capacity=3)
    add("80,4,3,FRAIL_POWER:1:0;DEXTERITY_POWER:5:0|34,0,1,-|-|3",
        actions="OPEN;P_STRIKE", relics="melted:VAJRA,melted:ANCHOR,FAKE_ANCHOR,BAG_OF_MARBLES",
        p_powers="FRAIL_POWER:1,DEXTERITY_POWER:5", e_powers="ARTIFACT_POWER:1", capacity=3)
    add("80,0,3,-|40,0,1,WEAK_POWER:1:0;POISON_POWER:4:0|-|3", actions="OPEN", capacity=3,
        relics="RED_MASK,TWISTED_FUNNEL")
    add("80,0,3,-|40,0,1,POISON_POWER:4:0|-|3", actions="OPEN", capacity=3,
        relics="RED_MASK,TWISTED_FUNNEL", e_powers="ARTIFACT_POWER:1")
    add("80,0,3,-|40,0,1,WEAK_POWER:1:0|-|3", actions="OPEN", capacity=3,
        relics="TWISTED_FUNNEL,RED_MASK", e_powers="ARTIFACT_POWER:1")
    add("80,0,3,-|36,0,1,POISON_POWER:3:0|-|3", actions="OPEN;END_ROUND", capacity=3,
        relics="RED_MASK,TWISTED_FUNNEL")
    add("74,6,3,THORNS_POWER:3:0;FOCUS_POWER:1:0|37,0,1,-|-|3", actions="OPEN;E_STRIKE;P_EVOKE",
        relics="BRONZE_SCALES,DATA_DISK", orbs="frost", capacity=3)
    add("74,5,3,-|40,0,1,-|-|3", actions="OPEN;E_STRIKE;P_EVOKE", orbs="frost", capacity=3,
        relics="melted:BRONZE_SCALES,melted:DATA_DISK,melted:RED_MASK,melted:TWISTED_FUNNEL")
    add("80,27,3,FRAIL_POWER:1:0;DEXTERITY_POWER:4:0;BLUR_POWER:1:0|40,0,1,-|-|3",
        actions="OPEN", relics="DIAMOND_DIADEM,SAI", p_powers="FRAIL_POWER:1,DEXTERITY_POWER:4", capacity=3)
    add("80,34,3,-|40,0,1,-|-|3", actions="OPEN;END_ROUND", relics="DIAMOND_DIADEM,SAI", capacity=3)
    add("80,7,3,-|40,0,1,-|-|3", actions="OPEN;" + rounds(2), relics="DIAMOND_DIADEM,SAI", capacity=3)
    add("80,0,3,-|40,0,1,-|-|3", actions="E_START;P_START", relics="melted:DIAMOND_DIADEM,melted:SAI", capacity=3)
    for n, block in ((1, 14), (2, 18), (3, 0)):
        add(f"80,{block},3,-|40,0,1,-|-|3", actions="OPEN;" + rounds(n),
            relics="ANCHOR,HORN_CLEAT,CAPTAINS_WHEEL,BAG_OF_MARBLES", capacity=3)
    add("80,42,3,BARRICADE_POWER:1:0|40,0,1,-|-|3", actions="OPEN;" + rounds(2),
        p_powers="BARRICADE_POWER:1", relics="ANCHOR,HORN_CLEAT,CAPTAINS_WHEEL", capacity=3)
    for relic, opening, second in (("BOUND_PHYLACTERY", 1, 2), ("PHYLACTERY_UNBOUND", 7, 9)):
        add(f"80,0,3,-|40,0,1,-|-|3|{opening}:{opening}", actions="OPEN", relics=relic, capacity=3, osty=True)
        add(f"80,0,3,-|40,0,1,-|-|3|{second}:{second}", actions="OPEN;END_ROUND",
            relics=relic, capacity=3, osty=True)
    add("80,0,3,RETAIN_HAND_POWER:1:0|40,0,1,-|-|3", actions="OPEN", relics="RINGING_TRIANGLE", capacity=3)
    add("80,0,3,-|40,0,1,-|-|3", actions="OPEN;END_ROUND", relics="RINGING_TRIANGLE", capacity=3)
    # Clay receives only real HP loss to its owner, not block absorption, Osty's
    # redirected damage, or the owner's lethal result.
    clay = "SELF_FORMING_CLAY"
    add("80,0,3,-|40,0,1,-|-|3", actions="E_STRIKE", p_block=6, relics=clay, capacity=3)
    add("76,0,3,SELF_FORMING_CLAY_POWER:3:0|40,0,1,-|-|3",
        actions="E_STRIKE", p_block=2, relics=clay, capacity=3)
    add("68,0,3,SELF_FORMING_CLAY_POWER:6:0|40,0,1,-|-|3",
        actions="E_STRIKE;E_STRIKE", relics=clay, capacity=3)
    add("0,0,3,-|40,0,0,-|-|3", actions="E_STRIKE", p_hp=6, relics=clay, capacity=3)
    add("74,0,3,-|40,0,1,-|-|3", actions="E_STRIKE", relics=f"melted:{clay}", capacity=3)
    add("75,3,3,DEXTERITY_POWER:2:0;FRAIL_POWER:1:0;VULNERABLE_POWER:1:0|40,0,1,-|-|3",
        mode=1, actions="END_ROUND", p_powers="DEXTERITY_POWER:2,FRAIL_POWER:2", relics=clay, capacity=3)
    add("80,0,3,-|40,0,1,-|-|3|1:7",
        actions="OPEN;E_STRIKE", relics=f"PHYLACTERY_UNBOUND,{clay}", capacity=3, osty=True)
    add("75,0,3,SELF_FORMING_CLAY_POWER:3:0|40,0,1,-|-|3|0:7",
        actions="OPEN;E_STRIKE;E_STRIKE", relics=f"PHYLACTERY_UNBOUND,{clay}", capacity=3, osty=True)
    # Slippery caps only HP loss after block; spend one stack per nonlethal loss.
    add("80,0,3,-|33,0,1,-|-", e_block=6, e_powers="SLIPPERY_POWER:1",
        actions="P_STRIKE;P_STRIKE;P_UNPOW")
    add("80,0,3,-|32,0,1,-|-", e_powers="SLIPPERY_POWER:2",
        actions="P_STRIKE;P_UNPOW;P_STRIKE")
    # Buffer runs Late after actual HP recipient selection and ordinary Rod.
    buffer = "BUFFER_POWER:2:0"
    add(f"80,0,3,{buffer}|40,0,1,-|-", actions="E_STRIKE", p_block=6, p_powers="BUFFER_POWER:2")
    add("80,0,3,BUFFER_POWER:1:0|40,0,1,-|-", actions="E_STRIKE", p_block=4, p_powers="BUFFER_POWER:2")
    add("74,0,3,-|40,0,1,-|-", actions="E_STRIKE;E_STRIKE;E_STRIKE", p_powers="BUFFER_POWER:2")
    add(f"80,0,3,{buffer}|40,0,1,-|-|3", actions="E_STRIKE", p_block=5, p_powers="BUFFER_POWER:2",
        relics="TUNGSTEN_ROD", capacity=3)
    add("80,0,3,BUFFER_POWER:1:0|40,0,1,-|-|3", actions="E_STRIKE", p_block=5, p_powers="BUFFER_POWER:2",
        relics="melted:TUNGSTEN_ROD", capacity=3)
    add(f"80,0,3,{buffer}|40,0,1,-|-|3|1:7", actions="OPEN;E_STRIKE", p_powers="BUFFER_POWER:2",
        relics="PHYLACTERY_UNBOUND", capacity=3, osty=True)
    add("80,0,3,BUFFER_POWER:1:0|40,0,1,-|-|3|0:7", actions="OPEN;E_STRIKE;E_STRIKE", p_powers="BUFFER_POWER:2",
        relics="PHYLACTERY_UNBOUND", capacity=3, osty=True)
    add(f"80,0,3,{buffer};INTANGIBLE_POWER:1:0|40,0,1,-|-|3", actions="E_STRIKE", p_powers="BUFFER_POWER:2,INTANGIBLE_POWER:1",
        relics="TUNGSTEN_ROD", capacity=3)

    # Lava Lamp sees the actual receiver, only after block, redirects and HP-loss hooks.
    lamp = "LAVA_LAMP"
    add("80,4,3,-|40,0,1,-|-|3|lava:0", actions="OPEN;E_STRIKE", relics=f"ANCHOR,{lamp}", capacity=3)
    add("76,0,3,-|40,0,1,-|-|3|lava:1", actions="E_STRIKE", p_block=2, relics=lamp, capacity=3)
    add("74,10,3,-|40,0,1,-|-|3|lava:0", actions="OPEN;E_HP_LOSS", relics=f"ANCHOR,{lamp}", capacity=3)
    add("74,0,3,-|40,0,1,-|-|3|lava:0", actions="E_STRIKE;OPEN", relics=lamp, capacity=3)
    add("74,0,3,-|40,0,1,-|-|3|lava:-1", actions="OPEN;E_STRIKE", relics=f"melted:{lamp}", capacity=3)
    add("80,0,3,-|40,0,1,-|-|3|1:7|lava:0", actions="OPEN;E_STRIKE",
        relics=f"PHYLACTERY_UNBOUND,{lamp}", capacity=3, osty=True)
    add("75,0,3,-|40,0,1,-|-|3|0:7|lava:1", actions="OPEN;E_STRIKE;E_STRIKE",
        relics=f"PHYLACTERY_UNBOUND,{lamp}", capacity=3, osty=True)
    add("0,0,3,-|40,0,0,-|-|3|lava:0", actions="OPEN;E_STRIKE", p_hp=6, relics=lamp, capacity=3)
    add("80,0,3,-|40,0,1,-|-|3|lava:-1", actions="E_STRIKE", p_block=4,
        p_powers="BUFFER_POWER:1", relics=lamp, capacity=3)

    # Orichalcum samples before Plating; the normal phase sees the real hand before flush.
    armor = "BARRICADE_POWER:1,PLATING_POWER:4,DEXTERITY_POWER:5"
    carried = "BARRICADE_POWER:1:0;PLATING_POWER:3:0;DEXTERITY_POWER:5:0"
    guard_relics = "ORICHALCUM,FAKE_ORICHALCUM,CLOAK_CLASP"
    add(f"80,16,3,{carried}|40,0,1,-|-|3|0,0,-", p_powers=armor,
        hand=3, relics=guard_relics, actions=rounds(1))
    add(f"80,8,3,{carried}|40,0,1,-|-|3|0,0,-", p_powers=armor, p_block=1,
        hand=3, relics=guard_relics, actions=rounds(1))
    add(f"80,10,3,{carried}|40,0,1,-|-|3|0,0,-", p_powers=armor,
        hand=3, relics="melted:ORICHALCUM,FAKE_ORICHALCUM,CLOAK_CLASP", actions=rounds(1))
    add("80,0,3,STRENGTH_POWER:10:0|20,0,1,-|-|3|0,0,30", p_powers="STRENGTH_POWER:10",
        hand=0, second_hp=50, relics="SCREAMING_FLAGON", actions=rounds(1))
    add("80,0,3,-|40,0,1,-|-|3|0,0,-", hand=1, relics="SCREAMING_FLAGON", actions=rounds(1))
    add("80,0,3,-|0,0,0,-|-|3|0,0,-", e_hp=20, hand=0,
        relics="SCREAMING_FLAGON,LUNAR_PASTRY", actions=rounds(1))
    add("80,0,3,BLACK_HOLE_POWER:3:0|34,0,1,-|-|3|2,0,-", hand=1, p_powers="BLACK_HOLE_POWER:3",
        relics="LUNAR_PASTRY", actions=rounds(2))
    add("80,9,3,BARRICADE_POWER:1:0|40,0,1,-|-|3|0,0,-", hand=0, p_block=9,
        p_powers="BARRICADE_POWER:1", relics="PARRYING_SHIELD", actions=rounds(1))
    # Seed 12345 selects the second enemy first; the later shield uses the next draw.
    add("80,10,3,BARRICADE_POWER:1:0|34,0,1,-|-|3|0,2,49", hand=1, second_hp=50,
        p_powers="BARRICADE_POWER:1", relics=guard_relics + ",PARRYING_SHIELD,OBSIDIAN_VICE", actions=rounds(1))
    # A real dealer is required for the Hand Drill reaction to a broken block.
    add("80,0,3,-|39,0,1,VULNERABLE_POWER:1:0|-|3|0,1,-", hand=3, e_block=2,
        relics="OBSIDIAN_VICE,HAND_DRILL", actions=rounds(1))
    return rows


def tier2_vectors() -> list[tuple[str, Expected]]:
    rows: list[tuple[str, Expected]] = []

    def add(kind: str, entry: str, expected: dict[str, int | str], *, found: bool = True,
            param=0, asc=0, p_strength=0, e_hp=80, e_block=0, p_powers="", e_powers="", choice="-") -> None:
        fields = ("TIER2_EFFECTS", kind, entry, param, asc, p_strength, e_hp, e_block,
                  p_powers, e_powers, choice)
        rows.append(("\t".join(map(str, fields)), {**expected, "found": f"found={int(found)}"}))

    # 40 cards: canonical and upgraded OnPlay effects; the fixture does not pay
    # costs; selection vectors explicitly identify the selected combat card.
    strikes = ",".join(["STRIKE_IRONCLAD"] * 5)
    dagger_hand = ",".join(["STRIKE_IRONCLAD"] * 4 + ["DEFEND_IRONCLAD"])
    sword_hand = strikes + ",SOVEREIGN_BLADE"
    debris_hand = strikes + ",DEBRIS"
    dex_frail = "DEXTERITY_POWER:2,FRAIL_POWER:1"
    card_cases = (
        ("SUCKER_PUNCH", {}, (
            dict(e_hp=72, e_powers="WEAK_POWER:1:0", energy=5),
            dict(e_hp=70, e_powers="WEAK_POWER:2:0", energy=5),
        )),
        ("ASTRAL_PULSE", dict(e_block=9), (
            dict(e_hp=77, e_block=0, stars=2), dict(e_hp=73, e_block=0, stars=2),
        )),
        ("ACROBATICS", dict(choice=1001), (
            dict(hand_count=7, draw_count=7, discard_count=3),
            dict(hand_count=8, draw_count=6, discard_count=3),
        )),
        ("ADRENALINE", {}, (
            dict(energy=6, hand_count=7, draw_count=8),
            dict(energy=7, hand_count=7, draw_count=8),
        )),
        ("AFTERLIFE", {}, (dict(allies=2), dict(allies=2))),
        ("BALL_LIGHTNING", dict(p_strength=2, e_powers="THORNS_POWER:3"), (
            dict(p_hp=67, e_hp=71, orbs=1), dict(p_hp=67, e_hp=68, orbs=1),
        )),
        ("ASSASSINATE", dict(p_strength=2, e_block=4, e_powers="VULNERABLE_POWER:1"), (
            dict(e_hp=66, e_block=0, e_powers="VULNERABLE_POWER:2:0"),
            dict(e_hp=62, e_block=0, e_powers="VULNERABLE_POWER:3:0"),
        )),
        # Bloodletting.cs: explicit Unblockable | Unpowered | Move overrides the
        # dynamic variable for damage; DaggerThrow.cs: attack, then draw, then discard.
        ("BLOODLETTING", dict(p_strength=2), (
            dict(p_hp=67, energy=7), dict(p_hp=67, energy=8),
        )),
        ("BULWARK", {}, (
            dict(p_block=12, hand=sword_hand), dict(p_block=15, hand=sword_hand),
        )),
        ("BURNING_PACT", dict(choice=1001), (
            dict(hand_count=6, draw_count=8, exhaust_count=1),
            dict(hand_count=7, draw_count=7, exhaust_count=1),
        )),
        ("COLLISION_COURSE", {}, (
            dict(e_hp=70, hand=debris_hand), dict(e_hp=66, hand=debris_hand),
        )),
        ("CONSUMING_SHADOW", {}, (
            dict(orbs=2, p_powers="CONSUMING_SHADOW_POWER:1:0"),
            dict(orbs=3, p_powers="CONSUMING_SHADOW_POWER:1:0"),
        )),
        ("DASH", dict(p_powers=dex_frail), (
            dict(p_block=9, e_hp=70), dict(p_block=11, e_hp=67),
        )),
        ("DEADLY_POISON", dict(e_powers="POISON_POWER:2"), (
            dict(e_powers="POISON_POWER:7:0"), dict(e_powers="POISON_POWER:9:0"),
        )),
        ("DAGGER_THROW", dict(choice=1001), (
            dict(e_hp=71, hand=dagger_hand, draw_count=9, discard_count=3),
            dict(e_hp=68, hand=dagger_hand, draw_count=9, discard_count=3),
        )),
        ("FIGHT_ME", {}, (
            dict(e_hp=70, p_powers="STRENGTH_POWER:3:0", e_powers="STRENGTH_POWER:1:0"),
            dict(e_hp=68, p_powers="STRENGTH_POWER:4:0", e_powers="STRENGTH_POWER:1:0"),
        )),
        ("FRIENDSHIP", dict(p_strength=1), (
            dict(p_powers="STRENGTH_POWER:-1:0;FRIENDSHIP_POWER:1:0"),
            dict(p_powers="FRIENDSHIP_POWER:1:0"),
        )),
        ("NOT_YET", {}, (dict(p_hp=80), dict(p_hp=80))),
        ("SHADOW_STEP", {}, (
            dict(hand="-", hand_count=0, discard_count=7, p_powers="SHADOW_STEP_POWER:1:0"),
            dict(hand="-", hand_count=0, discard_count=7, p_powers="SHADOW_STEP_POWER:1:0"),
        )),
        ("RICOCHET", {}, (dict(e_hp=68), dict(e_hp=65))),
    )
    for entry, setup, upgrades in card_cases:
        for upgrade, expected in enumerate(upgrades):
            add("CARD", entry, expected, **setup, param=upgrade)

    # 16 potions: OnUse values, with powered-stat and existing-stack fixtures.
    potion_cases = (
        ("BLOCK_POTION", dict(p_powers=dex_frail), dict(p_block=12)),
        ("FIRE_POTION", dict(p_strength=2, p_powers="WEAK_POWER:2", e_hp=10, e_block=7,
                             e_powers="VULNERABLE_POWER:2,THORNS_POWER:3"),
         dict(p_hp=70, e_hp=0, e_block=0, in_progress=0)),
        ("SHIP_IN_A_BOTTLE", dict(p_powers=dex_frail),
         dict(p_block=10, p_powers="DEXTERITY_POWER:2:0;FRAIL_POWER:1:0;BLOCK_NEXT_TURN_POWER:10:0")),
        ("FYSH_OIL", dict(p_strength=-1), dict(p_powers="DEXTERITY_POWER:1:0")),
        ("HEART_OF_IRON", dict(p_powers="PLATING_POWER:2"), dict(p_powers="PLATING_POWER:9:0")),
        ("LIQUID_BRONZE", {}, dict(p_powers="THORNS_POWER:3:0")),
        ("KINGS_COURAGE", {}, dict(hand=sword_hand)),
        ("BONE_BREW", {}, dict(allies=2)),
        ("POTION_OF_BINDING", dict(e_powers="ARTIFACT_POWER:1"), dict(e_powers="VULNERABLE_POWER:1:0")),
        ("POISON_POTION", dict(e_powers="POISON_POWER:2"), dict(e_powers="POISON_POWER:8:0")),
        ("STAR_POTION", dict(param=7), dict(stars=5)),
        ("ENERGY_POTION", {}, dict(energy=7)),
        ("SWIFT_POTION", {}, dict(hand_count=8, draw_count=7)),
        # ShrinkPower's real stack type is dynamic; this row checks lookup and
        # parity without presenting the extractor's static amount as vanilla.
        ("BEETLE_JUICE", {}, dict(e_hp=80, in_progress=1)),
        ("POTION_OF_DOOM", dict(e_hp=20), dict(e_hp=20, e_powers="DOOM_POWER:33:0", in_progress=1)),
        ("MAZALETHS_GIFT", {}, dict(p_powers="RITUAL_POWER:1:0")),
    )
    for entry, setup, expected in potion_cases:
        add("POTION", entry, expected, **setup)

    # 20 monsters: fixed action parameters and last performed move, not initial HP
    # scaling. DeadlyEnemies is A9, while ToughEnemies is A8.
    for asc, hp in enumerate((60, 60, 60, 60, 60, 60, 60, 60, 60, 59, 59)):
        add("MONSTER", "ASSASSIN_RUBY_RAIDER", dict(p_hp=hp, move="KILLSHOT_MOVE"), param=1, asc=asc)
    for asc, hp, block in ((8, 63, 7), (9, 62, 8)):
        add("MONSTER", "BOWLBUG_EGG", dict(p_hp=hp, e_block=block, move="BITE_MOVE"),
            param=1, asc=asc, e_block=99)
    for asc, hp, block, strength in ((7, 51, 7, 1), (8, 51, 8, 1), (9, 49, 8, 2)):
        add("MONSTER", "SEAPUNK",
            dict(p_hp=hp, e_block=block, e_powers=f"STRENGTH_POWER:{strength}:0", move="BUBBLE_BURP_MOVE"),
            param=3, asc=asc)
    add("MONSTER", "CALCIFIED_CULTIST",
        dict(p_hp=61, e_powers="RITUAL_POWER:2:0;STRENGTH_POWER:2:0", move="DARK_STRIKE_MOVE"), param=2)
    # Model-specific RNG fixture: seed 424242's first two-way roll is 1,
    # picking LASH from the source branch order (THWACK, LASH).
    add("MONSTER", "SLITHERING_STRANGLER", dict(move="LASH", e_block=0), param=2)
    add("MONSTER", "SHRINKER_BEETLE", dict(p_hp=70, move="SHRINKER_MOVE"), param=1)
    add("MONSTER", "BIG_DUMMY", dict(p_hp=70, energy=3, draw_count=5, move="NOTHING", in_progress=1))

    # Unified Content registry models both generated & handwritten items.
    add("CARD", "SHIV", dict(p_hp=70, energy=5, e_hp=76, hand=strikes, in_progress=1), found=True)
    add("CARD", "KNIFE_TRAP", dict(p_hp=70, energy=5, e_hp=80, hand=strikes, in_progress=1), found=False)
    add("POTION", "POWER_POTION", dict(p_hp=70, energy=5, e_hp=80, hand=strikes, in_progress=1), found=False)
    add("MONSTER", "VANTOM", dict(p_hp=63, energy=3, draw_count=5, move="INK_BLOT_MOVE", in_progress=1), found=True)
    add("MONSTER", "SLIME_BOSS", dict(p_hp=70, move="", in_progress=1), found=False)
    add("POTION", "FAIRY_IN_A_BOTTLE", dict(p_hp=70, e_hp=1, hand=strikes, in_progress=1), found=False, e_hp=1)
    return rows


def tier2_card_vectors() -> list[tuple[str, Expected]]:
    rows: list[tuple[str, Expected]] = []
    # Canonical constructor / OnUpgrade metadata from reference/sts2 card classes.
    # The fixture passes it to both runtimes instead of reading expected values from the IR.
    metadata = {
        "CAPACITOR": ("power", "S", (1, 1), (0, 0)),
        "BULK_UP": ("power", "S", (2, 2), (0, 0)),
        "MODDED": ("skill", "S", (0, 0), (0, 0)),
        "ADAPTIVE_STRIKE": ("attack", "E", (2, 2), (0, 0)),
        "ANGER": ("attack", "E", (0, 0), (0, 0)),
        "DUAL_WIELD": ("skill", "S", (1, 1), (0, 0)),
        "UNDEATH": ("skill", "S", (0, 0), (0, 0)),
        "ANGUISH": ("attack", "E", (1, 1), (0, 0)),
        "ARMAMENTS": ("skill", "S", (1, 1), (0, 0)),
        "BODY_SLAM": ("attack", "E", (1, 0), (0, 0)),
        "ASHEN_STRIKE": ("attack", "E", (1, 1), (0, 0)),
        "MIND_BLAST": ("attack", "E", (1, 0), (0, 0)),
        "BULLY": ("attack", "E", (0, 0), (0, 0)),
        "TIMES_UP": ("attack", "E", (2, 2), (0, 0)),
        "DODGE_AND_ROLL": ("skill", "S", (1, 1), (0, 0)),
        "GLITTERSTREAM": ("skill", "S", (2, 2), (0, 0)),
        "PROLONG": ("skill", "S", (0, 0), (1, 0)),
        "EQUILIBRIUM": ("skill", "S", (2, 2), (0, 0)),
        "EXPERTISE": ("skill", "S", (1, 1), (0, 0)),
        "THUNDER": ("power", "S", (1, 1), (0, 0)),
        "VOLTAIC": ("skill", "S", (3, 3), (1, 0)),
        "ALIGNMENT": ("skill", "S", (0, 0), (0, 0)),
        "CONVERGENCE": ("skill", "S", (1, 1), (0, 0)),
        "FALLING_STAR": ("attack", "E", (0, 0), (0, 0)),
        "GATHER_LIGHT": ("skill", "S", (1, 1), (0, 0)),
        "HIDDEN_CACHE": ("skill", "S", (1, 1), (0, 0)),
        "ROYAL_GAMBLE": ("skill", "S", (0, 0), (1, 1)),
        "PARTICLE_WALL": ("skill", "S", (0, 0), (0, 0)),
        "SHINING_STRIKE": ("attack", "E", (1, 1), (0, 0)),
        "REBOUND": ("attack", "E", (1, 1), (0, 0)),
        "GLIMMER": ("skill", "S", (1, 1), (0, 0)),
        "PHOTON_CUT": ("attack", "E", (1, 1), (0, 0)),
        "THINKING_AHEAD": ("skill", "S", (0, 0), (1, 0)),
        "AFTERIMAGE": ("power", "S", (1, 1), (0, 0)),
        "SOUL": ("skill", "S", (0, 0), (1, 1)),
        "STACK": ("skill", "S", (1, 1), (0, 0)),
        "MIMIC": ("skill", "A", (1, 1), (1, 0)),
        "DEMONIC_SHIELD": ("skill", "A", (0, 0), (1, 0)),
        "ENTRENCH": ("skill", "S", (2, 1), (0, 0)),
        "DOUBLE_ENERGY": ("skill", "S", (1, 0), (1, 1)),
        "BUBBLE_BUBBLE": ("skill", "E", (1, 1), (0, 0)),
        "DISMANTLE": ("attack", "E", (1, 1), (0, 0)),
        "IMPATIENCE": ("skill", "S", (0, 0), (0, 0)),
        "FIGHT_ME": ("attack", "E", (2, 2), (0, 0)),
        "MACHINE_LEARNING": ("power", "S", (1, 1), (0, 0)),
        "DEMESNE": ("power", "S", (3, 2), (0, 0)),
        "FLASH_OF_STEEL": ("attack", "E", (0, 0), (0, 0)),
        "NEUTRALIZE": ("attack", "E", (0, 0), (0, 0)),
        "SLICE": ("attack", "E", (0, 0), (0, 0)),
        "SUPPRESS": ("attack", "E", (0, 0), (0, 0)),
        "DAGGER_SPRAY": ("attack", "AE", (1, 1), (0, 0)),
        "SWEEPING_BEAM": ("attack", "AE", (1, 1), (0, 0)),
        "INFLAME": ("power", "S", (1, 1), (0, 0)),
        "HELLRAISER": ("power", "S", (2, 1), (0, 0)),
        "PYRE": ("power", "S", (2, 2), (0, 0)),
        "SPINNER": ("power", "S", (1, 1), (0, 0)),
        "SURVIVOR": ("skill", "S", (1, 1), (0, 0)),
        "SHADOW_STEP": ("skill", "S", (1, 0), (0, 0)),
        "CALCULATED_GAMBLE": ("skill", "S", (0, 0), (1, 1)),
        "HAND_TRICK": ("skill", "S", (1, 1), (0, 0)),
        "MEMENTO_MORI": ("attack", "RE", (3, 3), (0, 0)),
        "PREPARED": ("skill", "S", (0, 0), (0, 0)),
        "HIDDEN_DAGGERS": ("skill", "S", (0, 0), (0, 0)),
        "BARRAGE": ("attack", "E", (1, 1), (0, 0)),
        "BECKON": ("status", "S", (1, 1), (0, 0)),
        "CHILL": ("skill", "S", (0, 0), (1, 0)),
        "CLEANSE": ("skill", "S", (1, 1), (0, 0)),
        "COMPILE_DRIVER": ("attack", "E", (1, 1), (0, 0)),
        "FIEND_FIRE": ("attack", "E", (2, 2), (1, 1)),
        "FLAK_CANNON": ("attack", "RE", (2, 2), (0, 0)),
        "FLECHETTES": ("attack", "E", (1, 1), (0, 0)),
        "FINISHER": ("attack", "E", (1, 1), (0, 0)),
        "HELIX_DRILL": ("attack", "E", (0, 0), (0, 0)),
        "LUNAR_BLAST": ("attack", "E", (0, 0), (0, 0)),
        "PULL_FROM_BELOW": ("attack", "E", (1, 1), (0, 0)),
        "RADIATE": ("attack", "AE", (0, 0), (0, 0)),
        "POKE": ("attack", "E", (0, 0), (0, 0)),
        "SWEEPING_GAZE": ("attack", "RE", (0, 0), (1, 1)),
        "HIGH_FIVE": ("attack", "AE", (2, 2), (0, 0)),
        "BONE_SHARDS": ("attack", "AE", (1, 1), (0, 0)),
        "FISTICUFFS": ("attack", "E", (1, 1), (0, 0)),
        "SECOND_WIND": ("skill", "S", (1, 1), (0, 0)),
        "THE_SUN": ("skill", "S", (0, 0), (1, 1)),
        "CRESCENT_SPEAR": ("attack", "E", (1, 1), (0, 0)),
        "PERFECTED_STRIKE": ("attack", "E", (2, 2), (0, 0)),
        "PRECISE_CUT": ("attack", "E", (0, 0), (0, 0)),
        "MIRAGE": ("skill", "S", (1, 1), (1, 0)),
        "HARMONIC_SHIELD": ("skill", "S", (1, 1), (0, 0)),
        "FTL": ("attack", "E", (0, 0), (0, 0)),
        "ALL_FOR_ONE": ("attack", "E", (2, 2), (0, 0)),
        "SUMMON_FORTH": ("skill", "S", (1, 1), (0, 0)),
        "NO_ESCAPE": ("skill", "E", (1, 1), (0, 0)),
        "ESCAPE_PLAN": ("skill", "S", (0, 0), (0, 0)),
        "PILLAGE": ("attack", "E", (1, 1), (0, 0)),
        "COSMIC_INDIFFERENCE": ("skill", "S", (1, 1), (0, 0)),
        "EVIL_EYE": ("skill", "S", (1, 1), (0, 0)),
        "FORGOTTEN_RITUAL": ("skill", "S", (1, 1), (1, 1)),
        "DEATHS_DOOR": ("skill", "S", (1, 1), (0, 0)),
        "DARKNESS": ("skill", "S", (1, 1), (0, 0)),
        "TESLA_COIL": ("attack", "E", (0, 0), (0, 0)),
        "LOOP": ("power", "S", (1, 1), (0, 0)),
        "EXPOSE": ("skill", "E", (0, 0), (1, 1)),
        "TWIN_STRIKE": ("attack", "E", (1, 1), (0, 0)),
        "BLUR": ("skill", "S", (1, 1), (0, 0)),
        "BLIGHT_STRIKE": ("attack", "E", (1, 1), (0, 0)),
        "SUNDER": ("attack", "E", (3, 3), (0, 0)),
        "KNOCKOUT_BLOW": ("attack", "E", (3, 3), (0, 0)),
        "TIMBER": ("attack", "E", (3, 3), (0, 0)),
        "BOUNCING_FLASK": ("skill", "RE", (2, 2), (0, 0)),
        "MOLTEN_FIST": ("attack", "E", (1, 1), (1, 1)),
        "PACTS_END": ("attack", "AE", (0, 0), (0, 0)),
        "SOUL_STORM": ("attack", "E", (1, 1), (0, 0)),
        "SPITE": ("attack", "E", (0, 0), (0, 0)),
        "RESTLESSNESS": ("skill", "S", (0, 0), (0, 0)),
        "SACRIFICE": ("skill", "S", (1, 0), (0, 0)),
        "SHATTER": ("attack", "AE", (1, 1), (1, 1)),
        "DREDGE": ("skill", "S", (1, 1), (1, 1)),
        "NEOWS_FURY": ("attack", "E", (1, 1), (1, 1)),
        "PURITY": ("skill", "S", (0, 0), (1, 1)),
        "TUTOR": ("skill", "A", (1, 0), (0, 0)),
        "BULLET_TIME": ("skill", "S", (3, 2), (0, 0)),
        "ENLIGHTENMENT": ("skill", "S", (0, 0), (0, 0)),
        "EXPECT_A_FIGHT": ("skill", "S", (3, 3), (0, 0)),
        "KINGLY_KICK": ("attack", "E", (4, 4), (0, 0)),
        "GANG_UP": ("attack", "E", (1, 1), (0, 0)),
        "BEAT_INTO_SHAPE": ("attack", "E", (1, 1), (0, 0)),
        "REND": ("attack", "E", (1, 1), (0, 0)),
        "DOMINATE": ("skill", "E", (1, 1), (1, 1)),
        "CAPTURE_SPIRIT": ("skill", "E", (1, 1), (0, 0)),
        "REAVE": ("attack", "E", (1, 1), (0, 0)),
        "SEVERANCE": ("attack", "E", (2, 2), (0, 0)),
        "PROTECTOR": ("attack", "E", (1, 0), (0, 0)),
        "UNLEASH": ("attack", "E", (1, 1), (0, 0)),
        "SQUEEZE": ("attack", "E", (3, 3), (0, 0)),
        "RATTLE": ("attack", "E", (1, 1), (0, 0)),
        "FETCH": ("attack", "E", (0, 0), (0, 0)),
        "SNAP": ("attack", "E", (1, 1), (0, 0)),
        "FLATTEN": ("attack", "E", (2, 2), (0, 0)),
        "RIGHT_HAND_HAND": ("attack", "E", (0, 0), (0, 0)),
        "SIC_EM": ("attack", "E", (1, 1), (0, 0)),
        "BASH": ("attack", "E", (2, 2), (0, 0)),
        "DEFEND_IRONCLAD": ("skill", "S", (1, 1), (0, 0)),
        "RHYTHM_STRIKE": ("attack", "E", (0, 0), (0, 0)),
        "TEAR_ASUNDER": ("attack", "E", (2, 2), (0, 0)),
        "BURNING_PACT": ("skill", "S", (1, 1), (0, 0)),
        "BRAND": ("skill", "S", (0, 0), (0, 0)),
        "SCAVENGE": ("skill", "S", (1, 1), (0, 0)),
        "ACROBATICS": ("skill", "S", (1, 1), (0, 0)),
        "DAGGER_THROW": ("attack", "E", (1, 1), (0, 0)),
        "CHARGE_BATTERY": ("skill", "S", (1, 1), (0, 0)),
        "LIGHTNING_ROD": ("skill", "S", (1, 1), (0, 0)),
        "DIRGE": ("skill", "S", ("X", "X"), (1, 1)),
        "SPUR": ("skill", "S", (1, 1), (0, 0)),
        "LEGION_OF_BONE": ("skill", "S", (2, 2), (0, 0)),
        "NECRO_MASTERY": ("power", "S", (2, 2), (0, 0)),
        "DUALCAST": ("skill", "S", (1, 0), (0, 0)),
        "ARROW_STAB": ("attack", "E", (1, 1), (0, 0)),
        "INVOKE": ("skill", "S", (1, 1), (0, 0)),
        "PREDATOR": ("attack", "E", (2, 2), (0, 0)),
        "HIBERNATE": ("skill", "S", (2, 2), (0, 0)),
        "SOVEREIGN_BLADE": ("attack", "E", (2, 1), (0, 0)),
        "BULWARK": ("skill", "S", (2, 2), (0, 0)),
        "DEATH_MARCH": ("attack", "E", (1, 1), (0, 0)),
        "MURDER": ("attack", "E", (3, 2), (0, 0)),
        "GOLD_AXE": ("attack", "E", (1, 1), (0, 0)),
        "SUPERMASSIVE": ("attack", "E", (1, 1), (0, 0)),
        "CONQUEROR": ("skill", "E", (1, 1), (0, 0)),
        "WROUGHT_IN_WAR": ("attack", "E", (1, 1), (0, 0)),
        "ERADICATE": ("attack", "E", ("X", "X"), (0, 0)),
        "HAZE": ("skill", "AE", (2, 2), (0, 0)),
        "GRAVEBLAST": ("attack", "E", (1, 1), (1, 0)),
        "HEADBUTT": ("attack", "E", (1, 1), (0, 0)),
        "HEAVENLY_DRILL": ("attack", "E", ("X", "X"), (0, 0)),
        "HOLOGRAM": ("skill", "S", (1, 1), (1, 0)),
        "LOCKED_IN": ("skill", "S", (1, 0), (0, 0)),
        "MALAISE": ("skill", "E", ("X", "X"), (1, 1)),
        "MULTI_CAST": ("skill", "S", ("X", "X"), (0, 0)),
        "QUADCAST": ("skill", "S", (1, 0), (0, 0)),
        "SECRET_TECHNIQUE": ("skill", "S", (0, 0), (1, 0)),
        "SECRET_WEAPON": ("skill", "S", (0, 0), (1, 0)),
        "SKEWER": ("attack", "E", ("X", "X"), (0, 0)),
        "TEMPEST": ("skill", "S", ("X", "X"), (0, 0)),
        "VOLLEY": ("attack", "RE", ("X", "X"), (0, 0)),
        "WHIRLWIND": ("attack", "AE", ("X", "X"), (0, 0)),
        "WISH": ("skill", "S", (0, 0), (1, 1)),
        "STRIKE_IRONCLAD": ("attack", "E", (1, 1), (0, 0)),
        "COLLISION_COURSE": ("attack", "E", (0, 0), (0, 0)),
        "GRAVE_WARDEN": ("skill", "S", (1, 1), (0, 0)),
        "RUMMAGE": ("skill", "S", (1, 1), (0, 0)),
        "DEBRIS": ("status", "S", (1, 1), (1, 1)),
        "SPORE_MIND": ("curse", "S", (1, 1), (1, 1)),
        "DAZED": ("status", "S", (-1, -1), (0, 0)),
        "SADNESS": ("status", "S", (-1, -1), (0, 0)),
        "TOXIC": ("status", "S", (1, 1), (1, 1)),
        "BOOST_AWAY": ("skill", "S", (0, 0), (0, 0)),
        "FIGHT_THROUGH": ("skill", "S", (1, 1), (0, 0)),
        "GUNK_UP": ("attack", "E", (1, 1), (0, 0)),
        "MIGHTY_SHIELD": ("skill", "S", (1, 1), (0, 0)),
        "MIGHTY_WEAPON": ("attack", "AE", (1, 1), (0, 0)),
        "OVERCLOCK": ("skill", "S", (0, 0), (0, 0)),
        "TURBO": ("skill", "S", (0, 0), (0, 0)),
        "BRIGHTEN_UP": ("skill", "S", (1, 1), (1, 1)),
        "JEST": ("skill", "S", (2, 2), (0, 0)),
        "JOY": ("skill", "S", (0, 0), (1, 1)),
        "SORROWFUL_STRIKE": ("attack", "E", (1, 1), (0, 0)),
        "STARDUST": ("attack", "RE", (0, 0), (0, 0)),
        "CRASH_LANDING": ("attack", "AE", (1, 1), (0, 0)),
        "SCRAWL": ("skill", "S", (1, 1), (1, 1)),
        "BLADE_DANCE": ("skill", "S", (1, 1), (1, 1)),
        "CLOAK_AND_DAGGER": ("skill", "S", (1, 1), (0, 0)),
        "FAN_OF_KNIVES": ("power", "S", (2, 2), (0, 0)),
        "LEADING_STRIKE": ("attack", "E", (1, 1), (0, 0)),
        "SHIV": ("attack", "E", (0, 0), (1, 1)),
        "THE_MOON": ("skill", "S", (0, 0), (1, 1)),
        "UP_MY_SLEEVE": ("skill", "S", (2, 2), (0, 0)),
        "QUIVER": ("power", "S", (1, 1), (0, 0)),
        "SKY_SHOT": ("attack", "E", (1, 1), (1, 1)),
        "HOBBLING_SHOT": ("attack", "E", (1, 1), (0, 0)),
        "MOMENTUM_STRIKE": ("attack", "E", (1, 1), (0, 0)),
        "ANTICIPATE": ("skill", "S", (0, 0), (0, 0)),
        "CHO_BARBS": ("skill", "S", (1, 1), (0, 0)),
        "COORDINATE": ("skill", "A", (1, 1), (0, 0)),
        "DARK_SHACKLES": ("skill", "E", (0, 0), (1, 1)),
        "HOTFIX": ("skill", "S", (0, 0), (1, 0)),
        "HYPERBEAM": ("attack", "AE", (2, 2), (0, 0)),
    }

    Generation = (tuple[str, str, tuple[int, ...], int, str] |
                  tuple[str, str, tuple[int, ...], int, str, int])

    def add(entry: str, up: int, *, mode: str, energy: int = 5, p_block: int = 0,
            a_block: int = 0, discard: int = 0, filler: str = "-", capacity: int = 3,
            orbs: str = "-", p_powers: str = "-", a_powers: str = "-", e_powers: str = "-",
            player_hp: int = 70, enemy_hp: int = 80, final_energy: int | None = None,
            final_p_block: int | None = None, final_a_block: int | None = None,
            final_capacity: int | None = None, final_orbs: str | None = None,
            final_p_powers: str | None = None, final_a_powers: str | None = None,
            final_e_powers: str | None = None, drawn: int = 0, cost_delta: int = 0,
            ok: int = 1, round_draw: int = 5, automatic_discard: bool = False,
            relics: str = "-", ally_relics: str = "-", tag: str = "-", rng_draws: int | None = None,
            second_enemy_hp: int | None = None, shuffle_draws: int | None = None,
            generated: Generation | list[Generation] | None = None,
            check_no_generated: bool = False, generated_first_id: int = 2000,
            osty_before: str = "-", osty_after: str = "-", draw_pattern: str = "-",
            choice: int | tuple[int, ...] | None = None, moved: tuple[str, str, int, int] | None = None,
            pending: bool = False, exhausted: int = 0, retain_hand: bool = False,
            pre_channels: str = "-", stars: int | None = None, star_cost: int | str = 0,
            final_stars: int | None = None, result_pile: str | None = None,
            until_played: int = 0, prior_generated: str = "-", blade_damage: int = 10,
            blade_seed: str = "-", final_blades: str = "-", prior_actions: str = "-",
            relic_counters: str | None = None, arrow_seed: str = "-", final_arrows: str = "",
            retained_ids: str | None = None,
            moved_to_exhaust: tuple[tuple[str, int], ...] = (),
            enemy_hp_before: int = 80, enemy_block_before: int = 0, final_e_block: int = 0,
            exhaust_pattern: str = "-", discard_pattern: str = "-",
            second_enemy_powers: str | None = None,
            returned: tuple[tuple[str, str, int], ...] = (),
            target_override: str | None = None, ally_draw: str = "-", ally_hand_size: int = 0,
            ally_taken: int | None = None, pile_costs: dict[int, int] | None = None) -> None:
        kind, target, costs, exhausts = metadata[entry]
        cost_token, exhaust = costs[up], exhausts[up]
        cost = 0 if cost_token == "X" else cost_token
        target = target_override or target
        if second_enemy_hp is not None:
            target = {"E": "E2", "RE": "RE2", "S": "S2"}[target]
        choice_field = (",".join(map(str, choice)) or "empty") if isinstance(choice, tuple) else choice
        fields = ("TIER2_CARD", mode, entry, up, cost_token, kind, target, exhaust, energy, p_block, a_block,
                  discard, filler, capacity, orbs, p_powers, a_powers, e_powers, relics, ally_relics, tag,
                  "rng" if rng_draws is not None else "-", "shuffle" if shuffle_draws is not None else "-",
                  "generated" if generated or check_no_generated else "-", osty_before,
                  choice_field if choice_field is not None else "-", draw_pattern, exhausted, pre_channels,
                  stars if stars is not None else "-", star_cost, until_played, prior_generated, blade_damage, blade_seed,
                  prior_actions, "relic_counters" if relic_counters is not None else "-", arrow_seed,
                  "retained" if retained_ids is not None else "-", enemy_hp_before, enemy_block_before,
                  exhaust_pattern, discard_pattern, "enemy2_powers" if second_enemy_powers is not None else "-",
                  ally_draw, ally_hand_size)

        # CardModel result piles and CardPileCmd draw contract; exact instance IDs and order.
        initial_hand = [f"999:{max(0, cost + until_played) if until_played else cost}"]
        if entry == "MODDED":
            initial_hand.append(f"998:{cost}")
        if filler == "costs":
            initial_hand.extend(["1001:3", "1002:3", "1003:0", "1004:0", "1005:4"])
        elif filler != "-":
            filler_cost = {"status": -1, "osty": 0, "tactician": 3, "reflex": 3, "sly-x": 0}.get(filler, 1)
            initial_hand.append(f"1001:{filler_cost}")
        if filler == "mixed":
            initial_hand.extend(["1002:1", "1003:1"])
        if filler == "full":
            initial_hand.extend(f"{cid}:1" for cid in range(1002, 1010))
        pile_cost = {"V": -1, "O": 0, "Q": 0, "K": 0, "X": 0, "L": 0, "Y": 0, "J": 4}
        initial_draw = [f"{cid}:{pile_cost.get(tag, 1)}"
                        for cid, tag in enumerate("SSSSSSS" if draw_pattern == "-" else draw_pattern, 1011)]
        before = min(10 - len(initial_hand), sum(prior_actions.count(token) for token in "hdf"))
        initial_hand.extend(initial_draw[:before])
        del initial_draw[:before]
        initial_discard = ([f"{cid}:2" for cid in range(1021, 1021 + discard)] if discard_pattern == "-" else
                           [f"{cid}:{pile_cost.get(tag, 1)}" for cid, tag in enumerate(discard_pattern, 1021)])
        initial_discard.extend(f"{cid}:-1" for cid, model in enumerate(prior_generated, 2000) if model in "PV")
        if blade_seed == "discard":
            initial_discard.append("1040:2")
        prefix_costs = {"a": 1, "s": 1, "e": 1, "c": 1, "W": 1, "n": 1, "j": 1, "J": 1, "z": 0, "o": 0, "r": 0}
        initial_discard.extend(f"{1120 + i}:{prefix_costs[action]}"
                               for i, action in enumerate(prior_actions) if action in prefix_costs)
        hand, draw, disc = initial_hand.copy(), initial_draw.copy(), initial_discard.copy()
        exhaust_tags = "S" * exhausted if exhaust_pattern == "-" else exhaust_pattern
        exh = [f"{cid}:{pile_cost.get(tag, 1)}" for cid, tag in enumerate(exhaust_tags, 1041)]
        if blade_seed == "exhaust":
            exh.append("1040:2")
        exh.extend(f"{1120 + i}:0" for i, action in enumerate(prior_actions) if action == "x")
        play: list[str] = []
        labels: dict[str, str] = {}
        if ok or pending:
            played = f"999:{cost + cost_delta}"
            hand = hand[1:] + draw[:drawn]
            draw = draw[drawn:]
            piles = {"draw": draw, "discard": disc, "hand": hand, "exhaust": exh}
            for source, cid in moved_to_exhaust:
                found = next(card for card in piles[source] if int(card.split(":")[0]) == cid)
                piles[source].remove(found)
                exh.append(found)
            if moved is not None:
                source, destination, cid, index = moved
                found = next(card for card in piles[source] if int(card.split(":")[0]) == cid)
                piles[source].remove(found)
                piles[destination].insert(index, found)
            for source, destination, cid in returned:
                found = next(card for card in piles[source] if int(card.split(":")[0]) == cid)
                piles[source].remove(found)
                piles[destination].append(found)
            groups = generated if isinstance(generated, list) else [generated] if generated else []
            instance_id = generated_first_id
            for model, dest, indices, generated_cost, keywords, *first in groups:
                if first:
                    instance_id = first[0]
                pile = {"hand": hand, "draw": draw, "discard": disc}[dest]
                for index in indices:
                    pile.insert(index, f"{instance_id}:{generated_cost}")
                    labels[str(instance_id)] = f"{model}:{keywords}"
                    instance_id += 1
            if automatic_discard:
                disc.append(hand.pop(0))
            if pending or mode == "EFFECT" or (
                enemy_hp == 0 and second_enemy_hp in (None, 0)
                and (kind != "power" or exhaust or result_pile is not None)
            ):
                play.append(played)
            elif exhaust or result_pile == "exhaust":
                exh.append(played)
            elif result_pile == "hand":
                hand.append(played)
            elif result_pile == "draw":
                draw.insert(0, played)
            elif kind != "power":
                disc.append(played)
        available_energy = energy - sum(prefix_costs.get(action, 0) for action in prior_actions)
        available_energy += 2 * prior_actions.count("z")  # Alignment
        spent = available_energy if cost_token == "X" else max(0, cost + until_played)
        after_energy = available_energy - (spent if (ok or pending) and mode != "EFFECT" else 0)
        if mode == "ROUND":
            if not retain_hand:
                disc.extend(hand)
                hand = []
            hand, draw = hand + draw[:round_draw], draw[round_draw:]
            after_energy = 3
        elif mode == "NEXT":
            # The first combat was won with a real Strike; a fresh fight
            # clones the original deck in the scenario's fixed arrangement.
            hand, draw, disc = initial_hand, initial_draw, initial_discard
            after_energy = 3
        if player_hp == 0 and ok and mode == "PLAY":
            # In this fixture P2 is alive: the dead owner loses resources and all five combat piles.
            hand, draw, disc, exh, play = [], [], [], [], []
            after_energy = 0
            final_stars = 0
        if pile_costs:
            for pile in (hand, draw, disc, exh, play):
                for i, encoded in enumerate(pile):
                    instance = int(encoded.partition(":")[0])
                    if instance in pile_costs:
                        pile[i] = f"{instance}:{pile_costs[instance]}"

        def powers(given: str, expected: str | None) -> str:
            if expected is not None:
                return expected
            return "-" if given == "-" else ";".join(f"{power}:0" for power in given.split(","))

        player = (player_hp, p_block if final_p_block is None else final_p_block,
                  after_energy if final_energy is None else final_energy,
                  capacity if final_capacity is None else final_capacity)
        ally = (0 if osty_before == "team-ko" else 70, a_block if final_a_block is None else final_a_block)
        projection = (str(ok), ",".join(map(str, player)), ",".join(map(str, ally)), f"{enemy_hp},{final_e_block}",
                      powers(p_powers, final_p_powers), powers(a_powers, final_a_powers),
                      powers(e_powers, final_e_powers), orbs if final_orbs is None else final_orbs,
                      *(",".join(pile) or "-" for pile in (hand, draw, disc, exh, play)))
        if target == "AE":
            projection = (*projection, str(enemy_hp))
        if target in ("E2", "RE2", "S2"):
            projection = (*projection, str(second_enemy_hp))
        if second_enemy_powers is not None:
            projection = (*projection, second_enemy_powers)
        if rng_draws is not None:
            projection = (*projection, str(rng_draws))
        if shuffle_draws is not None:
            projection = (*projection, str(shuffle_draws))
        if generated or check_no_generated:
            codes = (label for pile in (hand, draw, disc, exh, play) for card in pile
                     if (label := labels.get(card.partition(":")[0])) is not None)
            projection = (*projection, ",".join(codes) or "-")
        if osty_before != "-":
            projection = (*projection, osty_after)
        if stars is not None:
            projection = (*projection, str(stars if final_stars is None else final_stars))
        if blade_seed != "-":
            projection = (*projection, final_blades)
        if relic_counters is not None:
            projection = (*projection, relic_counters)
        if arrow_seed != "-":
            projection = (*projection, final_arrows)
        if retained_ids is not None:
            projection = (*projection, retained_ids)
        if ally_draw != "-":
            receiver_hand = [f"{cid}:1" for cid in range(1150, 1150 + ally_hand_size)]
            receiver_draw = [f"{cid}:{pile_cost.get(tag, 1)}" for cid, tag in enumerate(ally_draw, 1140)]
            receiver_discard = []
            if ally_taken is not None:
                card = receiver_draw.pop(ally_taken - 1140)
                (receiver_hand if ally_hand_size < 10 else receiver_discard).append(card)
            projection = (*projection, *(",".join(pile) or "-" for pile in (receiver_hand, receiver_draw, receiver_discard)))
        rows.append(("\t".join(map(str, fields)), "|".join(projection)))

    for mode in ("EFFECT", "PLAY"):
        for up in (0, 1):
            # OrbCmd caps at ten; RemoveCapacity removes occupied excess from
            # the tail, not by evoking it. In particular frost gives no block.
            add("CAPACITOR", up, mode=mode, final_capacity=(5, 6)[up])
            add("CAPACITOR", up, mode=mode, capacity=9, final_capacity=10)
            add("CAPACITOR", up, mode=mode, capacity=10, final_capacity=10)
            bulk_powers = f"STRENGTH_POWER:{(2, 3)[up]}:0;DEXTERITY_POWER:{(2, 3)[up]}:0"
            add("BULK_UP", up, mode=mode, capacity=2, orbs="lightning,frost",
                final_capacity=1, final_orbs="lightning", final_p_powers=bulk_powers)
            add("BULK_UP", up, mode=mode, capacity=2, orbs="lightning",
                final_capacity=1, final_p_powers=bulk_powers)
            add("BULK_UP", up, mode=mode, capacity=0, final_capacity=0, final_p_powers=bulk_powers)
            add("MODDED", up, mode=mode, final_capacity=4, drawn=(1, 2)[up], cost_delta=1)
            add("MODDED", up, mode=mode, capacity=10, final_capacity=10, drawn=(1, 2)[up], cost_delta=1)

            # CalculatedVar reads the current source quantity; Power hooks
            # then modify powered damage or block, not the observed operand.
            add("BODY_SLAM", up, mode=mode, p_block=7, a_block=13,
                p_powers="STRENGTH_POWER:2", enemy_hp=71)
            add("BODY_SLAM", up, mode=mode, a_block=13, enemy_hp=80)
            add("ASHEN_STRIKE", up, mode=mode, exhausted=2, discard=3, filler="skill",
                relics="dummy", tag="strike", enemy_hp=(65, 63)[up])
            add("MIND_BLAST", up, mode=mode, draw_pattern="VSS", discard=2, exhausted=4, enemy_hp=77)
            add("BULLY", up, mode=mode, e_powers="VULNERABLE_POWER:2", enemy_hp=(68, 65)[up])
            add("TIMES_UP", up, mode=mode, e_powers="DOOM_POWER:7", enemy_hp=73)
            add("STACK", up, mode=mode, final_p_block=(0, 3)[up])
            add("STACK", up, mode=mode, discard=2, final_p_block=(2, 5)[up])
            add("MIMIC", up, mode=mode, p_block=3, a_block=7,
                p_powers="DEXTERITY_POWER:2,FRAIL_POWER:1", a_powers="DEXTERITY_POWER:9", final_p_block=9)
            add("MIMIC", up, mode=mode, p_block=3, final_p_block=3)
            # DemonicShield's first command is a one-HP loss, bypassing block and
            # Strength/Weak. Its second command uses the owner's block/dexterity,
            # but Frail belongs to the target: 7 + truncate((5 + 2) * .75) = 12.
            add("DEMONIC_SHIELD", up, mode=mode, p_block=5, a_block=7,
                p_powers="STRENGTH_POWER:5,WEAK_POWER:1,DEXTERITY_POWER:2",
                a_powers="DEXTERITY_POWER:9,FRAIL_POWER:1", player_hp=69, final_a_block=12)
            add("DEMONIC_SHIELD", up, mode=mode, a_block=7, player_hp=69, final_a_block=7)
            add("ENTRENCH", up, mode=mode, p_block=7, p_powers="DEXTERITY_POWER:8,FRAIL_POWER:1",
                final_p_block=14)

            add("DOUBLE_ENERGY", up, mode=mode, final_energy=(8, 10)[up] if mode == "PLAY" else 10)
            add("BUBBLE_BUBBLE", up, mode=mode, p_powers="POISON_POWER:2")
            add("BUBBLE_BUBBLE", up, mode=mode, e_powers="POISON_POWER:2",
                final_e_powers=f"POISON_POWER:{(11, 14)[up]}:0")
            # Artifact is only consumed if the conditional Apply is reached.
            add("BUBBLE_BUBBLE", up, mode=mode, e_powers="ARTIFACT_POWER:1")
            add("BUBBLE_BUBBLE", up, mode=mode, e_powers="POISON_POWER:2,ARTIFACT_POWER:1",
                final_e_powers="POISON_POWER:2:0")
            add("DISMANTLE", up, mode=mode, p_powers="VULNERABLE_POWER:1", enemy_hp=(72, 70)[up])
            add("DISMANTLE", up, mode=mode, e_powers="VULNERABLE_POWER:1", enemy_hp=(56, 50)[up])
            add("IMPATIENCE", up, mode=mode, drawn=(2, 3)[up])
            add("IMPATIENCE", up, mode=mode, filler="skill", discard=2, drawn=(2, 3)[up])
            add("IMPATIENCE", up, mode=mode, filler="attack", drawn=0)
            add("FIGHT_ME", up, mode=mode, enemy_hp=(70, 68)[up],
                final_p_powers=f"STRENGTH_POWER:{(3, 4)[up]}:0", final_e_powers="STRENGTH_POWER:1:0")

    # Zero-energy and exact-payment boundaries, and explicit combat duration.
    add("BODY_SLAM", 0, mode="PLAY", energy=0, p_block=7, ok=0)
    add("BODY_SLAM", 1, mode="PLAY", energy=0, p_block=7, enemy_hp=73)
    add("DOUBLE_ENERGY", 0, mode="PLAY", energy=1, final_energy=0)
    add("DOUBLE_ENERGY", 1, mode="PLAY", energy=0, final_energy=0)
    # Dualcast evokes the same orb twice, not the next orb after the first.
    add("DUALCAST", 0, mode="PLAY", orbs="frost,dark", final_p_block=10, final_orbs="dark")
    add("DUALCAST", 1, mode="PLAY", orbs="frost", final_p_block=10, final_orbs="-")
    add("DUALCAST", 0, mode="PLAY")
    add("DOUBLE_ENERGY", 0, mode="PLAY", energy=4,
        p_powers="NO_ENERGY_GAIN_POWER:1", final_energy=3)
    # OrbCmd uses Focus for Frost/Lightning, shares Frost with Hibernate allies,
    # rolls singleton lightning targets and checks IsOverOrEnding before every evoke.
    add("QUADCAST", 0, mode="PLAY", orbs="frost,dark", p_powers="FOCUS_POWER:2,HIBERNATE_POWER:1",
        final_p_block=28, final_a_block=28, final_orbs="dark")
    add("QUADCAST", 1, mode="PLAY", energy=0, orbs="lightning,dark", p_powers="FOCUS_POWER:50",
        enemy_hp=0, rng_draws=2)
    add("QUADCAST", 1, mode="PLAY", energy=0)
    add("MULTI_CAST", 0, mode="PLAY", energy=0, orbs="frost,dark")
    add("MULTI_CAST", 1, mode="PLAY", energy=0, orbs="frost,dark", final_p_block=5, final_orbs="dark")
    add("MULTI_CAST", 0, mode="PLAY", energy=0, relics="chemical", orbs="plasma,frost",
        p_powers="FOCUS_POWER:5", final_energy=4, final_orbs="frost")
    add("MULTI_CAST", 0, mode="PLAY", energy=3, orbs="lightning,frost",
        enemy_hp=72, second_enemy_hp=64, rng_draws=3, final_orbs="frost")
    add("TEMPEST", 0, mode="PLAY", energy=0, capacity=0)
    add("TEMPEST", 1, mode="PLAY", energy=0, final_orbs="lightning")
    add("TEMPEST", 0, mode="PLAY", energy=2, capacity=2, orbs="frost,lightning",
        p_powers="FOCUS_POWER:2", enemy_hp=70, rng_draws=1, final_p_block=7, final_orbs="lightning,lightning")
    # A lethal overflow evoke does not cancel the channel that is already in progress.
    add("TEMPEST", 0, mode="PLAY", energy=12, capacity=1, enemy_hp=0, rng_draws=10, final_orbs="lightning")
    add("BARRAGE", 0, mode="PLAY", orbs="-")
    add("BARRAGE", 0, mode="PLAY", orbs="frost,frost,lightning", enemy_hp=65)
    add("BARRAGE", 1, mode="PLAY", orbs="frost,frost,lightning",
        p_powers="STRENGTH_POWER:2", enemy_hp=53)
    add("BARRAGE", 1, mode="PLAY", orbs="frost,frost,lightning",
        e_powers="THORNS_POWER:70", player_hp=0, enemy_hp=73)
    add("CHILL", 0, mode="PLAY", energy=0, final_orbs="frost")
    add("CHILL", 1, mode="PLAY", energy=0, capacity=1, orbs="lightning",
        final_orbs="frost", final_p_block=5, rng_draws=1, second_enemy_hp=72)
    add("COMPILE_DRIVER", 0, mode="PLAY", enemy_hp=73)
    add("COMPILE_DRIVER", 1, mode="PLAY", orbs="frost,frost,lightning", enemy_hp=70, drawn=2)
    add("COMPILE_DRIVER", 0, mode="PLAY", orbs="frost,dark,lightning", filler="full", enemy_hp=73, drawn=1)
    add("COMPILE_DRIVER", 1, mode="PLAY", orbs="frost,frost,lightning",
        p_powers="STRENGTH_POWER:70", enemy_hp=0)
    # Attack counts use the live hand; the other piles do not supply extra hits.
    add("FLECHETTES", 0, mode="PLAY", tag="factory", filler="attack")
    add("FLECHETTES", 0, mode="PLAY", tag="factory", filler="mixed", enemy_hp=75)
    add("FLECHETTES", 1, mode="PLAY", filler="full", enemy_hp=17)
    # Fiend Fire snapshots all hand cards before exhausting each; the played attack
    # moves to Exhaust after its hits and also triggers Feel No Pain.
    add("FIEND_FIRE", 0, mode="PLAY", p_powers="FEEL_NO_PAIN_POWER:3", final_p_block=3)
    add("FIEND_FIRE", 0, mode="PLAY", filler="mixed", enemy_hp=59,
        p_powers="FEEL_NO_PAIN_POWER:3", final_p_block=12,
        moved_to_exhaust=(("hand", 1001), ("hand", 1002), ("hand", 1003)))
    add("FIEND_FIRE", 1, mode="PLAY", filler="status", enemy_hp=70, moved_to_exhaust=(("hand", 1001),))
    add("FLAK_CANNON", 0, mode="PLAY", rng_draws=0)
    add("FLAK_CANNON", 0, mode="PLAY", filler="skill", draw_pattern="SV", enemy_hp=72, rng_draws=1,
        moved_to_exhaust=(("draw", 1012),))
    add("FLAK_CANNON", 1, mode="PLAY", filler="status", draw_pattern="VS", prior_generated="V",
        p_powers="FEEL_NO_PAIN_POWER:3", final_p_block=9, enemy_hp=69, second_enemy_hp=58, rng_draws=3,
        moved_to_exhaust=(("hand", 1001), ("draw", 1011), ("discard", 2000)))
    # Combat-pile choices reserve after the prefix effect. A source move is not a draw.
    add("HEADBUTT", 0, mode="PLAY", discard=2, choice=1022, enemy_hp=71,
        moved=("discard", "draw", 1022, 0))
    add("HEADBUTT", 1, mode="PLAY", discard=2, enemy_hp=68, ok=0, pending=True)
    add("HEADBUTT", 1, mode="PLAY", discard=2, enemy_hp=0, p_powers="STRENGTH_POWER:80")
    add("HOLOGRAM", 0, mode="PLAY", discard=0, final_p_block=3)
    add("HOLOGRAM", 1, mode="PLAY", discard=1, final_p_block=5,
        moved=("discard", "hand", 1021, 0))
    add("GRAVEBLAST", 0, mode="PLAY", discard=1, enemy_hp=76,
        moved=("discard", "hand", 1021, 0))
    add("GRAVEBLAST", 1, mode="PLAY", discard=2, choice=1021, enemy_hp=74,
        moved=("discard", "hand", 1021, 0))
    add("WISH", 0, mode="PLAY", draw_pattern="AVS", choice=1012, rng_draws=0,
        moved=("draw", "hand", 1012, 0))
    add("SECRET_TECHNIQUE", 0, mode="PLAY", draw_pattern="ASHSH", choice=1014,
        moved=("draw", "hand", 1014, 0))
    add("SECRET_TECHNIQUE", 1, mode="PLAY", draw_pattern="ASHSH", choice=1011, ok=0, pending=True)
    add("SECRET_WEAPON", 1, mode="PLAY", draw_pattern="SSAS",
        moved=("draw", "hand", 1013, 0))
    add("SECRET_WEAPON", 0, mode="PLAY", draw_pattern="SSV")
    add("LOCKED_IN", 1, mode="PLAY", draw_pattern="ASH",
        moved=("draw", "hand", 1013, 0))
    add("LOCKED_IN", 0, mode="PLAY", draw_pattern="AHSH", choice=1014,
        moved=("draw", "hand", 1014, 0))
    # Delayed Block stores the amount before Block's stat cap and consumes the power
    # after turn-start block clear, without applying Dexterity/Frail again.
    add("DODGE_AND_ROLL", 0, mode="PLAY", p_block=999999997, final_p_block=999999999,
        p_powers="DEXTERITY_POWER:2,FRAIL_POWER:2",
        final_p_powers="DEXTERITY_POWER:2:0;FRAIL_POWER:2:0;BLOCK_NEXT_TURN_POWER:4:0")
    add("DODGE_AND_ROLL", 1, mode="ROUND",
        p_powers="DEXTERITY_POWER:2,FRAIL_POWER:2,BLOCK_NEXT_TURN_POWER:3", final_p_block=9,
        final_p_powers="DEXTERITY_POWER:2:0;FRAIL_POWER:1:0")
    add("GLITTERSTREAM", 0, mode="PLAY", p_block=2, p_powers="DEXTERITY_POWER:3,FRAIL_POWER:2",
        final_p_block=12, final_p_powers="DEXTERITY_POWER:3:0;FRAIL_POWER:2:0;BLOCK_NEXT_TURN_POWER:6:0")
    add("GLITTERSTREAM", 1, mode="ROUND", p_powers="DEXTERITY_POWER:1,FRAIL_POWER:2",
        final_p_block=6, final_p_powers="DEXTERITY_POWER:1:0;FRAIL_POWER:1:0")
    add("PROLONG", 0, mode="ROUND", p_block=9, final_p_block=9, p_powers="FRAIL_POWER:2",
        final_p_powers="FRAIL_POWER:1:0")
    add("PROLONG", 1, mode="PLAY", p_block=3, p_powers="BLOCK_NEXT_TURN_POWER:2",
        final_p_powers="BLOCK_NEXT_TURN_POWER:5:0")
    add("EQUILIBRIUM", 1, mode="ROUND", filler="skill", retain_hand=True, final_p_powers="-")
    add("EXPERTISE", 0, mode="ROUND", filler="skill", drawn=2, retain_hand=True,
        p_powers="RETAIN_HAND_POWER:1", final_p_powers="RETAIN_HAND_POWER:1:0")
    # Thunder follows the original Lightning target without a second RNG draw.
    add("DUALCAST", 0, mode="PLAY", orbs="lightning", p_powers="THUNDER_POWER:8,FOCUS_POWER:2",
        final_orbs="-", enemy_hp=44, rng_draws=2)
    add("DUALCAST", 1, mode="PLAY", orbs="lightning", a_powers="THUNDER_POWER:11",
        final_orbs="-", enemy_hp=64, rng_draws=2)
    add("DUALCAST", 0, mode="PLAY", orbs="lightning", p_powers="THUNDER_POWER:8,FOCUS_POWER:75",
        final_orbs="-", enemy_hp=0, second_enemy_hp=0, rng_draws=2)
    add("THUNDER", 1, mode="ROUND", orbs="lightning", final_p_powers="THUNDER_POWER:11:0", enemy_hp=77)
    # Voltaic counts successful Lightning channels, including evoked orbs; evaluating
    # the count again inside the loop would incorrectly increase its own bound.
    add("VOLTAIC", 0, mode="PLAY", pre_channels="LFL", final_orbs="lightning,lightning,lightning",
        enemy_hp=72, final_p_block=5, rng_draws=1)
    add("VOLTAIC", 1, mode="PLAY", capacity=1, pre_channels="LFL", final_orbs="lightning",
        enemy_hp=56, final_p_block=5, rng_draws=3)
    add("VOLTAIC", 0, mode="PLAY", capacity=0, pre_channels="LFL", final_orbs="-", rng_draws=0)
    # Successful enqueues count even if an earlier orb had to be evoked.
    # Exactly the seventh deals unpowered damage, even against multiple enemies.
    for count, hp in ((6, 80), (7, 50), (8, 50)):
        add("TEMPEST", 0, mode="PLAY", energy=count, capacity=10, relics="metronome:0",
            enemy_hp=hp, final_orbs=",".join(["lightning"] * count),
            relic_counters=f"METRONOME:{count}")
    add("CHILL", 0, mode="PLAY", capacity=1, orbs="frost", relics="metronome:6",
        p_powers="STRENGTH_POWER:12", enemy_hp=50, second_enemy_hp=50, final_p_block=10,
        final_orbs="frost", relic_counters="METRONOME:8")
    add("TEMPEST", 0, mode="PLAY", energy=7, capacity=0, relics="metronome:6",
        relic_counters="METRONOME:6")
    add("TEMPEST", 0, mode="PLAY", energy=1, capacity=10, relics="melted-metronome:6",
        final_orbs="lightning", relic_counters="METRONOME:6")
    # Stars are paid before the card's program, but Black Hole's spend burst is
    # after it. In Falling Star, premature damage would consume Slippery first.
    star_powers = "BLACK_HOLE_POWER:3,CHILD_OF_THE_STARS_POWER:2"
    add("ALIGNMENT", 0, mode="PLAY", stars=1, star_cost=2, p_powers=star_powers, ok=0)
    add("ALIGNMENT", 1, mode="PLAY", stars=4, star_cost=2, final_stars=2,
        p_powers=f"{star_powers},DEXTERITY_POWER:7,FRAIL_POWER:2",
        final_energy=8, final_p_block=4, enemy_hp=77)
    add("FALLING_STAR", 0, mode="PLAY", stars=2, star_cost=2, final_stars=0,
        p_powers=star_powers, final_p_block=4, e_powers="SLIPPERY_POWER:1",
        final_e_powers="WEAK_POWER:1:0;VULNERABLE_POWER:1:0", enemy_hp=76)
    add("GATHER_LIGHT", 0, mode="PLAY", stars=0, final_stars=1, p_powers=star_powers,
        e_powers="VULNERABLE_POWER:1", enemy_hp=77, second_enemy_hp=77, final_p_block=8)
    add("GATHER_LIGHT", 1, mode="PLAY", stars=3, final_stars=4, a_powers=star_powers, final_p_block=11)
    add("HIDDEN_CACHE", 1, mode="PLAY", stars=0, final_stars=1, p_powers=star_powers, enemy_hp=77,
        final_p_powers="BLACK_HOLE_POWER:3:0;CHILD_OF_THE_STARS_POWER:2:0;STAR_NEXT_TURN_POWER:4:0")
    add("HIDDEN_CACHE", 1, mode="ROUND", stars=0, final_stars=5, p_powers=star_powers, enemy_hp=74)
    add("CONVERGENCE", 1, mode="ROUND", stars=3, final_stars=5, final_energy=4,
        filler="skill", retain_hand=True, p_powers="BLACK_HOLE_POWER:4", enemy_hp=76)
    add("ROYAL_GAMBLE", 0, mode="PLAY", stars=6, star_cost=5, final_stars=10,
        p_powers=star_powers, final_p_block=10, enemy_hp=74)
    # Star X uses the captured payment plus Chemical X; spending listeners see only the actual payment.
    add("STARDUST", 0, mode="PLAY", stars=3, star_cost="X", final_stars=0,
        relics="mini,dust:8,chemical", relic_counters="MINI_REGENT:1,GALACTIC_DUST:1,CHEMICAL_X:-1",
        final_p_powers="STRENGTH_POWER:1:0", final_p_block=10, enemy_hp=50, rng_draws=5)
    add("STARDUST", 1, mode="PLAY", stars=0, star_cost="X", final_stars=0,
        relics="chemical,mini,dust:9", relic_counters="CHEMICAL_X:-1,MINI_REGENT:-1,GALACTIC_DUST:9",
        enemy_hp=66, rng_draws=2)
    add("STARDUST", 0, mode="PLAY", stars=12, star_cost="X", final_stars=0, relics="dust:9",
        relic_counters="GALACTIC_DUST:1", final_p_block=20, enemy_hp=20, rng_draws=12,
        p_powers="DEXTERITY_POWER:5,FRAIL_POWER:2")
    add("STARDUST", 1, mode="PLAY", stars=2, star_cost="X", final_stars=0,
        relics="melted-chemical,mini:1,melted-dust:9",
        relic_counters="CHEMICAL_X:-1,MINI_REGENT:1,GALACTIC_DUST:9", enemy_hp=66, rng_draws=2)
    add("ROYAL_GAMBLE", 0, mode="ROUND", stars=6, star_cost=5, final_stars=10,
        relics="dust:7,mini:1", relic_counters="GALACTIC_DUST:2,MINI_REGENT:0")
    add("BRIGHTEN_UP", 0, mode="PLAY", p_powers="DEXTERITY_POWER:5,FRAIL_POWER:2",
        relics="regalite", ally_relics="regalite", relic_counters="REGALITE:1", final_p_block=4,
        generated=[("SADNESS", "hand", (0, 1), -1, "0110"), ("JOY", "hand", (2, 3), 0, "1000")])
    add("TURBO", 0, mode="ROUND", relics="regalite:1", relic_counters="REGALITE:0",
        generated=("VOID", "discard", (0,), -1, "0011"))
    add("WROUGHT_IN_WAR", 0, mode="PLAY", p_powers="STRENGTH_POWER:80", enemy_hp=0,
        relics="regalite:1,mini:1,dust:9", relic_counters="REGALITE:0,MINI_REGENT:0,GALACTIC_DUST:9",
        check_no_generated=True)
    # The played card has left the hand before measuring the remaining slots.
    add("SCRAWL", 0, mode="PLAY", filler="full", draw_pattern="VSSSSSS", drawn=1, final_energy=3)
    add("SCRAWL", 1, mode="PLAY", drawn=7)
    add("SCRAWL", 0, mode="PLAY", relics="fiddle")
    add("SCRAWL", 0, mode="PLAY", ally_relics="fiddle", drawn=7)
    add("SCRAWL", 1, mode="ROUND", p_powers="NO_DRAW_POWER:1", final_p_powers="-")
    add("CRASH_LANDING", 0, mode="PLAY", filler="full", enemy_hp=57, p_powers="SMOKESTACK_POWER:2",
        generated=("DEBRIS", "hand", (9,), 1, "1000"))
    add("CRASH_LANDING", 1, mode="PLAY", enemy_hp=54, relics="regalite", final_p_block=4,
        generated=("DEBRIS", "hand", tuple(range(10)), 1, "1000"))
    add("CRASH_LANDING", 1, mode="PLAY", p_powers="STRENGTH_POWER:80", enemy_hp=0, check_no_generated=True)
    # The loop calls the single-Shiv helper each time. The Moon instead allocates
    # the whole batch, inserts base Shivs, then upgrades those exact instances.
    add("BLADE_DANCE", 0, mode="PLAY", filler="full", p_powers="ARSENAL_POWER:2",
        final_p_powers="ARSENAL_POWER:2:0;STRENGTH_POWER:6:0",
        generated=[("SHIV", "hand", (9,), 0, "1000"), ("SHIV", "discard", (0, 1), 0, "1000", 2002)])
    add("BLADE_DANCE", 1, mode="PLAY", generated=("SHIV", "hand", (0, 1, 2, 3), 0, "1000"))
    add("CLOAK_AND_DAGGER", 0, mode="PLAY", final_p_block=6, generated=("SHIV", "hand", (0,), 0, "1000"))
    add("CLOAK_AND_DAGGER", 1, mode="PLAY", p_powers="DEXTERITY_POWER:2,FRAIL_POWER:1",
        final_p_block=6, generated=("SHIV", "hand", (0, 1), 0, "1000"))
    for up in (0, 1):
        add("FAN_OF_KNIVES", up, mode="PLAY", final_p_powers="FAN_OF_KNIVES_POWER:1:0",
            generated=("SHIV", "hand", tuple(range(4 + up)), 0, "1000", 2001))
        add("UP_MY_SLEEVE", up, mode="PLAY", cost_delta=-1,
            generated=("SHIV", "hand", tuple(range(3 + up)), 0, "1000"))
    add("LEADING_STRIKE", 0, mode="PLAY", tag="strike", relics="dummy", enemy_hp=74,
        generated=("SHIV", "hand", (0, 1), 0, "1000"))
    add("LEADING_STRIKE", 1, mode="PLAY", tag="strike", p_powers="STRENGTH_POWER:80",
        enemy_hp=0, check_no_generated=True)
    add("SHIV", 0, mode="PLAY", tag="shiv", p_powers="ACCURACY_POWER:4",
        a_powers="FAN_OF_KNIVES_POWER:1,ACCURACY_POWER:8", enemy_hp=72, second_enemy_hp=80)
    add("SHIV", 1, mode="PLAY", tag="shiv", p_powers="FAN_OF_KNIVES_POWER:1,ACCURACY_POWER:6",
        enemy_hp=68, second_enemy_hp=68)
    add("THE_MOON", 0, mode="PLAY", filler="full", generated=("SHIV", "hand", (9,), 0, "1000"))
    add("THE_MOON", 1, mode="PLAY", filler="mixed", p_powers="ARSENAL_POWER:1",
        final_p_powers="ARSENAL_POWER:1:0;STRENGTH_POWER:7:0",
        generated=("SHIV", "hand", tuple(range(3, 10)), 0, "1000+1"))
    # Uppercase arrow statuses carry DestroyAfterImpaled. Existing arrows keep their order.
    add("QUIVER", 0, mode="PLAY", arrow_seed="aDrA", final_arrows="aDrAr")
    add("QUIVER", 1, mode="ROUND", arrow_seed="r", final_arrows="rrr")
    # Full-pile projection checks actual Exhaust and the ordered debuff results.
    for up, hp in ((0, 50), (1, 40)):
        add("SKY_SHOT", up, mode="PLAY", arrow_seed="r", final_arrows="a", enemy_hp=hp,
            final_e_powers="IMPALED_POWER:1:0")
    add("HOBBLING_SHOT", 0, mode="PLAY", arrow_seed="r", final_arrows="a", enemy_hp=67,
        e_powers="ARTIFACT_POWER:1", final_e_powers="IMPALED_POWER:1:0;VULNERABLE_POWER:1:0")
    add("MOMENTUM_STRIKE", 0, mode="PLAY", tag="strike", relics="dummy", until_played=2,
        cost_delta=-1, enemy_hp=66)
    add("MOMENTUM_STRIKE", 1, mode="ROUND", tag="strike", p_powers="STRENGTH_POWER:2",
        cost_delta=-1, enemy_hp=63)
    # Temporary PowerModel subclasses apply their linked stat before installing
    # the tracker; stacks adjust the live stat, expiration goes through Artifact.
    add("ANTICIPATE", 0, mode="PLAY", final_p_powers="DEXTERITY_POWER:2:0;ANTICIPATE_POWER:2:0")
    add("ANTICIPATE", 1, mode="PLAY", p_powers="DEXTERITY_POWER:4,ANTICIPATE_POWER:2",
        final_p_powers="DEXTERITY_POWER:8:0;ANTICIPATE_POWER:6:0")
    add("ANTICIPATE", 0, mode="ROUND", p_powers="DEXTERITY_POWER:4,ANTICIPATE_POWER:2",
        final_p_powers="DEXTERITY_POWER:2:0")
    add("ANTICIPATE", 1, mode="ROUND", p_powers="ARTIFACT_POWER:1,DEXTERITY_POWER:2",
        final_p_powers="DEXTERITY_POWER:6:0")
    add("DARK_SHACKLES", 0, mode="PLAY", e_powers="STRENGTH_POWER:3,ARTIFACT_POWER:1",
        final_e_powers="STRENGTH_POWER:3:0")
    add("DARK_SHACKLES", 1, mode="PLAY", e_powers="STRENGTH_POWER:3",
        final_e_powers="STRENGTH_POWER:-12:0;DARK_SHACKLES_POWER:15:0")
    add("DARK_SHACKLES", 1, mode="ROUND", e_powers="STRENGTH_POWER:3",
        final_e_powers="STRENGTH_POWER:3:0")
    add("COORDINATE", 0, mode="PLAY", a_powers="STRENGTH_POWER:2",
        final_a_powers="STRENGTH_POWER:7:0;COORDINATE_POWER:5:0")
    add("COORDINATE", 1, mode="ROUND", a_powers="STRENGTH_POWER:2",
        final_a_powers="STRENGTH_POWER:2:0")
    add("HOTFIX", 1, mode="ROUND", p_powers="BARRICADE_POWER:1", orbs="frost", final_p_block=4)
    add("CHO_BARBS", 0, mode="PLAY", final_p_block=7, final_p_powers="THORNS_POWER:3:0;CHO_BARBS_POWER:3:0")
    add("CHO_BARBS", 1, mode="ROUND", p_powers="THORNS_POWER:2", final_p_powers="THORNS_POWER:2:0")
    add("SHIV", 0, mode="PLAY", tag="shiv", relics="helical", enemy_hp=76,
        final_p_powers="DEXTERITY_POWER:1:0;HELICAL_DART_POWER:1:0")
    add("SHIV", 1, mode="PLAY", tag="shiv", relics="melted-helical", ally_relics="helical", enemy_hp=74)
    add("SHIV", 1, mode="ROUND", tag="shiv", relics="helical", p_powers="DEXTERITY_POWER:2",
        final_p_powers="DEXTERITY_POWER:2:0", enemy_hp=74)
    add("SHIV", 0, mode="PLAY", tag="shiv", relics="helical", p_powers="STRENGTH_POWER:80", enemy_hp=0)
    add("HYPERBEAM", 0, mode="PLAY", p_powers="FOCUS_POWER:4", enemy_hp=56,
        final_p_powers="FOCUS_POWER:1:0;HYPERBEAM_FOCUS_DOWN_POWER:3:0")
    add("HYPERBEAM", 1, mode="PLAY", p_powers="ARTIFACT_POWER:1,FOCUS_POWER:2", enemy_hp=50,
        final_p_powers="FOCUS_POWER:2:0")
    add("HYPERBEAM", 1, mode="ROUND", p_powers="BARRICADE_POWER:1,FOCUS_POWER:4", orbs="frost",
        final_p_block=3, enemy_hp=50)
    add("HYPERBEAM", 0, mode="PLAY", p_powers="STRENGTH_POWER:80", enemy_hp=0)
    # Card overrides choose the location first, and modifiers see the running
    # location. A Rebound stack is used only if it actually redirected the card.
    add("PARTICLE_WALL", 0, mode="PLAY", stars=4, star_cost=2, final_stars=2,
        filler="skill", result_pile="hand", final_p_block=9, p_powers="REBOUND_POWER:1")
    add("PARTICLE_WALL", 1, mode="PLAY", stars=2, star_cost=2, final_stars=0,
        final_p_block=12, p_powers="CORRUPTION_POWER:1", result_pile="exhaust")
    add("SHINING_STRIKE", 1, mode="PLAY", stars=2, final_stars=4, energy=0, until_played=-1,
        tag="strike", relics="dummy", p_powers="BLACK_HOLE_POWER:3,REBOUND_POWER:1",
        enemy_hp=63, result_pile="draw")
    add("REBOUND", 0, mode="PLAY", enemy_hp=71, final_p_powers="REBOUND_POWER:1:0")
    add("REBOUND", 1, mode="PLAY", enemy_hp=68, p_powers="REBOUND_POWER:1",
        final_p_powers="REBOUND_POWER:1:0", result_pile="draw")
    add("REBOUND", 0, mode="ROUND", enemy_hp=71, final_p_powers="-")
    add("GATHER_LIGHT", 0, mode="PLAY", energy=0, stars=0, final_stars=1, final_energy=0,
        p_powers="REBOUND_POWER:1,CORRUPTION_POWER:1,FEEL_NO_PAIN_POWER:3",
        final_p_powers="CORRUPTION_POWER:1:0;FEEL_NO_PAIN_POWER:3:0", final_p_block=11, result_pile="exhaust")
    add("GATHER_LIGHT", 0, mode="PLAY", energy=0, stars=0, final_stars=1, final_energy=0,
        p_powers="CORRUPTION_POWER:1,REBOUND_POWER:1", final_p_block=8, result_pile="exhaust")
    add("GATHER_LIGHT", 0, mode="PLAY", energy=0, a_powers="CORRUPTION_POWER:1", ok=0)
    # Draw happens before the hand choice; the same instance goes above the old
    # top card. Thinking Ahead+ changes the result pile and not the draw count.
    add("PHOTON_CUT", 0, mode="PLAY", enemy_hp=70, drawn=1, moved=("hand", "draw", 1011, 0))
    add("PHOTON_CUT", 1, mode="PLAY", enemy_hp=67, drawn=2, choice=1012, moved=("hand", "draw", 1012, 0))
    add("GLIMMER", 0, mode="PLAY", drawn=3, choice=1012, moved=("hand", "draw", 1012, 0))
    add("GLIMMER", 1, mode="PLAY", drawn=4, ok=0, pending=True)
    add("GLIMMER", 0, mode="PLAY", draw_pattern="")
    for upgraded in (0, 1):
        add("THINKING_AHEAD", upgraded, mode="PLAY", drawn=2, choice=1011,
            moved=("hand", "draw", 1011, 0))
    # Snapshot the previous After Image amount before the card itself can add it.
    add("AFTERIMAGE", 0, mode="PLAY", a_powers="AFTERIMAGE_POWER:7", final_p_powers="AFTERIMAGE_POWER:1:0")
    add("AFTERIMAGE", 1, mode="PLAY", p_powers="AFTERIMAGE_POWER:2,DEXTERITY_POWER:2,FRAIL_POWER:3",
        final_p_powers="AFTERIMAGE_POWER:3:0;DEXTERITY_POWER:2:0;FRAIL_POWER:3:0", final_p_block=2)
    add("SOUL", 1, mode="PLAY", drawn=3, p_powers="HAUNT_POWER:7,DEVOUR_LIFE_POWER:2,AFTERIMAGE_POWER:1",
        e_powers="ENRAGE_POWER:2,VULNERABLE_POWER:2", enemy_hp=73, rng_draws=1, final_p_block=1,
        final_e_powers="ENRAGE_POWER:2:0;VULNERABLE_POWER:2:0;STRENGTH_POWER:2:0",
        osty_before="absent", osty_after="2000:2:2:1")
    add("SOUL", 0, mode="PLAY", drawn=2, a_powers="HAUNT_POWER:7,DEVOUR_LIFE_POWER:2",
        rng_draws=0, osty_before="absent", osty_after="-")
    add("GATHER_LIGHT", 0, mode="PLAY", e_powers="ENRAGE_POWER:3",
        p_powers="HAUNT_POWER:7,DEVOUR_LIFE_POWER:2", final_p_block=8, rng_draws=0,
        final_e_powers="ENRAGE_POWER:3:0;STRENGTH_POWER:3:0", osty_before="absent", osty_after="-")
    add("REBOUND", 0, mode="PLAY", e_powers="ENRAGE_POWER:3", enemy_hp=71, final_p_powers="REBOUND_POWER:1:0")
    # Count generation events by creator and model, not the number of status cards in combat.
    add("ANGUISH", 0, mode="PLAY", enemy_hp=74)
    add("ANGUISH", 1, mode="PLAY", prior_generated="PAVP", p_powers="STRENGTH_POWER:1", enemy_hp=58)
    # A prior draw by the ally does not count; advancing their extra turn invalidates the old player-turn stamp.
    add("DEATH_MARCH", 0, mode="PLAY", prior_actions="hAd", enemy_hp=68)
    add("DEATH_MARCH", 1, mode="PLAY", prior_actions="dthd", enemy_hp=65)
    add("DEATH_MARCH", 0, mode="PLAY", filler="full", prior_actions="d", enemy_hp=72)
    add("MURDER", 1, mode="PLAY", prior_actions="dthdA", enemy_hp=76)
    # Count finished plays from all players, excluding the Gold Axe currently in Play.
    add("GOLD_AXE", 0, mode="PLAY")
    add("GOLD_AXE", 1, mode="PLAY", prior_actions="F", enemy_hp=74)
    add("SUPERMASSIVE", 1, mode="PLAY", prior_generated="PVAP", enemy_hp=63)
    add("ANGUISH", 0, mode="PLAY", prior_generated="AV", enemy_hp=74)
    # Generation effects use the creator, including when hand overflow changes the destination.
    add("RUMMAGE", 0, mode="PLAY", filler="full", drawn=1, relics="fertilizer", ally_relics="fertilizer",
        p_powers="SMOKESTACK_POWER:5,ALL_IS_WELL_POWER:4,DEXTERITY_POWER:7,FRAIL_POWER:2",
        a_powers="SMOKESTACK_POWER:12,ALL_IS_WELL_POWER:9", e_powers="VULNERABLE_POWER:2",
        final_p_block=4, enemy_hp=75, second_enemy_hp=75,
        final_p_powers="SMOKESTACK_POWER:5:0;ALL_IS_WELL_POWER:4:0;DEXTERITY_POWER:7:0;FRAIL_POWER:2:0;STRENGTH_POWER:1:0",
        generated=("SADNESS", "discard", (0,), -1, "0110"))
    add("RUMMAGE", 1, mode="PLAY", drawn=4, relics="melted-fertilizer",
        generated=("SADNESS", "hand", (4,), -1, "0110"))
    add("TURBO", 0, mode="PLAY", relics="fertilizer",
        p_powers="SMOKESTACK_POWER:6,ALL_IS_WELL_POWER:4,STRENGTH_POWER:9",
        final_energy=7, enemy_hp=74, generated=("VOID", "discard", (0,), -1, "0011"))
    add("MIGHTY_SHIELD", 0, mode="PLAY", p_powers="SMOKESTACK_POWER:80",
        final_p_block=20, enemy_hp=0, rng_draws=1, generated=("DAZED", "draw", (7,), -1, "0011"))
    # Decimal-cast loops allocate a homogeneous batch; callbacks run in insertion order.
    add("BRIGHTEN_UP", 0, mode="PLAY",
        generated=[("SADNESS", "hand", (0, 1), -1, "0110"), ("JOY", "hand", (2, 3), 0, "1000")])
    # The first Sadness listener allocates Strength after both Sadness cards, before the Joy batch.
    add("BRIGHTEN_UP", 1, mode="PLAY", filler="full", relics="fertilizer", enemy_hp=70, final_p_block=8,
        p_powers="SMOKESTACK_POWER:5,ALL_IS_WELL_POWER:4,ARSENAL_POWER:1",
        final_p_powers="SMOKESTACK_POWER:5:0;ALL_IS_WELL_POWER:4:0;ARSENAL_POWER:1:0;STRENGTH_POWER:7:0",
        generated=[("SADNESS", "hand", (9,), -1, "0110"), ("SADNESS", "discard", (0,), -1, "0110"),
                   ("JOY", "discard", (1, 2, 3), 0, "1000", 2003)])
    add("JEST", 1, mode="PLAY", p_powers="FRAIL_POWER:1,DEXTERITY_POWER:2,ALL_IS_WELL_POWER:4",
        final_p_block=19, generated=("SADNESS", "hand", (0,), -1, "0110"))
    add("SORROWFUL_STRIKE", 1, mode="PLAY", tag="strike", relics="dummy",
        p_powers="SMOKESTACK_POWER:5", enemy_hp=50, generated=("SADNESS", "hand", (0, 1), -1, "0110"))
    add("SORROWFUL_STRIKE", 0, mode="PLAY", p_powers="SMOKESTACK_POWER:67",
        enemy_hp=0, generated=("SADNESS", "hand", (0,), -1, "0110"))
    add("JOY", 0, mode="PLAY", tag="factory", drawn=1, final_energy=6)
    # Clone the mutable source before its after-play cost cleanup. The adaptive clone appends an absolute cost.
    add("ANGER", 1, mode="PLAY", until_played=2, enemy_hp=72,
        generated=("ANGER", "discard", (0,), 2, "0000+1"))
    add("ANGER", 0, mode="PLAY", p_powers="STRENGTH_POWER:80", enemy_hp=0, check_no_generated=True)
    add("ADAPTIVE_STRIKE", 1, mode="PLAY", until_played=1, tag="strike", relics="dummy",
        p_powers="ARSENAL_POWER:2,PILLAR_OF_CREATION_POWER:4", enemy_hp=54, final_p_block=4,
        final_p_powers="ARSENAL_POWER:2:0;PILLAR_OF_CREATION_POWER:4:0;STRENGTH_POWER:2:0",
        generated=("ADAPTIVE_STRIKE", "discard", (0,), 0, "0000+1"))
    add("UNDEATH", 1, mode="PLAY", p_powers="DEXTERITY_POWER:3", final_p_block=12,
        generated=("UNDEATH", "discard", (0,), 0, "0000+1"))
    add("DUAL_WIELD", 0, mode="PLAY", filler="skill", check_no_generated=True)
    add("DUAL_WIELD", 0, mode="PLAY", filler="attack",
        generated=("STRIKE_IRONCLAD", "hand", (1,), 1, "0000"))
    add("DUAL_WIELD", 1, mode="PLAY", filler="mixed", choice=1002, p_powers="PILLAR_OF_CREATION_POWER:3", final_p_block=6,
        generated=("HAUNT", "hand", (3, 4), 1, "0000+1"))
    add("DUAL_WIELD", 1, mode="PLAY", filler="mixed", choice=1003, ok=0, pending=True, check_no_generated=True)
    # Result-pile, explicit command and pile-selected exhaustion share listeners.
    exhaust_powers = "FEEL_NO_PAIN_POWER:3,DEXTERITY_POWER:6,FRAIL_POWER:1"
    add("DEBRIS", 0, mode="PLAY", tag="factory", relics="charon", ally_relics="charon",
        p_powers=exhaust_powers, a_powers="FEEL_NO_PAIN_POWER:8", enemy_hp=77, final_p_block=3)
    add("BURNING_PACT", 0, mode="PLAY", filler="skill", drawn=2, p_powers=exhaust_powers,
        final_p_block=3, moved=("hand", "exhaust", 1001, 0))
    add("BRAND", 1, mode="PLAY", filler="full", ok=0, pending=True, player_hp=69)
    add("BRAND", 1, mode="PLAY", filler="full", choice=1008, player_hp=69,
        final_p_powers="STRENGTH_POWER:2:0", moved=("hand", "exhaust", 1008, 0))
    add("SCAVENGE", 1, mode="ROUND", filler="full", choice=1008, final_energy=6,
        final_p_powers="-", moved=("hand", "exhaust", 1008, 0))
    add("ACROBATICS", 0, mode="PLAY", tag="factory", filler="skill", drawn=3, ok=0, pending=True, choice=1017)
    add("ACROBATICS", 0, mode="PLAY", tag="factory", filler="skill", drawn=3, choice=1013,
        moved=("hand", "discard", 1013, 0))
    add("DAGGER_THROW", 0, mode="PLAY", draw_pattern="S", drawn=1, enemy_hp=71,
        moved=("hand", "discard", 1011, 0))
    add("CLEANSE", 0, mode="PLAY", draw_pattern="S", osty_before="spawn", osty_after="2000:3:3:1",
        relics="charon", enemy_hp=77, second_enemy_hp=77, moved=("draw", "exhaust", 1011, 0))
    add("CLEANSE", 1, mode="PLAY", draw_pattern="SV", choice=1012, osty_before="spawn", osty_after="2000:5:5:1",
        p_powers=exhaust_powers, final_p_block=3, moved=("draw", "exhaust", 1012, 0))
    add("CHARGE_BATTERY", 0, mode="ROUND", final_energy=4, final_p_powers="-")
    add("CHARGE_BATTERY", 1, mode="ROUND", p_powers="ENERGY_NEXT_TURN_POWER:2",
        final_energy=6, final_p_powers="-")
    add("LIGHTNING_ROD", 1, mode="ROUND", capacity=1, orbs="plasma",
        final_orbs="lightning", final_energy=5, final_p_powers="LIGHTNING_ROD_POWER:1:0")
    add("INVOKE", 1, mode="ROUND", p_powers="SUMMON_NEXT_TURN_POWER:2", final_p_powers="-",
        final_energy=6, osty_before="spawn", osty_after="2001:5:5:1")
    add("INVOKE", 0, mode="ROUND", final_p_powers="-", final_energy=5,
        osty_before="grow", osty_after="190:5:9:1")
    add("INVOKE", 0, mode="PLAY", osty_before="spawn",
        final_p_powers="SUMMON_NEXT_TURN_POWER:2:0;ENERGY_NEXT_TURN_POWER:2:0")
    add("PREDATOR", 1, mode="ROUND", p_powers="CLARITY_POWER:2",
        round_draw=8, draw_pattern="S" * 9, enemy_hp=60, final_p_powers="CLARITY_POWER:1:0")
    add("HIBERNATE", 0, mode="ROUND", capacity=1, orbs="frost", p_powers="LIGHTNING_ROD_POWER:1",
        final_orbs="lightning", final_p_powers="-", final_p_block=5, final_a_block=5)
    # Creation hydrates keywords; random insertion uses Shuffle rather than CombatTargets.
    add("GRAVE_WARDEN", 0, mode="PLAY", final_p_block=8, rng_draws=1,
        generated=("SOUL", "draw", (7,), 0, "1000"))
    add("GRAVE_WARDEN", 1, mode="PLAY", p_powers="DEXTERITY_POWER:2,PILLAR_OF_CREATION_POWER:4,ARSENAL_POWER:3",
        a_powers="PILLAR_OF_CREATION_POWER:9", final_p_block=17, rng_draws=0, shuffle_draws=1,
        final_p_powers="DEXTERITY_POWER:2:0;PILLAR_OF_CREATION_POWER:4:0;ARSENAL_POWER:3:0;STRENGTH_POWER:3:0",
        generated=("SOUL", "draw", (0,), 0, "1000"))
    # Capture Spirit is direct HP loss, not a powered hit; only placement uses Shuffle.
    add("CAPTURE_SPIRIT", 0, mode="PLAY", p_powers="STRENGTH_POWER:9,WEAK_POWER:1",
        e_powers="VULNERABLE_POWER:2", enemy_block_before=12, final_e_block=12, enemy_hp=77,
        final_p_powers="STRENGTH_POWER:9:0;WEAK_POWER:1:0", final_e_powers="VULNERABLE_POWER:2:0",
        rng_draws=0, shuffle_draws=3, generated=("SOUL", "draw", (0, 3, 6), 0, "1000"))
    add("CAPTURE_SPIRIT", 1, mode="PLAY", enemy_hp=76, rng_draws=0, shuffle_draws=4,
        generated=("SOUL", "draw", (0, 3, 6, 10), 0, "1000"))
    add("CAPTURE_SPIRIT", 0, mode="PLAY", enemy_hp_before=3, enemy_hp=0, shuffle_draws=0, check_no_generated=True)
    add("REAVE", 0, mode="PLAY", enemy_hp=70, shuffle_draws=1, generated=("SOUL", "draw", (0,), 0, "1000"))
    add("REAVE", 1, mode="PLAY", enemy_hp=72, enemy_block_before=5, shuffle_draws=1,
        generated=("SOUL", "draw", (0,), 0, "1000+1"))
    add("REAVE", 1, mode="PLAY", enemy_hp_before=10, enemy_hp=0, second_enemy_hp=80, shuffle_draws=1,
        generated=("SOUL", "draw", (0,), 0, "1000+1"))
    # Severance allocates in draw/discard/hand order; the generated card events run in that order too.
    severance_souls = [("SOUL", "draw", (0,), 0, "1000"), ("SOUL", "discard", (1,), 0, "1000"),
                      ("SOUL", "hand", (0,), 0, "1000")]
    add("SEVERANCE", 0, mode="PLAY", discard=1, enemy_hp=67, rng_draws=0, shuffle_draws=1,
        generated=severance_souls)
    add("SEVERANCE", 1, mode="PLAY", filler="full", discard=1, enemy_hp=63, enemy_block_before=4, shuffle_draws=1,
        p_powers="STRENGTH_POWER:3,ARSENAL_POWER:2,PILLAR_OF_CREATION_POWER:4",
        final_p_powers="STRENGTH_POWER:9:0;ARSENAL_POWER:2:0;PILLAR_OF_CREATION_POWER:4:0",
        final_p_block=12,
        generated=[*severance_souls[:2], ("SOUL", "hand", (9,), 0, "1000")])
    add("SEVERANCE", 1, mode="PLAY", enemy_hp_before=18, enemy_hp=0, shuffle_draws=0, check_no_generated=True)
    add("COLLISION_COURSE", 1, mode="PLAY", filler="full", enemy_hp=66,
        generated=("DEBRIS", "hand", (9,), 1, "1000"))
    add("COLLISION_COURSE", 0, mode="PLAY", p_powers="STRENGTH_POWER:80", enemy_hp=0,
        check_no_generated=True)
    add("RUMMAGE", 0, mode="PLAY", filler="full", drawn=1,
        generated=("SADNESS", "discard", (0,), -1, "0110"))
    add("DEBRIS", 0, mode="PLAY", tag="factory", energy=1)
    add("SPORE_MIND", 0, mode="PLAY", tag="factory", energy=1)
    add("DAZED", 0, mode="PLAY", tag="factory", ok=0)
    add("BECKON", 0, mode="PLAY", tag="factory", energy=1)
    add("TOXIC", 0, mode="PLAY", tag="factory", energy=1)
    add("TOXIC", 0, mode="PLAY", tag="factory", energy=0, ok=0)
    # Dirge summons before allocating Souls; alive targets keep existing HP damage, dead pets revive in place.
    add("DIRGE", 0, mode="PLAY", energy=0, osty_before="spawn", shuffle_draws=0, check_no_generated=True)
    add("DIRGE", 0, mode="PLAY", energy=1, osty_before="spawn", osty_after="2000:3:3:1",
        rng_draws=0, shuffle_draws=1, generated=("SOUL", "draw", (0,), 0, "1000"), generated_first_id=2002)
    add("DIRGE", 0, mode="PLAY", energy=2, osty_before="grow", osty_after="190:9:13:1",
        shuffle_draws=2, generated=("SOUL", "draw", (0, 3), 0, "1000"))
    add("DIRGE", 1, mode="PLAY", energy=0, relics="chemical", osty_before="revive", osty_after="190:8:8:1",
        rng_draws=0, shuffle_draws=2, generated=("SOUL", "draw", (0, 3), 0, "1000+1"))
    # Spur heals the exact pet found after summoning, and never increases max HP a second time.
    add("SPUR", 0, mode="PLAY", osty_before="spawn", osty_after="2000:3:3:1")
    add("SPUR", 0, mode="PLAY", osty_before="grow", osty_after="190:10:10:1")
    add("SPUR", 1, mode="PLAY", osty_before="grow", osty_after="190:12:12:1")
    add("SPUR", 1, mode="PLAY", osty_before="revive", osty_after="190:5:5:1")
    add("LEGION_OF_BONE", 0, mode="PLAY", osty_before="team", osty_after="2000:6:6:1;2002:6:6:1")
    add("LEGION_OF_BONE", 1, mode="PLAY", osty_before="team-ko", osty_after="2000:8:8:1;-")
    # Necro Mastery uses actual HP lost (not overflow or blocked damage), applies before
    # damage-death cleanup and uses only the ability on the summoner.
    mastery = "NECRO_MASTERY_POWER:2"
    add("NECRO_MASTERY", 1, mode="PLAY", p_powers="NECRO_MASTERY_POWER:1",
        final_p_powers="NECRO_MASTERY_POWER:2:0", osty_before="revive", osty_after="190:8:8:1")
    add("DEFEND_IRONCLAD", 0, mode="PLAY", prior_actions="M", p_block=2, final_p_block=5,
        p_powers=mastery, player_hp=69, enemy_hp=74, osty_before="grow", osty_after="190:0:7:1")
    add("DEFEND_IRONCLAD", 0, mode="PLAY", prior_actions="M", p_block=6, final_p_block=5,
        p_powers=mastery, osty_before="grow", osty_after="190:3:7:1")
    add("BONE_SHARDS", 0, mode="PLAY", p_powers=mastery + ",STRENGTH_POWER:4",
        final_p_block=9, enemy_hp=65, osty_before="grow", osty_after="190:0:7:1")
    add("BONE_SHARDS", 0, mode="PLAY", a_powers=mastery, final_p_block=9, enemy_hp=71,
        osty_before="grow", osty_after="190:0:7:1")
    add("BONE_SHARDS", 0, mode="PLAY", p_powers=mastery, e_powers="THORNS_POWER:10",
        final_p_block=9, enemy_hp=65, osty_before="grow", osty_after="190:0:7:1")
    add("FISTICUFFS", 0, mode="PLAY", enemy_hp=73, final_p_block=7)
    add("FISTICUFFS", 0, mode="PLAY", enemy_block_before=10, final_e_block=3, final_p_block=7)
    add("FISTICUFFS", 0, mode="PLAY", e_powers="BUFFER_POWER:1", final_e_powers="-",
        p_powers="DEXTERITY_POWER:2", final_p_block=2)
    add("FISTICUFFS", 1, mode="PLAY", enemy_hp_before=3, enemy_block_before=2,
        enemy_hp=0, second_enemy_hp=80, p_powers="DEXTERITY_POWER:2,FRAIL_POWER:1", final_p_block=8)
    add("FISTICUFFS", 1, mode="PLAY", enemy_hp_before=3, enemy_hp=0)
    for up, block in [(0, 16), (1, 18)]:
        add("SECOND_WIND", up, mode="PLAY", filler="mixed", relics="charon", enemy_hp=74,
            p_powers="FEEL_NO_PAIN_POWER:3,DEXTERITY_POWER:2,FRAIL_POWER:1", final_p_block=block,
            moved_to_exhaust=(("hand", 1002), ("hand", 1003)))
    add("SECOND_WIND", 0, mode="PLAY", filler="mixed", relics="charon", enemy_hp_before=3, enemy_hp=0,
        p_powers="FEEL_NO_PAIN_POWER:3", final_p_block=3, moved_to_exhaust=(("hand", 1002),))
    add("THE_SUN", 0, mode="PLAY", drawn=2, final_energy=7, generated=("SOOT", "discard", (0,), -1, "0010"))
    add("THE_SUN", 1, mode="PLAY", drawn=3, final_energy=8, generated=("SOOT", "discard", (0,), -1, "0010"))
    add("THE_SUN", 1, mode="PLAY", p_powers="NO_DRAW_POWER:1,NO_ENERGY_GAIN_POWER:1",
        generated=("SOOT", "discard", (0,), -1, "0010"))
    add("SADNESS", 0, mode="PLAY", tag="factory", ok=0)
    for up in (0, 1):
        add("BOOST_AWAY", up, mode="PLAY", final_p_block=6 + up * 3,
            generated=("DAZED", "discard", (0,), -1, "0011"))
        add("FIGHT_THROUGH", up, mode="PLAY", final_p_block=13 + up * 4,
            generated=("WOUND", "discard", (0, 1), -1, "0010"))
        add("GUNK_UP", up, mode="PLAY", enemy_hp=68 - up * 3,
            generated=("SLIMED", "discard", (0,), 1, "1000"))
        add("MIGHTY_SHIELD", up, mode="PLAY", final_p_block=20 + up * 5, rng_draws=3,
            generated=("DAZED", "draw", (7, 1, 6), -1, "0011"))
        add("MIGHTY_WEAPON", up, mode="PLAY", enemy_hp=55 - up * 5, rng_draws=2,
            generated=("DAZED", "draw", (7, 1), -1, "0011"))
        add("OVERCLOCK", up, mode="PLAY", drawn=2 + up,
            generated=("BURN", "discard", (0,), -1, "0010"))
        add("TURBO", up, mode="PLAY", final_energy=7 + up,
            generated=("VOID", "discard", (0,), -1, "0011"))
    # Incomplete OnPlay implementations must not spend energy or remove their card.
    add("ARROW_STAB", 0, mode="PLAY", ok=0)
    # Forging updates previous copies, but a replacement starts from its own canonical 10 damage.
    add("BULWARK", 0, mode="PLAY", blade_seed="exhaust", final_blades="2000:20,1040:50",
        p_powers="PILLAR_OF_CREATION_POWER:4,ARSENAL_POWER:2", final_p_block=16,
        final_p_powers="PILLAR_OF_CREATION_POWER:4:0;ARSENAL_POWER:2:0;STRENGTH_POWER:2:0",
        generated=("SOVEREIGN_BLADE", "hand", (0,), 2, "0100"))
    add("BULWARK", 1, mode="PLAY", blade_seed="discard", final_blades="1040:53",
        p_powers="PILLAR_OF_CREATION_POWER:4", final_p_block=15, check_no_generated=True)
    add("WROUGHT_IN_WAR", 0, mode="PLAY", p_powers="STRENGTH_POWER:80", enemy_hp=0,
        blade_seed="empty", check_no_generated=True)
    add("CONQUEROR", 0, mode="ROUND", retain_hand=True,
        blade_seed="empty", final_blades="2000:13",
        generated=("SOVEREIGN_BLADE", "hand", (0,), 2, "0100"))
    add("SOVEREIGN_BLADE", 0, mode="PLAY", blade_damage=27, enemy_hp=53, second_enemy_hp=80,
        p_powers="DEXTERITY_POWER:9", a_powers="SEEKING_EDGE_POWER:1,PARRY_POWER:10")
    add("SOVEREIGN_BLADE", 1, mode="PLAY", blade_damage=17, enemy_hp=20, second_enemy_hp=60, final_p_block=9,
        p_powers="SEEKING_EDGE_POWER:1,PARRY_POWER:10,DEXTERITY_POWER:2,FRAIL_POWER:1,STRENGTH_POWER:3",
        e_powers="CONQUEROR_POWER:1,VULNERABLE_POWER:2")
    # CardModel.ResolveEnergyXValue uses the captured payment, then Hook.ModifyXValue.
    # Chemical X cannot change the paid amount; ownership/melting controls the +2.
    add("SKEWER", 0, mode="PLAY", energy=0)
    add("SKEWER", 1, mode="PLAY", energy=0, relics="chemical", enemy_hp=58)
    add("SKEWER", 1, mode="PLAY", energy=0, relics="melted-chemical", ally_relics="chemical")
    add("ERADICATE", 0, mode="PLAY", energy=3, enemy_hp=47)
    add("ERADICATE", 1, mode="PLAY", energy=2, enemy_hp=52)
    # HeavenlyDrill doubles the count (not damage) at resolved X >= 4.
    add("HEAVENLY_DRILL", 0, mode="PLAY", energy=3, enemy_hp=56)
    add("HEAVENLY_DRILL", 0, mode="PLAY", energy=4, enemy_hp=16)
    add("HEAVENLY_DRILL", 1, mode="PLAY", energy=2, relics="chemical", enemy_hp=0)
    add("WHIRLWIND", 0, mode="PLAY", energy=0)
    add("WHIRLWIND", 0, mode="PLAY", energy=2, enemy_hp=70)
    add("WHIRLWIND", 1, mode="PLAY", energy=2, enemy_hp=64)
    # Each hit calls CombatTargets.NextItem, even with one candidate. With seed 424242,
    # the first three two-enemy indices are 1, 0, 1. A dead enemy exits the pool.
    add("VOLLEY", 0, mode="PLAY", energy=0, rng_draws=0)
    add("VOLLEY", 0, mode="PLAY", energy=3, enemy_hp=50, rng_draws=3)
    add("VOLLEY", 0, mode="PLAY", energy=3, enemy_hp=70, second_enemy_hp=60, rng_draws=3)
    add("VOLLEY", 1, mode="PLAY", energy=10, enemy_hp=24, second_enemy_hp=0, rng_draws=10)
    # Malaise applies negative Strength before Weak, so one Artifact blocks the former.
    add("MALAISE", 0, mode="PLAY", energy=0)
    add("MALAISE", 1, mode="PLAY", energy=0, final_e_powers="STRENGTH_POWER:-1:0;WEAK_POWER:1:0")
    add("MALAISE", 0, mode="PLAY", energy=1, relics="chemical", e_powers="ARTIFACT_POWER:1",
        final_e_powers="WEAK_POWER:3:0")
    # Strike Dummy adds damage before Weak, and only for the owner or the card's owner.
    add("STRIKE_IRONCLAD", 0, mode="PLAY", relics="dummy", tag="strike", enemy_hp=71)
    add("STRIKE_IRONCLAD", 0, mode="PLAY", relics="dummy", tag="strike", p_powers="WEAK_POWER:1",
        enemy_hp=74)
    add("STRIKE_IRONCLAD", 0, mode="PLAY", relics="melted-dummy", ally_relics="dummy", tag="strike",
        enemy_hp=74)
    add("SLICE", 0, mode="PLAY", tag="factory", relics="dummy", enemy_hp=74)
    # Only the owner's attack card with multiple hits gains an additional hit.
    add("DAGGER_SPRAY", 0, mode="PLAY", relics="thumbscrew", enemy_hp=68)
    add("DAGGER_SPRAY", 0, mode="PLAY", relics="melted-thumbscrew", ally_relics="thumbscrew", enemy_hp=72)
    add("SLICE", 0, mode="PLAY", relics="thumbscrew", enemy_hp=74)
    add("BARRAGE", 0, mode="PLAY", orbs="frost,frost", relics="thumbscrew", enemy_hp=65)
    add("BARRAGE", 0, mode="PLAY", orbs="-", relics="thumbscrew")
    # Lethal Thorns stops the extra hits, not the remaining receivers of the first hit.
    add("DAGGER_SPRAY", 0, mode="PLAY", relics="thumbscrew", e_powers="THORNS_POWER:70", player_hp=0, enemy_hp=76)
    # Same-turn card, resource and melody queries read actual events, not current totals.
    add("FINISHER", 0, mode="PLAY", prior_actions="asF", enemy_hp=63, final_p_block=5)
    add("FINISHER", 1, mode="PLAY", prior_actions="a", enemy_hp=66)
    add("FINISHER", 1, mode="PLAY", prior_actions="at", enemy_hp=74)
    add("LUNAR_BLAST", 0, mode="PLAY", prior_actions="as", enemy_hp=70, final_p_block=5)
    add("LUNAR_BLAST", 1, mode="PLAY", prior_actions="s", enemy_hp=75, final_p_block=5)
    add("PULL_FROM_BELOW", 0, mode="PLAY", prior_actions="e", enemy_hp=62)
    add("PULL_FROM_BELOW", 1, mode="PLAY", prior_actions="et", enemy_hp=60)
    add("RHYTHM_STRIKE", 0, mode="PLAY", prior_actions="ct", enemy_hp=76, final_p_block=8,
        final_p_powers="AIM_POWER:3:0")
    add("RHYTHM_STRIKE", 1, mode="PLAY", prior_actions="cc", enemy_hp=70, final_p_block=16,
        final_p_powers="AIM_POWER:6:0")
    # Affine values count the actual runtime instances, not just deck models.
    add("PERFECTED_STRIKE", 0, mode="PLAY", tag="strike", discard=2, enemy_hp=72)
    add("PERFECTED_STRIKE", 1, mode="PLAY", tag="strike", draw_pattern="T", exhaust_pattern="TQ", enemy_hp=65)
    add("CRESCENT_SPEAR", 0, mode="PLAY", stars=1, star_cost=1, final_stars=0, enemy_hp=70)
    add("CRESCENT_SPEAR", 1, mode="PLAY", stars=5, star_cost=1, final_stars=4, enemy_hp=63,
        draw_pattern="SQ", exhaust_pattern="K")
    add("PRECISE_CUT", 0, mode="PLAY", enemy_hp=67)
    add("PRECISE_CUT", 1, mode="PLAY", filler="mixed", enemy_hp=70)
    add("PRECISE_CUT", 0, mode="PLAY", filler="full")
    add("MIRAGE", 0, mode="PLAY", p_powers="POISON_POWER:9", e_powers="POISON_POWER:7", final_p_block=7)
    add("MIRAGE", 1, mode="PLAY", enemy_hp_before=0, enemy_hp=0, second_enemy_hp=80,
        e_powers="POISON_POWER:7")
    add("HARMONIC_SHIELD", 0, mode="PLAY", prior_actions="cc", final_p_block=21, final_p_powers="AIM_POWER:6:0")
    add("HARMONIC_SHIELD", 1, mode="PLAY", prior_actions="cW", enemy_hp=74, final_p_block=22,
        final_p_powers="AIM_POWER:3:0", final_e_powers="VULNERABLE_POWER:1:0")
    add("HARMONIC_SHIELD", 1, mode="PLAY", prior_actions="ct", final_p_block=8, final_p_powers="AIM_POWER:3:0")
    add("FTL", 0, mode="PLAY", prior_actions="Fss", enemy_hp=70, final_p_block=10, drawn=1)
    add("FTL", 0, mode="PLAY", prior_actions="sss", enemy_hp=75, final_p_block=15)
    add("FTL", 1, mode="PLAY", prior_actions="sss", enemy_hp=74, final_p_block=15, drawn=1)
    add("FTL", 0, mode="PLAY", prior_actions="ssst", enemy_hp=75, final_p_block=15, drawn=1)
    add("FTL", 0, mode="PLAY", enemy_hp_before=3, enemy_hp=0)
    add("GANG_UP", 0, mode="PLAY", enemy_hp=75)
    add("GANG_UP", 1, mode="PLAY", prior_actions="F", enemy_hp=63)
    add("GANG_UP", 0, mode="PLAY", prior_actions="UFa", enemy_hp=56)
    add("GANG_UP", 0, mode="PLAY", prior_actions="Ft", enemy_hp=70)
    add("GANG_UP", 0, mode="PLAY", prior_actions="F", enemy_block_before=12, enemy_hp=77)
    add("GANG_UP", 0, mode="PLAY", prior_actions="B", enemy_hp=75, second_enemy_hp=79)
    add("GANG_UP", 0, mode="PLAY", prior_actions="o", enemy_hp=64, osty_before="grow", osty_after="190:3:7:1")
    add("BEAT_INTO_SHAPE", 0, mode="PLAY", enemy_hp=75, blade_seed="track", final_blades="2000:15",
        generated=("SOVEREIGN_BLADE", "hand", (0,), 2, "0100"))
    add("BEAT_INTO_SHAPE", 0, mode="PLAY", prior_actions="aF", enemy_hp=64,
        blade_seed="discard", final_blades="1040:50")
    add("BEAT_INTO_SHAPE", 1, mode="PLAY", prior_actions="x", enemy_block_before=10, enemy_hp=79,
        blade_seed="discard", final_blades="1040:54")
    add("BEAT_INTO_SHAPE", 0, mode="PLAY", enemy_hp_before=5, enemy_hp=0, blade_seed="track", check_no_generated=True)
    add("REND", 0, mode="PLAY", enemy_hp=70)
    add("REND", 1, mode="PLAY", e_powers="STRENGTH_POWER:-2,DARK_SHACKLES_POWER:2,POISON_POWER:7",
        enemy_hp=52)
    add("REND", 0, mode="PLAY", e_powers="STRENGTH_POWER:2,WEAK_POWER:12", enemy_hp=65)
    add("DOMINATE", 0, mode="PLAY", e_powers="VULNERABLE_POWER:3",
        final_e_powers="VULNERABLE_POWER:4:0", final_p_powers="STRENGTH_POWER:4:0")
    add("DOMINATE", 1, mode="PLAY", e_powers="VULNERABLE_POWER:3,ARTIFACT_POWER:1",
        final_e_powers="VULNERABLE_POWER:3:0", final_p_powers="STRENGTH_POWER:3:0")
    add("DOMINATE", 1, mode="PLAY", e_powers="ARTIFACT_POWER:1", final_e_powers="-")
    # Zero energy uses local and global modifiers, excludes energy X, and does not spend stars or draw.
    add("ALL_FOR_ONE", 0, mode="PLAY", discard_pattern="QXSLV", draw_pattern="L",
        p_powers="NO_DRAW_POWER:1", enemy_hp=70, returned=(("discard", "hand", 1021), ("discard", "hand", 1024)))
    add("ALL_FOR_ONE", 1, mode="PLAY", discard_pattern="XSV", p_powers="CORRUPTION_POWER:1", enemy_hp=66,
        returned=(("discard", "hand", 1022),))
    add("ALL_FOR_ONE", 0, mode="PLAY", discard_pattern="QSLO", filler="full", enemy_hp=70,
        returned=(("discard", "hand", 1021), ("discard", "discard", 1023), ("discard", "discard", 1024)))
    add("ALL_FOR_ONE", 0, mode="PLAY", discard_pattern="Q", enemy_hp_before=10, enemy_hp=0)
    add("SUMMON_FORTH", 0, mode="PLAY", blade_seed="exhaust", check_no_generated=True,
        returned=(("exhaust", "hand", 1040),), final_blades="1040:48")
    add("SUMMON_FORTH", 1, mode="PLAY", blade_seed="discard", filler="full", check_no_generated=True,
        returned=(("discard", "hand", 1040),), final_blades="1040:51")
    add("SUMMON_FORTH", 1, mode="PLAY", generated=("SOVEREIGN_BLADE", "hand", (0,), 2, "0100"),
        blade_seed="none", final_blades="2000:21")
    add("NO_ESCAPE", 0, mode="PLAY", final_e_powers="DOOM_POWER:10:0")
    add("NO_ESCAPE", 0, mode="PLAY", e_powers="DOOM_POWER:9", final_e_powers="DOOM_POWER:19:0")
    add("NO_ESCAPE", 1, mode="PLAY", e_powers="DOOM_POWER:20", final_e_powers="DOOM_POWER:45:0")
    add("NO_ESCAPE", 1, mode="PLAY", e_powers="DOOM_POWER:21,ARTIFACT_POWER:1",
        final_e_powers="DOOM_POWER:21:0")
    add("ESCAPE_PLAN", 0, mode="PLAY", draw_pattern="SA", drawn=1, final_p_block=3)
    add("ESCAPE_PLAN", 1, mode="PLAY", draw_pattern="S", drawn=1, final_p_block=6,
        p_powers="DEXTERITY_POWER:3,FRAIL_POWER:1")
    add("ESCAPE_PLAN", 1, mode="PLAY", draw_pattern="AS", drawn=1)
    add("ESCAPE_PLAN", 0, mode="PLAY", draw_pattern="VS", drawn=1, final_energy=4)
    add("ESCAPE_PLAN", 1, mode="PLAY", draw_pattern="S", p_powers="NO_DRAW_POWER:1")
    add("PILLAGE", 0, mode="PLAY", draw_pattern="AAASAA", enemy_hp=74, drawn=4)
    add("PILLAGE", 1, mode="PLAY", draw_pattern="AA", enemy_hp=71, drawn=2)
    add("PILLAGE", 1, mode="PLAY", draw_pattern="AAS", enemy_hp=71, filler="full", drawn=1)
    add("PILLAGE", 0, mode="PLAY", draw_pattern="AAS", enemy_hp=74, relics="fiddle")
    add("PILLAGE", 1, mode="PLAY", draw_pattern="AS", enemy_hp_before=8, enemy_hp=0)
    add("COSMIC_INDIFFERENCE", 0, mode="PLAY", final_p_block=6)
    add("COSMIC_INDIFFERENCE", 0, mode="PLAY", discard=1, final_p_block=6,
        moved=("discard", "draw", 1021, 0))
    add("COSMIC_INDIFFERENCE", 1, mode="PLAY", discard=2, final_p_block=9, pending=True, ok=0)
    add("COSMIC_INDIFFERENCE", 1, mode="PLAY", discard=2, choice=1022, final_p_block=9,
        moved=("discard", "draw", 1022, 0))
    # Seeded state is not a past event. Each powered gain rounds independently.
    add("EVIL_EYE", 0, mode="PLAY", exhausted=1, final_p_block=8)
    add("EVIL_EYE", 0, mode="PLAY", prior_actions="x", enemy_hp=76, final_p_block=16)
    add("EVIL_EYE", 1, mode="PLAY", prior_actions="x", enemy_hp=76, final_p_block=18,
        p_powers="DEXTERITY_POWER:2,FRAIL_POWER:1")
    add("EVIL_EYE", 1, mode="PLAY", prior_actions="X", enemy_hp=76, final_p_block=11)
    add("EVIL_EYE", 1, mode="PLAY", prior_actions="xt", enemy_hp=76, final_p_block=11)
    add("FORGOTTEN_RITUAL", 0, mode="PLAY")
    add("FORGOTTEN_RITUAL", 0, mode="PLAY", prior_actions="x", enemy_hp=76, final_energy=7)
    add("FORGOTTEN_RITUAL", 1, mode="PLAY", prior_actions="x", enemy_hp=76, final_energy=8)
    add("FORGOTTEN_RITUAL", 1, mode="PLAY", prior_actions="x", enemy_hp=76, p_powers="NO_ENERGY_GAIN_POWER:1")
    add("DEATHS_DOOR", 0, mode="PLAY", e_powers="DOOM_POWER:10", final_p_block=6)
    add("DEATHS_DOOR", 0, mode="PLAY", prior_actions="n", p_powers="FRAIL_POWER:1",
        final_p_block=12, final_e_powers="DOOM_POWER:10:0")
    add("DEATHS_DOOR", 1, mode="PLAY", prior_actions="N", final_p_block=7, final_e_powers="DOOM_POWER:10:0")
    add("DEATHS_DOOR", 1, mode="PLAY", prior_actions="nt", final_p_block=7, final_e_powers="DOOM_POWER:10:0")
    add("DEATHS_DOOR", 1, mode="PLAY", prior_actions="n", e_powers="ARTIFACT_POWER:1",
        final_p_block=7, final_e_powers="-")
    add("DEATHS_DOOR", 1, mode="PLAY", prior_actions="n", e_powers="DOOM_POWER:10,ARTIFACT_POWER:1",
        final_p_block=21, final_e_powers="DOOM_POWER:10:0")
    # OrbCmd.Passive has no passive-count hook unless its caller explicitly opts in.
    add("DARKNESS", 0, mode="PLAY", capacity=2, orbs="lightning,dark", final_orbs="dark,dark",
        enemy_hp=72, rng_draws=1)
    add("MULTI_CAST", 0, mode="PLAY", energy=3, prior_actions="j", relics="cables", p_powers="FOCUS_POWER:2",
        final_orbs="-", enemy_hp=52, rng_draws=0)
    add("MULTI_CAST", 0, mode="PLAY", energy=3, prior_actions="J", orbs="dark", p_powers="FOCUS_POWER:2",
        final_orbs="dark", enemy_hp=36, rng_draws=0)
    add("TESLA_COIL", 0, mode="PLAY", orbs="lightning,frost,lightning", relics="cables", enemy_hp=63,
        second_enemy_hp=80, rng_draws=0, p_powers="STRENGTH_POWER:2,FOCUS_POWER:2",
        e_powers="VULNERABLE_POWER:1")
    add("TESLA_COIL", 1, mode="PLAY", orbs="lightning,lightning", enemy_hp_before=6,
        enemy_hp=0, second_enemy_hp=80, rng_draws=0)
    add("TESLA_COIL", 1, mode="PLAY", orbs="lightning", enemy_hp=70, rng_draws=0)
    add("LOOP", 0, mode="ROUND", orbs="plasma", relics="cables", final_energy=6,
        final_p_powers="LOOP_POWER:1:0")
    add("LOOP", 1, mode="ROUND", orbs="frost,plasma", relics="cables", p_powers="FOCUS_POWER:1",
        final_p_powers="FOCUS_POWER:1:0;LOOP_POWER:2:0", final_p_block=6, final_energy=4)
    add("LOOP", 0, mode="ROUND", final_p_powers="LOOP_POWER:1:0")
    add("EXPOSE", 0, mode="PLAY", enemy_block_before=7, relics="drill", final_e_powers="VULNERABLE_POWER:4:0")
    add("EXPOSE", 1, mode="PLAY", enemy_block_before=7, relics="drill",
        e_powers="ARTIFACT_POWER:2", final_e_powers="VULNERABLE_POWER:3:0")
    add("EXPOSE", 0, mode="PLAY", enemy_block_before=7, relics="melted-drill", ally_relics="drill",
        final_e_powers="VULNERABLE_POWER:2:0")
    add("EXPOSE", 1, mode="PLAY", relics="drill", final_e_powers="VULNERABLE_POWER:3:0")
    add("TWIN_STRIKE", 0, mode="PLAY", enemy_block_before=5, relics="drill", enemy_hp=73,
        final_e_powers="VULNERABLE_POWER:2:0")
    add("TWIN_STRIKE", 0, mode="PLAY", enemy_block_before=20, relics="drill", final_e_block=10)
    add("POKE", 0, mode="PLAY", osty_before="grow", osty_after="190:3:7:1", enemy_block_before=6,
        relics="drill", final_e_powers="VULNERABLE_POWER:2:0")
    add("POKE", 0, mode="PLAY", osty_before="grow", osty_after="190:3:7:1", enemy_block_before=6,
        ally_relics="drill")
    add("LOOP", 0, mode="ROUND", p_block=16, relics="clamp", final_p_block=10, final_p_powers="LOOP_POWER:1:0")
    add("LOOP", 0, mode="ROUND", p_block=7, a_block=18, ally_relics="clamp", relics="melted-clamp",
        final_p_block=0, final_a_block=10, final_p_powers="LOOP_POWER:1:0")
    add("LOOP", 0, mode="ROUND", p_block=16, relics="clamp", p_powers="BARRICADE_POWER:1",
        final_p_powers="BARRICADE_POWER:1:0;LOOP_POWER:1:0")
    add("BLUR", 0, mode="ROUND", p_block=14, relics="clamp", final_p_block=19, final_p_powers="-")
    add("BLIGHT_STRIKE", 0, mode="PLAY", enemy_block_before=5, enemy_hp=77, final_e_powers="DOOM_POWER:8:0")
    add("BLIGHT_STRIKE", 0, mode="PLAY", tag="strike", relics="dummy,fake-dummy", enemy_hp=68,
        final_e_powers="DOOM_POWER:12:0")
    add("BLIGHT_STRIKE", 0, mode="PLAY", tag="strike", relics="melted-fake-dummy", ally_relics="fake-dummy",
        enemy_hp=72, final_e_powers="DOOM_POWER:8:0")
    add("FISTICUFFS", 0, mode="PLAY", relics="fake-dummy", enemy_hp=73, final_p_block=7)
    # 10 damage includes 2 blocked and 3 actual HP loss. The remaining 5 is overkill, not Doom.
    add("BLIGHT_STRIKE", 1, mode="PLAY", enemy_block_before=2, enemy_hp_before=3, enemy_hp=0,
        second_enemy_hp=80, final_e_powers="DOOM_POWER:5:0")
    add("BLIGHT_STRIKE", 1, mode="PLAY", enemy_block_before=10, e_powers="ARTIFACT_POWER:1", final_e_powers="-")
    add("SUNDER", 0, mode="PLAY", enemy_hp_before=26, enemy_hp=0, second_enemy_hp=80, final_energy=5)
    add("SUNDER", 0, mode="PLAY", enemy_hp_before=26, enemy_hp=0)
    add("SUNDER", 1, mode="PLAY", enemy_hp_before=35, enemy_hp=1)
    add("SUNDER", 1, mode="PLAY", enemy_hp_before=34, enemy_hp=0, second_enemy_hp=80,
        p_powers="NO_ENERGY_GAIN_POWER:1")
    add("KNOCKOUT_BLOW", 0, mode="PLAY", enemy_hp_before=30, enemy_hp=0, second_enemy_hp=80,
        stars=2, final_stars=7)
    add("KNOCKOUT_BLOW", 1, mode="PLAY", enemy_hp_before=39, enemy_hp=1, stars=2)
    add("KNOCKOUT_BLOW", 1, mode="PLAY", enemy_hp_before=38, enemy_hp=0, stars=2)
    add("TIMBER", 0, mode="PLAY", enemy_hp_before=20, enemy_hp=0, second_enemy_hp=50)
    add("TIMBER", 1, mode="PLAY", enemy_hp_before=25, enemy_hp=0, second_enemy_hp=45)
    add("TIMBER", 1, mode="PLAY", enemy_hp_before=26, enemy_hp=1, second_enemy_hp=80)
    add("BOUNCING_FLASK", 0, mode="PLAY", e_powers="ARTIFACT_POWER:1", final_e_powers="POISON_POWER:6:0",
        rng_draws=3)
    # Seed 424242 chooses enemies 201, 200, 201, 200, consuming the first enemy's Artifact on draw two.
    add("BOUNCING_FLASK", 1, mode="PLAY", second_enemy_hp=80, e_powers="ARTIFACT_POWER:1",
        final_e_powers="POISON_POWER:3:0", second_enemy_powers="POISON_POWER:6:0", rng_draws=4)
    add("TEAR_ASUNDER", 0, mode="PLAY", prior_actions="b", p_block=4, final_p_block=0, enemy_hp=75)
    add("TEAR_ASUNDER", 1, mode="PLAY", prior_actions="bu", p_block=4, final_p_block=0, player_hp=68, enemy_hp=66)
    add("TEAR_ASUNDER", 0, mode="PLAY", prior_actions="ut", player_hp=68, enemy_hp=70)
    add("SPITE", 0, mode="PLAY", prior_actions="b", p_block=4, final_p_block=0, enemy_hp=75)
    add("SPITE", 0, mode="PLAY", prior_actions="u", player_hp=68, enemy_hp=70)
    add("SPITE", 1, mode="PLAY", prior_actions="uu", player_hp=66, enemy_hp=65)
    add("SPITE", 1, mode="PLAY", prior_actions="ut", player_hp=68, enemy_hp=75)
    add("SPITE", 1, mode="PLAY", prior_actions="u", p_powers="BUFFER_POWER:1", final_p_powers="-", enemy_hp=75)
    add("SPITE", 0, mode="PLAY", prior_actions="M", p_block=4, final_p_block=0,
        osty_before="grow", osty_after="190:1:7:1", enemy_hp=75)
    add("PACTS_END", 0, mode="PLAY", exhaust_pattern="SY", discard_pattern="Y")
    add("PACTS_END", 0, mode="PLAY", exhaust_pattern="SYS", enemy_hp=62)
    add("PACTS_END", 1, mode="PLAY", exhaust_pattern="SYVV", enemy_hp=56)
    add("SOUL_STORM", 0, mode="PLAY", exhaust_pattern="HYVYS", draw_pattern="YSS", discard_pattern="Y", enemy_hp=63)
    add("SOUL_STORM", 1, mode="PLAY", exhaust_pattern="YYS", enemy_hp=59)
    add("SOUL_STORM", 0, mode="PLAY", exhaust_pattern="SSS", discard_pattern="YY", enemy_hp=71)
    add("MOLTEN_FIST", 0, mode="PLAY", enemy_hp=70)
    add("MOLTEN_FIST", 1, mode="PLAY", e_powers="VULNERABLE_POWER:2", enemy_hp=59,
        final_e_powers="VULNERABLE_POWER:4:0")
    add("MOLTEN_FIST", 0, mode="PLAY", enemy_block_before=10, relics="drill", final_e_powers="VULNERABLE_POWER:4:0")
    add("MOLTEN_FIST", 0, mode="PLAY", e_powers="VULNERABLE_POWER:2,ARTIFACT_POWER:1", enemy_hp=65,
        final_e_powers="VULNERABLE_POWER:2:0")
    add("MOLTEN_FIST", 1, mode="PLAY", e_powers="VULNERABLE_POWER:2", enemy_hp_before=12, enemy_hp=0,
        second_enemy_hp=80)
    add("RESTLESSNESS", 0, mode="PLAY", drawn=2, final_energy=7)
    add("RESTLESSNESS", 1, mode="PLAY", filler="attack")
    add("RESTLESSNESS", 0, mode="PLAY", p_powers="NO_DRAW_POWER:1", final_energy=7)
    add("RESTLESSNESS", 1, mode="PLAY", p_powers="NO_ENERGY_GAIN_POWER:1", drawn=3)
    add("RESTLESSNESS", 1, mode="PLAY", draw_pattern="V", drawn=1, final_energy=7)
    add("SACRIFICE", 0, mode="PLAY")
    add("SACRIFICE", 1, mode="PLAY", osty_before="revive", osty_after="190:0:7:0")
    add("SACRIFICE", 0, mode="PLAY", osty_before="grow", osty_after="190:0:7:1", final_p_block=21)
    add("SACRIFICE", 1, mode="PLAY", osty_before="grow", osty_after="190:0:7:1", final_p_block=18,
        p_powers="DEXTERITY_POWER:3,FRAIL_POWER:1,NECRO_MASTERY_POWER:2", enemy_hp=74)
    add("SACRIFICE", 0, mode="PLAY", osty_before="grow", osty_after="190:0:7:1",
        p_powers="NECRO_MASTERY_POWER:2", enemy_hp_before=6, enemy_hp=0)
    add("SHATTER", 0, mode="PLAY", orbs="frost,plasma", p_powers="FOCUS_POWER:2", enemy_hp=73,
        final_orbs="-", final_p_block=14, final_energy=8, rng_draws=0)
    add("SHATTER", 1, mode="PLAY", orbs="lightning", p_powers="THUNDER_POWER:3", enemy_hp=58,
        final_orbs="-", rng_draws=2)
    add("SHATTER", 0, mode="PLAY", enemy_hp=73, rng_draws=0)
    # The first non-dequeuing Glass evoke is lethal to both opponents, so neither orb is removed.
    add("SHATTER", 0, mode="PLAY", orbs="glass,frost", p_powers="FOCUS_POWER:50", enemy_hp=0, rng_draws=0)
    add("DREDGE", 0, mode="PLAY", discard=2, returned=(("discard", "hand", 1021), ("discard", "hand", 1022)))
    add("DREDGE", 1, mode="PLAY", discard=4, choice=(1024, 1021, 1023),
        returned=(("discard", "hand", 1024), ("discard", "hand", 1021), ("discard", "hand", 1023)))
    add("DREDGE", 0, mode="PLAY", discard=4, filler="full", choice=1024, returned=(("discard", "hand", 1024),))
    add("DREDGE", 0, mode="PLAY", discard=4, choice=(1021, 1021, 1022), ok=0, pending=True)
    add("DREDGE", 0, mode="PLAY", discard=4, choice=(1022,), ok=0, pending=True)
    add("NEOWS_FURY", 0, mode="PLAY", discard=1, enemy_hp=70, ok=0, pending=True)
    add("NEOWS_FURY", 0, mode="PLAY", discard=1, enemy_hp=70, choice=())
    add("NEOWS_FURY", 1, mode="PLAY", discard=3, choice=(1023, 1021, 1022), enemy_hp=66,
        returned=(("discard", "hand", 1023), ("discard", "hand", 1021), ("discard", "hand", 1022)))
    add("NEOWS_FURY", 1, mode="PLAY", discard=2, enemy_hp_before=14, enemy_hp=0)
    add("PURITY", 0, mode="PLAY", filler="skill", ok=0, pending=True)
    add("PURITY", 0, mode="PLAY", filler="skill", choice=())
    add("PURITY", 0, mode="PLAY", filler="mixed", choice=(1003, 1001),
        moved_to_exhaust=(("hand", 1003), ("hand", 1001)), p_powers="FEEL_NO_PAIN_POWER:3", final_p_block=9)
    add("PURITY", 0, mode="PLAY", filler="full", choice=(1004, 1002, 1001, 1003), ok=0, pending=True)
    add("PURITY", 1, mode="PLAY", filler="full", choice=(1004, 1002, 1001, 1003),
        moved_to_exhaust=(("hand", 1004), ("hand", 1002), ("hand", 1001), ("hand", 1003)))
    # Of the three siblings in hand, the already upgraded Haunt is not a candidate.
    add("ARMAMENTS", 0, mode="PLAY", filler="mixed", choice=1003, final_p_block=5)
    add("ARMAMENTS", 0, mode="PLAY", filler="mixed", choice=1002, final_p_block=5, ok=0, pending=True)
    add("ARMAMENTS", 0, mode="PLAY", filler="mixed", final_p_block=5, ok=0, pending=True)
    # Tutor moves a specific instance; it does not use Draw, even for Void or under No Draw.
    add("TUTOR", 0, mode="PLAY", ally_draw="V", ally_taken=1140, a_powers="NO_DRAW_POWER:1")
    add("TUTOR", 1, mode="PLAY", ally_draw="SVS", choice=1141, ally_taken=1141)
    add("TUTOR", 0, mode="PLAY", ally_draw="SS", choice=1141, ally_taken=1141, ally_hand_size=10)
    add("TUTOR", 0, mode="PLAY", ally_draw="SS", choice=1011, ok=0, pending=True)
    add("TUTOR", 0, mode="PLAY", ally_draw="", ally_hand_size=1)
    add("TUTOR", 1, mode="PLAY", ally_draw="S", osty_before="team-ko", osty_after="-;-", ok=0)
    add("TUTOR", 1, mode="PLAY", ally_draw="S", target_override="E", ok=0)
    add("TUTOR", 0, mode="PLAY", ally_draw="S", target_override="S", draw_pattern="SV",
        choice=1012, moved=("draw", "hand", 1012, 0))
    add("BULLET_TIME", 0, mode="PLAY", filler="costs", pile_costs={1001: 0, 1002: 0, 1005: 0},
        final_p_powers="NO_DRAW_POWER:1:0")
    add("BULLET_TIME", 1, mode="PLAY", filler="costs", pile_costs={1001: 0, 1002: 0, 1005: 0},
        p_powers="ARTIFACT_POWER:1", final_p_powers="-")
    add("BULLET_TIME", 1, mode="ROUND", filler="costs", p_powers="RETAIN_HAND_POWER:1", retain_hand=True,
        final_p_powers="-")
    add("ENLIGHTENMENT", 0, mode="PLAY", filler="costs", pile_costs={1001: 1, 1002: 1, 1005: 1})
    add("ENLIGHTENMENT", 0, mode="ROUND", filler="costs", p_powers="RETAIN_HAND_POWER:1", retain_hand=True,
        final_p_powers="-")
    add("ENLIGHTENMENT", 1, mode="ROUND", filler="costs", p_powers="RETAIN_HAND_POWER:1", retain_hand=True,
        pile_costs={1001: 1, 1002: 1, 1005: 1}, final_p_powers="-")
    add("EXPECT_A_FIGHT", 0, mode="PLAY", filler="costs", final_p_block=15, pile_costs={1001: 2, 1005: 3})
    add("EXPECT_A_FIGHT", 1, mode="PLAY", filler="costs", p_powers="DEXTERITY_POWER:2", final_p_block=22,
        pile_costs={1001: 2, 1005: 3})
    add("EXPECT_A_FIGHT", 1, mode="ROUND", filler="costs", p_powers="RETAIN_HAND_POWER:1", retain_hand=True,
        pile_costs={1001: 2, 1005: 3}, final_p_powers="-")
    add("FLASH_OF_STEEL", 0, mode="PLAY", filler="costs", draw_pattern="JJSSSSS", drawn=1, enemy_hp=75,
        pile_costs={1011: 3})
    add("KINGLY_KICK", 0, mode="PLAY", energy=3, ok=0)
    add("KINGLY_KICK", 0, mode="PLAY", enemy_hp=53)
    add("KINGLY_KICK", 1, mode="PLAY", enemy_hp=45)
    add("HELIX_DRILL", 0, mode="PLAY", until_played=2)
    add("HELIX_DRILL", 1, mode="PLAY", prior_actions="saF", until_played=2, enemy_hp=59, final_p_block=5)
    add("RADIATE", 0, mode="PLAY", prior_actions="gGz", stars=1, final_stars=1, enemy_hp=74)
    add("RADIATE", 1, mode="PLAY", prior_actions="g", stars=0, final_stars=2, enemy_hp=72)
    add("RADIATE", 1, mode="PLAY", prior_actions="gt", stars=1, final_stars=3)
    healthy_osty = {"osty_before": "grow", "osty_after": "190:3:7:1"}
    add("SWEEPING_GAZE", 0, mode="PLAY", **healthy_osty, tag="factory", rng_draws=1, enemy_hp=70)
    for up in (0, 1):
        add("POKE", up, mode="PLAY", **healthy_osty, enemy_hp=(74, 71)[up], p_powers="STRENGTH_POWER:10")
        add("SWEEPING_GAZE", up, mode="PLAY", **healthy_osty, rng_draws=1, enemy_hp=(70, 65)[up])
        add("HIGH_FIVE", up, mode="PLAY", **healthy_osty, enemy_hp=(69, 67)[up],
            final_e_powers=f"VULNERABLE_POWER:{2 + up}:0")
        add("BONE_SHARDS", up, mode="PLAY", osty_before="grow", osty_after="190:0:7:1",
            enemy_hp=(71, 68)[up], final_p_block=(9, 12)[up])
        add("PROTECTOR", up, mode="PLAY", **healthy_osty, enemy_hp=(63, 58)[up])
        add("UNLEASH", up, mode="PLAY", **healthy_osty, enemy_hp=(71, 68)[up])
        add("SQUEEZE", up, mode="PLAY", **healthy_osty, prior_actions="o", draw_pattern="O",
            tag="osty", filler="osty", enemy_hp=(34, 26)[up])
        add("RATTLE", up, mode="PLAY", **healthy_osty, prior_actions="oo", enemy_hp=(47, 41)[up])
    add("POKE", 0, mode="PLAY", osty_before="absent", osty_after="-")
    add("SWEEPING_GAZE", 0, mode="PLAY", osty_before="revive", osty_after="190:0:7:0", rng_draws=0)
    add("BONE_SHARDS", 0, mode="PLAY", osty_before="grow", osty_after="190:0:7:1",
        enemy_hp=71, final_p_block=9, e_powers="THORNS_POWER:3")
    add("RATTLE", 0, mode="PLAY", **healthy_osty, prior_actions="oot", enemy_hp=61)
    add("RATTLE", 0, mode="PLAY", **healthy_osty, prior_actions="ooa", enemy_hp=41)
    add("RATTLE", 0, mode="PLAY", **healthy_osty, prior_actions="oo", enemy_hp=40, relics="thumbscrew")
    add("FETCH", 0, mode="PLAY", **healthy_osty, enemy_hp=77, drawn=1)
    add("FETCH", 0, mode="PLAY", **healthy_osty, prior_actions="f", enemy_hp=74)
    add("FETCH", 1, mode="PLAY", **healthy_osty, prior_actions="ft", enemy_hp=68, drawn=1)
    add("FETCH", 1, mode="PLAY", osty_before="absent", osty_after="-")
    add("SNAP", 0, mode="PLAY", osty_before="absent", osty_after="-", filler="skill", retained_ids="1001")
    add("SNAP", 1, mode="PLAY", **healthy_osty, enemy_hp=70, filler="mixed", choice=1002, retained_ids="1002")
    add("FLATTEN", 0, mode="PLAY", **healthy_osty, enemy_hp=68, cost_delta=-2)
    add("FLATTEN", 1, mode="PLAY", **healthy_osty, energy=0, prior_actions="o", enemy_hp=58,
        cost_delta=-2, final_energy=0)
    add("FLATTEN", 0, mode="PLAY", **healthy_osty, energy=1, prior_actions="a", enemy_hp=74, ok=0)
    add("FLATTEN", 0, mode="ROUND", **healthy_osty, enemy_hp=68)
    add("RIGHT_HAND_HAND", 0, mode="PLAY", **healthy_osty, enemy_hp=76)
    add("RIGHT_HAND_HAND", 1, mode="PLAY", **healthy_osty, enemy_hp=74)
    add("BASH", 0, mode="PLAY", prior_actions="r", osty_before="absent", osty_after="-",
        enemy_hp=72, final_e_powers="VULNERABLE_POWER:2:0", moved=("discard", "hand", 1120, 0))
    add("BASH", 0, mode="PLAY", **healthy_osty, prior_actions="r", until_played=-1,
        enemy_hp=68, final_e_powers="VULNERABLE_POWER:2:0")
    add("SIC_EM", 0, mode="PLAY", **healthy_osty, enemy_hp=75, final_e_powers="SIC_EM_POWER:3:0")
    add("SIC_EM", 1, mode="PLAY", osty_before="absent", osty_after="-", final_e_powers="SIC_EM_POWER:4:0")
    add("SIC_EM", 1, mode="PLAY", **healthy_osty, enemy_hp=74, e_powers="ARTIFACT_POWER:1", final_e_powers="-")
    add("SIC_EM", 0, mode="PLAY", osty_before="grow", osty_after="190:6:10:1", enemy_hp=75,
        e_powers="SIC_EM_POWER:3:101,SIC_EM_POWER:4:102", final_e_powers="SIC_EM_POWER:6:0;SIC_EM_POWER:4:0")
    add("POKE", 0, mode="PLAY", osty_before="grow", osty_after="190:3:3:1", enemy_hp=74,
        e_powers="THORNS_POWER:3,SIC_EM_POWER:3:101", final_e_powers="THORNS_POWER:3:0;SIC_EM_POWER:3:0")
    add("POKE", 0, mode="PLAY", osty_before="grow", osty_after="190:6:10:1",
        e_powers="BUFFER_POWER:1,SIC_EM_POWER:3:101", final_e_powers="SIC_EM_POWER:3:0")
    add("SIC_EM", 0, mode="ROUND", **healthy_osty, enemy_hp=75)
    # Haze applies Poison before Weak, including when Artifact absorbs Poison.
    add("HAZE", 0, mode="EFFECT", final_e_powers="POISON_POWER:4:0;WEAK_POWER:1:0")
    add("HAZE", 1, mode="PLAY", final_e_powers="POISON_POWER:6:0;WEAK_POWER:2:0")
    add("HAZE", 1, mode="PLAY", e_powers="ARTIFACT_POWER:1", final_e_powers="WEAK_POWER:2:0")
    # Discard listeners distinguish CardCmd.Discard from the result pile and hand cleanup.
    add("SURVIVOR", 0, mode="PLAY", relics="tingsha,bandages", final_p_block=8, rng_draws=0)
    add("SURVIVOR", 0, mode="PLAY", filler="skill", automatic_discard=True, relics="tingsha,bandages",
        p_powers="STRENGTH_POWER:9,DEXTERITY_POWER:4", e_powers="VULNERABLE_POWER:1",
        final_p_block=15, enemy_block_before=2, enemy_hp=79, rng_draws=1)
    add("SURVIVOR", 1, mode="PLAY", filler="mixed", choice=1002, moved=("hand", "discard", 1002, 0),
        relics="bandages,tingsha", enemy_hp=77, final_p_block=14, rng_draws=1)
    add("SURVIVOR", 0, mode="PLAY", filler="skill", automatic_discard=True, relics="melted-tingsha,melted-bandages",
        ally_relics="tingsha,bandages", final_p_block=8, rng_draws=0)
    add("DEFEND_IRONCLAD", 0, mode="ROUND", filler="skill", relics="tingsha,bandages", rng_draws=0)
    discarded = tuple(("hand", "discard", card_id) for card_id in (1001, 1002, 1003))
    add("SHADOW_STEP", 0, mode="PLAY", filler="mixed", returned=discarded, relics="tingsha,bandages",
        enemy_hp=77, second_enemy_hp=74, final_p_block=9, rng_draws=3,
        final_p_powers="SHADOW_STEP_POWER:1:0")
    add("SHADOW_STEP", 1, mode="PLAY", filler="mixed", returned=discarded[:1], relics="tingsha,bandages",
        enemy_hp_before=3, enemy_hp=0, final_p_block=0, rng_draws=1)
    add("SHADOW_STEP", 1, mode="PLAY", filler="mixed", returned=discarded[:1], relics="bandages,tingsha",
        enemy_hp_before=3, enemy_hp=0, final_p_block=3, rng_draws=1)
    # Sly plays the discarded instance in the same action, without paying its printed cost.
    add("SURVIVOR", 0, mode="PLAY", energy=1, filler="tactician", automatic_discard=True, final_energy=1,
        final_p_block=8, rng_draws=0)
    add("SHADOW_STEP", 1, mode="PLAY", energy=0, filler="reflex", automatic_discard=True, drawn=2,
        final_p_powers="SHADOW_STEP_POWER:1:0", final_energy=0, rng_draws=0)
    add("SHADOW_STEP", 0, mode="PLAY", energy=3, filler="sly-x", automatic_discard=True,
        enemy_hp=70, final_energy=2, rng_draws=0, final_p_powers="SHADOW_STEP_POWER:1:0")
    add("CALCULATED_GAMBLE", 0, mode="PLAY", energy=0, rng_draws=0)
    add("CALCULATED_GAMBLE", 1, mode="PLAY", energy=0, filler="reflex", automatic_discard=True,
        drawn=3, rng_draws=0)
    add("DEFEND_IRONCLAD", 0, mode="ROUND", filler="tactician", rng_draws=0)
    add("MEMENTO_MORI", 0, mode="PLAY", enemy_hp_before=100, enemy_hp=100, second_enemy_hp=61, rng_draws=0)
    add("MEMENTO_MORI", 1, mode="PLAY", enemy_hp=57, second_enemy_hp=80, rng_draws=0)
    add("HAND_TRICK", 0, mode="PLAY", filler="attack", final_p_block=7)
    add("HAND_TRICK", 1, mode="PLAY", filler="skill", final_p_block=10)
    add("PREPARED", 0, mode="PLAY", drawn=1, automatic_discard=True, relics="bandages", final_p_block=3)
    add("PREPARED", 1, mode="PLAY", filler="attack", drawn=2, choice=(1012, 1011),
        returned=(("hand", "discard", 1012), ("hand", "discard", 1011)), relics="bandages", final_p_block=6)
    add("HIDDEN_DAGGERS", 0, mode="PLAY", energy=0, generated=("SHIV", "hand", (0, 1), 0, "1000"))
    add("HIDDEN_DAGGERS", 1, mode="PLAY", energy=0, filler="tactician", automatic_discard=True,
        generated=("SHIV", "hand", (1, 2), 0, "1000+1"), final_energy=1)
    add("STRIKE_IRONCLAD", 0, mode="PLAY", enemy_hp=74, a_powers="SNEAKY_POWER:2,FRAIL_POWER:2",
        p_powers="SNEAKY_POWER:4", final_a_block=2)
    add("DEFEND_IRONCLAD", 0, mode="PLAY", a_powers="SNEAKY_POWER:2", final_p_block=5)
    add("SHADOW_STEP", 1, mode="ROUND", p_powers="SHADOW_STEP_POWER:1,DOUBLE_DAMAGE_POWER:1",
        final_p_powers="DOUBLE_DAMAGE_POWER:2:0")
    add("DEFEND_IRONCLAD", 0, mode="ROUND", p_powers="DOUBLE_DAMAGE_POWER:1", final_p_powers="-")
    add("STRIKE_IRONCLAD", 0, mode="PLAY", p_powers="DOUBLE_DAMAGE_POWER:2",
        a_powers="DOUBLE_DAMAGE_POWER:1", enemy_hp=68)
    add("POKE", 0, mode="PLAY", p_powers="DOUBLE_DAMAGE_POWER:1", enemy_hp=68,
        osty_before="grow", osty_after="190:3:7:1")
    for up in (0, 1):
        add("SURVIVOR", up, mode="PLAY", final_p_block=(8, 11)[up])
        add("SURVIVOR", up, mode="PLAY", filler="skill", automatic_discard=True,
            final_p_block=(8, 11)[up])
        add("MODDED", up, mode="ROUND", p_block=4, final_p_block=0, final_capacity=4,
            drawn=(1, 2)[up], cost_delta=1)
        add("MACHINE_LEARNING", up, mode="ROUND", round_draw=6, final_p_powers="MACHINE_LEARNING_POWER:1:0")
        add("DEMESNE", up, mode="ROUND", round_draw=6, final_energy=4,
            final_p_powers="DEMESNE_POWER:1:0", a_powers="DEMESNE_POWER:3")
        add("FLASH_OF_STEEL", up, mode="EFFECT", drawn=1, enemy_hp=(75, 72)[up])
        add("NEUTRALIZE", up, mode="EFFECT", enemy_hp=(77, 76)[up], final_e_powers=f"WEAK_POWER:{1 + up}:0")
        add("SLICE", up, mode="EFFECT", enemy_hp=(74, 71)[up])
        add("SUPPRESS", up, mode="EFFECT", enemy_hp=(69, 63)[up], final_e_powers=f"WEAK_POWER:{3 + 2 * up}:0")
        add("DAGGER_SPRAY", up, mode="EFFECT", enemy_hp=(72, 68)[up])
        add("SWEEPING_BEAM", up, mode="EFFECT", drawn=1, enemy_hp=(74, 71)[up])
        add("INFLAME", up, mode="EFFECT", final_p_powers=f"STRENGTH_POWER:{2 + up}:0")
        add("HELLRAISER", up, mode="EFFECT", final_p_powers="HELLRAISER_POWER:1:0")
        add("PYRE", up, mode="EFFECT", final_p_powers=f"PYRE_POWER:{1 + up}:0")
        add("PYRE", up, mode="ROUND", final_energy=4 + up, final_p_powers=f"PYRE_POWER:{1 + up}:0")
        add("SPINNER", up, mode="EFFECT", final_orbs="glass" if up else "-", final_p_powers="SPINNER_POWER:1:0")
        # The Silent ally gains a single slot; stacking two Glass channels
        # evokes the first for 8. Spinner+ already dealt 4 with its own Glass.
        add("SPINNER", up, mode="ROUND", enemy_hp=(72, 68)[up],
            final_orbs="glass,glass" if up else "glass", final_p_powers="SPINNER_POWER:1:0", a_powers="SPINNER_POWER:2")
    add("MODDED", 0, mode="NEXT", filler="attack", p_block=4, a_block=7,
        orbs="frost", p_powers="DEXTERITY_POWER:2", a_powers="FRAIL_POWER:1",
        drawn=1, cost_delta=1, final_p_block=0, final_a_block=0, final_capacity=3, final_orbs="-",
        final_p_powers="-", final_a_powers="-")
    add("DEFEND_IRONCLAD", 0, mode="NEXT", filler="attack", relics="burning", player_hp=76)
    add("DEFEND_IRONCLAD", 0, mode="NEXT", filler="attack", relics="black", player_hp=80)
    add("DEFEND_IRONCLAD", 0, mode="NEXT", filler="attack", relics="black", prior_actions="bbbbbbb", player_hp=54)
    add("DEFEND_IRONCLAD", 0, mode="NEXT", filler="attack", relics="burning,bone", prior_actions="bbbbbbbu", player_hp=58)
    add("DEFEND_IRONCLAD", 0, mode="NEXT", filler="attack", relics="bone", prior_actions="bbbbbbb", player_hp=42)
    add("DEFEND_IRONCLAD", 0, mode="NEXT", filler="attack", relics="melted-bone", prior_actions="bbbbbbbu", player_hp=40)
    return rows


def hand_draw_vectors() -> list[tuple[str, Expected]]:
    def add(drawn, remaining, *, turn=1, relics="-", other="-", hand=0, cards="N" * 12, mode="TURN",
            side="P", own_power=0, other_power=0, energy=None, kept=None, discard=(), exhaust=(),
            block=None, hp=70, hp_before=None, final_block=0, powers="-", final_powers="-",
            generated=None, shuffle_draws=None):
        fields = ("HAND_DRAW", turn, relics, other, hand, cards, mode, side, own_power, other_power,
                  block if block is not None else "-", powers, hp_before if hp_before is not None else "-",
                  "generated" if generated is not None else "-", "shuffle" if shuffle_draws is not None else "-")
        final_hand = [*range(101, 101 + hand), *drawn] if kept is None else kept
        if energy is None:
            energy = 3 if mode == "TURN" else 2
        expected = "|".join([str(energy), *(
            ",".join(map(str, pile)) or "-" for pile in (final_hand, remaining, discard, exhaust))])
        if block is not None:
            expected += f"|{hp},{final_block}"
        if powers != "-":
            expected += f"|{final_powers}"
        if generated is not None:
            expected += f"|{generated}"
        if shuffle_draws is not None:
            expected += f"|{shuffle_draws}"
        return "\t".join(map(str, fields)), expected

    return [
        add(range(1, 6), range(6, 13)),
        # Pocketwatch ignores the first opening and rewards a quiet turn after it.
        add(range(1, 6), range(6, 13), relics="watch"),
        add(range(1, 9), range(9, 13), relics="watch", turn=2),
        # The real Eye gives two extra cards on every turn; the imitation only applies Confused.
        add(range(1, 8), range(8, 13), relics="snecko", mode="OPEN", energy=3,
            powers="none", final_powers="CONFUSED_POWER:1:0"),
        add(range(1, 6), range(6, 13), relics="fake-snecko", mode="OPEN", energy=3,
            powers="none", final_powers="CONFUSED_POWER:1:0"),
        add(range(1, 8), range(8, 13), turn=2, relics="snecko",
            powers="CONFUSED_POWER:1", final_powers="CONFUSED_POWER:1:0"),
        add(range(1, 6), range(6, 13), other="snecko", mode="OPEN", energy=3,
            powers="none"),
        # Fencing Manual runs after the opening draw, not BeforeHandDraw.
        add([*range(1, 6), 1000], range(6, 13), relics="manual", mode="START", energy=3,
            generated="SOVEREIGN_BLADE:0100"),
        add(range(1, 6), range(6, 13), relics="manual", mode="START", energy=3, turn=2,
            generated="-"),
        add(range(1, 6), range(6, 13), relics="melted-manual", mode="START", energy=3,
            generated="-"),
        add([1000, 1001, *range(1, 6)], range(6, 13), powers="SENTRY_MODE_POWER:2",
            final_powers="SENTRY_MODE_POWER:2:0"),
        add([1000], range(1, 13), hand=9, discard=[1001], turn=2, powers="SENTRY_MODE_POWER:2",
            final_powers="SENTRY_MODE_POWER:2:0"),
        add([1, 2], range(3, 13), mode=2, powers="SENTRY_MODE_POWER:2", final_powers="SENTRY_MODE_POWER:2:0"),
        add([], [], hand="G", cards="-", mode="FLUSH", kept=[], exhaust=[101]),
        add([], [], hand="J", cards="-", mode="FLUSH", kept=[], exhaust=[101]),
        # Start effects reserve instances before drawing. The two shuffled insert fixtures use seed 42.
        add([1000, 1001, 1002, *range(1, 6)], range(6, 13), relics="ninja", generated="SHIV:1000,SHIV:1000,SHIV:1000"),
        add([1000, 1001], range(1, 13), hand=8, relics="ninja", discard=[1002], generated="SHIV:1000,SHIV:1000,SHIV:1000"),
        add([1000, 1001, 1002, *range(1, 6)], range(6, 13), relics="lamp,pearl",
            generated="JOY:1000,SADNESS:0110,LUMINESCE:1100"),
        add([1000], range(1, 13), hand=9, relics="lamp,pearl", discard=[1001, 1002],
            generated="JOY:1000,SADNESS:0110,LUMINESCE:1100"),
        add([1, 1000, 2, 3, 4], [1001, 5, 6, 7, 8, 1002, 9, 10, 11, 12], relics="mask",
            generated="SOUL:1000,SOUL:1000,SOUL:1000", shuffle_draws=3),
        add([1000, 1, 1001, 2, 1002], [3, 4, 1005, 1003, 1004], cards="NNNN", relics="mask,antler",
            energy=4, generated="SOUL:1000,SOUL:1000,SOUL:1000,DAZED:0011,DAZED:0011,DAZED:0011", shuffle_draws=6),
        add(range(1, 6), range(6, 13), turn=2, relics="ninja,mask,antler,lamp,pearl,towel",
            energy=4, block=0, hp_before=50, hp=50, generated="-", shuffle_draws=0),
        add(range(1, 6), range(6, 13), other="ninja,mask,antler,lamp,pearl,towel",
            block=0, hp_before=50, hp=50, generated="-", shuffle_draws=0),
        add(range(1, 6), range(6, 13), relics="melted-ninja,melted-antler,melted-towel",
            block=0, hp_before=50, hp=50, generated="-", shuffle_draws=0),
        add(range(1, 6), range(6, 13), relics="towel", block=0, hp_before=50, hp=58),
        add(range(1, 8), range(8, 13), relics="ring"),
        add(range(1, 8), range(8, 13), relics="bag"),
        add(range(1, 10), range(10, 13), relics="ring,bag", other="bag"),
        add(range(1, 6), range(6, 13), other="ring,bag"),
        add(range(1, 6), range(6, 13), relics="ring,bag", turn=2, cards="NIXNIBNNNNNN"),
        add(range(1, 8), range(8, 13), relics="ring,melted-bag"),
        add([1, 2], range(3, 13), relics="ring,bag", cards="NIXNIBNNNNNN", mode=2),
        add([5, 2, 1, 4, 7, 8, 9, 10, 11], [12, 3, 6], relics="ring,bag", cards="NIXNIBNNNNNN"),
        add(range(8, 0, -1), [10, 11, 12, 9], relics="bag", cards="IIIIIIIIXNNN"),
        add([12, 11], range(10, 0, -1), relics="ring,bag", hand=8, cards="I" * 12),
        add([], [], relics="ring,bag", cards="-"),
        add(range(1, 8), range(8, 13), turn=3, relics="drake"),
        add(range(1, 6), range(6, 13), turn=4, relics="drake"),
        add(range(1, 7), range(7, 13), turn=4, relics="blood", other="blood"),
        add(range(1, 8), range(8, 13), turn=2, relics="fiddle"),
        add([], range(1, 13), relics="fiddle", mode=2),
        add([1, 2], range(3, 13), relics="fiddle", side="E", mode=2),
        add([1, 2], range(3, 13), other="fiddle", mode=2),
        add(range(1, 6), range(6, 13), turn=1, relics="ice"),
        add(range(1, 6), range(6, 13), turn=2, relics="ice", energy=5),
        add(range(1, 6), range(6, 13), turn=2, other="ice"),
        add(range(1, 6), range(6, 13), relics="vial", block=0, hp_before=68, hp=70),
        add(range(1, 6), range(6, 13), relics="fake-vial", block=0, hp_before=60, hp=61),
        add(range(1, 6), range(6, 13), relics="vial", turn=2, block=0, hp_before=60, hp=60),
        add(range(1, 6), range(6, 13), relics="melted-vial", other="fake-vial", block=0, hp_before=60, hp=60),
        add([], [], relics="pyramid", hand="NER", cards="-", mode="FLUSH", kept=[101, 103], exhaust=[102]),
        add([], [], other="pyramid", hand="NER", cards="-", mode="FLUSH", kept=[103], discard=[101], exhaust=[102]),
        add(range(1, 10), range(10, 13), turn=2, relics="blood", own_power=3, other_power=4),
        add([1, 2], range(3, 13), own_power=3, mode=2),
        add([1], [2], hand="VV", kept=[101, 102, 1], cards="VV", mode=1, energy=1),
        add([1, 2, 3], [4], cards="VVVN", mode=3, energy=0),
        add([1, 2, 3, 4, 5], [6], cards="NVVVVN", energy=0),
        add([], [1], relics="fiddle", cards="V", mode=1, energy=2),
        add([], [], relics="pyramid", hand="UVERU", cards="-", mode="FLUSH",
            kept=[104], discard=[101, 105], exhaust=[102, 103], block=3, hp=69),
        add([], [], hand="NUN", cards="-", mode="FLUSH",
            kept=[], discard=[102, 101, 103], block=4, final_block=2),
        add([], [], relics="pyramid", hand="DFTCL", cards="-", mode="FLUSH",
            kept=[], discard=[101, 102, 103, 104, 105], block=4, hp=45),
        add([], [], hand="CL", cards="-", mode="FLUSH",
            kept=[], discard=[101, 102], block=20, hp=51, final_block=20),
        add([], [], hand="QM", cards="-", mode="FLUSH", kept=[], discard=[101, 102],
            powers="none", final_powers="WEAK_POWER:1:1;FRAIL_POWER:1:1"),
        add([], [], hand="QQMM", cards="-", mode="FLUSH", kept=[], discard=[101, 102, 103, 104],
            powers="WEAK_POWER:2", final_powers="WEAK_POWER:4:0;FRAIL_POWER:2:1"),
        add([], [], hand="QM", cards="-", mode="FLUSH", kept=[], discard=[101, 102],
            powers="ARTIFACT_POWER:1", final_powers="FRAIL_POWER:1:1"),
        add([], [], hand="UEQ", cards="-", mode="FLUSH", kept=[], discard=[101, 103], exhaust=[102],
            block=0, final_block=1, powers="FEEL_NO_PAIN_POWER:3",
            final_powers="FEEL_NO_PAIN_POWER:3:0;WEAK_POWER:1:1"),
        add(range(1, 6), range(6, 13), turn=2, relics="ice", energy=8,
            powers="ENERGY_NEXT_TURN_POWER:2,RADIANCE_POWER:2", final_powers="RADIANCE_POWER:1:0"),
        add(range(1, 6), range(6, 13), turn=2, energy=3,
            powers="NO_ENERGY_GAIN_POWER:1,ENERGY_NEXT_TURN_POWER:2,RADIANCE_POWER:1",
            final_powers="NO_ENERGY_GAIN_POWER:1:0"),
        add(range(1, 9), range(9, 13), turn=2, powers="DRAW_CARDS_NEXT_TURN_POWER:3", final_powers="-"),
        add(range(1, 11), range(11, 13), turn=2, powers="DRAW_CARDS_NEXT_TURN_POWER:7", final_powers="-"),
        add([], [], hand="QENR", cards="-", mode="FLUSH", kept=[103, 104], discard=[101], exhaust=[102],
            powers="RETAIN_HAND_POWER:1", final_powers="WEAK_POWER:1:1"),
    ]


def obtain_relic_vectors() -> list[tuple[str, Expected]]:
    def card(card_id: int, entry: str = "STRIKE_IRONCLAD", **fields) -> dict:
        return dict(instanceId=card_id, modelEntry=entry, ownerId=1, **fields)

    def defend(card_id: int, card_type: str = "skill", **fields) -> dict:
        return card(card_id, "DEFEND_IRONCLAD", cardType=card_type, targetType="self",
                    tags=["defend"], **fields)

    def obtain(relic: str, deck: list[dict], expected: str, *,
               selected: list[int] | None = None, relics: tuple[str, ...] = (),
               non_combat_rng: dict | None = None, gold: int | None = None) -> tuple[str, Expected]:
        payload = {
            "player": {
                "playerId": 1, "creatureId": 101, "deck": deck,
                "relics": [{"modelEntry": entry} for entry in relics],
            },
            "relicEntry": relic,
        }
        if selected is not None:
            payload["selectedCardIds"] = selected
        if non_combat_rng is not None:
            payload["nonCombatGenerationRng"] = non_combat_rng
        if gold is not None:
            payload["gold"] = gold
        return "EXPEDITION\tobtainRelic\t" + json.dumps(payload, separators=(",", ":")), expected

    swift = {"modelEntry": "SWIFT", "amount": 2}
    attacks = [card(i) for i in (8, 4, 11, 6)]
    seeded_rng = dict(seed="1", counter=7)
    return [
        # Pael grants Goopy to all four eligible Defends, not just three.
        obtain("PAELS_CLAW", [
            defend(19), defend(6, keywords=["unplayable"]), defend(12),
            defend(23, "status"), defend(8, enchantment=swift),
            defend(17), card(3, "SHRUG_IT_OFF", cardType="skill", targetType="self",
                             keywords=["exhaust"]),
            defend(14, "curse"), defend(20, "quest"), defend(5),
        ], "BURNING_BLOOD,THE_ABACUS,PAELS_CLAW|19@GOOPY:1:1,6@-:0:0,12@GOOPY:1:1,"
           "23@-:0:0,8@SWIFT:2:0,17@GOOPY:1:1,3@-:0:1,14@-:0:0,20@-:0:0,5@GOOPY:1:1",
           relics=("BURNING_BLOOD", "THE_ABACUS")),
        obtain("PAELS_CLAW", [defend(19)], "PAELS_CLAW|19@GOOPY:1:1"),
        obtain("PAELS_CLAW", [], "PAELS_CLAW|-"),
        # Tri automatically takes all eligible attacks when fewer than three qualify.
        obtain("TRI_BOOMERANG", [card(8), defend(9), card(4, enchantment=swift), card(11)],
               "TRI_BOOMERANG|8@INSTINCT:1:0,9@-:0:0,4@SWIFT:2:0,11@INSTINCT:1:0"),
        obtain("TRI_BOOMERANG", attacks, "TRI_BOOMERANG|8@INSTINCT:1:0,4@-:0:0,"
               "11@INSTINCT:1:0,6@INSTINCT:1:0", selected=[6, 8, 11]),
        obtain("TRI_BOOMERANG", attacks, "ERR:missing deck enchantment selection"),
        obtain("TRI_BOOMERANG", attacks, "ERR:invalid deck enchantment selection", selected=[8, 8, 11]),
        obtain("PUNCH_DAGGER", [card(8)], "PUNCH_DAGGER|8@MOMENTUM:5:0"),
        obtain("PUNCH_DAGGER", [card(8), defend(9), card(4)],
               "ERR:invalid deck enchantment selection", selected=[9]),
        obtain("GNARLED_HAMMER", attacks, "GNARLED_HAMMER|8@-:0:0,4@-:0:0,11@-:0:0,6@-:0:0",
               selected=[]),
        obtain("GNARLED_HAMMER", attacks, "GNARLED_HAMMER|8@-:0:0,4@SHARP:3:0,11@-:0:0,6@SHARP:3:0",
               selected=[6, 4]),
        obtain("KIFUDA", [card(8), defend(9), card(4)],
               "KIFUDA|8@ADROIT:3:0,9@ADROIT:3:0,4@-:0:0", selected=[9, 8]),
        obtain("FRESNEL_LENS", [defend(9, gainsBlock=True, baseBlock=5)],
               "BURNING_BLOOD,FRESNEL_LENS|9@-:0:0", relics=("BURNING_BLOOD",)),
        # Shuffle only eligible cards, then apply Swift without reordering the deck.
        obtain("BEAUTIFUL_BRACELET", [
            card(1), defend(2), card(7, keywords=["unplayable"]), defend(3),
            card(4), defend(5), card(6),
        ], "BEAUTIFUL_BRACELET|1@SWIFT:2:0,2@-:0:0,7@-:0:0,3@SWIFT:2:0,"
           "4@SWIFT:2:0,5@SWIFT:2:0,6@-:0:0|rng:8:9600361134598540522",
           non_combat_rng=seeded_rng),
        obtain("BEAUTIFUL_BRACELET", [], "BEAUTIFUL_BRACELET|-|rng:8:9600361134598540522",
               non_combat_rng=seeded_rng),
        obtain("BEAUTIFUL_BRACELET", [], "ERR:missing player non-combat generation RNG"),
        obtain("BEAUTIFUL_BRACELET", attacks, "ERR:unexpected deck enchantment selection",
               selected=[8, 4, 11, 6], non_combat_rng=seeded_rng),
        obtain("SILKEN_TRESS", [card(8)], "SILKEN_TRESS|8@-:0:0|rng:7:12966619160104079557|gold:0",
               gold=69, non_combat_rng=seeded_rng),
        obtain("SILVER_CRUCIBLE", [card(8), defend(9, enchantment=swift, keywords=["exhaust"])],
               "SILVER_CRUCIBLE|8@-:0:0,9@SWIFT:2:1"),
        obtain("LAVA_LAMP", [card(8)], "LAVA_LAMP|8@-:0:0"),
        obtain("UNKNOWN_RELIC", [], "ERR:unsupported relic obtain: UNKNOWN_RELIC"),
    ]


def modify_run_card_vectors() -> list[tuple[str, Expected]]:
    def modify(stage: str, cards: list[dict], expected: str, *relics: dict,
               **options) -> tuple[str, Expected]:
        payload = {
            "stage": stage,
            "player": {"playerId": 1, "creatureId": 101, "deck": [], "relics": relics},
            "cards": cards,
            **options,
        }
        return "EXPEDITION\tmodifyRunCards\t" + json.dumps(payload, separators=(",", ":")), expected

    strike = dict(instanceId=8, modelEntry="STRIKE_IRONCLAD", ownerId=1, cardType="attack",
                  rarity="basic", baseCost=1, baseDamage=6, tags=["strike"])
    defend = dict(instanceId=4, modelEntry="DEFEND_IRONCLAD", ownerId=1, cardType="skill",
                  rarity="basic", targetType="self", baseCost=1, baseBlock=5, gainsBlock=True,
                  tags=["defend"])
    inflame = dict(instanceId=11, modelEntry="INFLAME", ownerId=1, cardType="power",
                   rarity="uncommon", targetType="self", baseCost=1)
    child_of_the_stars = dict(inflame, instanceId=2, modelEntry="CHILD_OF_THE_STARS",
                              gainsBlock=False)
    dagger = dict(strike, instanceId=6, modelEntry="DINGY_DAGGER", rarity="event",
                  baseCost=0, baseDamage=7, tags=[])
    lens = dict(modelEntry="FRESNEL_LENS", rarity="event")
    molten = dict(modelEntry="MOLTEN_EGG", rarity="rare")
    frozen = dict(modelEntry="FROZEN_EGG", rarity="rare")
    toxic = dict(modelEntry="TOXIC_EGG", rarity="rare")
    wing = dict(modelEntry="WING_CHARM", rarity="shop")
    glitter = dict(modelEntry="GLITTER", rarity="ancient")
    tress = dict(modelEntry="SILKEN_TRESS", rarity="ancient")
    crucible = dict(modelEntry="SILVER_CRUCIBLE", rarity="ancient")
    seeded_rng = dict(seed="1", counter=7)
    status = dict(defend, instanceId=7, cardType="status")
    enchanted = dict(defend, instanceId=13, enchantment={"modelEntry": "SWIFT", "amount": 2})
    burn = dict(instanceId=16, modelEntry="BURN", ownerId=1, cardType="status",
                rarity="status", targetType="none", baseCost=-1, baseDamage=2,
                keywords=["unplayable"])
    return [
        # Also mark the status as directly granting Block to isolate the card-type restriction.
        modify("reward", [
            defend, child_of_the_stars,
            dict(defend, instanceId=13, enchantment={"modelEntry": "SWIFT", "amount": 2}),
            dict(defend, instanceId=7, cardType="status"),
            dict(defend, instanceId=15, keywords=["unplayable"]),
        ], "4@NIMBLE:2:0:1:0:5,2@-:0:0:1:0:0,13@SWIFT:2:0:1:0:5,7@-:0:0:1:0:5,"
           "15@NIMBLE:2:0:1:0:5", lens),
        modify("merchant", [defend], "4@NIMBLE:2:0:1:0:5", lens),
        modify("merchant", [defend], "4@-:0:0:1:0:5", dict(lens, isMelted=True)),
        modify("add", [defend, dict(defend, instanceId=17,
                                    enchantment={"modelEntry": "NIMBLE", "amount": 4})],
               "4@NIMBLE:2:0:1:0:5,17@NIMBLE:4:0:1:0:5", lens),
        modify("add", [defend], "4@-:0:0:1:0:5", lens, active=False),
        modify("reward", [strike, defend, inflame], "8@-:0:1:1:9:0,4@-:0:1:1:0:8,11@-:0:1:1:0:0",
               molten, frozen, toxic),
        modify("reward", [strike, defend, inflame], "8@-:0:0:1:6:0,4@NIMBLE:2:0:1:0:5,11@-:0:0:1:0:0",
               molten, frozen, toxic, lens, noHookUpgrades=True),
        modify("merchant", [strike, dict(strike, instanceId=12, upgradeLevel=1, baseDamage=9)],
               "8@-:0:1:1:9:0,12@-:0:1:1:9:0", molten, noHookUpgrades=True),
        modify("add", [defend], "4@NIMBLE:2:1:1:0:8", toxic, lens),
        modify("add", [dict(dagger, upgradeLevel=1, baseDamage=11)], "6@-:0:1:0:11:0", molten),
        modify("reward", [dagger], "ERR:unmodeled card upgrade: DINGY_DAGGER", molten),
        modify("reward", [strike, dict(defend, baseCost=0, canonicalCost=1, deckVersionId=None,
                                       enchantment={"modelEntry": "GOOPY", "amount": 1})],
               "8@-:0:0:1:6:0,4@GOOPY:1:0:0:0:5"),
        modify("reward", [strike], "ERR:missing player rewards RNG", wing),
        modify("reward", [strike, defend, inflame],
               "8@-:0:0:1:6:0,4@-:0:0:1:0:5,11@SWIFT:1:0:1:0:0|rng:8:9600361134598540522",
               wing, rewardsRng=seeded_rng),
        modify("reward", [strike], "8@SWIFT:1:0:1:6:0|rng:8:9600361134598540522",
               wing, rewardsRng=seeded_rng),
        modify("reward", [status, enchanted],
               "7@-:0:0:1:0:5,13@SWIFT:2:0:1:0:5|rng:7:12966619160104079557",
               wing, rewardsRng=seeded_rng),
        modify("reward", [strike, dict(defend, keywords=["unplayable"]), status, enchanted],
               "8@GLAM:1:0:1:6:0,4@GLAM:1:0:1:0:5,7@-:0:0:1:0:5,13@SWIFT:2:0:1:0:5",
               glitter),
        modify("reward", [strike, defend],
               "8@GLAM:1:0:1:6:0,4@GLAM:1:0:1:0:5|rng:7:12966619160104079557",
               glitter, wing, rewardsRng=seeded_rng),
        modify("reward", [strike, defend],
               "8@GLAM:1:0:1:6:0,4@SWIFT:1:0:1:0:5|rng:8:9600361134598540522",
               wing, glitter, rewardsRng=seeded_rng),
        modify("reward", [strike], "8@-:0:0:1:6:0|rng:7:12966619160104079557",
               dict(wing, isMelted=True), rewardsRng=seeded_rng),
        modify("reward", [strike, status, enchanted],
               "8@GLAM:1:0:1:6:0,7@-:0:0:1:0:5,13@SWIFT:2:0:1:0:5|consumed:SILKEN_TRESS@1",
               tress),
        modify("reward", [strike], "8@-:0:0:1:6:0|consumed:SILKEN_TRESS@1", dict(tress, counter=1)),
        modify("reward", [strike], "8@-:0:0:1:6:0|consumed:SILKEN_TRESS@0", tress, isCardReward=False),
        modify("reward", [], "-|consumed:SILKEN_TRESS@1", tress),
        modify("reward", [strike, defend], "8@-:0:1:1:9:0,4@-:0:1:1:0:8|consumed:SILVER_CRUCIBLE@3",
               dict(crucible, counter=2), noHookUpgrades=True),
        modify("reward", [strike, defend], "8@-:0:0:1:6:0,4@-:0:0:1:0:5|consumed:SILVER_CRUCIBLE@3",
               dict(crucible, counter=3)),
        modify("reward", [strike], "8@-:0:0:1:6:0|rng:7:12966619160104079557"
               "|consumed:SILVER_CRUCIBLE@2,SILKEN_TRESS@0",
               dict(crucible, counter=2), tress, noModifyHooks=True, rewardsRng=seeded_rng),
        modify("reward", [strike], "8@-:0:0:1:6:0|consumed:SILKEN_TRESS@0,SILVER_CRUCIBLE@2",
               dict(tress, isMelted=True), dict(crucible, counter=2, isMelted=True)),
        modify("reward", [burn], "16@-:0:0:-1:2:0|consumed:SILKEN_TRESS@1,SILVER_CRUCIBLE@1",
               tress, crucible),
        # Lava Lamp checks room and damage, not either reward flag.
        modify("reward", [strike, defend], "8@-:0:1:1:9:0,4@-:0:1:1:0:8",
               dict(modelEntry="LAVA_LAMP", counter=0), noHookUpgrades=True, isCardReward=False),
        modify("reward", [strike], "8@-:0:0:1:6:0", dict(modelEntry="LAVA_LAMP", counter=1)),
        modify("reward", [strike], "ERR:missing Lava Lamp damage state", dict(modelEntry="LAVA_LAMP")),
        modify("reward", [burn], "16@-:0:0:-1:2:0", dict(modelEntry="LAVA_LAMP")),
        modify("reward", [strike], "8@-:0:0:1:6:0", dict(modelEntry="LAVA_LAMP", counter=0), inCombatRoom=False),
        modify("reward", [strike], "8@-:0:0:1:6:0", dict(modelEntry="LAVA_LAMP", isMelted=True)),
        modify("reward", [strike], "8@-:0:0:1:6:0", dict(modelEntry="LAVA_LAMP"), noModifyHooks=True),
    ]


def enter_treasure_vectors() -> list[tuple[str, Expected]]:
    def enter(expected: str, relic: str = "SILVER_CRUCIBLE", **fields) -> tuple[str, Expected]:
        rarity = "ancient" if relic == "SILVER_CRUCIBLE" else "shop"
        payload = {"player": {"playerId": 1, "creatureId": 101, "deck": [],
                              "relics": [dict(modelEntry=relic, rarity=rarity, **fields)]}}
        return "EXPEDITION\tenterTreasure\t" + json.dumps(payload, separators=(",", ":")), expected

    return [
        enter("allow:0|treasure:1", treasureRoomsEntered=0),
        enter("allow:1|treasure:2", treasureRoomsEntered=1),
        enter("allow:1|treasure:0", isMelted=True),
        enter("allow:1|treasure:-|lava:0", "LAVA_LAMP", counter=1),
    ]


FIXED_VECTORS = lifecycle_vectors() + tier2_vectors() + tier2_card_vectors() + hand_draw_vectors() + [
    ("EXPEDITION", "99,5,111,1,1,1,1|53,75,0,3,3,3,5,3,1,1,1,3|1,1,1,5,1,1,1,7,1,1|1,1,1,101,1,1|0,99,0,1"),
    ("EXPEDITION\tsilentRooms",
     "buy=151:11,12,13,1000:51,-|rebuy=1|remove=75:76:11,13,1000|repeatRemove=1|nextRemove=100:76:1|eternal=1"
     "|inflation=100,150|heal=58,71|smith=11:6>9:11,13,1000|pearl=249"),
    ("EXPEDITION\tencounterHp\t43", "41,44|162|45|4"),
    ("EXPEDITION\tvantomCycle\t70",
     "173:8:1|63,51,25,25,16|INK_BLOT_MOVE,INKY_LANCE_MOVE,DISMEMBER_MOVE,PREPARE_MOVE,INK_BLOT_MOVE|3:3:true|2|ongoing"),
    ("EXPEDITION\tvantomCycle\t20",
     "173:8:1|13,1,0|INK_BLOT_MOVE,INKY_LANCE_MOVE|0:0:true|0|defeat"),
    ("EXPEDITION\tvantomSlippery", "173:8|171:6"),
    ("EXPEDITION\tfuzzyWurm\t0",
     "57:1|66:0:FIRST_ACID_GOOP>INHALE|66:7:INHALE>ACID_GOOP|55:7:ACID_GOOP>FIRST_ACID_GOOP|44:7:FIRST_ACID_GOOP>INHALE"),
    ("EXPEDITION\tfuzzyWurm\t8",
     "59:1|66:0:FIRST_ACID_GOOP>INHALE|66:7:INHALE>ACID_GOOP|55:7:ACID_GOOP>FIRST_ACID_GOOP|44:7:FIRST_ACID_GOOP>INHALE"),
    ("EXPEDITION\tfuzzyWurm\t9",
     "59:1|64:0:FIRST_ACID_GOOP>INHALE|64:7:INHALE>ACID_GOOP|51:7:ACID_GOOP>FIRST_ACID_GOOP|38:7:FIRST_ACID_GOOP>INHALE"),
    ("EXPEDITION\tnibbits\t0",
     "46@BUTT_MOVE:1|88/BUTT_MOVE:0:0|82/SLICE_MOVE:5:0|82/HISS_MOVE:0:2;"
     "46@SLICE_MOVE,42@HISS_MOVE:2|94/SLICE_MOVE:5:0,HISS_MOVE:0:2|"
     "80/HISS_MOVE:0:2,BUTT_MOVE:0:2|58/BUTT_MOVE:0:2,SLICE_MOVE:5:2"),
    ("EXPEDITION\tnibbits\t8",
     "48@BUTT_MOVE:1|88/BUTT_MOVE:0:0|82/SLICE_MOVE:6:0|82/HISS_MOVE:0:2;"
     "48@SLICE_MOVE,44@HISS_MOVE:2|94/SLICE_MOVE:6:0,HISS_MOVE:0:2|"
     "80/HISS_MOVE:0:2,BUTT_MOVE:0:2|58/BUTT_MOVE:0:2,SLICE_MOVE:6:2"),
    ("EXPEDITION\tnibbits\t9",
     "48@BUTT_MOVE:1|87/BUTT_MOVE:0:0|80/SLICE_MOVE:6:0|80/HISS_MOVE:0:3;"
     "48@SLICE_MOVE,44@HISS_MOVE:2|93/SLICE_MOVE:6:0,HISS_MOVE:0:3|"
     "77/HISS_MOVE:0:3,BUTT_MOVE:0:3|51/BUTT_MOVE:0:3,SLICE_MOVE:6:3"),
    # ShrinkPower, ShrinkerBeetle, BeetleJuice and FirePotion: exact damage, sign, owner side, and original applier.
    ("EXPEDITION\tshrink\t0",
     "40:1|-1:S:2|36,16|4:C:1|66:3:C:1,57:2:C:1,53:1:C:1,44:-,37:-|3:C:2,-,-1:S:3,3:C:2,-,4:C:1,3:C:2,-"),
    ("EXPEDITION\tshrink\t8",
     "42:1|-1:S:2|38,18|4:C:1|66:3:C:1,57:2:C:1,53:1:C:1,44:-,37:-|3:C:2,-,-1:S:3,3:C:2,-,4:C:1,3:C:2,-"),
    ("EXPEDITION\tshrink\t9",
     "42:1|-1:S:2|38,18|4:C:1|65:3:C:1,56:2:C:1,51:1:C:1,42:-,34:-|3:C:2,-,-1:S:3,3:C:2,-,4:C:1,3:C:2,-"),
    ("EXPEDITION\tpotionReward\tfull",
     "ENERGY_POTION,STRENGTH_POTION,BLOCK_POTION|ENERGY_POTION,-,BLOCK_POTION|ENERGY_POTION,FIRE_POTION,BLOCK_POTION|111111111"),
    ("EXPEDITION\tpotionReward\thole", "-,STRENGTH_POTION,-|-,STRENGTH_POTION,-|FIRE_POTION,STRENGTH_POTION,-|111111111"),
    ("EXPEDITION\tpael\t0",
     "70:39:1|11001010|1111111|1,2,3,4:2|RING_OF_THE_SNAKE,PAELS_CLAW;RING_OF_THE_SNAKE,PAELS_BLOOD|7,8,6"),
    ("EXPEDITION\tpael\t2",
     "62:31:1|11001010|1111111|1,2,3,4:2|RING_OF_THE_SNAKE,PAELS_CLAW;RING_OF_THE_SNAKE,PAELS_BLOOD|7,8,6"),
    ("EXPEDITION\ttunneler\t0",
     "87:1|57:32:1|5:5:33:33|9:ongoing|0:33:true|0:33:false|0:11:STUNNED|33:STUNNED:BITE_MOVE|20:BITE_MOVE|rewards:20:12"),
    ("EXPEDITION\ttunneler\t8",
     "92:1|57:37:1|10:10:38:33|9:ongoing|0:38:true|0:38:false|0:21:STUNNED|33:STUNNED:BITE_MOVE|20:BITE_MOVE|rewards:20:12"),
    ("EXPEDITION\ttunneler\t9",
     "92:1|55:37:1|10:10:38:27|0:defeat|0:38:true|0:38:false|0:21:STUNNED|27:STUNNED:BITE_MOVE|12:BITE_MOVE|rewards:12:12"),
    ("EXPEDITION\tinsatiable\t0",
     "321:1|3xxxxxxxxx21xx:xx4xxxx6x5|6:7|70,54,26,26|4,3,2,1|"
     "LIQUIFY_GROUND_MOVE,THRASH_MOVE,LUNGING_BITE_MOVE,SALIVATE_MOVE|4>5:2:2|defeat:0|combat:6|1:3>0:2:0,70,0,7,7:70"),
    ("EXPEDITION\tinsatiable\t9",
     "341:1|3xxxxxxxxx21xx:xx4xxxx6x5|6:7|70,52,21,21|4,3,2,1|"
     "LIQUIFY_GROUND_MOVE,THRASH_MOVE,LUNGING_BITE_MOVE,SALIVATE_MOVE|4>5:2:2|defeat:0|defeat:0|1:3>0:2:0,70,0,7,7:70"),
    ("EXPEDITION\taeonglass\t0",
     "512:3:1|6,1,6|3:199|175,153,153,128,100,100|33,0,0,33,0,0|0,0,3,3,3,7|6,6|9,9,9|2:3|0:defeat"),
    ("EXPEDITION\taeonglass\t9",
     "535:3:1|6,1,6|3:199|171,147,147,117,85,85|33,0,0,33,0,0|0,0,4,4,4,9|6,6,6|9,9,9,9,9|2:5|0:defeat"),
    ("EXPEDITION\tbossRewards\tearlier", "1:199|2:329|nextAct"),
    ("EXPEDITION\tbossRewards\tlast", "0:99|1:129|victory"),
    ("EXPEDITION\tnonupeipe\t0", "70:39:1|110101|111111111|1,2,3,4:1|20:1:68|4:3:4|GLAM:1"),
    ("EXPEDITION\tnonupeipe\t2", "62:31:1|110101|111111111|1,2,3,4:1|20:1:60|4:3:4|GLAM:1"),
    # Source order: potion decision, gold fill, potion rarity/item, then rarity/item/upgrade per card.
    ("EXPEDITION\tnativeRewards\t43\tm0,m0,f0,b0,m1,m2,z2",
     "20:ENERGY_POTION:ACCELERANT,BOUNCING_FLASK,DEADLY_POISON:1050253722:3164854026:13|"
     "11:-:DEADLY_POISON,BACKFLIP,BOUNCING_FLASK:1053609165:1008981770:24|"
     "16:VULNERABLE_POTION:BACKFLIP,DEADLY_POISON,DAGGER_SPRAY:1053609165:1025758986:36|"
     "100:-:CORROSIVE_WAVE,ENVENOM,AFTERIMAGE:1056964608:3175926989:47|"
     "19:-:BOUNCING_FLASK,DAGGER_SPRAY,BUBBLE_BUBBLE:1058642330:3164854026:58|"
     "19:POWDERED_DEMISE:ACCELERANT,DEADLY_POISON+,DAGGER_SPRAY:1056964608:1008981770:71|"
     "-:-:-:1056964608:1008981770:71"),
    ("EXPEDITION\tnativeRewards\t0\tf0,f0,m2,z2",
     "16:BLOCK_POTION:BUBBLE_BUBBLE,BOUNCING_FLASK,DAGGER_SPRAY:1053609165:3164854026:12|"
     "19:BLOCK_POTION:DAGGER_SPRAY,ACCELERANT,BOUNCING_FLASK:1053609165:1008981770:24|"
     "12:BLOCK_POTION:BUBBLE_BUBBLE+,BACKFLIP,DAGGER_SPRAY:1050253722:1025758986:37|"
     "-:-:-:1050253722:1025758986:37"),
    ("EXPEDITION\tnativeRewards\t8\tm0,m1,z2",
     "17:POISON_POTION:BOUNCING_FLASK,DAGGER_SPRAY,BACKFLIP:1050253722:3164854026:13|"
     "13:FRUIT_JUICE:ACCELERANT+,BOUNCING_FLASK,BUBBLE_BUBBLE:1045220558:1008981770:26|"
     "-:-:-:1045220558:1008981770:26"),
    ("EXPEDITION\tnativeRewards\t43\tb1,z2\tthin",
     "100:ENERGY_POTION:ADRENALINE,DAGGER_SPRAY,DEADLY_POISON+:1050253722:3175926989:13|"
     "-:-:-:1050253722:3175926989:13"),
    ("EXPEDITION\tnativePotionEdges\t1036831949,1036831950,1051931443,1051931444,1053609165,1057384037,1057384038",
     "rare:1,1050253722:1,1050253722|uncommon:1,1050253722:1,1050253722|uncommon:1,1050253722:1,1050253722|"
     "common:1,1050253722:1,1050253722|common:0,1056964608:1,1050253722|common:0,1056964608:1,1050253722|"
     "common:0,1056964608:0,1056964608"),
    ("EXPEDITION\tnativeRewardUpgrade\t0\t276662197", "1,1"),
    ("EXPEDITION\tnativeRewardUpgrade\t0\t276662198", "0,0"),
    ("EXPEDITION\tnativeRewardUpgrade\t1\t1048576001", "1,0"),
    ("EXPEDITION\tnativeRewardUpgrade\t1\t1048576002", "0,0"),
    ("EXPEDITION\tnativeRewardUpgrade\t2\t1056964608", "1,0"),
    ("EXPEDITION\tnativeRewardUpgrade\t2\t1056964609", "0,0"),
    # Each Epoch alone and both endpoints fix the full candidate sequence, not just its count.
    ("EXPEDITION\tsilentPool\t0", "77:3457340790297032316|39:14968911864033726827"),
    ("EXPEDITION\tsilentPool\t1", "80:11175295392803335105|39:14968911864033726827"),
    ("EXPEDITION\tsilentPool\t2", "77:3457340790297032316|42:765137078314967240"),
    ("EXPEDITION\tsilentPool\t4", "80:2977040549913288682|39:14968911864033726827"),
    ("EXPEDITION\tsilentPool\t8", "80:15293281761230296206|39:14968911864033726827"),
    ("EXPEDITION\tsilentPool\t16", "77:3457340790297032316|42:6207064623678041657"),
    ("EXPEDITION\tsilentPool\t32", "77:3457340790297032316|42:8934086380798127541"),
    ("EXPEDITION\tsilentPool\t63", "86:1830087646393283329|48:3118521594495099238"),
    ("EXPEDITION\tsilentNativeRewards\t43\t0\tm0,m1,m2,z2",
     "20:FIRE_POTION:BACKSTAB,FINISHER,RICOCHET:1050253722:3164854026:13|"
     "11:-:PREDATOR+,DEFLECT,HAZE+:1053609165:1008981770:24|"
     "15:-:PREPARED+,PIERCING_WAIL,MIRAGE+:1056964608:1025758986:35|"
     "-:-:-:1056964608:1025758986:35"),
    ("EXPEDITION\tsilentNativeRewards\t43\t63\tm0,m1,m2,z2",
     "20:EXPLOSIVE_AMPOULE:ACROBATICS,FLECHETTES,SLICE:1050253722:3164854026:13|"
     "11:-:PREPARED+,DEFLECT,HAZE+:1053609165:1008981770:24|"
     "15:-:RICOCHET+,POISONED_STAB,MEMENTO_MORI+:1056964608:1025758986:35|"
     "-:-:-:1056964608:1025758986:35"),
    ("EXPEDITION\tsilentNativeRewards\t0\t18\tf0,b1,z2",
     "16:COLORLESS_POTION:PRECISE_CUT,INFINITE_BLADES,DEADLY_POISON:1053609165:3164854026:12|"
     "100:-:WELL_LAID_PLANS,AFTERIMAGE,FAN_OF_KNIVES:1056964608:3175926989:23|"
     "-:-:-:1056964608:3175926989:23"),
    ("EXPEDITION\tsilentNativeRewards\t18446744073709551615\t63\tm0,b1,m2,z2",
     "20:-:NOXIOUS_FUMES,PREPARED,EXPOSE:1056964608:3164854026:11|"
     "100:-:SHADOWMELD,FAN_OF_KNIVES,ADRENALINE:1058642330:3175926989:22|"
     "14:EXPLOSIVE_AMPOULE:POISONED_STAB,LEADING_STRIKE,BLADE_DANCE+:1056964608:3164854026:35|"
     "-:-:-:1056964608:3164854026:35"),
    # Constructor builds relics and potions before the cards; the sale recalculates its price.
    ("EXPEDITION\tnativeMerchant\ttwice\t43\t3175926989",
     "DAGGER_THROW:51:0,BACKSTAB:75:0,ACROBATICS:72:0,ADRENALINE:151:0,AFTERIMAGE:73:1,FLASH_OF_STEEL:89:0,MASTER_OF_STRATEGY:177:0|"
     "WHITE_BEAST_STATUE:271,HAPPY_FLOWER:193,WING_CHARM:207|ENERGY_POTION:49,POISON_POTION:49,VULNERABLE_POTION:50|"
     "42|BAG_OF_PREPARATION;ORICHALCUM;MANGO,OLD_COIN;LAVA_LAMP~"
     "SLICE:48:0,BACKSTAB:38:1,BACKFLIP:48:0,ACROBATICS:73:0,ENVENOM:144:0,FLASH_OF_STEEL:84:0,HAND_OF_GREED:171:0|"
     "BAG_OF_PREPARATION:195,ORICHALCUM:236,LAVA_LAMP:201|LIQUID_BRONZE:75,POISON_POTION:48,VULNERABLE_POTION:49|"
     "84|-;-;MANGO,OLD_COIN;-"),
    ("EXPEDITION\tnativeMerchant\ttwice\t43\t1053609165",
     "DAGGER_THROW:51:0,DAGGER_SPRAY:50:0,ADRENALINE:143:0,DEADLY_POISON:50:0,AFTERIMAGE:73:1,FLASH_OF_STEEL:89:0,MASTER_OF_STRATEGY:177:0|"
     "WHITE_BEAST_STATUE:271,HAPPY_FLOWER:193,WING_CHARM:207|ENERGY_POTION:49,POISON_POTION:49,VULNERABLE_POTION:50|"
     "42|BAG_OF_PREPARATION;ORICHALCUM;MANGO,OLD_COIN;LAVA_LAMP~"
     "FLECHETTES:72:0,DAGGER_SPRAY:25:1,ACROBATICS:72:0,ADRENALINE:145:0,ENVENOM:144:0,FLASH_OF_STEEL:84:0,HAND_OF_GREED:171:0|"
     "BAG_OF_PREPARATION:195,ORICHALCUM:236,LAVA_LAMP:201|LIQUID_BRONZE:75,POISON_POTION:48,VULNERABLE_POTION:49|"
     "84|-;-;MANGO,OLD_COIN;-"),
    ("EXPEDITION\tnativeMerchant\tempty\t43\t3175926989",
     "DAGGER_THROW:51:0,BACKSTAB:75:0,ACROBATICS:72:0,ADRENALINE:151:0,AFTERIMAGE:73:1,FLASH_OF_STEEL:89:0,MASTER_OF_STRATEGY:177:0|"
     "CIRCLET:1,CIRCLET:1,CIRCLET:1|ENERGY_POTION:49,POISON_POTION:49,VULNERABLE_POTION:50|42|-;-;-;-"),
] + obtain_relic_vectors() + modify_run_card_vectors() + enter_treasure_vectors()


def matches_expected(output: str, expected: Expected) -> bool:
    if isinstance(expected, str):
        return output == expected
    try:
        player, enemy, p_powers, e_powers, hand, found = output.split("|")
        player_keys = ("p_hp", "p_block", "energy", "stars", "hand_count", "draw_count",
                       "discard_count", "exhaust_count", "orbs", "allies")
        enemy_keys = ("e_hp", "e_block", "move", "in_progress")
        actual = dict(zip(player_keys, player.split(","), strict=True))
        actual.update(zip(enemy_keys, enemy.split(","), strict=True))
    except ValueError:
        return False
    actual.update(p_powers=p_powers, e_powers=e_powers, hand=hand, found=found)
    return all(actual[key] == str(value) for key, value in expected.items())


def main() -> int:
    if not TEST_BIN.exists():
        raise SystemExit(f"Lean test binary not found: {TEST_BIN} (run `lake build sts2test` first)")
    if not SIM_BIN.exists():
        raise SystemExit(f"Lean sim binary not found: {SIM_BIN} (run `lake build sts2sim` first)")

    work_root = ROOT / ".agent_works"
    work_root.mkdir(exist_ok=True)
    expected_by_vector = dict(FIXED_VECTORS)
    vectors = generate_vectors(expected=expected_by_vector)
    with tempfile.TemporaryDirectory(dir=work_root, prefix="lean-reg-") as tmpdir:
        work_dir = pathlib.Path(tmpdir)
        tsv_path = work_dir / "vectors.tsv"
        tsv_path.write_text("\n".join(vectors) + "\n", encoding="utf-8")
        lean_proc = subprocess.run([str(TEST_BIN), "--eval-vectors", tsv_path], capture_output=True, text=True, check=True)

        # MOD_SORT on "" emits an empty line; preserve the 1:1 correspondence.
        lean_raw = lean_proc.stdout.splitlines()
        if len(lean_raw) != len(vectors):
            print(f"LINE COUNT MISMATCH: vectors={len(vectors)}, lean={len(lean_raw)}")
            return 1

        family_counts: Counter[str] = Counter()
        by_family_outputs: dict[str, list[str]] = defaultdict(list)
        mismatches = 0
        for idx, (vec, l_out) in enumerate(zip(vectors, lean_raw)):
            fam = vec.split("\t", 1)[0]
            family_counts[fam] += 1
            by_family_outputs[fam].append(l_out)
            expected = expected_by_vector.get(vec)
            if expected is not None and not matches_expected(l_out, expected):
                mismatches += 1
                if mismatches <= 15:
                    print(f"[MISMATCH #{idx} {fam}] input={vec!r}\n  Lean: {l_out!r}\n  Expected: {expected!r}")

        digest_failures = 0
        for fam, (exp_count, exp_sha) in GOLDEN_FAMILY_DIGESTS.items():
            lines = by_family_outputs.get(fam, [])
            actual_sha = hashlib.sha256(("\n".join(lines) + "\n").encode("utf-8")).hexdigest()
            if len(lines) != exp_count or actual_sha != exp_sha:
                digest_failures += 1
                print(f"[DIGEST MISMATCH {fam}] count=({len(lines)} vs {exp_count}) sha=({actual_sha} vs {exp_sha})")

        print("Lean 4 regression summary (sts2test):")
        for fam, cnt in sorted(family_counts.items()):
            print(f"  {fam:14s}: {cnt} vectors")
        print(f"Total vectors: {len(vectors)}, expected mismatches: {mismatches}, golden digest failures: {digest_failures}")
        if mismatches != 0 or digest_failures != 0:
            return 1

        lean_trace = work_dir / "lean_export.json"
        subprocess.run([str(SIM_BIN), "--export-sample-trace", lean_trace], capture_output=True, text=True, check=True)
        lean_inspect = subprocess.run(
            [str(SIM_BIN), "--inspect", lean_trace, "--verify", "--viewer", "2", "--seek", "2"],
            capture_output=True, text=True, check=True,
        )
        if "ChecksumsVerified=true" not in lean_inspect.stdout:
            print(f"Lean sample trace roundtrip verification failed:\n{lean_inspect.stdout}\n{lean_inspect.stderr}")
            return 1

    print("Lean sample trace export & verify: PASS")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
