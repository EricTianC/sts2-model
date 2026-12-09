/-
  Native source-witness regression tests consolidated from the legacy check scripts
  (CardUpgradeCatalog, CombatRngSeed, NativeMerchant, NativeRewards, PotionRewardOdds,
   RelicBag, RunRelics, SilentStartup) plus end-to-end replay fixtures.
-/
import Sts2Tests.VectorEval
import Sts2Tests.Fixtures.CardUpgradeCatalogFixture
import Sts2Tests.Fixtures.MerchantStockFixture
import Sts2Tests.Fixtures.NativeRewardRollFixture
import Sts2Tests.Fixtures.RunRelicsFixture
import Sts2Tests.Fixtures.SilentStartupFixture

namespace Sts2Tests.WitnessTests

open Sts2Tests.Fixtures

private def checkEval (label : String) (fn : String → Except String String) (input expected : String) :
    String × Bool :=
  (label, match fn input with | .ok out => out == expected | .error _ => false)

private def checkVec (label input expected : String) : String × Bool :=
  (label, Sts2Tests.VectorEval.evalLine input == expected)

private def cardUpgradeWitnesses : List (String × Bool) :=
  [ checkEval "witness_upgrade_melodic_shot" CardUpgradeCatalogFixture.evalLine "CARD_UPGRADE_SPEC\tMELODIC_SHOT" "1|energy:-1,damage:1"
  , checkEval "witness_upgrade_graveblast" CardUpgradeCatalogFixture.evalLine "CARD_UPGRADE_SPEC\tGRAVEBLAST" "1|damage:2,remove:exhaust"
  , checkEval "witness_upgrade_afterimage" CardUpgradeCatalogFixture.evalLine "CARD_UPGRADE_SPEC\tAFTERIMAGE" "1|add:innate"
  , checkEval "witness_upgrade_survivor" CardUpgradeCatalogFixture.evalLine "CARD_UPGRADE_SPEC\tSURVIVOR" "1|block:3"
  , checkEval "witness_upgrade_amnesia" CardUpgradeCatalogFixture.evalLine "CARD_UPGRADE_SPEC\tAMNESIA" "0|"
  , checkEval "witness_upgrade_acrobatics" CardUpgradeCatalogFixture.evalLine "CARD_UPGRADE_SPEC\tACROBATICS" "1|"
  , checkEval "witness_upgrade_dingy_dagger" CardUpgradeCatalogFixture.evalLine "CARD_UPGRADE_SPEC\tDINGY_DAGGER" "999999999|unsupported"
  , checkEval "witness_upgrade_missing" CardUpgradeCatalogFixture.evalLine "CARD_UPGRADE_SPEC\tMISSING_UPGRADE_ENTRY" "missing" ]

private def combatRngSeedWitnesses : List (String × Bool) :=
  [ checkVec "witness_combat_cost_seed_0" "COMBAT_COST_SEED\t0" "5056441935615883832"
  , checkVec "witness_combat_cost_seed_max" "COMBAT_COST_SEED\t18446744073709551615" "7434108189465028363"
  , checkVec "witness_native_run_streams_43_0" "NATIVE_RUN_STREAMS\t43\t0"
      ("4073764357126072168,8344910492570841741,10991702707054192975,11695514476721177597,16813918553209918911," ++
       "12050454585985099769,9570156349704413801,13382881241750029009,7221453795724210310,15509216512088253239," ++
       "17813226874495625624,1646269858960463929,4960161603395422227,15653193294529985873,13870520263632160082,8895438243808933539")
  , checkVec "witness_native_run_streams_max_0" "NATIVE_RUN_STREAMS\t18446744073709551615\t0"
      ("636285102499846322,9573656593572608976,17413586483987305469,1546367908083302671,8413490255946189228," ++
       "8528206454739807460,7434108189465028363,6562433443177916144,11814466004376938889,8226184297238922849," ++
       "6714299378321608767,5060137957332407167,9264759060106216580,1914220729777685180,11648254980999667822,15701756504415891831")
  , checkVec "witness_native_run_streams_max_1" "NATIVE_RUN_STREAMS\t18446744073709551615\t1"
      ("636285102499846322,9573656593572608976,17413586483987305469,1546367908083302671,8413490255946189228," ++
       "8528206454739807460,7434108189465028363,6562433443177916144,11814466004376938889,8226184297238922849," ++
       "6714299378321608767,5060137957332407167,10385144778748160861,14110772946349554713,14689845808807669512,8825349242005179549") ]

