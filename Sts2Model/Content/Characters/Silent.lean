/-
  Silent character definition: starter metadata, unlock profiles, class relic/card/potion
  pools, and `Expedition.initializeSilentNativePools`.
-/
import Sts2Model.Content.Characters.SharedPools

namespace Sts2Model.Content

open Sts2Model.Core Sts2Model.Model Sts2Model.Run

def silentCharacterId : ModelId := ModelId.mkCharacter "SILENT"
def silentStartingHp : Nat := 70
def silentStartingGold : Nat := 99
def silentStartingRelics : List ModelId := [ModelId.mkRelic "RING_OF_THE_SNAKE"]
def silentStartingDeckEntries : List String :=
  List.replicate 5 "STRIKE_SILENT" ++ List.replicate 5 "DEFEND_SILENT" ++ ["NEUTRALIZE", "SURVIVOR"]

/-- Relic ID, rarity, required epoch bit (0 if ungated), shop eligibility, and solo floor ≥41 ban. -/
def silentRelicPoolRows : List RelicPoolRow := [
  ("HELICAL_DART", .rare, 64, true, false),
  ("NINJA_SCROLL", .shop, 0, true, false),
  ("PAPER_KRANE", .rare, 32, true, false),
  ("RING_OF_THE_SNAKE", .starter, 0, true, false),
  ("SNECKO_SKULL", .common, 64, true, false),
  ("TINGSHA", .uncommon, 32, true, false),
  ("TOUGH_BANDAGES", .rare, 32, true, false),
  ("TWISTED_FUNNEL", .uncommon, 64, true, false),
]

