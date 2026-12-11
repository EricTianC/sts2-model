/-
  Concrete Ancient specifications (`paelAncient`, `nonupeipeAncient`) and `Expedition`
  entry helpers (`enterPael`, `enterNonupeipe`), decoupled from `Sts2Model/Run/`.
-/
import Sts2Model.Run.Expedition
import Sts2Model.Content.Relics.Run

namespace Sts2Model.Content

open Sts2Model.Core Sts2Model.Model Sts2Model.Run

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
         p.deck.countP (fun c => Sts2Model.Hook.DeckEnchantment.canEnchant .goopy c) ≥ 3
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
    (mid == ModelId.mkRelic "BEAUTIFUL_BRACELET" && p.deck.countP (fun c => Sts2Model.Hook.DeckEnchantment.canEnchant .swift c) ≥ 4)
  match offers with
  | [a, b, c] => a != b && a != c && b != c && allowed a && allowed b && allowed c
  | _ => false

def paelAncient : AncientSpec :=
  { id := "PAEL"
    actIndex := 1
    validOffers := validPaelOffers
    supportedPickups := ["PAELS_CLAW", "PAELS_BLOOD"].map ModelId.mkRelic }

def nonupeipeAncient : AncientSpec :=
  { id := "NONUPEIPE"
    actIndex := 2
    validOffers := validNonupeipeOffers
    supportedPickups := ["DIAMOND_DIADEM", "BLESSED_ANTLER", "BEAUTIFUL_BRACELET", "GLITTER"].map ModelId.mkRelic }

end Sts2Model.Content

def Sts2Model.Run.Expedition.enterPael (s : Sts2Model.Run.Expedition) (offers : List Sts2Model.Core.ModelId) :
    Except String Sts2Model.Run.Expedition :=
  s.enterAncient Sts2Model.Content.paelAncient offers Sts2Model.Content.vanillaRunRelicRegistry

def Sts2Model.Run.Expedition.enterNonupeipe (s : Sts2Model.Run.Expedition) (offers : List Sts2Model.Core.ModelId) :
    Except String Sts2Model.Run.Expedition :=
  s.enterAncient Sts2Model.Content.nonupeipeAncient offers Sts2Model.Content.vanillaRunRelicRegistry
