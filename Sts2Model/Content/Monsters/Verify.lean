/-
  Kernel-verified Monster catalog & blueprint well-formedness proofs (38 monsters).
-/
import Sts2Model.Core.SortedList
import Sts2Model.Content.Monsters.Act1
import Sts2Model.Content.Monsters.Act2
import Sts2Model.Content.Monsters.Act3
import Sts2Model.Content.Monsters.Generic

namespace Sts2Model.Content

open Sts2Model.Core

def monsterGroups : List (List MonsterDef) :=
  [act1MonsterDefs, act2MonsterDefs, act3MonsterDefs, genericMonsterDefs]

def allMonsterDefs : List MonsterDef :=
  monsterGroups.flatten

private theorem act1Monsters_sorted : isStrictlySorted (act1MonsterDefs.map (·.id)) = true := by decide
private theorem act2Monsters_sorted : isStrictlySorted (act2MonsterDefs.map (·.id)) = true := by decide
private theorem act3Monsters_sorted : isStrictlySorted (act3MonsterDefs.map (·.id)) = true := by decide
private theorem genericMonsters_sorted : isStrictlySorted (genericMonsterDefs.map (·.id)) = true := by decide

theorem allMonsterDefs_length : allMonsterDefs.length = 38 := by decide

theorem allMonsterDefs_nodup : (allMonsterDefs.map (·.id)).Nodup := by
  have h := nodup_flatten_of_sortedDisjoint (monsterGroups.map (fun g => g.map (·.id)))
    (by intro p hp; simp only [monsterGroups, List.map_cons, List.map_nil, List.mem_cons, List.not_mem_nil, or_false] at hp; rcases hp with rfl | rfl | rfl | rfl; exact act1Monsters_sorted; exact act2Monsters_sorted; exact act3Monsters_sorted; exact genericMonsters_sorted)
    (by decide)
  simpa [allMonsterDefs, List.map_flatten] using h

theorem allMonsterDefs_wellFormed : allMonsterDefs.all monsterDefWellFormed = true := by decide

end Sts2Model.Content
