/-
  Defect character definition: starter metadata, unlock profiles, class relic/card/potion
  pools, `CharacterPoolData`, `CharacterTemplate`, and `Expedition.initializeDefectNativePools`.
-/
import Sts2Model.Content.Characters.SharedPools

namespace Sts2Model.Content

open Sts2Model.Core Sts2Model.Model Sts2Model.Run

def defectCharacterId : ModelId := ModelId.mkCharacter "DEFECT"
def defectStartingHp : Nat := 75
def defectStartingGold : Nat := 99
def defectBaseOrbSlots : Nat := 3
def defectBaseArrowSlots : Nat := 0
def defectStartingRelics : List ModelId := [ModelId.mkRelic "CRACKED_CORE"]
def defectStartingDeckEntries : List String :=
  List.replicate 4 "STRIKE_DEFECT" ++ List.replicate 4 "DEFEND_DEFECT" ++ ["ZAP"] ++ ["DUALCAST"]

/-- Relic ID, rarity, required epoch bit (0 if ungated), shop eligibility, and solo floor ≥41 ban. -/
def defectRelicPoolRows : List RelicPoolRow := [
  ("CRACKED_CORE", .starter, 0, true, false),
  ("DATA_DISK", .common, 32, true, false),
  ("EMOTION_CHIP", .rare, 64, true, false),
  ("GOLD_PLATED_CABLES", .uncommon, 64, true, false),
  ("POWER_CELL", .rare, 64, true, false),
  ("METRONOME", .rare, 32, true, false),
  ("RUNIC_CAPACITOR", .shop, 0, true, false),
  ("SYMBIOTIC_VIRUS", .uncommon, 32, true, false),
]

/-- Card ID, type, original rarity, unlock bit (0 if ungated), and MultiplayerOnly. -/
def defectRewardCardRows : List (String × CardType × CardRarity × Nat × Bool) := [
  ("ADAPTIVE_STRIKE", .attack, .rare, 0, false),
  ("ALL_FOR_ONE", .attack, .rare, 0, false),
  ("BALL_LIGHTNING", .attack, .common, 0, false),
  ("BARRAGE", .attack, .common, 4, false),
  ("BEAM_CELL", .attack, .common, 0, false),
  ("BIASED_COGNITION", .power, .ancient, 0, false),
  ("BOOST_AWAY", .skill, .common, 0, false),
  ("BOOT_SEQUENCE", .skill, .uncommon, 0, false),
  ("BUFFER", .power, .rare, 0, false),
  ("BULK_UP", .power, .uncommon, 0, false),
  ("CAPACITOR", .power, .uncommon, 0, false),
  ("CHAOS", .skill, .uncommon, 0, false),
  ("CHARGE_BATTERY", .skill, .common, 0, false),
  ("CHILL", .skill, .uncommon, 0, false),
  ("CLAW", .attack, .common, 0, false),
  ("COLD_SNAP", .attack, .common, 0, false),
  ("COMPACT", .skill, .uncommon, 0, false),
  ("COMPILE_DRIVER", .attack, .common, 0, false),
  ("CONSUMING_SHADOW", .power, .rare, 1, false),
  ("COOLANT", .power, .rare, 0, false),
  ("COOLHEADED", .skill, .common, 0, false),
  ("CREATIVE_AI", .power, .rare, 0, false),
  ("DARKNESS", .skill, .uncommon, 0, false),
  ("DEFEND_DEFECT", .skill, .basic, 0, false),
  ("DEFRAGMENT", .power, .rare, 0, false),
  ("DOUBLE_ENERGY", .skill, .uncommon, 0, false),
  ("DUALCAST", .skill, .basic, 0, false),
  ("ECHO_FORM", .power, .rare, 0, false),
  ("ENERGY_SURGE", .skill, .uncommon, 0, true),
  ("FERAL", .power, .uncommon, 0, false),
  ("FIGHT_THROUGH", .skill, .uncommon, 0, false),
  ("FLAK_CANNON", .attack, .rare, 4, false),
  ("FOCUSED_STRIKE", .attack, .common, 0, false),
  ("FTL", .attack, .uncommon, 0, false),
  ("FUSION", .skill, .uncommon, 0, false),
  ("GENETIC_ALGORITHM", .skill, .rare, 0, false),
  ("GLACIER", .skill, .uncommon, 0, false),
  ("GLASSWORK", .skill, .uncommon, 0, false),
  ("GO_FOR_THE_EYES", .attack, .common, 0, false),
  ("GUNK_UP", .attack, .common, 0, false),
  ("HAILSTORM", .power, .uncommon, 0, false),
  ("HELIX_DRILL", .attack, .rare, 8, false),
  ("HIBERNATE", .skill, .uncommon, 0, true),
  ("HOLOGRAM", .skill, .common, 0, false),
  ("HOTFIX", .skill, .common, 0, false),
  ("HYPERBEAM", .attack, .rare, 0, false),
  ("ICE_LANCE", .attack, .rare, 0, false),
  ("IGNITION", .skill, .uncommon, 0, true),
  ("IMITATION_LEARNING", .skill, .rare, 0, true),
  ("ITERATION", .power, .uncommon, 0, false),
  ("LEAP", .skill, .common, 0, false),
  ("LIGHTNING_ROD", .skill, .common, 0, false),
  ("LOOP", .power, .uncommon, 1, false),
  ("MACHINE_LEARNING", .power, .rare, 0, false),
  ("METEOR_STRIKE", .attack, .rare, 0, false),
  ("MODDED", .skill, .rare, 0, false),
  ("MOMENTUM_STRIKE", .attack, .common, 0, false),
  ("MULTI_CAST", .skill, .rare, 0, false),
  ("NULL", .attack, .uncommon, 1, false),
  ("ONE_FOR_ALL", .power, .rare, 0, true),
  ("OVERCLOCK", .skill, .uncommon, 0, false),
  ("QUADCAST", .skill, .ancient, 0, false),
  ("RAINBOW", .skill, .rare, 0, false),
  ("REBOOT", .skill, .rare, 0, false),
  ("REFRACT", .attack, .uncommon, 0, false),
  ("ROCKET_PUNCH", .attack, .uncommon, 0, false),
  ("SCAVENGE", .skill, .uncommon, 8, false),
  ("SCRAPE", .attack, .uncommon, 0, false),
  ("SHADOW_SHIELD", .skill, .uncommon, 0, false),
  ("SHATTER", .attack, .rare, 0, false),
  ("SIGNAL_BOOST", .skill, .rare, 0, false),
  ("SKIM", .skill, .uncommon, 0, false),
  ("SMOKESTACK", .power, .uncommon, 4, false),
  ("SPINNER", .power, .rare, 0, false),
  ("STORM", .power, .uncommon, 0, false),
  ("STRIKE_DEFECT", .attack, .basic, 0, false),
  ("SUBROUTINE", .power, .uncommon, 0, false),
  ("SUNDER", .attack, .uncommon, 0, false),
  ("SUPERCRITICAL", .skill, .rare, 0, false),
  ("SWEEPING_BEAM", .attack, .common, 0, false),
  ("SYNCHRONIZE", .skill, .uncommon, 0, false),
  ("SYNTHESIS", .attack, .uncommon, 0, false),
  ("TEMPEST", .skill, .uncommon, 0, false),
  ("TESLA_COIL", .attack, .uncommon, 0, false),
  ("THUNDER", .power, .uncommon, 0, false),
  ("TRASH_TO_TREASURE", .power, .rare, 0, false),
  ("TURBO", .skill, .common, 8, false),
  ("UPROAR", .attack, .common, 0, false),
  ("VOLTAIC", .skill, .rare, 0, false),
  ("WHITE_NOISE", .skill, .uncommon, 0, false),
  ("ZAP", .skill, .basic, 0, false),
]

