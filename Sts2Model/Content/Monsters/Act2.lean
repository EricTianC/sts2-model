/-
  Unified Act2 monster definitions (4 monsters).
-/
import Sts2Model.Content.Types

namespace Sts2Model.Content

open Sts2Model.Core Sts2Model.Model Sts2Model.Combat

def act2MonsterDefs : List MonsterDef := [
  { id := "BOWLBUG_EGG"
  , initialStateId := "BITE_MOVE"
  , nodes := [
      { id := "BITE_MOVE", followUpId := "BITE_MOVE" } ]
  , moves := [
      { moveId := "BITE_MOVE", effect := (do
        EffectM.attackAsc .allAllies { threshold := 9, ascVal := 8, baseVal := 7 } 1 DamageProps.monsterMove true
        EffectM.gainBlockAsc .self { threshold := 9, ascVal := 8, baseVal := 7 } BlockProps.monsterMove) } ] },
  { id := "BOWLBUG_NECTAR"
  , initialStateId := "THRASH_MOVE"
  , nodes := [
      { id := "THRASH_MOVE", followUpId := "BUFF_MOVE" },
      { id := "BUFF_MOVE", followUpId := "THRASH2_MOVE" },
      { id := "THRASH2_MOVE", followUpId := "THRASH2_MOVE" } ]
  , moves := [
      { moveId := "THRASH_MOVE", effect := (EffectM.attackAsc .allAllies (AscensionVal.const 3) 1 DamageProps.monsterMove true) },
      { moveId := "BUFF_MOVE", effect := (EffectM.applyPowerAsc .self (mkGenPower "STRENGTH_POWER" .buff .counter .none true) { threshold := 9, ascVal := 16, baseVal := 15 }) },
      { moveId := "THRASH2_MOVE", effect := (EffectM.attackAsc .allAllies (AscensionVal.const 3) 1 DamageProps.monsterMove true) } ] },
  { id := "THE_INSATIABLE"
  , initialStateId := "LIQUIFY_GROUND_MOVE"
  , nodes := [
      { id := "LIQUIFY_GROUND_MOVE", followUpId := "THRASH_MOVE" },
      { id := "THRASH_MOVE", followUpId := "LUNGING_BITE_MOVE" },
      { id := "LUNGING_BITE_MOVE", followUpId := "SALIVATE_MOVE" },
      { id := "SALIVATE_MOVE", followUpId := "THRASH_MOVE_2" },
      { id := "THRASH_MOVE_2", followUpId := "THRASH_MOVE" } ]
  , moves := [
      { moveId := "LIQUIFY_GROUND_MOVE", requiresShuffleRng := true, effect := (do
        EffectM.applyLinkedPowerToOpponents (mkGenPower "SANDPIT_POWER" .buff .counter .instanced false) (Dec.ofNat 4) false
        EffectM.addGeneratedCardsToPlayers "FRANTIC_ESCAPE" [(.draw, .random, .const 3), (.discard, .random, .const 3)] false) },
      { moveId := "THRASH_MOVE", effect := (EffectM.attackAsc .allAllies { threshold := 9, baseVal := 8, ascVal := 9 } 2 DamageProps.monsterMove true) },
      { moveId := "LUNGING_BITE_MOVE", effect := (EffectM.attackAsc .allAllies { threshold := 9, baseVal := 28, ascVal := 31 } 1 DamageProps.monsterMove true) },
      { moveId := "SALIVATE_MOVE", effect := EffectM.applyPowerAsc .self (mkStrengthPower 2) { threshold := 9, baseVal := 2, ascVal := 3 } },
      { moveId := "THRASH_MOVE_2", effect := (EffectM.attackAsc .allAllies { threshold := 9, baseVal := 8, ascVal := 9 } 2 DamageProps.monsterMove true) } ] },
  { id := "TUNNELER"
  , initialStateId := "BITE_MOVE"
  , nodes := [
      { id := "BITE_MOVE", followUpId := "BURROW_MOVE" },
      { id := "BURROW_MOVE", followUpId := "FROM_BELOW_MOVE" },
      { id := "FROM_BELOW_MOVE", followUpId := "FROM_BELOW_MOVE" },
      { id := "DIZZY_MOVE", followUpId := "BITE_MOVE" } ]
  , moves := [
      { moveId := "BITE_MOVE", effect := (EffectM.attackAsc .allAllies { threshold := 9, baseVal := 13, ascVal := 15 } 1 DamageProps.monsterMove true) },
      { moveId := "BURROW_MOVE", effect := (do
        EffectM.applyPower .self (mkGenPower "BURROWED_POWER" .buff .single .none false) Dec.one
        EffectM.gainBlockAsc .self { threshold := 8, baseVal := 32, ascVal := 37 } BlockProps.monsterMove) },
      { moveId := "FROM_BELOW_MOVE", effect := (EffectM.attackAsc .allAllies { threshold := 9, baseVal := 24, ascVal := 28 } 1 DamageProps.monsterMove true) },
      { moveId := "DIZZY_MOVE", effect := pure () } ] }
]

end Sts2Model.Content
