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
        let (newCid, cs1) := cs.allocInstanceId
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
def getDoomedCreatures (cs : CombatState) (side : CombatSide) : List CreatureId :=
  (cs.getTeammatesOf side).filter (fun c => c.isAlive && isCreatureDoomed c) |>.map (·.id)

/-- Dispatch `Hook.AfterDiedToDoom` after a batch Doom kill completes. -/
def dispatchAfterDiedToDoom (cs : CombatState) (reg : BehaviorRegistry) (doomedIds : List CreatureId)
    (modSubscribers : List (ModId × ModelId) := []) : CombatState :=
  if doomedIds.isEmpty then cs
  else
    let creatures : List (Creature × Bool) := doomedIds.filterMap fun cid =>
      (cs.findCreature cid).map fun c => (c, shouldOwnerDeathTriggerFatal cs reg c)
    runSnapshotHooks (snapshotCombatListeners cs modSubscribers) cs fun s ref =>
      let effects := (reg ref.modelId).afterDiedToDoom (resolveListenerCtx s ref) s creatures
      effects.foldl (fun st eff =>
        match eff with
        | .heal target amount => healWithHooks st reg target amount modSubscribers) s

/-- Execute `DoomPower.DoomKill` for every doomed living creature on `side`. -/
def triggerSideDoomKill (cs : CombatState) (reg : BehaviorRegistry) (side : CombatSide)
    (modSubscribers : List (ModId × ModelId) := []) : CombatState :=
  if cs.isEnding then cs
  else
    let doomed := getDoomedCreatures cs side
    if doomed.isEmpty then cs
    else
      let killed := doomed.foldl (fun acc cid => (kill acc reg cid false modSubscribers).1) cs
      dispatchAfterDiedToDoom killed reg doomed modSubscribers

end Sts2Model.Command
