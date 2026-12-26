/-
  Regent mechanics: Stars resource, `ForgeCmd.Forge` & `SovereignBlade` damage scaling,
  and excess energy payment with Stars (1 missing energy = 2 stars).
  Reference:
  - `reference/sts2/MegaCrit.Sts2.Core.Commands/ForgeCmd.cs`
  - `reference/sts2/MegaCrit.Sts2.Core.Models.Cards/SovereignBlade.cs`
  - `reference/sts2/MegaCrit.Sts2.Core.Entities.Players/PlayerCombatState.cs`
-/
import Sts2Model.Command.CardCmd

namespace Sts2Model.Mechanics

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Hook
open Sts2Model.Command

def sovereignBladeModelId : ModelId := ModelId.mkCard "SOVEREIGN_BLADE"

/-- Canonical unupgraded `SovereignBlade` instance (`cost = 2`, `Attack`, `Token`, `baseDamage = 10`).
    Ref: `SovereignBlade.cs` line 23 & 118. -/
def mkSovereignBlade (instanceId : CardInstanceId) (ownerId : PlayerId)
    (damage : Dec := Dec.ofInt 10) : CardInstance :=
  { instanceId := instanceId
  , modelId := sovereignBladeModelId
  , ownerId := ownerId
  , cardType := .attack
  , rarity := .token
  , targetType := .anyEnemy
  , keywords := [.retain]
  , energyCost := CardEnergyCost.mkCanonical 2
  , baseStarCost := -1
  , baseDamage := damage }

private def isSovereignBlade (card : CardInstance) : Bool :=
  !card.isDupe && card.modelId == sovereignBladeModelId

/-- Return all non-dupe `SovereignBlade` cards in a player's combat piles (`includeExhausted` flag
    matches `ForgeCmd.GetSovereignBlades`, `ForgeCmd.cs` line 67). -/
def getSovereignBlades (pcs : PlayerCombatState) (includeExhausted : Bool) : List CardInstance :=
  let cards :=
    if includeExhausted then
      pcs.piles.hand ++ pcs.piles.draw ++ pcs.piles.discard ++ pcs.piles.play ++ pcs.piles.exhaust
    else
      pcs.piles.hand ++ pcs.piles.draw ++ pcs.piles.discard ++ pcs.piles.play
  cards.filter isSovereignBlade

private def forgeOne (behaviorReg : CombatState → BehaviorRegistry) (cs : CombatState)
    (pid : PlayerId) (amount : Dec) (modSubscribers : List (ModId × ModelId)) :
    CombatState × Option CardInstanceId := Id.run do
  let some pcs := (cs.findPlayer pid).bind (·.combatState) | return (cs, none)
  let piles := pcs.piles
  let (withBlade, newId) :=
    if piles.hand.any isSovereignBlade || piles.draw.any isSovereignBlade ||
        piles.discard.any isSovereignBlade || piles.play.any isSovereignBlade then (cs, none)
    else
      let (id, allocated) := cs.allocInstanceId
      (finishGeneratedCard behaviorReg allocated (mkSovereignBlade id pid) (some pid) .hand .bottom modSubscribers, some id)
  let next := withBlade.updatePlayer pid fun p =>
    { p with combatState := p.combatState.map fun st =>
      { st with piles := st.piles.mapCards fun c =>
          if isSovereignBlade c then { c with baseDamage := Dec.add c.baseDamage amount } else c } }
  return (next, newId)

def forgeStopped (cs : CombatState) (reg : BehaviorRegistry) (mods : List (ModId × ModelId)) : Bool :=
  !cs.isInProgress || cs.isEnding || isCombatEnding cs reg mods

/-- `ForgeCmd.Forge` strengthens the forger's blades before `AfterForge`.
    Hammer Time is the only combat-state listener of this hook; calls sourced by that
    power forge normally but do not mirror again. New instances are reported in allocation order. -/
def forgeSovereignBlade (behaviorReg : CombatState → BehaviorRegistry) (cs : CombatState)
    (pid : PlayerId) (amount : Dec) (modSubscribers : List (ModId × ModelId) := []) :
    CombatState × List (PlayerId × CardInstanceId) := Id.run do
  if forgeStopped cs (behaviorReg cs) modSubscribers then return (cs, [])
  let (next, fresh) := forgeOne behaviorReg cs pid amount modSubscribers
  let created := fresh.toList.map (pid, ·)
  let forger := (next.findPlayer pid).bind (fun p => next.findCreature p.creatureId)
  if !forger.any (·.hasPower (ModelId.mkPower "HAMMER_TIME_POWER")) then return (next, created)
  let (final, mirrored) := next.players.foldl (fun (acc, ids) ally =>
    if ally.playerId == pid || !(acc.findCreature ally.creatureId).any Creature.isAlive ||
        forgeStopped acc (behaviorReg acc) modSubscribers then (acc, ids)
    else
      let (forged, spawned) := forgeOne behaviorReg acc ally.playerId amount modSubscribers
      (forged, spawned.elim ids (fun id => (ally.playerId, id) :: ids))) (next, [])
  return (final, created ++ mirrored.reverse)

/-- Side-start Forge listeners execute in the same snapshot as other `AfterSideTurnStart` hooks. -/
def forgeAfterSideTurnStart (cs : CombatState) (reg : BehaviorRegistry) (ref : ListenerRef)
    (participants : List CreatureId) (modSubscribers : List (ModId × ModelId)) : CombatState := Id.run do
  let requested := match ref with
    | .power owner iid mid =>
        if mid == ModelId.mkPower "FURNACE_POWER" && participants.contains owner then do
          let creature ← cs.findCreature owner
          let pid ← creature.playerId
          let power ← creature.powers.find? (·.instanceId == iid)
          some (pid, Dec.ofInt power.amount)
        else none
    | .relic pid mid =>
        if mid == ModelId.mkRelic "FENCING_MANUAL" then do
          let p ← cs.findPlayer pid
          let pcs ← p.combatState
          if participants.contains p.creatureId && pcs.turnNumber ≤ 1 then some (pid, Dec.ofNat 10) else none
        else none
    | _ => none
  let some (pid, amount) := requested | return cs
  return (forgeSovereignBlade (fun _ => reg) cs pid amount modSubscribers).1

def loseStars (cs : CombatState) (pid : PlayerId) (amount : Nat) : CombatState × Nat :=
  match cs.findPlayer pid |>.bind (·.combatState) with
  | none => (cs, 0)
  | some pcs =>
      let spent := min pcs.stars amount
      let cs1 := cs.updatePlayer pid fun p =>
        match p.combatState with
        | none => p
        | some st => { p with combatState := some (st.loseStars amount) }
      (if spent == 0 then cs1 else cs1.recordHistory (.starsModified cs1.turnStamp pid (-(spent : Int))), spent)

end Sts2Model.Mechanics