/-- Card ID, type, original rarity, unlock bit (0 if ungated), and MultiplayerOnly. -/
def silentRewardCardRows : List (String × CardType × CardRarity × Nat × Bool) := [
  ("ABRASIVE", .power, .rare, 0, false),
  ("ACCELERANT", .power, .uncommon, 1, false),
  ("ACCURACY", .power, .uncommon, 0, false),
  ("ACROBATICS", .skill, .uncommon, 0, false),
  ("ADRENALINE", .skill, .rare, 0, false),
  ("AFTERIMAGE", .power, .rare, 0, false),
  ("ANTICIPATE", .skill, .common, 0, false),
  ("ASSASSINATE", .attack, .rare, 0, false),
  ("BACKFLIP", .skill, .common, 0, false),
  ("BACKSTAB", .attack, .uncommon, 0, false),
  ("BLADE_OF_INK", .skill, .rare, 8, false),
  ("BLADE_DANCE", .skill, .common, 0, false),
  ("BLADE_SYMPHONY", .skill, .uncommon, 0, true),
  ("BLUR", .skill, .uncommon, 0, false),
  ("BOUNCING_FLASK", .skill, .uncommon, 0, false),
  ("BUBBLE_BUBBLE", .skill, .uncommon, 1, false),
  ("BULLET_TIME", .skill, .rare, 0, false),
  ("BURST", .skill, .rare, 0, false),
  ("CALCULATED_GAMBLE", .skill, .uncommon, 0, false),
  ("CLOAK_AND_DAGGER", .skill, .common, 0, false),
  ("CORROSIVE_WAVE", .skill, .rare, 0, false),
  ("CONCOCT", .skill, .uncommon, 0, true),
  ("DAGGER_SPRAY", .attack, .common, 0, false),
  ("DAGGER_THROW", .attack, .common, 0, false),
  ("DASH", .attack, .uncommon, 0, false),
  ("DEADLY_POISON", .skill, .common, 0, false),
  ("DEFEND_SILENT", .skill, .basic, 0, false),
  ("DEFLECT", .skill, .common, 0, false),
  ("DODGE_AND_ROLL", .skill, .common, 0, false),
  ("ECHOING_SLASH", .attack, .uncommon, 0, false),
  ("ENVENOM", .power, .rare, 0, false),
  ("ESCAPE_PLAN", .skill, .uncommon, 0, false),
  ("EXPERTISE", .skill, .uncommon, 0, false),
  ("EXPOSE", .skill, .uncommon, 0, false),
  ("FADE", .skill, .uncommon, 0, true),
  ("FAN_OF_KNIVES", .power, .rare, 0, false),
  ("FINISHER", .attack, .uncommon, 0, false),
  ("FLANKING", .skill, .rare, 0, true),
  ("FLECHETTES", .attack, .uncommon, 0, false),
  ("FLICK_FLACK", .attack, .common, 0, false),
  ("SIDESTEP", .skill, .uncommon, 0, false),
  ("FOOTWORK", .power, .uncommon, 0, false),
  ("GRAND_FINALE", .attack, .rare, 0, false),
  ("HAND_TRICK", .skill, .uncommon, 4, false),
  ("HAZE", .skill, .uncommon, 0, false),
  ("HIDDEN_DAGGERS", .skill, .uncommon, 8, false),
  ("INFINITE_BLADES", .power, .uncommon, 0, false),
  ("KNIFE_TRAP", .skill, .rare, 0, false),
  ("LEADING_STRIKE", .attack, .common, 0, false),
  ("LEG_SWEEP", .skill, .uncommon, 0, false),
  ("MALAISE", .skill, .rare, 0, false),
  ("MASTER_PLANNER", .power, .rare, 4, false),
  ("MEMENTO_MORI", .attack, .uncommon, 0, false),
  ("MIRAGE", .skill, .uncommon, 0, false),
  ("MURDER", .attack, .rare, 0, false),
  ("NEUTRALIZE", .attack, .basic, 0, false),
  ("NIGHTMARE", .skill, .rare, 0, false),
  ("NOXIOUS_FUMES", .power, .uncommon, 0, false),
  ("OUTBREAK", .skill, .rare, 0, false),
  ("PHANTOM_BLADES", .power, .uncommon, 8, false),
  ("PIERCING_WAIL", .skill, .common, 0, false),
  ("PINPOINT", .attack, .uncommon, 0, false),
  ("POISONED_STAB", .attack, .common, 0, false),
  ("POUNCE", .attack, .uncommon, 0, false),
  ("PRECISE_CUT", .attack, .uncommon, 0, false),
  ("PREDATOR", .attack, .common, 0, false),
  ("PREPARED", .skill, .common, 0, false),
  ("REFLEX", .skill, .uncommon, 4, false),
  ("RICOCHET", .attack, .common, 0, false),
  ("SERPENT_FORM", .power, .rare, 0, false),
  ("SHADOW_STEP", .skill, .rare, 0, false),
  ("SHADOWMELD", .skill, .rare, 0, false),
  ("SKEWER", .attack, .uncommon, 0, false),
  ("SLICE", .attack, .common, 0, false),
  ("SNAKEBITE", .skill, .common, 1, false),
  ("SNEAKY", .power, .rare, 0, true),
  ("SPEEDSTER", .power, .uncommon, 0, false),
  ("STORM_OF_STEEL", .skill, .rare, 0, false),
  ("STRANGLE", .attack, .uncommon, 0, false),
  ("STRIKE_SILENT", .attack, .basic, 0, false),
  ("SUCKER_PUNCH", .attack, .common, 0, false),
  ("SUPPRESS", .attack, .ancient, 0, false),
  ("SURVIVOR", .skill, .basic, 0, false),
  ("TACTICIAN", .skill, .uncommon, 0, false),
  ("THE_HUNT", .attack, .rare, 0, false),
  ("TOOLS_OF_THE_TRADE", .power, .rare, 0, false),
  ("TRACKING", .power, .rare, 0, false),
  ("UNTOUCHABLE", .skill, .common, 0, false),
  ("UP_MY_SLEEVE", .skill, .uncommon, 0, false),
  ("WELL_LAID_PLANS", .power, .rare, 0, false),
  ("WRAITH_FORM", .power, .ancient, 0, false),
]

/-- Silent-exclusive potion rows in native order. -/
def silentClassPotionRows : List (String × String × Nat) := [
  ("POISON_POTION", "common", 2),
  ("GHOST_IN_A_JAR", "rare", 2),
  ("CUNNING_POTION", "uncommon", 2),
]

