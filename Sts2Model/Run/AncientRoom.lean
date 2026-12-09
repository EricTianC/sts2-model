import Sts2Model.Run.RelicObtain

namespace Sts2Model.Run

open Core Model

/-- Standard, non-Neow Ancient healing. Weary Traveler heals 80% of missing HP;
    `HealInternal` caps and truncates the resulting decimal HP. -/
def ancientEntryHp (ascension hp maxHp : Nat) : Nat :=
  if ascension < 2 then maxHp else min maxHp (hp + (maxHp - hp) * 4 / 5)

theorem ancientEntryHp_le_maxHp (ascension hp maxHp : Nat) :
    ancientEntryHp ascension hp maxHp ≤ maxHp := by
  unfold ancientEntryHp
  split
  · exact Nat.le_refl _
  · exact Nat.min_le_left _ _

private def hasEventPet (p : Player) : Bool :=
  p.relics.any (fun r => ["BYRDINE", "BYRDPIP", "PAELS_LEGION", "WUPPY"].contains r.modelId.entry) ||
  p.deck.any (·.modelId == ModelId.mkCard "BYRDONIS_EGG")

/-- Check the three resolved relic IDs in display order, for an unmodified, standard
    Act 2 Pael event. Each native pool contains an unconditional relic in this mode. -/
def validPaelOffers (p : Player) (offers : List ModelId) : Bool :=
  match offers with
  | [first, second, third] =>
      ["PAELS_FLESH", "PAELS_HORN", "PAELS_TEARS"].any (fun e => first == ModelId.mkRelic e) &&
      (if second == ModelId.mkRelic "PAELS_CLAW" then
         p.deck.countP (fun c => DeckEnchantment.goopy.canEnchant c) ≥ 3
       else if second == ModelId.mkRelic "PAELS_TOOTH" then p.deck.countP (·.isRemovable) ≥ 5
       else ["PAELS_WING", "PAELS_GROWTH"].any (fun e => second == ModelId.mkRelic e)) &&
      (third == ModelId.mkRelic "PAELS_EYE" || third == ModelId.mkRelic "PAELS_BLOOD" ||
        (third == ModelId.mkRelic "PAELS_LEGION" && !hasEventPet p))
  | _ => false

/-- `Nonupeipe.cs:36–49,144–154`: one shuffle of a single pool, then take three
    distinct options. None of these items is disallowed by standard-run floor rules. -/
def validNonupeipeOffers (p : Player) (offers : List ModelId) : Bool :=
  let allowed := fun mid =>
    ["BLESSED_ANTLER", "BRILLIANT_SCARF", "DELICATE_FROND", "DIAMOND_DIADEM", "FUR_COAT",
     "GLITTER", "JEWELRY_BOX", "LOOMING_FRUIT", "SIGNET_RING"].any (fun id => mid == ModelId.mkRelic id) ||
    (mid == ModelId.mkRelic "BEAUTIFUL_BRACELET" && p.deck.countP (fun c => DeckEnchantment.swift.canEnchant c) ≥ 4)
  match offers with
  | [a, b, c] => a != b && a != c && b != c && allowed a && allowed b && allowed c
  | _ => false

/-- Resolved standard ancient visits supported by the run model. -/
inductive AncientKind where
  | pael | nonupeipe
  deriving Repr, DecidableEq

def AncientKind.actIndex : AncientKind → Nat
  | .pael => 1
  | .nonupeipe => 2

def AncientKind.validOffers : AncientKind → Player → List ModelId → Bool
  | .pael => validPaelOffers
  | .nonupeipe => validNonupeipeOffers

def AncientKind.supportsPickup (kind : AncientKind) (mid : ModelId) : Bool :=
  let entries := match kind with
    | .pael => ["PAELS_CLAW", "PAELS_BLOOD"]
    | .nonupeipe => ["DIAMOND_DIADEM", "BLESSED_ANTLER", "BEAUTIFUL_BRACELET", "GLITTER"]
  entries.any (fun id => mid == ModelId.mkRelic id)

end Sts2Model.Run
