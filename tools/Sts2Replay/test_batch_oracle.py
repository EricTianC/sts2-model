"""Unit tests for batch_oracle.py and omp_shards.py (offline, stdlib-only)."""

from __future__ import annotations

import json
import tempfile
import unittest
from pathlib import Path

from tools.Sts2Replay import batch_oracle, omp_shards


class BatchOracleAndOmpShardsTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.catalog = batch_oracle.load_catalog()

    def test_catalog_counts(self) -> None:
        self.assertEqual(len(self.catalog["cards"]), 718)
        self.assertEqual(len(self.catalog["relics"]), 316)
        self.assertEqual(len(self.catalog["powers"]), 303)
        self.assertEqual(len(self.catalog["potions"]), 68)
        self.assertEqual(len(self.catalog["monsters"]), 122)
        self.assertEqual(len(self.catalog["encounters"]), 80)

    def test_validate_scenario_spec_valid_and_invalid(self) -> None:
        valid = {
            "schema": batch_oracle.SPEC_SCHEMA,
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
        ok, errs, norm = batch_oracle.validate_scenario_spec(valid, self.catalog)
        self.assertTrue(ok, errs)
        self.assertIsNotNone(norm)
        assert norm is not None
        self.assertEqual(norm["deck"][2], {"entry": "STRIKE_SILENT", "upgraded": False})

        # Unknown card + draw_order exceeding deck + hp > max_hp
        bad = {
            "schema": batch_oracle.SPEC_SCHEMA,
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
        ok2, errs2, norm2 = batch_oracle.validate_scenario_spec(bad, self.catalog)
        self.assertFalse(ok2)
        self.assertIsNone(norm2)
        joined = "\n".join(errs2)
        self.assertIn("FAKE_ENCOUNTER", joined)
        self.assertIn("exceeds count in deck", joined)
        self.assertIn("NOT_A_RELIC", joined)
        self.assertIn("NOT_A_POTION", joined)
        self.assertIn("hp (60) cannot exceed max_hp (50)", joined)

    def test_structured_fuzzer_determinism_and_validity(self) -> None:
        s1 = batch_oracle.generate_fuzz_specs(self.catalog, count=18, fuzz_seed=42)
        s2 = batch_oracle.generate_fuzz_specs(self.catalog, count=18, fuzz_seed=42)
        self.assertEqual(s1, s2)
        self.assertEqual(len(s1), 18)
        chars = {s["character"] for s in s1}
        self.assertEqual(chars, set(batch_oracle.ALL_CHARACTERS))
        for spec in s1:
            ok, errs, _ = batch_oracle.validate_scenario_spec(spec, self.catalog)
            self.assertTrue(ok, f"{spec['id']}: {errs}")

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
                    "schema": batch_oracle.SPEC_SCHEMA,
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
                    "schema": batch_oracle.SPEC_SCHEMA,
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
