/-
  Regent character definition: starter metadata, unlock profiles, class relic/card/potion
  pools, `CharacterPoolData`, `CharacterTemplate`, and `Expedition.initializeRegentNativePools`.
-/
import Sts2Model.Content.Characters.SharedPools

namespace Sts2Model.Content

open Sts2Model.Core Sts2Model.Model Sts2Model.Run

def regentCharacterId : ModelId := ModelId.mkCharacter "REGENT"
def regentStartingHp : Nat := 75
def regentStartingGold : Nat := 99
def regentBaseOrbSlots : Nat := 0
def regentBaseArrowSlots : Nat := 0
def regentStartingRelics : List ModelId := [ModelId.mkRelic "DIVINE_RIGHT"]
def regentStartingDeckEntries : List String :=
  List.replicate 4 "STRIKE_REGENT" ++ List.replicate 4 "DEFEND_REGENT" ++ ["FALLING_STAR"] ++ ["VENERATE"]

/-- Relic ID, rarity, required epoch bit (0 if ungated), shop eligibility, and solo floor ≥41 ban. -/
def regentRelicPoolRows : List RelicPoolRow := [
  ("DIVINE_RIGHT", .starter, 0, true, false),
  ("FENCING_MANUAL", .common, 32, true, false),
  ("GALACTIC_DUST", .uncommon, 32, true, false),
  ("LUNAR_PASTRY", .rare, 32, true, false),
  ("MINI_REGENT", .rare, 64, true, false),
  ("ORANGE_DOUGH", .rare, 64, true, false),
  ("REGALITE", .uncommon, 64, true, false),
  ("VITRUVIAN_MINION", .shop, 0, true, false),
]

/-- Card ID, type, original rarity, unlock bit (0 if ungated), and MultiplayerOnly. -/
def regentRewardCardRows : List (String × CardType × CardRarity × Nat × Bool) := [
  ("ALIGNMENT", .skill, .uncommon, 0, false),
  ("ARSENAL", .power, .rare, 4, false),
  ("ASTRAL_PULSE", .attack, .common, 0, false),
  ("BEAT_INTO_SHAPE", .attack, .rare, 0, false),
  ("BEGONE", .skill, .common, 4, false),
  ("BIG_BANG", .skill, .rare, 0, false),
  ("BLACK_HOLE", .power, .uncommon, 0, false),
  ("BOMBARDMENT", .attack, .rare, 0, false),
  ("BULWARK", .skill, .uncommon, 0, false),
  ("BUNDLE_OF_JOY", .skill, .rare, 0, false),
  ("CELESTIAL_MIGHT", .attack, .common, 0, false),
  ("CHARGE", .skill, .uncommon, 0, false),
  ("CHILD_OF_THE_STARS", .power, .uncommon, 0, false),
  ("CLOAK_OF_STARS", .skill, .common, 0, false),
  ("COLLISION_COURSE", .attack, .common, 0, false),
  ("COMET", .attack, .rare, 0, false),
  ("CONQUEROR", .skill, .uncommon, 0, false),
  ("CONSTELLATION", .skill, .uncommon, 0, true),
  ("CONVERGENCE", .skill, .uncommon, 0, false),
  ("COSMIC_INDIFFERENCE", .skill, .common, 0, false),
  ("CRASH_LANDING", .attack, .rare, 0, false),
  ("CRESCENT_SPEAR", .attack, .common, 0, false),
  ("CRUSH_UNDER", .attack, .common, 0, false),
  ("DECISIONS_DECISIONS", .skill, .rare, 0, false),
  ("DEFEND_REGENT", .skill, .basic, 0, false),
  ("DEVASTATE", .attack, .uncommon, 0, false),
  ("DYING_STAR", .attack, .rare, 0, false),
  ("FALLING_STAR", .attack, .basic, 0, false),
  ("FOREGONE_CONCLUSION", .skill, .rare, 0, false),
  ("FURNACE", .power, .uncommon, 1, false),
  ("GAMMA_BLAST", .attack, .uncommon, 0, false),
  ("GATHER_LIGHT", .skill, .common, 0, false),
  ("GENESIS", .power, .rare, 0, false),
  ("GLIMMER", .skill, .uncommon, 0, false),
  ("GLITTERSTREAM", .skill, .common, 0, false),
  ("GLOW", .skill, .common, 0, false),
  ("GUARDS", .skill, .rare, 0, false),
  ("GUIDING_STAR", .attack, .common, 0, false),
  ("HAMMER_TIME", .power, .rare, 0, true),
  ("HEAVENLY_DRILL", .attack, .rare, 8, false),
  ("HEGEMONY", .attack, .uncommon, 0, false),
  ("HEIRLOOM_HAMMER", .attack, .rare, 0, false),
  ("HIDDEN_CACHE", .skill, .common, 0, false),
  ("I_AM_INVINCIBLE", .skill, .rare, 0, false),
  ("KINGLY_KICK", .attack, .uncommon, 0, false),
  ("KINGLY_PUNCH", .attack, .uncommon, 0, false),
  ("KNOCKOUT_BLOW", .attack, .uncommon, 0, false),
  ("KNOW_THY_PLACE", .skill, .common, 0, false),
  ("LARGESSE", .skill, .uncommon, 0, true),
  ("LUNAR_BLAST", .attack, .uncommon, 8, false),
  ("MAKE_IT_SO", .attack, .rare, 0, false),
  ("MANIFEST_AUTHORITY", .skill, .uncommon, 0, false),
  ("METEOR_SHOWER", .attack, .ancient, 0, false),
  ("MONARCHS_GAZE", .power, .rare, 0, false),
  ("MONOLOGUE", .skill, .uncommon, 0, false),
  ("NEUTRON_AEGIS", .power, .rare, 0, false),
  ("ORBIT", .power, .uncommon, 0, false),
  ("PALE_BLUE_DOT", .power, .uncommon, 0, false),
  ("PARRY", .power, .uncommon, 0, false),
  ("PARTICLE_WALL", .skill, .uncommon, 0, false),
  ("PATTER", .skill, .common, 8, false),
  ("PHOTON_CUT", .attack, .common, 0, false),
  ("PLOT", .skill, .uncommon, 0, true),
  ("PILLAR_OF_CREATION", .power, .uncommon, 0, false),
  ("PROPHESIZE", .skill, .uncommon, 0, false),
  ("QUASAR", .skill, .uncommon, 0, false),
  ("RADIATE", .attack, .uncommon, 0, false),
  ("REFINE_BLADE", .skill, .common, 0, false),
  ("REFLECT", .skill, .uncommon, 0, false),
  ("RESONANCE", .skill, .uncommon, 0, false),
  ("ROYAL_GAMBLE", .skill, .uncommon, 0, false),
  ("ROYALTIES", .power, .rare, 0, false),
  ("SEEKING_EDGE", .power, .rare, 0, false),
  ("SEVEN_STARS", .attack, .rare, 0, false),
  ("SHINING_STRIKE", .attack, .uncommon, 0, false),
  ("SOLAR_STRIKE", .attack, .common, 0, false),
  ("SPECTRUM_SHIFT", .power, .uncommon, 0, false),
  ("SPOILS_OF_BATTLE", .skill, .common, 1, false),
  ("STARDUST", .attack, .uncommon, 0, false),
  ("STRIKE_REGENT", .attack, .basic, 0, false),
  ("SUMMON_FORTH", .skill, .uncommon, 0, false),
  ("SUPERMASSIVE", .attack, .uncommon, 4, false),
  ("SWORD_SAGE", .power, .rare, 1, false),
  ("TERRAFORMING", .skill, .uncommon, 0, false),
  ("THE_SEALED_THRONE", .power, .ancient, 0, false),
  ("THE_SMITH", .skill, .rare, 0, false),
  ("TUTOR", .skill, .rare, 0, true),
  ("TYRANNY", .power, .rare, 0, false),
  ("VENERATE", .skill, .basic, 0, false),
  ("VOID_FORM", .power, .rare, 0, false),
  ("WROUGHT_IN_WAR", .attack, .common, 0, false),
]

