/-
  Ironclad character definition: starter metadata, unlock profiles, class relic/card/potion
  pools, `CharacterPoolData`, `CharacterTemplate`, and `Expedition.initializeIroncladNativePools`.
-/
import Sts2Model.Content.Characters.SharedPools

namespace Sts2Model.Content

open Sts2Model.Core Sts2Model.Model Sts2Model.Run

def ironcladCharacterId : ModelId := ModelId.mkCharacter "IRONCLAD"
def ironcladStartingHp : Nat := 80
def ironcladStartingGold : Nat := 99
def ironcladBaseOrbSlots : Nat := 0
def ironcladBaseArrowSlots : Nat := 0
def ironcladStartingRelics : List ModelId := [ModelId.mkRelic "BURNING_BLOOD"]
def ironcladStartingDeckEntries : List String :=
  List.replicate 5 "STRIKE_IRONCLAD" ++ List.replicate 4 "DEFEND_IRONCLAD" ++ ["BASH"]

/-- Relic ID, rarity, required epoch bit (0 if ungated), shop eligibility, and solo floor ≥41 ban. -/
def ironcladRelicPoolRows : List RelicPoolRow := [
  ("BRIMSTONE", .shop, 0, true, false),
  ("BURNING_BLOOD", .starter, 0, true, false),
  ("CHARONS_ASHES", .rare, 64, true, false),
  ("DEMON_TONGUE", .rare, 64, true, false),
  ("PAPER_PHROG", .uncommon, 32, true, false),
  ("RED_SKULL", .common, 32, true, false),
  ("RUINED_HELMET", .rare, 32, true, false),
  ("SELF_FORMING_CLAY", .uncommon, 64, true, false),
]

/-- Card ID, type, original rarity, unlock bit (0 if ungated), and MultiplayerOnly. -/
def ironcladRewardCardRows : List (String × CardType × CardRarity × Nat × Bool) := [
  ("AGGRESSION", .power, .rare, 0, false),
  ("ANGER", .attack, .common, 0, false),
  ("ARMAMENTS", .skill, .common, 0, false),
  ("ASHEN_STRIKE", .attack, .uncommon, 0, false),
  ("BARRICADE", .power, .rare, 0, false),
  ("BASH", .attack, .basic, 0, false),
  ("BATTLE_TRANCE", .skill, .uncommon, 0, false),
  ("BLAZE", .skill, .uncommon, 0, true),
  ("BLOOD_WALL", .skill, .common, 8, false),
  ("BLOODLETTING", .skill, .uncommon, 0, false),
  ("BLUDGEON", .attack, .uncommon, 0, false),
  ("BODY_SLAM", .attack, .common, 0, false),
  ("BRAND", .skill, .rare, 0, false),
  ("BREAK", .attack, .ancient, 0, false),
  ("BREAKTHROUGH", .attack, .common, 0, false),
  ("BULLY", .attack, .uncommon, 0, false),
  ("BURNING_PACT", .skill, .uncommon, 0, false),
  ("CASCADE", .skill, .rare, 0, false),
  ("CINDER", .attack, .common, 4, false),
  ("COLOSSUS", .skill, .uncommon, 0, false),
  ("CONFLAGRATION", .attack, .rare, 0, false),
  ("CORRUPTION", .power, .ancient, 0, false),
  ("CRIMSON_MANTLE", .power, .rare, 0, false),
  ("CRUELTY", .power, .uncommon, 1, false),
  ("DARK_EMBRACE", .power, .rare, 0, false),
  ("DEFEND_IRONCLAD", .skill, .basic, 0, false),
  ("DEMON_FORM", .power, .rare, 0, false),
  ("DEMONIC_SHIELD", .skill, .uncommon, 0, true),
  ("DISMANTLE", .attack, .uncommon, 0, false),
  ("DOMINATE", .skill, .rare, 1, false),
  ("DRUM_OF_BATTLE", .skill, .uncommon, 4, false),
  ("EVIL_EYE", .skill, .uncommon, 0, false),
  ("EXPECT_A_FIGHT", .skill, .uncommon, 0, false),
  ("FEED", .attack, .rare, 0, false),
  ("FEEL_NO_PAIN", .power, .uncommon, 0, false),
  ("FIEND_FIRE", .attack, .rare, 0, false),
  ("FIGHT_ME", .attack, .uncommon, 0, false),
  ("FLAME_BARRIER", .skill, .uncommon, 0, false),
  ("FORGOTTEN_RITUAL", .skill, .uncommon, 0, false),
  ("HAVOC", .skill, .common, 0, false),
  ("HEADBUTT", .attack, .common, 0, false),
  ("HELLRAISER", .power, .rare, 0, false),
  ("HEMOKINESIS", .attack, .uncommon, 0, false),
  ("HOWL_FROM_BEYOND", .attack, .uncommon, 0, false),
  ("IMPERVIOUS", .skill, .rare, 0, false),
  ("INFERNAL_BLADE", .skill, .uncommon, 0, false),
  ("INFERNO", .power, .uncommon, 8, false),
  ("INFLAME", .power, .uncommon, 0, false),
  ("IRON_WAVE", .attack, .common, 0, false),
  ("JUGGERNAUT", .power, .rare, 0, false),
  ("JUGGLING", .power, .uncommon, 0, false),
  ("MANGLE", .attack, .rare, 0, false),
  ("MIDNIGHT", .attack, .rare, 0, true),
  ("MOLTEN_FIST", .attack, .common, 1, false),
  ("NOT_YET", .skill, .rare, 0, false),
  ("OFFERING", .skill, .rare, 0, false),
  ("ONE_TWO_PUNCH", .skill, .rare, 0, false),
  ("OUTRAGE", .attack, .uncommon, 0, true),
  ("PACTS_END", .attack, .rare, 4, false),
  ("PERFECTED_STRIKE", .attack, .common, 0, false),
  ("PILLAGE", .attack, .uncommon, 0, false),
  ("POMMEL_STRIKE", .attack, .common, 0, false),
  ("PRIMAL_FORCE", .skill, .rare, 0, false),
  ("PYRE", .power, .rare, 0, false),
  ("RAGE", .skill, .uncommon, 0, false),
  ("RAMPAGE", .attack, .uncommon, 0, false),
  ("RUPTURE", .power, .uncommon, 0, false),
  ("SECOND_WIND", .skill, .uncommon, 0, false),
  ("SETUP_STRIKE", .attack, .common, 0, false),
  ("SHRUG_IT_OFF", .skill, .common, 0, false),
  ("SPITE", .attack, .uncommon, 0, false),
  ("STAMPEDE", .power, .uncommon, 0, false),
  ("STOKE", .skill, .rare, 0, false),
  ("STOMP", .attack, .uncommon, 0, false),
  ("STONE_ARMOR", .power, .uncommon, 0, false),
  ("STRIKE_IRONCLAD", .attack, .basic, 0, false),
  ("SWORD_BOOMERANG", .attack, .common, 0, false),
  ("TANK", .power, .rare, 0, true),
  ("TAUNT", .skill, .common, 0, false),
  ("TEAR_ASUNDER", .attack, .rare, 8, false),
  ("THRASH", .attack, .rare, 0, false),
  ("THUNDERCLAP", .attack, .common, 0, false),
  ("TREMBLE", .skill, .common, 0, false),
  ("TRUE_GRIT", .skill, .common, 0, false),
  ("TWIN_STRIKE", .attack, .common, 0, false),
  ("UNMOVABLE", .power, .rare, 0, false),
  ("UNRELENTING", .attack, .uncommon, 0, false),
  ("UPPERCUT", .attack, .uncommon, 0, false),
  ("VICIOUS", .power, .uncommon, 0, false),
  ("WHIRLWIND", .attack, .uncommon, 0, false),
]

