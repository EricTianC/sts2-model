import Sts2Model.Content.Characters.Verify
import Sts2Model.Content.CombatPools
import Sts2Model.Content.Modifiers.Catalog

namespace Sts2Model.Content

open Sts2Model.Core Sts2Model.Model Sts2Model.Run

/-- `CardModel.cs:1225–1243` and the four `IsAllowedInBlitz` overrides.
    Debt belongs to the curse pool, not to a character or colorless pool. -/
def blitzBannedCards : List String := ["DEBT", "HAND_OF_GREED", "MY_SHINIES", "ROYALTIES"]

/-- `RelicLists.cs:15–61`. This is a pull-time restriction, not an unlock gate. -/
def blitzBannedRelics : List ModelId :=
  ["AMETHYST_AUBERGINE", "BLACK_STAR", "BOOK_OF_FIVE_RINGS", "BOWLER_HAT", "CURSED_PEARL",
   "DOWSING_ROD", "DRAGON_FRUIT", "DREAM_CATCHER", "DRIFTWOOD", "ECTOPLASM", "ETERNAL_FEATHER",
   "FISHING_ROD", "FUR_COAT", "GIRYA", "GOLDEN_COMPASS", "GOLDEN_PEARL", "JUZU_BRACELET",
   "LASTING_CANDY", "LORDS_PARASOL", "LUCKY_FYSH", "MAW_BANK", "MEAL_TICKET", "MEAT_CLEAVER",
   "MEMBERSHIP_CARD", "MINIATURE_TENT", "OLD_COIN", "PAELS_CLAW", "PAELS_GROWTH", "PAELS_WING",
   "PLANISPHERE", "PRAYER_WHEEL", "PUMPKIN_CANDLE", "REGAL_PILLOW", "SEAL_OF_GOLD", "SHOVEL",
   "SIGNET_RING", "SILKEN_TRESS", "STONE_HUMIDIFIER", "THE_COURIER", "TINY_MAILBOX", "TOY_BOX",
   "VENERABLE_TEA_SET", "WHITE_BEAST_STATUE", "WINGED_BOOTS"].map ModelId.mkRelic

/-- `RunManager.cs:578–587`, `DeadlyEvents.cs:10–16`: after *all* UpFront shuffles,
    apply to the shared bag and each player's personal bag. -/
def applyModifierRelicRemovals (modifiers : List ModifierSelection) (bag : RelicGrabBag) : RelicGrabBag :=
  if modifiers.any (·.id == ModelId.mkModifier "DEADLY_EVENTS") then
    bag.removeRelic (ModelId.mkRelic "JUZU_BRACELET")
  else bag

/-- `Draft.cs:31–35`, `SealedDeck.cs:39–43`, `Insanity.cs:40–44`: only on
    completing Neow's deck replacement, not when the modifier is attached. -/
def applyDeckReplacementRelicRemoval (bag : RelicGrabBag) : RelicGrabBag :=
  bag.removeRelic (ModelId.mkRelic "PANDORAS_BOX")

private def characterData (id : ModelId) : Except String CharacterPoolData := do
  let some data := lookupCharacterPoolData id.entry | throw s!"unknown character: {id}"
  unless data.characterId == id do throw s!"invalid character id: {id}"
  return data

private def allowedCards (blitz : Bool) (cards : List MerchantCardCandidate) : List MerchantCardCandidate :=
  if blitz then cards.filter fun c => !blitzBannedCards.contains c.candidate.modelId.entry
  else cards

/-- For foreign classes use the player's epochs for *that* class. CardPoolModel.GetUnlockedCards
    itself does not require the character's first epoch (manual CharacterCards selection). -/
private def foreignCards (id : ModelId) (epochs : Option (List String)) (multiplayer blitz : Bool) :
    Except String (List MerchantCardCandidate) := do
  let data ← characterData id
  let has := fun (n : Nat) => epochs.all (·.contains s!"{id.entry}{n}_EPOCH")
  let gates : CharacterRewardUnlocks := { char2 := has 2, char5 := has 5, char7 := has 7 }
  let rows := epochCardRows data.rewardCardRows gates.includes multiplayer
  return allowedCards blitz (rows.map fun (entry, kind, rarity) => ⟨⟨ModelId.mkCard entry, rarity, none⟩, kind⟩)