/-- Defect-exclusive potion rows in native order. -/
def defectClassPotionRows : List (String × String × Nat) := [
  ("FOCUS_POTION", "common", 2),
  ("ESSENCE_OF_DARKNESS", "rare", 2),
  ("POTION_OF_CAPACITY", "uncommon", 2),
]

/-- Full native potion pool order: Defect's three class potions followed by the shared pool. -/
def defectRewardPotionRows : List (String × String × Nat) :=
  defectClassPotionRows ++ sharedRewardPotionRows

/-- The potion pool begins with the character's three potions, then the shared pool. -/
theorem defectPotionPool_nativeOrder :
    (defectRewardPotionRows.take 3).map (·.1) = ["FOCUS_POTION", "ESSENCE_OF_DARKNESS", "POTION_OF_CAPACITY"] := by decide

def defectPoolData : CharacterPoolData :=
  { characterId := defectCharacterId
    label := "Defect"
    startingHp := defectStartingHp
    startingGold := defectStartingGold
    baseOrbSlots := defectBaseOrbSlots
    baseArrowSlots := defectBaseArrowSlots
    startingRelics := defectStartingRelics
    startingDeckEntries := defectStartingDeckEntries
    relicPoolRows := defectRelicPoolRows
    rewardCardRows := defectRewardCardRows
    classPotionRows := defectClassPotionRows }

def defectTemplate : CharacterTemplate CharacterNativeUnlocks :=
  defectPoolData.toTemplate

end Sts2Model.Content

/-- Initialize new ordinary Defect pools and relic grab bags via `Expedition.initializeNativeRunPools`. -/
def Sts2Model.Run.Expedition.initializeDefectNativePools (s : Sts2Model.Run.Expedition)
    (unlocks : Sts2Model.Content.CharacterNativeUnlocks) : Except String Sts2Model.Run.Expedition :=
  s.initializeCharacterNativePools Sts2Model.Content.defectPoolData unlocks