/-- Full native potion pool order: Silent's three class potions followed by the shared pool. -/
def silentRewardPotionRows : List (String × String × Nat) :=
  silentClassPotionRows ++ sharedRewardPotionRows

/-- The potion pool begins with the character's three potions, then the shared pool. -/
theorem silentPotionPool_nativeOrder :
    (silentRewardPotionRows.take 3).map (·.1) = ["POISON_POTION", "GHOST_IN_A_JAR", "CUNNING_POTION"] := by decide

structure SilentRelicUnlocks where
  relic1 : Bool := false
  relic2 : Bool := false
  relic3 : Bool := false
  relic4 : Bool := false
  relic5 : Bool := false
  silent3 : Bool := false
  silent6 : Bool := false
  deriving Repr, DecidableEq

private def SilentRelicUnlocks.includes (u : SilentRelicUnlocks) : Nat → Bool
  | 0 => true
  | 1 => u.relic1
  | 2 => u.relic2
  | 4 => u.relic3
  | 8 => u.relic4
  | 16 => u.relic5
  | 32 => u.silent3
  | 64 => u.silent6
  | _ => false

private def unlockedRelics (u : SilentRelicUnlocks) (pool : List RelicPoolRow) : List RelicPoolRow :=
  pool.filter fun (_, _, epoch, _, _) => u.includes epoch

/-- Shared and class relic candidates in original order, before filtering personal rarities. -/
def unlockedSilentRelics (u : SilentRelicUnlocks) : List RelicPoolRow × List RelicPoolRow :=
  (unlockedRelics u sharedRelicPoolRows, unlockedRelics u silentRelicPoolRows)

structure SilentStartupBags where
  shared : RelicGrabBag
  personal : RelicGrabBag
  upfront : Rng
  deriving Repr, DecidableEq

/-- `RunManager.InitializeNewRun`: populate the shared bag first, then the solo player's
    bag from the shared and character pools. Both advance UpFront before `GenerateRooms`. -/
def initializeSilentRelicBags (u : SilentRelicUnlocks) (upfront : Rng) : Except String SilentStartupBags := do
  let (shared, character) := unlockedSilentRelics u
  let ids := fun rows : List RelicPoolRow => rows.map fun (id, rarity, _, _, _) => (rarity, ModelId.mkRelic id)
  let (sharedBag, upfront) ← RelicGrabBag.fromOrderedStartupPool (ids shared) upfront
  let personal := (ids (shared ++ character)).filter (fun (rarity, _) => RelicGrabBag.isPersonalRarity rarity)
  let (personalBag, upfront) ← RelicGrabBag.fromOrderedStartupPool personal upfront
  return { shared := sharedBag, personal := personalBag, upfront }

/-- Revealed epochs relevant to the unmodified single-player Silent reward pools. -/
structure SilentRewardUnlocks where
  silent2 : Bool := false
  silent4 : Bool := false
  silent5 : Bool := false
  silent7 : Bool := false
  potion1 : Bool := false
  potion2 : Bool := false
  deriving Repr, DecidableEq

private def SilentRewardUnlocks.includes (unlocks : SilentRewardUnlocks) : Nat → Bool
  | 0 => true
  | 1 => unlocks.silent2
  | 2 => unlocks.silent4
  | 4 => unlocks.silent5
  | 8 => unlocks.silent7
  | 16 => unlocks.potion1
  | 32 => unlocks.potion2
  | _ => false

def silentOrderedCards (unlocks : SilentRewardUnlocks) (templates : List CardInstance := []) :
    List (RewardCardCandidate × CardType) :=
  (soloEpochCardRows silentRewardCardRows unlocks.includes).map fun (entry, kind, rarity) =>
    let id := ModelId.mkCard entry
    let template := templates.find? (·.modelId == id)
    (⟨id, rarity, template⟩, kind)