private def nativeMerchantWitnesses : List (String × Bool) :=
  [ checkEval "witness_merchant_twice_3175926989" MerchantStockFixture.evalLine
      "NATIVE_MERCHANT\ttwice\t43\t3175926989"
      ("DAGGER_THROW:51:0,BACKSTAB:75:0,ACROBATICS:72:0,ADRENALINE:151:0,AFTERIMAGE:73:1,FLASH_OF_STEEL:89:0,MASTER_OF_STRATEGY:177:0|" ++
       "WHITE_BEAST_STATUE:271,HAPPY_FLOWER:193,WING_CHARM:207|ENERGY_POTION:49,POISON_POTION:49,VULNERABLE_POTION:50|" ++
       "42|BAG_OF_PREPARATION;ORICHALCUM;MANGO,OLD_COIN;LAVA_LAMP~" ++
       "SLICE:48:0,BACKSTAB:38:1,BACKFLIP:48:0,ACROBATICS:73:0,ENVENOM:144:0,FLASH_OF_STEEL:84:0,HAND_OF_GREED:171:0|" ++
       "BAG_OF_PREPARATION:195,ORICHALCUM:236,LAVA_LAMP:201|LIQUID_BRONZE:75,POISON_POTION:48,VULNERABLE_POTION:49|" ++
       "84|-;-;MANGO,OLD_COIN;-")
  , checkEval "witness_merchant_twice_1053609165" MerchantStockFixture.evalLine
      "NATIVE_MERCHANT\ttwice\t43\t1053609165"
      ("DAGGER_THROW:51:0,DAGGER_SPRAY:50:0,ADRENALINE:143:0,DEADLY_POISON:50:0,AFTERIMAGE:73:1,FLASH_OF_STEEL:89:0,MASTER_OF_STRATEGY:177:0|" ++
       "WHITE_BEAST_STATUE:271,HAPPY_FLOWER:193,WING_CHARM:207|ENERGY_POTION:49,POISON_POTION:49,VULNERABLE_POTION:50|" ++
       "42|BAG_OF_PREPARATION;ORICHALCUM;MANGO,OLD_COIN;LAVA_LAMP~" ++
       "FLECHETTES:72:0,DAGGER_SPRAY:25:1,ACROBATICS:72:0,ADRENALINE:145:0,ENVENOM:144:0,FLASH_OF_STEEL:84:0,HAND_OF_GREED:171:0|" ++
       "BAG_OF_PREPARATION:195,ORICHALCUM:236,LAVA_LAMP:201|LIQUID_BRONZE:75,POISON_POTION:48,VULNERABLE_POTION:49|" ++
       "84|-;-;MANGO,OLD_COIN;-")
  , checkEval "witness_merchant_empty" MerchantStockFixture.evalLine
      "NATIVE_MERCHANT\tempty\t43\t3175926989"
      ("DAGGER_THROW:51:0,BACKSTAB:75:0,ACROBATICS:72:0,ADRENALINE:151:0,AFTERIMAGE:73:1,FLASH_OF_STEEL:89:0,MASTER_OF_STRATEGY:177:0|" ++
       "CIRCLET:1,CIRCLET:1,CIRCLET:1|ENERGY_POTION:49,POISON_POTION:49,VULNERABLE_POTION:50|42|-;-;-;-") ]

