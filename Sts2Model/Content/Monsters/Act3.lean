/-
  Unified Act3 monster definitions (3 monsters).
-/
import Sts2Model.Content.Types

namespace Sts2Model.Content

open Sts2Model.Core Sts2Model.Model Sts2Model.Combat

def act3MonsterDefs : List MonsterDef := [
  { id := "AEONGLASS"
  , initialStateId := "EBB_MOVE"
  , nodes := [
      { id := "EBB_MOVE", followUpId := "EYE_LASERS_MOVE" },
      { id := "EYE_LASERS_MOVE", followUpId := "INCREASING_INTENSITY_MOVE" },
      { id := "INCREASING_INTENSITY_MOVE", followUpId := "EBB_MOVE" } ]
  , moves := [
      { moveId := "EBB_MOVE", effect := (do
        EffectM.attackAsc .allAllies { threshold := 9, baseVal := 22, ascVal := 26 } 1 DamageProps.monsterMove true
        EffectM.gainBlock .self (Dec.ofNat 33) BlockProps.monsterMove) },
      { moveId := "EYE_LASERS_MOVE", effect := (EffectM.attackAsc .allAllies { threshold := 9, baseVal := 11, ascVal := 12 } 2 DamageProps.monsterMove true) },
      { moveId := "INCREASING_INTENSITY_MOVE", requiresShuffleRng := true, effect := (do
        EffectM.escalateCardDamage (ModelId.mkCard "WITHER") (Dec.ofNat 3)
        EffectM.addGeneratedCardsToPlayers "WITHER" [(.discard, .random, { threshold := 9, baseVal := 1, ascVal := 2 })]
        let base ← EffectM.evalAscensionVal { threshold := 9, baseVal := 3, ascVal := 4 }
        let esc ← EffectM.getActorEscalation
        EffectM.applyPower .self (mkStrengthPower 0) (base.add (Dec.ofNat (esc - 1)))) } ]
  , afterAddedToRoom := (do
        EffectM.applyLinkedPowerToOpponents { (mkGenPower "WITHERING_PRESENCE_POWER" .buff .counter .instanced false) with internalData := InternalData.empty.setOptNat InternalKey.playsUntilTrigger (some 6) } (Dec.ofNat 6) true
        EffectM.applyPower .self (mkGenPower "ARTIFACT_POWER" .buff .counter .none false) (Dec.ofNat 3)) },
  { id := "DEVOTED_SCULPTOR"
  , initialStateId := "FORBIDDEN_INCANTATION_MOVE"
  , nodes := [
      { id := "FORBIDDEN_INCANTATION_MOVE", followUpId := "SAVAGE_MOVE" },
      { id := "SAVAGE_MOVE", followUpId := "SAVAGE_MOVE" } ]
  , moves := [
      { moveId := "FORBIDDEN_INCANTATION_MOVE", effect := (EffectM.applyPowerAsc .self (mkGenPower "RITUAL_POWER" .buff .counter .none false) (AscensionVal.const 9)) },
      { moveId := "SAVAGE_MOVE", effect := (EffectM.attackAsc .allAllies { threshold := 9, ascVal := 15, baseVal := 12 } 1 DamageProps.monsterMove true) } ] },
  { id := "TURRET_OPERATOR"
  , initialStateId := "UNLOAD_MOVE"
  , nodes := [
      { id := "UNLOAD_MOVE", followUpId := "UNLOAD_MOVE_2" },
      { id := "UNLOAD_MOVE_2", followUpId := "RELOAD_MOVE" },
      { id := "RELOAD_MOVE", followUpId := "UNLOAD_MOVE" } ]
  , moves := [
      { moveId := "UNLOAD_MOVE", effect := (EffectM.attackAsc .allAllies { threshold := 9, ascVal := 4, baseVal := 3 } 5 DamageProps.monsterMove true) },
      { moveId := "UNLOAD_MOVE_2", effect := (EffectM.attackAsc .allAllies { threshold := 9, ascVal := 4, baseVal := 3 } 5 DamageProps.monsterMove true) },
      { moveId := "RELOAD_MOVE", effect := (EffectM.applyPowerAsc .self (mkGenPower "STRENGTH_POWER" .buff .counter .none true) (AscensionVal.const 1)) } ] }
]

end Sts2Model.Content
