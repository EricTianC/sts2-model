import Sts2Model.Model.Modifier
import Sts2Model.Core.SortedList
import Sts2Model.Content.Characters.Ironclad

namespace Sts2Model.Content

open Sts2Model.Core Sts2Model.Run

/-- `UnlockState.cs:146–150,190–209` drops unknown IDs before counting epochs.
    `EpochModel.cs:233–372,413–416` and `Timeline.Epochs/*.cs` (literal Ids).
    In particular Ironclad has no character-unlock epoch. -/
private def validEpochIds : List String :=
  [ "ACT2_B_EPOCH", "ACT3_B_EPOCH", "BLITZ_EPOCH",
    "COLORLESS1_EPOCH", "COLORLESS2_EPOCH", "COLORLESS3_EPOCH", "COLORLESS4_EPOCH", "COLORLESS5_EPOCH",
    "CUSTOM_AND_SEEDS_EPOCH", "DAILY_RUN_EPOCH", "DARV_EPOCH",
    "DEFECT1_EPOCH", "DEFECT2_EPOCH", "DEFECT3_EPOCH", "DEFECT4_EPOCH", "DEFECT5_EPOCH", "DEFECT6_EPOCH", "DEFECT7_EPOCH",
    "DREAD_EPOCH", "EVENT1_EPOCH", "EVENT2_EPOCH", "EVENT3_EPOCH",
    "FOOL1_EPOCH", "FOOL2_EPOCH", "FOOL3_EPOCH", "FOOL4_EPOCH", "FOOL5_EPOCH", "FOOL6_EPOCH", "FOOL7_EPOCH",
    "IRONCLAD2_EPOCH", "IRONCLAD3_EPOCH", "IRONCLAD4_EPOCH", "IRONCLAD5_EPOCH", "IRONCLAD6_EPOCH", "IRONCLAD7_EPOCH",
    "NECROBINDER1_EPOCH", "NECROBINDER2_EPOCH", "NECROBINDER3_EPOCH", "NECROBINDER4_EPOCH",
    "NECROBINDER5_EPOCH", "NECROBINDER6_EPOCH", "NECROBINDER7_EPOCH", "NEOW_EPOCH", "OROBAS_EPOCH",
    "POTION1_EPOCH", "POTION2_EPOCH",
    "REGENT1_EPOCH", "REGENT2_EPOCH", "REGENT3_EPOCH", "REGENT4_EPOCH", "REGENT5_EPOCH", "REGENT6_EPOCH", "REGENT7_EPOCH",
    "RELIC1_EPOCH", "RELIC2_EPOCH", "RELIC3_EPOCH", "RELIC4_EPOCH", "RELIC5_EPOCH",
    "SILENT1_EPOCH", "SILENT2_EPOCH", "SILENT3_EPOCH", "SILENT4_EPOCH", "SILENT5_EPOCH", "SILENT6_EPOCH", "SILENT7_EPOCH",
    "UNDERDOCKS_EPOCH" ]

private theorem validEpochIds_catalog :
    validEpochIds.length = 66 ∧ isStrictlySorted validEpochIds = true := by decide

private def cards (a b c : String) : List ModelId := [.mkCard a, .mkCard b, .mkCard c]

/-- `RewardsSet.cs:259–393`. These are directly created cards, not draws from
    the player's unlocked pool. Elite relics are preferred only while in the
    player's grab bag. Monster rewards count points containing a monster room;
    elite and boss rewards count map point types, all across act boundaries. -/
private def firstOffers : TutorialTable :=
  { monsters :=
      [ { cards := cards "SETUP_STRIKE" "TREMBLE" "BLOOD_WALL" },
        { cards := cards "BREAKTHROUGH" "INFLAME" "ANGER" },
        { cards := cards "IRON_WAVE" "DISMANTLE" "CINDER", potion := some (.mkPotion "FIRE_POTION") },
        { cards := cards "STOMP" "SHRUG_IT_OFF" "ARMAMENTS" },
        { cards := cards "THUNDERCLAP" "SETUP_STRIKE" "RAGE", potion := some (.mkPotion "STRENGTH_POTION") },
        { cards := cards "BATTLE_TRANCE" "TRUE_GRIT" "UPPERCUT" },
        { cards := cards "BLOODLETTING" "WHIRLWIND" "TREMBLE", potion := some (.mkPotion "ENERGY_POTION") } ]
    elites :=
      [ { cards := cards "BLUDGEON" "PYRE" "EVIL_EYE", potion := some (.mkPotion "BLOCK_POTION"),
          relic := some (.mkRelic "VAJRA") },
        { cards := cards "PILLAGE" "RAMPAGE" "FLAME_BARRIER", relic := some (.mkRelic "ORNAMENTAL_FAN") } ]
    bosses := [{ cards := cards "PRIMAL_FORCE" "DEMON_FORM" "THRASH" }]
    treasure := [.mkRelic "GORGET"] }

/-- Account predicates are per player, even in a party. The first treasure
    candidate needs only zero runs. `TreasureRoomRelicSynchronizer.cs:129–145,
    449–458` checks solo play, room history and the personal bag at chest open,
    after the rarity roll; it does not use the combat character or epoch gates. -/
def tutorialRewards (runs : Nat) (epochs : List String) (character : ModelId) : TutorialTable :=
  if runs != 0 then {}
  else if character == ironcladCharacterId && !epochs.any validEpochIds.contains then firstOffers
  else { treasure := firstOffers.treasure }

/-- Check every fixed choice against the full class and shared catalogs, not
    against a particular player's unlocks. Repeats across offers are intended. -/
theorem tutorialRewards_valid :
    let t := tutorialRewards 0 [] ironcladCharacterId
    let offers := t.monsters ++ t.elites ++ t.bosses
    t.monsters.length = 7 ∧ t.elites.length = 2 ∧ t.bosses.length = 1 ∧
    offers.all (fun o => o.cards.length == 3 && decide o.cards.Nodup &&
      o.cards.all (fun id => ironcladRewardCardRows.any (fun row => id == .mkCard row.1))) = true ∧
    (offers.filterMap (·.potion)).all (fun id =>
      sharedRewardPotionRows.any (fun row => id == .mkPotion row.1)) = true ∧
    (t.treasure ++ offers.filterMap (·.relic)).all (fun id =>
      sharedRelicPoolRows.any (fun row => id == .mkRelic row.1)) = true := by decide

end Sts2Model.Content
