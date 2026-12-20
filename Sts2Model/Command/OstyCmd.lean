/-
  Osty summoning/revival (`OstyCmd.Summon`) and Doom execution commands.
  Reference:
  - `reference/sts2/MegaCrit.Sts2.Core.Commands/OstyCmd.cs`
  - `reference/sts2/MegaCrit.Sts2.Core.Models.Powers/DoomPower.cs`
-/
import Sts2Model.Command.CreatureCmd
import Sts2Model.Command.PowerCmd

namespace Sts2Model.Command

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Hook

def ostyMonsterModelId : ModelId := ModelId.mkMonster "OSTY"
def dieForYouPowerModelId : ModelId := ModelId.mkPower "DIE_FOR_YOU_POWER"
def doomPowerModelId : ModelId := ModelId.mkPower "DOOM_POWER"
def sicEmPowerModelId : ModelId := ModelId.mkPower "SIC_EM_POWER"
def necroMasteryPowerModelId : ModelId := ModelId.mkPower "NECRO_MASTERY_POWER"

def findOsty (cs : CombatState) (summonerId : PlayerId) : Option Creature :=
  cs.allies.find? fun c => c.modelId == ostyMonsterModelId && c.petOwnerId == some summonerId

/-- Summon or empower/revive Osty matching `OstyCmd.Summon`:
    1. Alive Osty exists -> `GainMaxHp(osty, amount)`
    2. Dead Osty exists -> revive in place: `SetMaxHp(amount)` + `Heal(amount)`
    3. No Osty exists -> spawn new pet Osty with `DieForYouPower` + `SetMaxHp(amount)` + `Heal(amount)` -/
def summonOsty (cs : CombatState) (reg : BehaviorRegistry) (summonerId : PlayerId) (amount : Dec)
    (modSubscribers : List (ModId × ModelId) := []) : CombatState × SummonResult :=
  if Dec.eqVal amount Dec.zero || amount < Dec.zero then
    (cs, { creatureId := (findOsty cs summonerId).map (·.id), amount := Dec.zero })
  else
    match findOsty cs summonerId with
    | some osty =>
        let grown := growOrRevivePet cs osty amount
        if osty.isAlive then
          (grown, { creatureId := some osty.id, amount })
        else
          let cs2 := grown.updatePlayer summonerId fun p =>
            match p.combatState with
            | none => p
            | some pcs =>
                let pets' := if pcs.petIds.contains osty.id then pcs.petIds else pcs.petIds ++ [osty.id]
                { p with combatState := some { pcs with petIds := pets' } }
          (cs2, { creatureId := some osty.id, amount := amount })
    | none =>
        let (newCid, cs1) := cs.allocCreatureId
        let hpNat := min amount.toNat Creature.statCap
        let newOsty : Creature :=
          { id := newCid
          , modelId := ostyMonsterModelId
          , side := .player
          , petOwnerId := some summonerId
          , currentHp := hpNat
          , maxHp := hpNat
          , isHittableFlag := true }
        let cs2 := { cs1 with allies := cs1.allies ++ [newOsty] }
        let cs3 := cs2.updatePlayer summonerId fun p =>
          match p.combatState with
          | none => p
          | some pcs => { p with combatState := some { pcs with petIds := pcs.petIds ++ [newCid] } }
        let dieTemplate : PowerInstance :=
          { instanceId := 0
          , modelId := dieForYouPowerModelId
          , ownerId := newCid
          , powerType := .buff
          , stackType := .single }
        let (cs4, _) := applyPower cs3 reg dieTemplate newCid Dec.one none modSubscribers
        (cs4, { creatureId := some newCid, amount := amount })

/-- `DoomPower.IsOwnerDoomed()`: `Owner.CurrentHp <= Amount` (`DoomPower.cs` line 149). -/
def isCreatureDoomed (c : Creature) : Bool :=
  match c.getPower doomPowerModelId with
  | none => false
  | some p => (c.currentHp : Int) ≤ p.amount

/-- Collect all living creatures on `side` that are doomed. Ref: `DoomPower.GetDoomedCreatures`. -/
def getDoomedCreatures (cs : CombatState) (side : CombatSide) : List Creature :=
  (cs.getTeammatesOf side).filter fun c => c.isAlive && isCreatureDoomed c

/-- `DoomPower.cs:30–55` passes the original cohort, including detached enemies.
    Evaluate Fatal against the completed batch (notably, surviving Reattach siblings). -/
def doomKill (cs : CombatState) (behaviorReg : CombatState → BehaviorRegistry) (doomed : List Creature)
    (modSubscribers : List (ModId × ModelId) := [])
    (onDraw : Option (CombatState → PlayerId → Nat → CombatState) := none) : CombatState :=
  if doomed.isEmpty then cs
  else
    let cs := doomed.foldl (fun s c =>
      if (s.findCreature c.id).any Creature.isAlive then
        (kill s (behaviorReg s) c.id false modSubscribers onDraw).1
      else s) cs
    let reg := behaviorReg cs
    let creatures := doomed.filterMap fun original => do
      let c ← match cs.findCreature original.id with
        | some current => some current
        | none => (cs.deathSnapshots.find? (·.id == original.id)).map fun dead =>
            { dead with powers := dead.powers.filter fun p => !shouldRemovePowerOnDeath reg dead p }
      return (c, shouldOwnerDeathTriggerFatal cs reg c)
    runSnapshotHooks (snapshotCombatListeners cs modSubscribers) cs fun s ref =>
      let effects := (reg ref.modelId).afterDiedToDoom (resolveListenerCtx s ref) s creatures
      effects.foldl (fun st eff =>
        match eff with
        | .heal target amount => healWithHooks st reg target amount modSubscribers) s

/-- Execute `DoomPower.DoomKill` for every doomed living creature on `side`. -/
def triggerSideDoomKill (cs : CombatState) (reg : BehaviorRegistry) (side : CombatSide)
    (modSubscribers : List (ModId × ModelId) := []) : CombatState :=
  if cs.isEnding then cs
  else doomKill cs (fun _ => reg) (getDoomedCreatures cs side) modSubscribers

end Sts2Model.Command
