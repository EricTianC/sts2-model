/-
  Fool character definition: starter metadata, unlock profiles, class relic/card/potion
  pools, `CharacterPoolData`, `CharacterTemplate`, and `Expedition.initializeFoolNativePools`.
-/
import Sts2Model.Content.Characters.SharedPools

namespace Sts2Model.Content

open Sts2Model.Core Sts2Model.Model Sts2Model.Run

def foolCharacterId : ModelId := ModelId.mkCharacter "FOOL"
def foolStartingHp : Nat := 77
def foolStartingGold : Nat := 99
def foolBaseOrbSlots : Nat := 0
def foolBaseArrowSlots : Nat := 1
def foolStartingRelics : List ModelId := [ModelId.mkRelic "SONG_BOW"]
def foolStartingDeckEntries : List String :=
  List.replicate 5 "STRIKE_FOOL" ++ List.replicate 4 "DEFEND_FOOL" ++ ["FOOLISH_SHOT"]

/-- Relic ID, rarity, required epoch bit (0 if ungated), shop eligibility, and solo floor ≥41 ban. -/
def foolRelicPoolRows : List RelicPoolRow := [
  ("BIZARRE_LAMP", .shop, 0, true, false),
  ("CONDUCTORS_BATON", .rare, 64, true, false),
  ("EXERCISE_MAT", .common, 32, true, false),
  ("FERTILIZER", .rare, 32, true, false),
  ("OCARINA", .uncommon, 32, true, false),
  ("SONG_BOW", .starter, 0, true, false),
  ("TWINE", .rare, 64, true, false),
  ("WHITTLING_KNIFE", .uncommon, 64, true, false),
]

/-- Card ID, type, original rarity, unlock bit (0 if ungated), and MultiplayerOnly. -/
def foolRewardCardRows : List (String × CardType × CardRarity × Nat × Bool) := [
  ("ALL_IS_WELL", .power, .uncommon, 0, false),
  ("ANGUISH", .attack, .uncommon, 0, false),
  ("ARCHERY", .power, .rare, 0, false),
  ("ARROW_STAB", .attack, .common, 1, false),
  ("BLOSSOM_SHOT", .attack, .uncommon, 1, false),
  ("BLOT_OUT_THE_SKY", .skill, .uncommon, 0, false),
  ("BOUNCE", .skill, .rare, 0, false),
  ("BOW_SMACK", .attack, .common, 0, false),
  ("BRACE", .skill, .uncommon, 0, false),
  ("BRIGHTEN_UP", .skill, .rare, 0, false),
  ("CHO_BARBS", .skill, .common, 0, false),
  ("CHO_CHORUS", .skill, .rare, 0, false),
  ("CHO_FIRM", .skill, .common, 0, false),
  ("CHO_KI", .skill, .uncommon, 0, false),
  ("CHO_LIMBS", .skill, .uncommon, 4, false),
  ("CHO_READY", .skill, .common, 0, false),
  ("CODA", .attack, .rare, 0, false),
  ("COMPOST", .power, .uncommon, 0, true),
  ("COVERING_FIRE", .power, .rare, 0, true),
  ("DEEP_STRETCH", .skill, .common, 0, false),
  ("DEFEND_FOOL", .skill, .basic, 0, false),
  ("DISLIKE_YOU", .attack, .uncommon, 0, false),
  ("DIVINE_SHOT", .attack, .ancient, 0, false),
  ("ECSTASY", .power, .rare, 0, false),
  ("ENCORE", .skill, .rare, 0, false),
  ("ENNUI", .power, .rare, 8, false),
  ("ENRAPTURE", .skill, .uncommon, 0, true),
  ("ENSEMBLE", .skill, .rare, 0, true),
  ("EPIC_RETRIEVAL", .attack, .uncommon, 0, false),
  ("EXPLOSIVE_ARROWS", .power, .uncommon, 0, false),
  ("FLORESCENCE", .skill, .rare, 0, false),
  ("GROWTH", .skill, .uncommon, 8, false),
  ("HARMONIC_SHIELD", .skill, .uncommon, 0, false),
  ("HEAVY_SHOT", .attack, .uncommon, 0, false),
  ("HIDDEN_ROOTS", .power, .uncommon, 0, false),
  ("HOBBLING_SHOT", .attack, .uncommon, 0, false),
  ("HONING", .power, .rare, 0, false),
  ("JEST", .skill, .common, 0, false),
  ("KI_CHANT", .skill, .common, 0, false),
  ("KI_HOP", .attack, .common, 0, false),
  ("KI_REST", .skill, .uncommon, 0, false),
  ("KI_VERSE", .skill, .rare, 4, false),
  ("KI_WHIP", .attack, .common, 0, false),
  ("LOCKED_IN", .skill, .uncommon, 0, false),
  ("FOOLISH_SHOT", .attack, .basic, 0, false),
  ("LOST_LUTE", .power, .ancient, 0, false),
  ("LULLABY", .power, .rare, 0, false),
  ("MELODIC_SHOT", .attack, .rare, 0, false),
  ("MOTIF", .power, .rare, 0, false),
  ("MOURNING_BLOW", .attack, .common, 0, false),
  ("MYTHIC_FORM", .power, .rare, 0, false),
  ("NAIL", .attack, .rare, 0, false),
  ("NOCK", .skill, .common, 0, false),
  ("OPTIMISM", .skill, .rare, 0, false),
  ("PUNCH_OF_JOY", .attack, .uncommon, 0, false),
  ("QUICK_SHOT", .attack, .common, 0, false),
  ("QUIETUS", .skill, .rare, 0, false),
  ("QUIVER", .power, .uncommon, 1, false),
  ("RAIN_SHOT", .attack, .common, 0, false),
  ("TWIN_SHOT", .attack, .common, 0, false),
  ("RECALL", .skill, .common, 0, false),
  ("REPEAT_SHOT", .attack, .rare, 0, false),
  ("RHYTHM_STRIKE", .attack, .uncommon, 0, false),
  ("RUMMAGE", .skill, .uncommon, 0, false),
  ("SELF_DEPRECATE", .skill, .rare, 0, true),
  ("SERRATED_ARROWS", .power, .uncommon, 0, false),
  ("SHOW_OFF", .skill, .rare, 0, false),
  ("SIMPLETON", .power, .rare, 0, false),
  ("SKY_SHOT", .attack, .rare, 0, false),
  ("SONG_PATH", .power, .uncommon, 0, false),
  ("SORROWFUL_STRIKE", .attack, .common, 8, false),
  ("STEADY_CADENCE", .skill, .uncommon, 0, false),
  ("STRIKE_FOOL", .attack, .basic, 0, false),
  ("TIMBER", .attack, .uncommon, 0, false),
  ("TRICK_SHOT", .attack, .uncommon, 0, false),
  ("TUNE", .power, .uncommon, 0, false),
  ("UPROOT", .skill, .uncommon, 0, false),
  ("VIOLENT_CHORD", .power, .uncommon, 0, false),
  ("VITRIOL", .skill, .uncommon, 0, false),
  ("WAH_BLAST", .attack, .uncommon, 0, false),
  ("WAH_CHO", .attack, .uncommon, 0, false),
  ("WAH_CHO_KI", .attack, .rare, 0, false),
  ("WAH_HAMMER", .attack, .common, 0, false),
  ("WAH_KI", .attack, .uncommon, 0, false),
  ("WAH_SYMPHONY", .attack, .rare, 0, false),
  ("WAH_SWEEP", .attack, .common, 0, false),
  ("WAH_TOUCH", .attack, .common, 4, false),
  ("WHISTLING_ARROWS", .skill, .uncommon, 0, false),
  ("WREST", .skill, .uncommon, 0, false),
  ("YAH", .power, .rare, 0, false),
  ("YOGA", .skill, .uncommon, 0, true),
]

