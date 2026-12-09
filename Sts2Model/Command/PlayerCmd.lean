import Sts2Model.Hook.Pipeline
import Sts2Model.Command.CreatureCmd

namespace Sts2Model.Command

open Sts2Model.Core Sts2Model.Model Sts2Model.Hook

/-- `PlayerCmd.LoseEnergy` does not go through `ModifyEnergyGain`. -/
def losePlayerEnergy (cs : CombatState) (reg : BehaviorRegistry) (pid : PlayerId) (amount : Nat)
    (modSubscribers : List (ModId × ModelId) := []) : CombatState :=
  if amount == 0 || cs.isEnding || isCombatEnding cs reg modSubscribers then cs
  else cs.updatePlayer pid fun p => { p with combatState := p.combatState.map (·.loseEnergy amount) }

/-- `PlayerCmd.GainStars`: update the resource, then run the gain observers. -/
def gainPlayerStars (cs : CombatState) (reg : BehaviorRegistry) (pid : PlayerId) (amount : Nat)
    (modSubscribers : List (ModId × ModelId) := []) : CombatState × Bool :=
  if !cs.isInProgress || cs.isEnding || isCombatEnding cs reg modSubscribers then (cs, false)
  else match cs.findPlayer pid with
    | none => (cs, false)
    | some player =>
        if player.combatState.isNone then (cs, false)
        else if !(snapshotCombatListeners cs modSubscribers).all (fun ref =>
          (reg ref.modelId).shouldGainStars (resolveListenerCtx cs ref) player amount) then (cs, false)
        else
          let changed := cs.updatePlayer pid fun p => { p with combatState := p.combatState.map (·.gainStars amount) }
          let changed := if amount == 0 then changed
            else changed.recordHistory (.starsModified changed.turnStamp pid (Int.ofNat amount))
          let next := runSnapshotHooks (snapshotCombatListeners changed modSubscribers) changed fun acc ref =>
            match acc.findPlayer pid with
            | none => acc
            | some gainer =>
                match (reg ref.modelId).afterStarsGainedDamage (resolveListenerCtx acc ref) gainer amount with
                | none => acc
                | some (dealer, damageAmount) =>
                    (damage acc reg (acc.hittableEnemies.map (·.id)) damageAmount
                      DamageProps.nonCardUnpowered (some dealer) none .all modSubscribers).1
          (next, true)

/-- `PlayerCmd.GainGold`: awards combat gold directly onto the player's run counter. -/
def gainPlayerGold (cs : CombatState) (pid : PlayerId) (amount : Nat) : CombatState :=
  if amount == 0 then cs
  else cs.updatePlayer pid fun p => { p with gold := p.gold + amount }

/-- `PlayerCmd.LoseGold`: deducts gold cleanly (saturating at 0). -/
def losePlayerGold (cs : CombatState) (pid : PlayerId) (amount : Nat) : CombatState :=
  if amount == 0 then cs
  else cs.updatePlayer pid fun p => { p with gold := p.gold - amount }

end Sts2Model.Command