/-- Ironclad-exclusive potion rows in native order. -/
def ironcladClassPotionRows : List (String × String × Nat) := [
  ("BLOOD_POTION", "common", 2),
  ("SOLDIERS_STEW", "rare", 2),
  ("ASHWATER", "uncommon", 2),
]

/-- Full native potion pool order: Ironclad's three class potions followed by the shared pool. -/
def ironcladRewardPotionRows : List (String × String × Nat) :=
  ironcladClassPotionRows ++ sharedRewardPotionRows

/-- The potion pool begins with the character's three potions, then the shared pool. -/
theorem ironcladPotionPool_nativeOrder :
    (ironcladRewardPotionRows.take 3).map (·.1) = ["BLOOD_POTION", "SOLDIERS_STEW", "ASHWATER"] := by decide

def ironcladPoolData : CharacterPoolData :=
  { characterId := ironcladCharacterId
    label := "Ironclad"
    startingHp := ironcladStartingHp
    startingGold := ironcladStartingGold
    baseOrbSlots := ironcladBaseOrbSlots
    baseArrowSlots := ironcladBaseArrowSlots
    startingRelics := ironcladStartingRelics
    startingDeckEntries := ironcladStartingDeckEntries
    relicPoolRows := ironcladRelicPoolRows
    rewardCardRows := ironcladRewardCardRows
    classPotionRows := ironcladClassPotionRows }

def ironcladTemplate : CharacterTemplate CharacterNativeUnlocks :=
  ironcladPoolData.toTemplate

end Sts2Model.Content

/-- Initialize new ordinary Ironclad pools and relic grab bags via `Expedition.initializeNativeRunPools`. -/
def Sts2Model.Run.Expedition.initializeIroncladNativePools (s : Sts2Model.Run.Expedition)
    (unlocks : Sts2Model.Content.CharacterNativeUnlocks) : Except String Sts2Model.Run.Expedition :=
  s.initializeCharacterNativePools Sts2Model.Content.ironcladPoolData unlocks
