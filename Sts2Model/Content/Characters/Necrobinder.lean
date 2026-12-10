/-
  Necrobinder character definition: starter metadata, unlock profiles, class relic/card/potion
  pools, `CharacterPoolData`, `CharacterTemplate`, and `Expedition.initializeNecrobinderNativePools`.
-/
import Sts2Model.Content.Characters.SharedPools

namespace Sts2Model.Content

open Sts2Model.Core Sts2Model.Model Sts2Model.Run

def necrobinderCharacterId : ModelId := ModelId.mkCharacter "NECROBINDER"
def necrobinderStartingHp : Nat := 66
def necrobinderStartingGold : Nat := 99
def necrobinderBaseOrbSlots : Nat := 0
def necrobinderBaseArrowSlots : Nat := 0
def necrobinderStartingRelics : List ModelId := [ModelId.mkRelic "BOUND_PHYLACTERY"]
def necrobinderStartingDeckEntries : List String :=
  List.replicate 4 "STRIKE_NECROBINDER" ++ List.replicate 4 "DEFEND_NECROBINDER" ++ ["BODYGUARD"] ++ ["UNLEASH"]

/-- Relic ID, rarity, required epoch bit (0 if ungated), shop eligibility, and solo floor ≥41 ban. -/
def necrobinderRelicPoolRows : List RelicPoolRow := [
  ("BIG_HAT", .rare, 64, true, false),
  ("BONE_FLUTE", .common, 32, true, false),
  ("BOOK_REPAIR_KNIFE", .uncommon, 32, true, false),
  ("BOOKMARK", .rare, 64, true, false),
  ("BOUND_PHYLACTERY", .starter, 0, true, false),
  ("FUNERARY_MASK", .uncommon, 32, true, false),
  ("IVORY_TILE", .rare, 64, true, false),
  ("UNDYING_SIGIL", .shop, 0, true, false),
]

/-- Card ID, type, original rarity, unlock bit (0 if ungated), and MultiplayerOnly. -/
def necrobinderRewardCardRows : List (String × CardType × CardRarity × Nat × Bool) := [
  ("AFTERLIFE", .skill, .common, 4, false),
  ("BANSHEES_CRY", .attack, .rare, 8, false),
  ("BLIGHT_STRIKE", .attack, .common, 0, false),
  ("BODYGUARD", .skill, .basic, 0, false),
  ("BONE_SHARDS", .attack, .uncommon, 0, false),
  ("BORROWED_TIME", .skill, .uncommon, 0, false),
  ("BURY", .attack, .uncommon, 0, false),
  ("CACOPHONY", .power, .rare, 0, true),
  ("CALCIFY", .power, .uncommon, 4, false),
  ("CALL_OF_THE_VOID", .power, .rare, 0, false),
  ("CAPTURE_SPIRIT", .skill, .uncommon, 0, false),
  ("CLEANSE", .skill, .uncommon, 0, false),
  ("COUNTDOWN", .power, .uncommon, 1, false),
  ("DANSE_MACABRE", .power, .uncommon, 0, false),
  ("DEATH_MARCH", .attack, .uncommon, 0, false),
  ("DEATHBRINGER", .skill, .uncommon, 0, false),
  ("DEATHS_DOOR", .skill, .uncommon, 0, false),
  ("DEBILITATE", .attack, .uncommon, 0, false),
  ("DEFEND_NECROBINDER", .skill, .basic, 0, false),
  ("DEFILE", .attack, .common, 0, false),
  ("DEFY", .skill, .common, 0, false),
  ("DELAY", .skill, .uncommon, 0, false),
  ("DEMESNE", .power, .rare, 0, false),
  ("DEVOUR_LIFE", .power, .rare, 0, false),
  ("DIRGE", .skill, .uncommon, 0, false),
  ("DRAIN_POWER", .attack, .common, 0, false),
  ("DREDGE", .skill, .uncommon, 0, false),
  ("EIDOLON", .skill, .rare, 0, false),
  ("END_OF_DAYS", .skill, .rare, 0, false),
  ("ENFEEBLING_TOUCH", .skill, .uncommon, 0, false),
  ("ERADICATE", .attack, .rare, 0, false),
  ("FEAR", .attack, .common, 0, false),
  ("FETCH", .attack, .uncommon, 0, false),
  ("FLATTEN", .attack, .common, 0, false),
  ("FORBIDDEN_GRIMOIRE", .power, .ancient, 0, false),
  ("FRIENDSHIP", .power, .uncommon, 0, false),
  ("GLIMPSE_BEYOND", .skill, .rare, 0, true),
  ("GRAVE_WARDEN", .skill, .common, 0, false),
  ("GRAVEBLAST", .attack, .common, 0, false),
  ("HANG", .attack, .rare, 0, false),
  ("HAUNT", .power, .uncommon, 0, false),
  ("HIGH_FIVE", .attack, .uncommon, 0, false),
  ("INVOKE", .skill, .common, 0, false),
  ("LEGION_OF_BONE", .skill, .uncommon, 0, true),
  ("LETHALITY", .power, .uncommon, 0, false),
  ("MELANCHOLY", .skill, .uncommon, 0, false),
  ("MISERY", .attack, .rare, 0, false),
  ("NECRO_MASTERY", .power, .rare, 0, false),
  ("NEGATIVE_PULSE", .skill, .common, 0, false),
  ("NEUROSURGE", .power, .rare, 0, false),
  ("NO_ESCAPE", .skill, .uncommon, 0, false),
  ("OBLIVION", .skill, .rare, 1, false),
  ("PAGESTORM", .power, .uncommon, 0, false),
  ("PARSE", .skill, .uncommon, 0, false),
  ("POKE", .attack, .common, 0, false),
  ("PROTECTOR", .attack, .ancient, 0, false),
  ("PULL_AGGRO", .skill, .common, 0, false),
  ("PULL_FROM_BELOW", .attack, .uncommon, 0, false),
  ("PUTREFY", .skill, .uncommon, 0, false),
  ("RATTLE", .attack, .uncommon, 0, false),
  ("REANIMATE", .skill, .rare, 0, false),
  ("REAP", .attack, .common, 0, false),
  ("REAPER_FORM", .power, .rare, 0, false),
  ("REAVE", .attack, .common, 0, false),
  ("RIGHT_HAND_HAND", .attack, .uncommon, 0, false),
  ("SACRIFICE", .skill, .rare, 4, false),
  ("SCOURGE", .skill, .common, 1, false),
  ("SCULPTING_STRIKE", .attack, .common, 8, false),
  ("SEANCE", .skill, .rare, 0, false),
  ("SENTRY_MODE", .power, .rare, 0, false),
  ("SEVERANCE", .attack, .uncommon, 0, false),
  ("SHARED_FATE", .skill, .rare, 0, false),
  ("SHROUD", .power, .uncommon, 0, false),
  ("SIC_EM", .attack, .uncommon, 0, false),
  ("SLEIGHT_OF_FLESH", .power, .uncommon, 0, false),
  ("SNAP", .attack, .common, 0, false),
  ("SOUL_STORM", .attack, .rare, 0, false),
  ("SOULBOUND", .power, .uncommon, 0, true),
  ("SOW", .attack, .common, 0, false),
  ("SPIRIT_OF_ASH", .power, .rare, 0, false),
  ("SPUR", .skill, .uncommon, 0, false),
  ("SQUEEZE", .attack, .rare, 0, false),
  ("STRIKE_NECROBINDER", .attack, .basic, 0, false),
  ("THE_SCYTHE", .attack, .rare, 0, false),
  ("TIMES_UP", .attack, .rare, 0, false),
  ("TRANSFIGURE", .skill, .rare, 0, false),
  ("UNDEATH", .skill, .rare, 0, false),
  ("UNDERWORLD", .skill, .uncommon, 0, true),
  ("UNLEASH", .attack, .basic, 0, false),
  ("VEILPIERCER", .attack, .uncommon, 8, false),
  ("WISP", .skill, .common, 0, false),
]

