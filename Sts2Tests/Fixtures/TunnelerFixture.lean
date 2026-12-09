import Sts2Tests.SilentHarness
import Sts2Model.Replay.TraceCodec

namespace Sts2Tests.Fixtures.TunnelerFixture

open Lean
open Sts2Model.Core Sts2Model.Model Sts2Model.Run Sts2Model.Combat Sts2Model.Content Sts2Model.Command Sts2Model.Replay
open Sts2Tests.SilentHarness (makeCard)

private def apply (run : Expedition) (action : ExpeditionAction) : Except String Expedition :=
  run.step vanillaEffectEnv action

private def combat (run : Expedition) : Except String CombatState :=
  run.combat.elim (.error "expected active Tunneler fight") .ok

private def creature (state : CombatState) (id : CreatureId) : Except String Creature :=
  (state.findCreature id).elim (.error "missing Tunneler participant") .ok

private def enemy (run : Expedition) : Except String Creature := do
  creature (← combat run) 2

private def endTurn (run : Expedition) : Except String Expedition := apply run (.combatInput .endTurn)

private def strike (n : Nat) (run : Expedition) : Except String Expedition := do
  let mut s := run
  for _ in [:n] do
    if s.phase != .combat then break
    let cards := ((← combat s).findPlayer 1).bind (·.combatState)
    let some card := cards.bind (·.piles.hand.head?) | throw "missing test Strike+"
    s ← apply s (.combatInput (.playCard card.instanceId (some 2)))
  return s

private def hp (s : Expedition) : Except String Nat := do
  if s.phase == .combat then return (← creature (← combat s) 1).currentHp
  else return s.currentHp

private def burrowed : ModelId := ModelId.mkPower "BURROWED_POWER"

private def begin (ascension : Nat) : Except String Expedition := do
  let start : MapCoord := ⟨3, 0⟩
  let room : MapCoord := ⟨3, 1⟩
  let boss : MapCoord := ⟨3, 2⟩
  let actMap : ActMap :=
    { startPoint := start, bossPoint := boss
      points := [⟨start, .ancient, [room]⟩, ⟨room, .monster, [boss]⟩, ⟨boss, .boss, []⟩] }
  let deck ← (List.range 7).mapM fun i => do vanillaUpgradeCard (← makeCard "STRIKE_SILENT" (i + 1))
  let p : Player :=
    { playerId := 1, creatureId := 1, deck, characterId := ModelId.mkCharacter "SILENT"
      relics := [{ modelId := ModelId.mkRelic "RING_OF_THE_SNAKE", rarity := .starter }] }
  let nav : RunNavigationState :=
    { runState := { runSeed := 43, rngSet := RunRngSet.fromNativeSeed 43, players := [p],
                    currentActIndex := 1, ascensionLevel := ascension }, actMap, currentCoord := start }
  let before : Expedition := { nav, currentHp := 70, maxHp := 70, actCount := 3 }
  let pael ← apply before (.enterPael (["PAELS_FLESH", "PAELS_WING", "PAELS_BLOOD"].map ModelId.mkRelic))
  let choice ← apply pael (.chooseAncientRelic 2)
  let next ← apply (← apply choice .leaveRoom) (.enterPoint room .monster)
  next.startTunnelerWeak vanillaEffectEnv [.independent (.gold 12)]

private def powerAmount (en : Creature) : Int := (en.getPower burrowed).elim 0 (·.amount)

private def roundTrip (en : Creature) : Except String Creature := do
  let wire : WireCreature ← fromJson? (toJson (encodeCreature en))
  decodeCreature wire

/-- Actual Expedition actions plus focused command checks from the same live branch. -/
def tunnelerVector (ascension : Nat) : Except String String := do
  let start ← begin ascension
  let initial ← enemy start
  let bite ← endTurn (← strike 3 start)
  let burrow ← endTurn (← strike 3 bite)
  let armor ← enemy burrow
  let partialRun ← strike 3 burrow
  let partialArmor ← enemy partialRun
  let below ← endTurn partialRun
  let still ← enemy below
  let unbroken ← endTurn below
  let side := if unbroken.phase == .terminal .defeat then "defeat" else "ongoing"
  if side == "ongoing" then
    let repeatAttack ← enemy unbroken
    unless repeatAttack.monster.any (·.currentMoveId == "FROM_BELOW_MOVE") && repeatAttack.block == still.block do
      throw "unbroken Tunneler did not stay below"
  let cs ← combat below
  let exactBreak ← creature (loseBlock cs (vanillaEffectEnv.behaviorReg cs) 2 (Dec.ofNat still.block)) 2
  let removed ← creature (removePowerByModel cs 2 burrowed) 2
  unless powerAmount exactBreak == 0 && powerAmount removed == 0 do throw "Burrowed persisted after removal"
  let broken ← strike 3 below
  let en ← enemy broken
  let some forced := en.monster | throw "missing forced move"
  unless powerAmount en == 0 && (← roundTrip en).monster == en.monster &&
      (decodeCreature { encodeCreature en with monsterStunFollowUp := none }).isOk == false do
    throw "invalid queued stun snapshot"
  let stun ← endTurn broken
  let s ← enemy stun
  let some recovery := s.monster | throw "missing stun recovery"
  unless (← roundTrip s).monster == s.monster && recovery.stateLog == forced.stateLog do
    throw "temporary stun changed the rolled state log"
  let nextBite ← endTurn (← strike 1 stun)
  let resumed ← enemy nextBite
  let some after := resumed.monster | throw "missing resumed bite"
  unless after.stateLog == recovery.stateLog ++ ["BITE_MOVE"] && powerAmount resumed == 0 &&
      (← combat nextBite).monsterAiRng == (← combat start).monsterAiRng do
    throw "stun recovery changed the AI stream or burrowed again"
  let victory ← strike 3 nextBite
  unless victory.phase == .rewards && victory.nav.runState.players.head?.map (·.deck) ==
      start.nav.runState.players.head?.map (·.deck) do throw "Tunneler victory did not preserve permanent deck"
  let gold ← apply victory (.claimGold 0)
  let left ← apply gold .leaveRewards
  unless left.phase == .map do throw "ordinary fight did not return to act two"
  return s!"{initial.maxHp}:{start.nav.runState.rngSet.niche.counter}|{← hp bite}:{armor.block}:{powerAmount armor}|{partialArmor.block}:{still.block}:{still.currentHp}:{← hp below}|{← hp unbroken}:{side}|{exactBreak.block}:{exactBreak.currentHp}:{exactBreak.isStunned}|{removed.block}:{removed.currentHp}:{removed.isStunned}|{en.block}:{en.currentHp}:{forced.nextMoveId}|{← hp stun}:{recovery.currentMoveId}:{recovery.nextMoveId}|{← hp nextBite}:{after.currentMoveId}|rewards:{left.currentHp}:{left.nav.runState.gold - start.nav.runState.gold}"

end Sts2Tests.Fixtures.TunnelerFixture
