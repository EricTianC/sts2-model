import Sts2Tests.TimelineTests
import Sts2Tests.Corpus

namespace Sts2Tests.ReplayDomain

open Sts2Model.Core Sts2Model.Model Sts2Model.Multiplayer Sts2Model.Combat Sts2Model.Content Sts2Model.Replay

private def sampleBashCard : CardInstance :=
  { instanceId := 1001, modelId := ModelId.mkCard "BASH", ownerId := 1
  , cardType := .attack, rarity := .basic, targetType := .anyEnemy
  , energyCost := CardEnergyCost.mkCanonical 2 }

private def sampleTwinStrikeCard : CardInstance :=
  { instanceId := 2001, modelId := ModelId.mkCard "TWIN_STRIKE", ownerId := 2
  , cardType := .attack, rarity := .common, targetType := .anyEnemy
  , energyCost := CardEnergyCost.mkCanonical 1 }

private def sampleStrikePlusCard : CardInstance :=
  { instanceId := 2002, modelId := ModelId.mkCard "STRIKE_IRONCLAD", ownerId := 2
  , cardType := .attack, rarity := .basic, targetType := .anyEnemy
  , energyCost := CardEnergyCost.mkCanonical 1, upgradeLevel := 1 }

private def sampleCoopGuardian : Creature :=
  { id := 200, modelId := ModelId.mkMonster "COOP_GUARDIAN", side := .enemy
  , currentHp := 34, maxHp := 34
  , monster := some { modelId := ModelId.mkMonster "COOP_GUARDIAN", currentMoveId := "SLAM" } }

private def sampleCoopInit : TimelineState :=
  let cP1 : Creature :=
    { id := 101, modelId := ModelId.mkCharacter "IRONCLAD", side := .player, playerId := some 1
    , currentHp := 80, maxHp := 80 }
  let cP2 : Creature :=
    { id := 102, modelId := ModelId.mkCharacter "SILENT", side := .player, playerId := some 2
    , currentHp := 70, maxHp := 70 }
  let p1 : Player :=
    { playerId := 1, creatureId := 101, characterId := ModelId.mkCharacter "IRONCLAD"
    , combatState := some { energy := 3, piles := { hand := [sampleBashCard] } } }
  let p2 : Player :=
    { playerId := 2, creatureId := 102, characterId := ModelId.mkCharacter "SILENT"
    , combatState := some { energy := 3, piles := { hand := [sampleTwinStrikeCard, sampleStrikePlusCard] } } }
  let cs : CombatState :=
    { combatId := 1, roundNumber := 1, currentSide := .player, isInProgress := true
    , allies := [cP1, cP2], enemies := [sampleCoopGuardian], players := [p1, p2]
    , rng := Rng.ofSeed 42 }
  { combat := some cs
  , queueSet := (ActionQueueSet.init [1, 2]).combatStarted
  , choiceSync := PlayerChoiceSynchronizer.init [1, 2] }

private def mkSamplePlayEv (seqIdx : Nat) (pid : PlayerId) (cid : CardInstanceId) (tid : CreatureId) : TimelineEvent :=
  { seqIdx := seqIdx, actIndex := 0, floor := 1, roundNumber := 1, actorPlayerId := pid
  , kind := .combat { eventType := .gameAction, playerId := some pid, payload := some (.playCard cid (some tid)) } }

private def sampleEvents : List TimelineEvent :=
  [ mkSamplePlayEv 0 2 2001 200
  , mkSamplePlayEv 1 2 2002 200
  , mkSamplePlayEv 2 1 1001 200
  , { seqIdx := 3, actIndex := 0, floor := 1, roundNumber := 1, actorPlayerId := 1
    , kind := .endRoundAndRunEnemies }
  , { seqIdx := 4, actIndex := 0, floor := 1, roundNumber := 2, actorPlayerId := 1
    , kind := .opaqueStep { label := "COOP_BONUS", blockDeltas := [(101, 5)], energyDeltas := [(1, 1)] } } ]

private def sampleTraceRoundtripOk : Bool :=
  let bundle := encodeArchiveBundle (buildArchive vanillaEffectEnv sampleCoopInit sampleEvents 2 1) 2
  let json := serializeTraceJson bundle true
  match parseTraceJson json with
  | .error _ => false
  | .ok parsed =>
      match decodeArchiveBundle vanillaEffectEnv parsed with
      | .error _ => false
      | .ok baseArch =>
          let arch := switchViewer baseArch 2
          (seek vanillaEffectEnv arch arch.events.length).actionError.isNone &&
            (seek vanillaEffectEnv arch 2).actionError.isNone &&
            (verifyTraceChecksums vanillaEffectEnv arch parsed.expectedChecksums).allMatched

def unitTests : List (String × Bool) :=
  Sts2Tests.allTimelineTests ++ [("sample_trace_export_verify", sampleTraceRoundtripOk)]

def corpus : Sts2Tests.Corpus.CorpusSpec := Sts2Tests.Corpus.replayCorpus

end Sts2Tests.ReplayDomain