def silentRewardPotions (unlocks : SilentRewardUnlocks) : Except String (List RewardPotionCandidate) := do
  let eligible := silentRewardPotionRows.filter fun (_, _, epoch) => unlocks.includes epoch
  eligible.mapM fun (entry, raw, _) => do
    let rarity ← match raw with
      | "common" => pure PotionRewardRarity.common
      | "uncommon" => pure .uncommon
      | "rare" => pure .rare
      | _ => throw s!"invalid canonical potion rarity for {entry}"
    return ({ modelId := ModelId.mkPotion entry, rarity } : RewardPotionCandidate)

/-- Original Silent reward candidates, including candidates without a modeled constructor or effect. -/
def silentRewardPools (unlocks : SilentRewardUnlocks) (templates : List CardInstance := []) :
    Except String StandardCombatRewardPools := do
  return { cards := (silentOrderedCards unlocks templates).map Prod.fst, potions := ← silentRewardPotions unlocks }

/-- Already revealed account epochs, not choices or future random outcomes. -/
structure SilentNativeUnlocks where
  rewards : SilentRewardUnlocks := {}
  colorless : ColorlessShopUnlocks := {}
  relics : SilentRelicUnlocks := {}
  deriving Repr, DecidableEq

def silentMerchantRelicRules (u : SilentRelicUnlocks) (totalFloors : Nat) : List MerchantRelicRule :=
  let (shared, character) := unlockedSilentRelics u
  (shared ++ character).filterMap
    fun (id, rarity, _, inShop, lateBanned) =>
      (nativeMerchantRelicPrice rarity).map fun price =>
        ⟨ModelId.mkRelic id, price, !(lateBanned && totalFloors ≥ 41), inShop⟩

def silentMerchantPools (u : SilentNativeUnlocks) (totalFloors : Nat) : Except String StandardMerchantPools := do
  let potions ← silentRewardPotions u.rewards
  return {
    colored := (silentOrderedCards u.rewards).map fun (candidate, kind) => ⟨candidate, kind⟩
    colorless := colorlessShopCards u.colorless
    potions
    relicRules := silentMerchantRelicRules u.relics totalFloors }

def silentCharacterPoolSpec (u : SilentNativeUnlocks) : Except String CharacterPoolSpec := do
  let potions ← silentRewardPotions u.rewards
  let (shared, character) := unlockedSilentRelics u.relics
  let toNativeRow := fun (id, rarity, _, inShop, lateBanned) => ({ id, rarity, inShop, lateBanned } : NativeRelicRow)
  return {
    characterId := silentCharacterId
    label := "Silent"
    coloredCards := (silentOrderedCards u.rewards).map fun (candidate, kind) => ⟨candidate, kind⟩
    colorlessCards := colorlessShopCards u.colorless
    potions
    sharedRelics := shared.map toNativeRow
    classRelics := character.map toNativeRow }

def silentPoolData : CharacterPoolData :=
  { characterId := silentCharacterId
    label := "Silent"
    startingHp := silentStartingHp
    startingGold := silentStartingGold
    startingRelics := silentStartingRelics
    startingDeckEntries := silentStartingDeckEntries
    relicPoolRows := silentRelicPoolRows
    rewardCardRows := silentRewardCardRows
    classPotionRows := silentClassPotionRows }

def silentTemplate : CharacterTemplate SilentNativeUnlocks :=
  { characterId := silentCharacterId
    label := "Silent"
    startingHp := silentStartingHp
    startingGold := silentStartingGold
    startingRelics := silentStartingRelics
    startingDeckEntries := silentStartingDeckEntries
    poolSpec := silentCharacterPoolSpec }

end Sts2Model.Content

/-- Initialize new ordinary Silent pools and relic grab bags via `Expedition.initializeNativeRunPools`. -/
def Sts2Model.Run.Expedition.initializeSilentNativePools (s : Sts2Model.Run.Expedition)
    (unlocks : Sts2Model.Content.SilentNativeUnlocks) : Except String Sts2Model.Run.Expedition := do
  let spec ← Sts2Model.Content.silentCharacterPoolSpec unlocks
  s.initializeNativeRunPools spec