private abbrev ClassPools := List (ModelId × List RewardCardCandidate)

private def fullClassPools (multiplayer blitz : Bool) : Except String ClassPools :=
  modifierCharacters.mapM fun id => do
    let cards ← foreignCards id none multiplayer blitz
    return (id, cards.map (·.candidate))

-- Closed tables share immutable candidate lists across the fully unlocked seats and runs.
private def fullSolo := fullClassPools false false
private def fullParty := fullClassPools true false
private def fullBlitzSolo := fullClassPools false true
private def fullBlitzParty := fullClassPools true true

private def classPoolsFor (player : Player) (gates : CharacterRewardUnlocks) (spec : CharacterPoolSpec) :
    Except String ClassPools := do
  if player.unlockedEpochIds.isNone && gates.char2 && gates.char5 && gates.char7 then
    if spec.blitz then return ← if spec.multiplayer then fullBlitzParty else fullBlitzSolo
    return ← if spec.multiplayer then fullParty else fullSolo
  let unlocked := unlockedClassIds player
  -- A Daily can assign a character not yet selectable on this account.
  let classes := if unlocked.contains player.characterId then unlocked else unlocked ++ [player.characterId]
  classes.mapM fun id => do
    let cards ← if id == player.characterId then pure spec.coloredCards
      else foreignCards id player.unlockedEpochIds spec.multiplayer spec.blitz
    return (id, cards.map (·.candidate))

/-- Resolve one seat without drawing RNG. The standard pool remains the character's
    own (for direct factory calls); `cardRewardPools` applies CharacterCards only
    when the source enables pool modifications and sets `IsCardReward`. PotionFactory.cs:92–95
    has no game-mode exclusion, and relics are still present for the startup shuffle. -/
def modeCharacterPools (profile : RunConfig) (player : Player) (unlocks : CharacterNativeUnlocks)
    (multiplayer : Bool) (modifiers : List ModifierSelection)
    (sharedRelicUnlocks : Option CharacterRelicUnlocks := none) : Except String CharacterPoolSpec := do
  profile.validate
  -- Validate parameters but preserve listener order (daily order need not be tickbox order).
  if !modifiers.isEmpty then discard <| validateCustomModifiers modifiers
  let data ← characterData player.characterId
  let base ← data.partyPoolSpec unlocks multiplayer
  -- RunManager.cs:578–581: a shared pull can return a relic unlocked by another
  -- player. The personal bag itself was shuffled using only the seat's epochs.
  let base := match sharedRelicUnlocks with
    | some u =>
      if u == unlocks.relics then base else
        { base with sharedRelics := (data.unlockedRelics u).1.map fun (id, rarity, _, inShop, lateBanned) =>
            { id, rarity, inShop, lateBanned } }
    | none => base
  let blitz := profile.mode == .blitz
  let spec := if !blitz then base else
    { base with
      blitz := true, blitzBannedCards, bannedRelics := blitzBannedRelics
      coloredCards := allowedCards true base.coloredCards
      colorlessCards := allowedCards true base.colorlessCards
      -- PotionBelt.cs:20–27: only Blitz applies the additional late exclusion.
      sharedRelics := base.sharedRelics.map fun row =>
        if row.id == "POTION_BELT" then { row with lateBanned := true } else row }
  let classCardPools ← classPoolsFor player unlocks.rewards spec
  let modifierClassCards ← (modifiers.filterMap (·.character)).mapM fun id => do
    let cards ← if id == player.characterId then pure spec.coloredCards
      else foreignCards id player.unlockedEpochIds multiplayer blitz
    return (id, cards)
  return { spec with classCardPools, modifierClassCards }

end Sts2Model.Content