private def nativeRewardWitnesses : List (String × Bool) :=
  [ checkEval "witness_reward_43" NativeRewardRollFixture.evalLine
      "NATIVE_REWARD\tnativeRewards\t43\tm0,m0,f0,b0,m1,m2,z2"
      ("20:ENERGY_POTION:ACCELERANT,BOUNCING_FLASK,DEADLY_POISON:1050253722:3164854026:13|" ++
       "11:-:DEADLY_POISON,BACKFLIP,BOUNCING_FLASK:1053609165:1008981770:24|" ++
       "16:VULNERABLE_POTION:BACKFLIP,DEADLY_POISON,DAGGER_SPRAY:1053609165:1025758986:36|" ++
       "100:-:CORROSIVE_WAVE,ENVENOM,AFTERIMAGE:1056964608:3175926989:47|" ++
       "19:-:BOUNCING_FLASK,DAGGER_SPRAY,BUBBLE_BUBBLE:1058642330:3164854026:58|" ++
       "19:POWDERED_DEMISE:ACCELERANT,DEADLY_POISON+,DAGGER_SPRAY:1056964608:1008981770:71|" ++
       "-:-:-:1056964608:1008981770:71")
  , checkEval "witness_reward_0" NativeRewardRollFixture.evalLine
      "NATIVE_REWARD\tnativeRewards\t0\tf0,f0,m2,z2"
      ("16:BLOCK_POTION:BUBBLE_BUBBLE,BOUNCING_FLASK,DAGGER_SPRAY:1053609165:3164854026:12|" ++
       "19:BLOCK_POTION:DAGGER_SPRAY,ACCELERANT,BOUNCING_FLASK:1053609165:1008981770:24|" ++
       "12:BLOCK_POTION:BUBBLE_BUBBLE+,BACKFLIP,DAGGER_SPRAY:1050253722:1025758986:37|" ++
       "-:-:-:1050253722:1025758986:37")
  , checkEval "witness_reward_8" NativeRewardRollFixture.evalLine
      "NATIVE_REWARD\tnativeRewards\t8\tm0,m1,z2"
      ("17:POISON_POTION:BOUNCING_FLASK,DAGGER_SPRAY,BACKFLIP:1050253722:3164854026:13|" ++
       "13:FRUIT_JUICE:ACCELERANT+,BOUNCING_FLASK,BUBBLE_BUBBLE:1045220558:1008981770:26|" ++
       "-:-:-:1045220558:1008981770:26")
  , checkEval "witness_reward_43_thin" NativeRewardRollFixture.evalLine
      "NATIVE_REWARD\tnativeRewards\t43\tb1,z2\tthin"
      "100:ENERGY_POTION:ADRENALINE,DAGGER_SPRAY,DEADLY_POISON+:1050253722:3175926989:13|-:-:-:1050253722:3175926989:13"
  , checkEval "witness_reward_potion_edges" NativeRewardRollFixture.evalLine
      "NATIVE_REWARD\tnativePotionEdges\t1036831949,1036831950,1051931443,1051931444,1053609165,1057384037,1057384038"
      ("rare:1,1050253722:1,1050253722|uncommon:1,1050253722:1,1050253722|uncommon:1,1050253722:1,1050253722|" ++
       "common:1,1050253722:1,1050253722|common:0,1056964608:1,1050253722|common:0,1056964608:1,1050253722|" ++
       "common:0,1056964608:0,1056964608")
  , checkEval "witness_reward_upgrade_0_a" NativeRewardRollFixture.evalLine "NATIVE_REWARD\tnativeRewardUpgrade\t0\t276662197" "1,1"
  , checkEval "witness_reward_upgrade_0_b" NativeRewardRollFixture.evalLine "NATIVE_REWARD\tnativeRewardUpgrade\t0\t276662198" "0,0"
  , checkEval "witness_reward_upgrade_1_a" NativeRewardRollFixture.evalLine "NATIVE_REWARD\tnativeRewardUpgrade\t1\t1048576001" "1,0"
  , checkEval "witness_reward_upgrade_1_b" NativeRewardRollFixture.evalLine "NATIVE_REWARD\tnativeRewardUpgrade\t1\t1048576002" "0,0"
  , checkEval "witness_reward_upgrade_2_a" NativeRewardRollFixture.evalLine "NATIVE_REWARD\tnativeRewardUpgrade\t2\t1056964608" "1,0"
  , checkEval "witness_reward_upgrade_2_b" NativeRewardRollFixture.evalLine "NATIVE_REWARD\tnativeRewardUpgrade\t2\t1056964609" "0,0"
  , checkEval "witness_silent_pool_0" NativeRewardRollFixture.evalLine "NATIVE_REWARD\tsilentPool\t0" "77:3457340790297032316|39:14968911864033726827"
  , checkEval "witness_silent_pool_1" NativeRewardRollFixture.evalLine "NATIVE_REWARD\tsilentPool\t1" "80:11175295392803335105|39:14968911864033726827"
  , checkEval "witness_silent_pool_2" NativeRewardRollFixture.evalLine "NATIVE_REWARD\tsilentPool\t2" "77:3457340790297032316|42:765137078314967240"
  , checkEval "witness_silent_pool_4" NativeRewardRollFixture.evalLine "NATIVE_REWARD\tsilentPool\t4" "80:2977040549913288682|39:14968911864033726827"
  , checkEval "witness_silent_pool_8" NativeRewardRollFixture.evalLine "NATIVE_REWARD\tsilentPool\t8" "80:15293281761230296206|39:14968911864033726827"
  , checkEval "witness_silent_pool_16" NativeRewardRollFixture.evalLine "NATIVE_REWARD\tsilentPool\t16" "77:3457340790297032316|42:6207064623678041657"
  , checkEval "witness_silent_pool_32" NativeRewardRollFixture.evalLine "NATIVE_REWARD\tsilentPool\t32" "77:3457340790297032316|42:8934086380798127541"
  , checkEval "witness_silent_pool_63" NativeRewardRollFixture.evalLine "NATIVE_REWARD\tsilentPool\t63" "86:1830087646393283329|48:3118521594495099238"
  , checkEval "witness_silent_native_rewards_43_0" NativeRewardRollFixture.evalLine
      "NATIVE_REWARD\tsilentNativeRewards\t43\t0\tm0,m1,m2,z2"
      ("20:FIRE_POTION:BACKSTAB,FINISHER,RICOCHET:1050253722:3164854026:13|" ++
       "11:-:PREDATOR+,DEFLECT,HAZE+:1053609165:1008981770:24|" ++
       "15:-:PREPARED+,PIERCING_WAIL,MIRAGE+:1056964608:1025758986:35|" ++
       "-:-:-:1056964608:1025758986:35")
  , checkEval "witness_silent_native_rewards_43_63" NativeRewardRollFixture.evalLine
      "NATIVE_REWARD\tsilentNativeRewards\t43\t63\tm0,m1,m2,z2"
      ("20:EXPLOSIVE_AMPOULE:ACROBATICS,FLECHETTES,SLICE:1050253722:3164854026:13|" ++
       "11:-:PREPARED+,DEFLECT,HAZE+:1053609165:1008981770:24|" ++
       "15:-:RICOCHET+,POISONED_STAB,MEMENTO_MORI+:1056964608:1025758986:35|" ++
       "-:-:-:1056964608:1025758986:35")
  , checkEval "witness_silent_native_rewards_0_18" NativeRewardRollFixture.evalLine
      "NATIVE_REWARD\tsilentNativeRewards\t0\t18\tf0,b1,z2"
      ("16:COLORLESS_POTION:PRECISE_CUT,INFINITE_BLADES,DEADLY_POISON:1053609165:3164854026:12|" ++
       "100:-:WELL_LAID_PLANS,AFTERIMAGE,FAN_OF_KNIVES:1056964608:3175926989:23|" ++
       "-:-:-:1056964608:3175926989:23")
  , checkEval "witness_silent_native_rewards_max_63" NativeRewardRollFixture.evalLine
      "NATIVE_REWARD\tsilentNativeRewards\t18446744073709551615\t63\tm0,b1,m2,z2"
      ("20:-:NOXIOUS_FUMES,PREPARED,EXPOSE:1056964608:3164854026:11|" ++
       "100:-:SHADOWMELD,FAN_OF_KNIVES,ADRENALINE:1058642330:3175926989:22|" ++
       "14:EXPLOSIVE_AMPOULE:POISONED_STAB,LEADING_STRIKE,BLADE_DANCE+:1056964608:3164854026:35|" ++
       "-:-:-:1056964608:3164854026:35") ]

