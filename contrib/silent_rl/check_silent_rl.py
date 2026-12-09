"""Play the scoped Silent course from reset through battles and actual defeat."""
from __future__ import annotations

import json
from pathlib import Path
from subprocess import PIPE, Popen
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parent.parent
BIN = ROOT / ".lake/build/bin/sts2sim"


def course() -> dict:
    def node(col, row, kind, children, **content):
        return dict(at=[col, row], type=kind, to=list(children), **content)

    def fight(row, encounter, gold, cards):
        return node(3, row, "monster", [[2, 2], [4, 2]] if row == 1 else [[3, row + 1]],
                    encounter=encounter, rewards=[dict(type="gold", amount=gold), dict(type="cards", cards=cards)])

    def shop(col, row, cards):
        return node(col, row, "shop", [[3, row + 1]], stock=[dict(card=card, price=price) for card, price in cards])

    nodes = [node(3, 0, "neow", [[3, 1]], relics=["GOLDEN_PEARL", "NUTRITIOUS_OYSTER", "SILVER_CRUCIBLE"]),
             fight(1, "SEAPUNK_WEAK", 18, ["DEADLY_POISON", "DAGGER_THROW", "BACKFLIP"]),
             shop(2, 2, [("DEADLY_POISON", 25), ("SLICE", 52)]),
             shop(4, 2, [("DAGGER_THROW", 50), ("BACKFLIP", 24)]),
             fight(3, "SEAPUNK_NORMAL", 17, ["DEADLY_POISON", "DAGGER_THROW", "BACKFLIP"]),
             shop(3, 4, [("SLICE", 49)]), node(3, 5, "rest", [[3, 6]]),
             fight(6, "CULTISTS_NORMAL", 16, ["DEADLY_POISON", "DAGGER_THROW", "BACKFLIP"]),
             node(3, 7, "boss", [])]
    # Explicit resolved course, not a claim that this short map was rolled by StandardActMap.
    return dict(acts=[dict(start=[3, 0], boss=[3, 7], nodes=nodes)])


def choose(state: dict, kind: str, **fields) -> int:
    return next(i for i, action in enumerate(state["actions"])
                if state["legalMask"][i] and action["type"] == kind
                and all(action.get(k) == v for k, v in fields.items()))


class Session:
    def __init__(self, process):
        self.p = process
        self.frames = []
        self.s = None

    def send(self, **args):
        self.p.stdin.write(json.dumps(args) + "\n")
        self.p.stdin.flush()
        line = self.p.stdout.readline()
        assert line, self.p.stderr.read()
        return json.loads(line)

    def reset(self):
        self.s = self.send(op="reset", seed="43")
        assert self.s["ok"], self.s
        self.frames.append(self.s)
        return self.s

    def step(self, kind, **fields):
        i = choose(self.s, kind, **fields)
        self.s = self.send(op="step", revision=self.s["revision"], action=i)
        assert self.s["ok"], self.s
        assert len(self.s["actions"]) == len(self.s["legalMask"]) == len(self.s["blocked"])
        self.frames.append(self.s)
        return self.s

    def fight(self, win):
        seen = set()
        permanence = set()
        turns = 0
        for _ in range(240):
            if self.s["phase"] != "combat":
                assert self.s["phase"] == ("rewards" if win else "terminal"), self.s
                return seen, permanence, turns
            combat = self.s["combat"]
            all_visible = [card for pile in ("hand", "discard", "exhaust", "play") for card in combat[pile]]
            seen.update(c["id"] for c in all_visible)
            permanence.update(c["permanentId"] for c in all_visible)
            legal = [a for a, ok in zip(self.s["actions"], self.s["legalMask"], strict=True) if ok]
            choices = [a for a in legal if a["type"] == "choose"]
            if choices:
                hand = {c["id"]: c["entry"] for c in combat["hand"]}
                pick = min(choices, key=lambda a: hand[a["cards"][0]] not in ("DEFEND_SILENT", "SURVIVOR"))
                self.step("choose", choiceId=pick["choiceId"], cards=pick["cards"])
                continue
            plays = [a for a in legal if a["type"] == "play"]
            if not win or not plays or combat["energy"] == 0 and not any(
                    c["energyCost"] == 0 for c in combat["hand"]):
                turns += 1
                self.step("endTurn")
                continue
            target = next(c for c in combat["enemies"] if c["hp"] > 0)["id"]
            hand = {c["id"]: c for c in combat["hand"]}
            rank = {"NEUTRALIZE": 0, "DEADLY_POISON": 1, "DAGGER_THROW": 2,
                    "SLICE": 3, "STRIKE_SILENT": 4, "BACKFLIP": 5, "SURVIVOR": 6, "DEFEND_SILENT": 7}
            best = min(plays, key=lambda a: (rank[hand[a["card"]]["entry"]], a["target"] not in (None, target)))
            self.step("play", card=best["card"], target=best["target"])
        raise AssertionError("battle did not settle")


