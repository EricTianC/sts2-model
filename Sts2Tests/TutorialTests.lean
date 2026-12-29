import Sts2Model.Content.Encounters.Tutorial

namespace Sts2Tests.TutorialTests

open Sts2Model.Core Sts2Model.Run Sts2Model.Content

private def eligibility : Bool :=
  let fresh := tutorialRewards 0 [] ironcladCharacterId
  let chest : TutorialTable := { treasure := [.mkRelic "GORGET"] }
  fresh.treasure == chest.treasure &&
    tutorialRewards 0 ["IRONCLAD1_EPOCH", "neow_epoch"] ironcladCharacterId == fresh &&
    tutorialRewards 0 ["IRONCLAD1_EPOCH", "ACT2_B_EPOCH"] ironcladCharacterId == chest &&
    tutorialRewards 0 ["NEOW_EPOCH"] ironcladCharacterId == chest &&
    tutorialRewards 0 [] (.mkCharacter "SILENT") == chest &&
    tutorialRewards 1 [] ironcladCharacterId == {}

-- A new account cannot roll Blood Wall or Cinder, but the fixed offers
-- create both. Multiplayer changes the ordinary pool, not this player's rows.
private def lockedCards : Except String Bool := do
  let t := tutorialRewards 0 [] ironcladCharacterId
  for multiplayer in [false, true] do
    let spec ← ironcladPoolData.partyPoolSpec {} multiplayer
    let pool := spec.combatRewardPools.cards.map (·.modelId)
    if pool.contains (.mkCard "BLOOD_WALL") || pool.contains (.mkCard "CINDER") then return false
  return t.monsters[0]?.map (·.cards) == some [.mkCard "SETUP_STRIKE", .mkCard "TREMBLE", .mkCard "BLOOD_WALL"] &&
    t.monsters[2]? == some { cards := [.mkCard "IRON_WAVE", .mkCard "DISMANTLE", .mkCard "CINDER"],
                             potion := some (.mkPotion "FIRE_POTION") } &&
    t.elites.map (·.relic) == [some (.mkRelic "VAJRA"), some (.mkRelic "ORNAMENTAL_FAN")] &&
    t.bosses.head?.map (·.cards) == some [.mkCard "PRIMAL_FORCE", .mkCard "DEMON_FORM", .mkCard "THRASH"]

def allTutorialTests : List (String × Bool) :=
  [("tutorial_distinct_combat_and_chest_gates", eligibility),
   ("tutorial_fixed_offers_bypass_locked_pools", lockedCards.toOption == some true)]

end Sts2Tests.TutorialTests