/-- Necrobinder-exclusive potion rows in native order. -/
def necrobinderClassPotionRows : List (String × String × Nat) := [
  ("POTION_OF_DOOM", "common", 2),
  ("POT_OF_GHOULS", "rare", 2),
  ("BONE_BREW", "uncommon", 2),
]

/-- Full native potion pool order: Necrobinder's three class potions followed by the shared pool. -/
def necrobinderRewardPotionRows : List (String × String × Nat) :=
  necrobinderClassPotionRows ++ sharedRewardPotionRows

/-- The potion pool begins with the character's three potions, then the shared pool. -/
theorem necrobinderPotionPool_nativeOrder :
    (necrobinderRewardPotionRows.take 3).map (·.1) = ["POTION_OF_DOOM", "POT_OF_GHOULS", "BONE_BREW"] := by decide

def necrobinderPoolData : CharacterPoolData :=
  { characterId := necrobinderCharacterId
    label := "Necrobinder"
    startingHp := necrobinderStartingHp
    startingGold := necrobinderStartingGold
    baseOrbSlots := necrobinderBaseOrbSlots
    baseArrowSlots := necrobinderBaseArrowSlots
    startingRelics := necrobinderStartingRelics
    startingDeckEntries := necrobinderStartingDeckEntries
    relicPoolRows := necrobinderRelicPoolRows
    rewardCardRows := necrobinderRewardCardRows
    classPotionRows := necrobinderClassPotionRows }

def necrobinderTemplate : CharacterTemplate CharacterNativeUnlocks :=
  necrobinderPoolData.toTemplate

end Sts2Model.Content

/-- Initialize new ordinary Necrobinder pools and relic grab bags via `Expedition.initializeNativeRunPools`. -/
def Sts2Model.Run.Expedition.initializeNecrobinderNativePools (s : Sts2Model.Run.Expedition)
    (unlocks : Sts2Model.Content.CharacterNativeUnlocks) : Except String Sts2Model.Run.Expedition :=
  s.initializeCharacterNativePools Sts2Model.Content.necrobinderPoolData unlocks
