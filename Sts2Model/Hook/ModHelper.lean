/-
  Modding registries (`ModHelper`) for deterministic mod pool additions
  and ordinal-sorted mod hook subscriptions.
  Reference:
  - `reference/sts2/MegaCrit.Sts2.Core.Modding/ModHelper.cs`
-/
import Sts2Model.Core.Ids

namespace Sts2Model.Hook

open Sts2Model.Core

-- ============================================================================
-- ModHelper Pool Registration & Hook Subscription Registries
-- Ref: `Core.Modding/ModHelper.cs`
-- ============================================================================

structure ModPoolEntry where
  poolKey     : String
  isFrozen    : Bool := false
  modelsToAdd : List ModelId := []
  deriving Repr, DecidableEq, Inhabited

structure ModPoolRegistry where
  entries : List ModPoolEntry := []
  deriving Repr, DecidableEq, Inhabited

namespace ModPoolRegistry

def empty : ModPoolRegistry := ⟨[]⟩

def findEntry (reg : ModPoolRegistry) (poolKey : String) : Option ModPoolEntry :=
  reg.entries.find? (·.poolKey == poolKey)

def isPoolFrozen (reg : ModPoolRegistry) (poolKey : String) : Bool :=
  (reg.findEntry poolKey).map (·.isFrozen) |>.getD false

def upsertEntry (entries : List ModPoolEntry) (e : ModPoolEntry) : List ModPoolEntry :=
  if entries.any (·.poolKey == e.poolKey) then
    entries.map fun cur => if cur.poolKey == e.poolKey then e else cur
  else
    entries ++ [e]

/-- Ref: `ModHelper.AddModelToPool(Type poolType, Type modelType)`.
    Returns `.error` if the pool has already been frozen by `concatModelsFromMods`. -/
def addModelToPool (reg : ModPoolRegistry) (poolKey : String) (modelId : ModelId) :
    Except String ModPoolRegistry :=
  match reg.findEntry poolKey with
  | some e =>
      if e.isFrozen then
        .error s!"Tried to add model {modelId} to pool {poolKey}, but it's too late!"
      else
        let e' := { e with modelsToAdd := e.modelsToAdd ++ [modelId] }
        .ok ⟨upsertEntry reg.entries e'⟩
  | none =>
      let e' : ModPoolEntry := ⟨poolKey, false, [modelId]⟩
      .ok ⟨upsertEntry reg.entries e'⟩

/-- Ref: `ModHelper.ConcatModelsFromMods`. Freezes the pool and appends modded models. -/
def concatModelsFromMods (reg : ModPoolRegistry) (poolKey : String) (basePool : List ModelId) :
    ModPoolRegistry × List ModelId :=
  match reg.findEntry poolKey with
  | some e =>
      let e' := { e with isFrozen := true }
      (⟨upsertEntry reg.entries e'⟩, basePool ++ e.modelsToAdd)
  | none =>
      let e' : ModPoolEntry := ⟨poolKey, true, []⟩
      (⟨upsertEntry reg.entries e'⟩, basePool)

end ModPoolRegistry

/-- Mod subscriber entry sorted deterministically by ordinal `id`.
    Ref: `ModHelper.ModRunHookSubscriber` / `ModCombatHookSubscriber`. -/
structure ModHookSubscriber where
  id     : ModId
  models : List ModelId
  deriving Repr, DecidableEq, Inhabited

/-- Ordered insertion by `String.compare` (`string.CompareOrdinal` in C#). -/
def insertSubscriberSorted (s : ModHookSubscriber) : List ModHookSubscriber → List ModHookSubscriber
  | [] => [s]
  | x :: xs =>
      if s.id == x.id then
        x :: xs
      else if String.compare s.id x.id == .lt then
        s :: x :: xs
      else
        x :: insertSubscriberSorted s xs

structure ModHookRegistry where
  runSubscribers    : List ModHookSubscriber := []
  combatSubscribers : List ModHookSubscriber := []
  deriving Repr, DecidableEq, Inhabited

namespace ModHookRegistry

def empty : ModHookRegistry := ⟨[], []⟩

/-- Ref: `ModHelper.SubscribeForRunStateHooks`. Ignores duplicate `id`, keeps sorted by ordinal `id`. -/
def subscribeRunHooks (reg : ModHookRegistry) (id : ModId) (models : List ModelId) : ModHookRegistry :=
  if reg.runSubscribers.any (·.id == id) then reg
  else { reg with runSubscribers := insertSubscriberSorted ⟨id, models⟩ reg.runSubscribers }

/-- Ref: `ModHelper.SubscribeForCombatStateHooks`. Ignores duplicate `id`, keeps sorted by ordinal `id`. -/
def subscribeCombatHooks (reg : ModHookRegistry) (id : ModId) (models : List ModelId) : ModHookRegistry :=
  if reg.combatSubscribers.any (·.id == id) then reg
  else { reg with combatSubscribers := insertSubscriberSorted ⟨id, models⟩ reg.combatSubscribers }

def flattenRun (reg : ModHookRegistry) : List (ModId × ModelId) :=
  reg.runSubscribers.flatMap fun s => s.models.map (s.id, ·)

def flattenCombat (reg : ModHookRegistry) : List (ModId × ModelId) :=
  reg.combatSubscribers.flatMap fun s => s.models.map (s.id, ·)

end ModHookRegistry

end Sts2Model.Hook