private def oddsAndBagWitnesses : List (String × Bool) :=
  [ checkVec "witness_potion_reward_odds_thresholds"
      "POTION_REWARD_ODDS\t1053609164,1053609165,1053609166,1057384037,1057384038,1057384039"
      ("1,1050253722:1,1050253722|0,1056964608:1,1050253722|0,1056964608:1,1050253722|" ++
       "0,1056964608:1,1050253722|0,1056964608:0,1056964608|0,1056964608:0,1056964608")
  , checkVec "witness_relic_bag_remove" "RELIC_BAG_REMOVE" "B,H,B;C;;D;E;F|A,B|A|B|E,F|B:B,H:D" ]

private def runRelicWitnesses : List (String × Bool) :=
  let deck := "1@-,2@-,7@-,3@-,4@-,5@-,6@-,8@SWIFT:2"
  let pickup := fun (entry outDeck : String) (gold : Nat) (shuffles : Bool) =>
    let rng := if shuffles then "8:9600361134598540522" else "7:12966619160104079557"
    s!"RING_OF_THE_SNAKE,{entry}|PAELS_BLOOD|{gold}|{rng}|{outDeck}"
  [ checkEval "witness_run_relic_obtain_claw" RunRelicsFixture.evalLine "RUN_RELICS\tobtain\tclaw"
      (pickup "PAELS_CLAW" "1@-,2@GOOPY:1!,7@-,3@GOOPY:1!,4@-,5@GOOPY:1!,6@-,8@SWIFT:2,9@GOOPY:1!" 69 false)
  , checkEval "witness_run_relic_obtain_bracelet" RunRelicsFixture.evalLine "RUN_RELICS\tobtain\tbracelet"
      (pickup "BEAUTIFUL_BRACELET" "1@SWIFT:2,2@-,7@-,3@SWIFT:2,4@SWIFT:2,5@SWIFT:2,6@-,8@SWIFT:2" 69 true)
  , checkEval "witness_run_relic_obtain_bracelet_empty" RunRelicsFixture.evalLine "RUN_RELICS\tobtain\tbracelet-empty"
      (pickup "BEAUTIFUL_BRACELET" "" 69 true)
  , checkEval "witness_run_relic_obtain_bracelet_missing" RunRelicsFixture.evalLine "RUN_RELICS\tobtain\tbracelet-missing"
      "ERR:missing player non-combat generation RNG"
  , checkEval "witness_run_relic_obtain_kifuda" RunRelicsFixture.evalLine "RUN_RELICS\tobtain\tkifuda"
      (pickup "KIFUDA" "1@-,2@ADROIT:3,7@-,3@-,4@-,5@-,6@ADROIT:3,8@SWIFT:2" 69 false)
  , checkEval "witness_run_relic_obtain_duplicate" RunRelicsFixture.evalLine "RUN_RELICS\tobtain\tduplicate"
      "ERR:invalid deck enchantment selection"
  , checkEval "witness_run_relic_obtain_pearl" RunRelicsFixture.evalLine "RUN_RELICS\tobtain\tpearl"
      (pickup "GOLDEN_PEARL" deck 219 false)
  , checkEval "witness_run_relic_obtain_tress" RunRelicsFixture.evalLine "RUN_RELICS\tobtain\ttress"
      (pickup "SILKEN_TRESS" deck 0 false)
  , checkEval "witness_run_relic_visit_active" RunRelicsFixture.evalLine "RUN_RELICS\tvisit\tactive" "0:1:3:0,0:1:3:0,1:2:3:0"
  , checkEval "witness_run_relic_visit_melted" RunRelicsFixture.evalLine "RUN_RELICS\tvisit\tmelted" "1:0:3:0,1:0:3:0,1:0:3:0"
  , checkEval "witness_run_relic_visit_inactive" RunRelicsFixture.evalLine "RUN_RELICS\tvisit\tinactive" "1:0:3:1,1:0:3:1,1:0:3:1"
  , checkEval "witness_run_relic_ancient_eligibility" RunRelicsFixture.evalLine "RUN_RELICS\tancient\teligibility" "70,62,70|1010100|100"
  , checkEval "witness_run_relic_encounter_native" RunRelicsFixture.evalLine "RUN_RELICS\tencounter\tnative" "41,44|162|45|4"
  , checkEval "witness_run_relic_encounter_overlap" RunRelicsFixture.evalLine "RUN_RELICS\tencounter\toverlap" "42,43,42|3" ]