/-- Regent-exclusive potion rows in native order. -/
def regentClassPotionRows : List (String × String × Nat) := [
  ("STAR_POTION", "common", 2),
  ("COSMIC_CONCOCTION", "rare", 2),
  ("KINGS_COURAGE", "uncommon", 2),
]

/-- Full native potion pool order: Regent's three class potions followed by the shared pool. -/
def regentRewardPotionRows : List (String × String × Nat) :=
  regentClassPotionRows ++ sharedRewardPotionRows

/-- The potion pool begins with the character's three potions, then the shared pool. -/
theorem regentPotionPool_nativeOrder :
    (regentRewardPotionRows.take 3).map (·.1) = ["STAR_POTION", "COSMIC_CONCOCTION", "KINGS_COURAGE"] := by decide

def regentPoolData : CharacterPoolData :=
  { characterId := regentCharacterId
    label := "Regent"
    startingHp := regentStartingHp
    startingGold := regentStartingGold
    baseOrbSlots := regentBaseOrbSlots
    baseArrowSlots := regentBaseArrowSlots
    startingRelics := regentStartingRelics
    startingDeckEntries := regentStartingDeckEntries
    relicPoolRows := regentRelicPoolRows
    rewardCardRows := regentRewardCardRows
    classPotionRows := regentClassPotionRows }

def regentTemplate : CharacterTemplate CharacterNativeUnlocks :=
  regentPoolData.toTemplate

end Sts2Model.Content

/-- Initialize new ordinary Regent pools and relic grab bags via `Expedition.initializeNativeRunPools`. -/
def Sts2Model.Run.Expedition.initializeRegentNativePools (s : Sts2Model.Run.Expedition)
    (unlocks : Sts2Model.Content.CharacterNativeUnlocks) : Except String Sts2Model.Run.Expedition :=
  s.initializeCharacterNativePools Sts2Model.Content.regentPoolData unlocks
