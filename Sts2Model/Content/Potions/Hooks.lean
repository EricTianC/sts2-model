/-
  Potion-listener hook behaviors (currently `Fairy in a Bottle`).
  Reference: `reference/sts2/MegaCrit.Sts2.Core.Models.Potions/FairyInABottle.cs`
-/
import Sts2Model.Hook.Behavior

namespace Sts2Model.Content

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Hook

def fairyInABottleBehavior : HookBehavior :=
  { shouldDie := fun ctx creature => ctx.ownerId != some creature.id
  , afterPreventingDeath := fun ctx _ creature =>
      match ctx.ref with
      | .potion pid slotIdx mid =>
          if ctx.ownerId == some creature.id then
            some (.consumePotionAndHealMaxHpPercent pid slotIdx mid (Dec.ofInt 30) Dec.one)
          else none
      | _ => none }

def potionHookEntries : List (String × (CombatState → HookBehavior)) :=
  [ ("FAIRY_IN_A_BOTTLE", fun _ => fairyInABottleBehavior) ]

end Sts2Model.Content
