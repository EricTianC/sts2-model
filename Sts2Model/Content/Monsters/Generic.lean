/-
  Unified Generic monster definitions (7 monsters).
-/
import Sts2Model.Content.Types

namespace Sts2Model.Content

open Sts2Model.Core Sts2Model.Model Sts2Model.Combat

def coopGuardianDef : MonsterDef :=
  { id := "COOP_GUARDIAN"
  , initialStateId := "SLAM"
  , nodes := [
      { id := "SLAM", followUpId := "FORTIFY" },
      { id := "FORTIFY", followUpId := "SLAM" } ]
  , moves := [
      { moveId := "SLAM", effect := EffectM.dealDamage .allAllies (Dec.ofNat 7) 1 DamageProps.monsterMove false },
      { moveId := "FORTIFY", effect := (do
        EffectM.gainBlock .self (Dec.ofNat 8) BlockProps.monsterMove
        EffectM.applyPower .self (mkStrengthPower 1) (Dec.ofNat 1)) } ] }

def cultistDef : MonsterDef :=
  { id := "CULTIST"
  , initialStateId := "INCANT"
  , nodes := [
      { id := "INCANT", followUpId := "DARK_STRIKE", mustPerformOnce := true },
      { id := "DARK_STRIKE", followUpId := "DARK_STRIKE" } ]
  , moves := [
      { moveId := "INCANT", effect := EffectM.applyPower .self (mkStrengthPower 1) (Dec.ofNat 3) },
      { moveId := "DARK_STRIKE", effect := EffectM.dealDamage .firstLivingPlayer (Dec.ofNat 6) 1 DamageProps.monsterMove false } ] }

def coopGuardianBlueprint : MonsterBlueprint := coopGuardianDef.toBlueprint
def cultistBlueprint : MonsterBlueprint := cultistDef.toBlueprint

def genericMonsterDefs : List MonsterDef := [
  { id := "BIG_DUMMY"
  , initialStateId := "NOTHING"
  , nodes := [
      { id := "NOTHING", followUpId := "NOTHING" } ]
  , moves := [
      { moveId := "NOTHING", effect := (pure ()) } ] },
  coopGuardianDef,
  cultistDef,
  { id := "MULTI_ATTACK_MOVE_MONSTER"
  , initialStateId := "POKE"
  , nodes := [
      { id := "POKE", followUpId := "POKE" } ]
  , moves := [
      { moveId := "POKE", effect := (EffectM.attackAsc .allAllies (AscensionVal.const 1) 5 DamageProps.monsterMove true) } ] },
  { id := "ONE_HP_MONSTER"
  , initialStateId := "NOTHING"
  , nodes := [
      { id := "NOTHING", followUpId := "NOTHING" } ]
  , moves := [
      { moveId := "NOTHING", effect := (pure ()) } ] },
  { id := "SINGLE_ATTACK_MOVE_MONSTER"
  , initialStateId := "POKE"
  , nodes := [
      { id := "POKE", followUpId := "POKE" } ]
  , moves := [
      { moveId := "POKE", effect := (EffectM.attackAsc .allAllies (AscensionVal.const 1) 1 DamageProps.monsterMove true) } ] },
  { id := "TEN_HP_MONSTER"
  , initialStateId := "NOTHING"
  , nodes := [
      { id := "NOTHING", followUpId := "NOTHING" } ]
  , moves := [
      { moveId := "NOTHING", effect := (pure ()) } ] }
]

end Sts2Model.Content