private def silentStartupWitnesses : List (String × Bool) :=
  [ checkEval "witness_silent_startup_43_0_0" SilentStartupFixture.evalLine "SILENT_STARTUP\t43\t0\t0"
      "103:3675361768441338083|101:973764758452388437|10|39:12078315374218312148"
  , checkEval "witness_silent_startup_43_127_31" SilentStartupFixture.evalLine "SILENT_STARTUP\t43\t127\t31"
      "118:3294653419071728169|122:16155460981204042920|10|54:4845764440522520200"
  , checkEval "witness_silent_startup_43_1_1" SilentStartupFixture.evalLine "SILENT_STARTUP\t43\t1\t1"
      "106:12738231051315992475|104:8690933101992842447|10|42:10748540183968785618"
  , checkEval "witness_silent_startup_43_2_2" SilentStartupFixture.evalLine "SILENT_STARTUP\t43\t2\t2"
      "106:7941016407577317554|104:6166623168977936600|10|42:5363193932644846610"
  , checkEval "witness_silent_startup_43_4_4" SilentStartupFixture.evalLine "SILENT_STARTUP\t43\t4\t4"
      "106:18067467677863834797|104:2923527456556685871|10|42:3597839498085662667"
  , checkEval "witness_silent_startup_43_8_8" SilentStartupFixture.evalLine "SILENT_STARTUP\t43\t8\t8"
      "106:16168831605281778373|104:1151975466603457103|10|42:13274542076048453992"
  , checkEval "witness_silent_startup_43_16_16" SilentStartupFixture.evalLine "SILENT_STARTUP\t43\t16\t16"
      "106:6822637029018566390|104:18151754784861845250|10|42:287810575770217471"
  , checkEval "witness_silent_startup_43_32_0" SilentStartupFixture.evalLine "SILENT_STARTUP\t43\t32\t0"
      "103:3675361768441338083|104:14090920517082141196|10|39:12078315374218312148"
  , checkEval "witness_silent_startup_43_64_0" SilentStartupFixture.evalLine "SILENT_STARTUP\t43\t64\t0"
      "103:3675361768441338083|104:17670325532536590403|10|39:12078315374218312148"
  , checkEval "witness_silent_startup_43_53_21" SilentStartupFixture.evalLine "SILENT_STARTUP\t43\t53\t21"
      "112:9120550585852990274|113:13919609538696612943|10|48:1307809094372582284"
  , checkEval "witness_silent_startup_max_127_31" SilentStartupFixture.evalLine "SILENT_STARTUP\t18446744073709551615\t127\t31"
      "118:284205174054262731|122:4685771651601408602|10|54:4845764440522520200"
  , checkEval "witness_silent_startup_wrap_85_18" SilentStartupFixture.evalLine "SILENT_STARTUP\t16534267426030469504\t85\t18"
      "112:2684116839976322038|113:17860417463159594884|10|45:4778249380834294057" ]

private def replayWitnesses : List (String × Bool) :=
  [ ("replay_silent_victory_3_acts", SilentVictoryFixture.replay.isOk)
  , ("replay_silent_native_shops", NativeMerchantFixture.replayStartup.isOk) ]

def allWitnessTests : List (String × Bool) :=
  cardUpgradeWitnesses ++ combatRngSeedWitnesses ++ nativeMerchantWitnesses ++
    nativeRewardWitnesses ++ oddsAndBagWitnesses ++ runRelicWitnesses ++
    silentStartupWitnesses ++ replayWitnesses

end Sts2Tests.WitnessTests
