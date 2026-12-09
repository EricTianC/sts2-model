/-
  Unified O(1) HashMap-backed `vanillaBehaviorRegistry` with kernel-verified
  duplicate-free key lists (`Nodup`).
-/
import Std.Data.HashMap
import Sts2Model.Content.Powers.Character
import Sts2Model.Content.Powers.Temporary
import Sts2Model.Content.Relics.Opening
import Sts2Model.Content.Relics.CardFlow
import Sts2Model.Content.Cards.Hooks
import Sts2Model.Content.Enchantments
import Sts2Model.Content.Monsters.Hooks

namespace Sts2Model.Content

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Hook

def powerEntries : List (String × (CombatState → HookBehavior)) :=
  corePowerEntries ++ combatPowerEntries ++ characterPowerEntries

def relicEntries : List (String × (CombatState → HookBehavior)) :=
  openingRelicEntries ++ combatRelicEntries ++ cardFlowRelicEntries

theorem powerEntries_nodup : (powerEntries.map Prod.fst).Nodup := by decide
theorem relicEntries_nodup : (relicEntries.map Prod.fst).Nodup := by decide
theorem cardHookEntries_nodup : (cardHookEntries.map Prod.fst).Nodup := by decide
theorem enchantmentEntries_nodup : (enchantmentEntries.map Prod.fst).Nodup := by decide
theorem monsterHookEntries_nodup : (monsterHookEntries.map Prod.fst).Nodup := by decide

private def powerMap : Std.HashMap String (CombatState → HookBehavior) :=
  Std.HashMap.ofList powerEntries
private def lookupPowerFast (k : String) : Option (CombatState → HookBehavior) := powerMap[k]?

@[implemented_by lookupPowerFast]
def lookupPowerBehavior (k : String) : Option (CombatState → HookBehavior) :=
  powerEntries.lookup k

private def relicMap : Std.HashMap String (CombatState → HookBehavior) :=
  Std.HashMap.ofList relicEntries
private def lookupRelicFast (k : String) : Option (CombatState → HookBehavior) := relicMap[k]?

@[implemented_by lookupRelicFast]
def lookupRelicBehavior (k : String) : Option (CombatState → HookBehavior) :=
  relicEntries.lookup k

private def cardHookMap : Std.HashMap String (CombatState → HookBehavior) :=
  Std.HashMap.ofList cardHookEntries
private def lookupCardHookFast (k : String) : Option (CombatState → HookBehavior) := cardHookMap[k]?

@[implemented_by lookupCardHookFast]
def lookupCardHookBehavior (k : String) : Option (CombatState → HookBehavior) :=
  cardHookEntries.lookup k

private def enchantmentMap : Std.HashMap String (CombatState → HookBehavior) :=
  Std.HashMap.ofList enchantmentEntries
private def lookupEnchantmentFast (k : String) : Option (CombatState → HookBehavior) := enchantmentMap[k]?

@[implemented_by lookupEnchantmentFast]
def lookupEnchantmentBehavior (k : String) : Option (CombatState → HookBehavior) :=
  enchantmentEntries.lookup k

private def monsterHookMap : Std.HashMap String (CombatState → HookBehavior) :=
  Std.HashMap.ofList monsterHookEntries
private def lookupMonsterHookFast (k : String) : Option (CombatState → HookBehavior) := monsterHookMap[k]?

@[implemented_by lookupMonsterHookFast]
def lookupMonsterHookBehavior (k : String) : Option (CombatState → HookBehavior) :=
  monsterHookEntries.lookup k

/-- Complete original-game hook behavior registry dispatched by `ModelCategory` & `entry`. -/
def vanillaBehaviorRegistry (cs : CombatState) : BehaviorRegistry := fun mid =>
  if mid.category == ModelCategory.power.slug then
    match lookupPowerBehavior mid.entry with
    | some mk => mk cs
    | none => (lookupTemporaryPower mid.entry).getD HookBehavior.neutral
  else if mid.category == ModelCategory.relic.slug then
    (lookupRelicBehavior mid.entry).elim HookBehavior.neutral (· cs)
  else if mid.category == ModelCategory.card.slug then
    (lookupCardHookBehavior mid.entry).elim HookBehavior.neutral (· cs)
  else if mid.category == ModelCategory.enchantment.slug then
    (lookupEnchantmentBehavior mid.entry).elim HookBehavior.neutral (· cs)
  else if mid.category == ModelCategory.monster.slug then
    (lookupMonsterHookBehavior mid.entry).elim HookBehavior.neutral (· cs)
  else HookBehavior.neutral

end Sts2Model.Content