/-- Fool-exclusive potion rows in native order. -/
def foolClassPotionRows : List (String × String × Nat) := [
  ("PRECISION_POTION", "common", 2),
  ("BOTTLED_SONG", "uncommon", 2),
  ("CRYSTALLINE_EUPHORIA", "rare", 2),
]

/-- Full native potion pool order: Fool's three class potions followed by the shared pool. -/
def foolRewardPotionRows : List (String × String × Nat) :=
  foolClassPotionRows ++ sharedRewardPotionRows

/-- The potion pool begins with the character's three potions, then the shared pool. -/
theorem foolPotionPool_nativeOrder :
    (foolRewardPotionRows.take 3).map (·.1) = ["PRECISION_POTION", "BOTTLED_SONG", "CRYSTALLINE_EUPHORIA"] := by decide

def foolPoolData : CharacterPoolData :=
  { characterId := foolCharacterId
    label := "Fool"
    startingHp := foolStartingHp
    startingGold := foolStartingGold
    baseOrbSlots := foolBaseOrbSlots
    baseArrowSlots := foolBaseArrowSlots
    startingRelics := foolStartingRelics
    startingDeckEntries := foolStartingDeckEntries
    relicPoolRows := foolRelicPoolRows
    rewardCardRows := foolRewardCardRows
    classPotionRows := foolClassPotionRows }

def foolTemplate : CharacterTemplate CharacterNativeUnlocks :=
  foolPoolData.toTemplate

end Sts2Model.Content

/-- Initialize new ordinary Fool pools and relic grab bags via `Expedition.initializeNativeRunPools`. -/
def Sts2Model.Run.Expedition.initializeFoolNativePools (s : Sts2Model.Run.Expedition)
    (unlocks : Sts2Model.Content.CharacterNativeUnlocks) : Except String Sts2Model.Run.Expedition :=
  s.initializeCharacterNativePools Sts2Model.Content.foolPoolData unlocks