def replay(path: Path, col: int, camp_choice: str = "heal"):
    with Popen([BIN, "--silent-rl", path], stdin=PIPE, stdout=PIPE, stderr=PIPE, text=True) as proc:
        game = Session(proc)
        assert game.send(op="step", action=0, revision=0)["ok"] is False
        assert game.send(op="load")["ok"] is False
        start = game.reset()
        assert start["floor"] == 1 and start["gold"] == 99 and start["hp"] == start["maxHp"] == 70
        assert start["relics"] == ["RING_OF_THE_SNAKE"] and len(start["deck"]) == 12
        assert start["legalMask"] == [True, False, False]
        assert "DAGGER_THROW" not in json.dumps(start) and "SEAPUNK_WEAK" not in json.dumps(start)
        assert game.send(op="step", action=1, revision=0)["error"] == "unmodeled Neow relic"
        assert game.step("takeNeow", slot=0)["gold"] == 249
        assert game.send(op="step", action=0, revision=0)["error"] == "stale action revision"
        game.step("proceed")
        opened = game.step("travel", to=[3, 1])
        assert opened["combat"]["energy"] == 3 and len(opened["combat"]["hand"]) == 7
        assert opened["combat"]["enemies"][0]["hp"] == 46
        assert "draw" not in opened["combat"] and "rng" not in json.dumps(opened).lower()
        assert opened["rewards"] == [] and opened["shop"] is None
        assert "DAGGER_THROW" not in json.dumps(opened)
        prev_ids, permutations, _ = game.fight(win=True)
        assert permutations <= set(range(1, 13)) and None not in permutations
        first_health = game.s["hp"]
        game.step("claimGold", reward=0)
        if col == 2:
            game.step("claimCard", reward=1, slot=0)
        else:
            # Native proceed leaves the card offer unclaimed.
            assert any(r["pending"] for r in game.s["rewards"])
        game.step("proceed")
        shop = game.step("travel", to=[col, 2])
        assert shop["hp"] == first_health and shop["gold"] == 267
        assert shop["shop"]["removalPrice"] == 75
        before_ids = {c["id"] for c in game.s["deck"]}
        game.step("buy", slot=0)
        fresh_id, = {c["id"] for c in game.s["deck"]} - before_ids
        assert game.s["shop"]["cards"][0] is None and fresh_id not in prev_ids
        sold = game.s["actions"].index({"type": "buy", "slot": 0})
        assert not game.s["legalMask"][sold]
        assert game.send(op="step", action=sold, revision=game.s["revision"])["error"] == \
            "out of stock or insufficient gold"
        game.step("remove", card=10)
        assert 10 not in {c["id"] for c in game.s["deck"]}
        assert not any(ok and a["type"] == "remove" for a, ok in zip(game.s["actions"], game.s["legalMask"], strict=True))
        assert game.s["gold"] == (167 if col == 2 else 142)
        game.step("proceed")
        second = game.step("travel", to=[3, 3])
        assert second["hp"] == first_health and [e["hp"] for e in second["combat"]["enemies"]] == [38, 44]
        assert {c["id"] for c in second["combat"]["hand"]}.isdisjoint(prev_ids)
        assert all(c["permanentId"] in {d["id"] for d in second["deck"]} for c in second["combat"]["hand"])
        if col == 2:
            _, in_combat, _ = game.fight(win=True)
            assert fresh_id in in_combat and 10 not in in_combat
            assert game.s["gold"] == 167
            game.step("claimGold", reward=0)
            game.step("claimCard", reward=1, slot=0)
            game.step("proceed")
            assert game.step("travel", to=[3, 4])["shop"]["removalPrice"] == 100
            game.step("proceed")
            camp = game.step("travel", to=[3, 5])
            hp = camp["hp"]
            if camp_choice == "heal":
                game.step("heal")
                assert game.s["hp"] == min(70, hp + 21)
            else:
                game.step("smith", card=1)
                assert next(c for c in game.s["deck"] if c["id"] == 1)["upgrade"] == 1
            assert not any(ok and a["type"] in ("heal", "smith")
                           for a, ok in zip(game.s["actions"], game.s["legalMask"], strict=True))
            game.step("proceed")
            game.step("travel", to=[3, 6])
        game.fight(win=False)
        assert game.s["outcome"] == "defeat" and game.s["hp"] == 0
        assert game.s["combat"] is None and not game.s["actions"]
        assert game.send(op="step", action=0, revision=game.s["revision"])["ok"] is False
        reopened = game.send(op="reset", seed="43")
        assert reopened["revision"] == game.s["revision"] + 1
        assert {k: v for k, v in reopened.items() if k != "revision"} == {
            k: v for k, v in start.items() if k != "revision"}
        proc.stdin.close()
        assert proc.wait(timeout=5) == 0, proc.stderr.read()
        return game.frames


def main():
    root = ROOT / ".agent_works"
    root.mkdir(exist_ok=True)
    with TemporaryDirectory(dir=root) as d:
        path = Path(d) / "course.json"
        path.write_text(json.dumps(course()), encoding="utf-8")
        left = replay(path, 2)
        assert left == replay(path, 2), "seed/action replay diverged"
        right = replay(path, 4)
        smith = replay(path, 2, "smith")
        assert smith[-1]["floor"] == left[-1]["floor"]
        assert right[-1]["floor"] < left[-1]["floor"]
        print(f"Silent JSONL: deterministic {len(left)} frames; two legal routes ended in defeat at floors "
              f"{left[-1]['floor']} and {right[-1]['floor']}")


if __name__ == "__main__":
    main()
