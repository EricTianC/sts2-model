import Sts2Tests.SilentHarness
import Sts2Model.Replay.TraceCodec

namespace Sts2Tests.Fixtures.AeonglassFixture

open Lean
open Sts2Model.Core Sts2Model.Model Sts2Model.Run Sts2Model.Content Sts2Model.Combat
open Sts2Model.Command Sts2Model.Replay
open Sts2Tests.SilentHarness (makeCard)

private def env := vanillaEffectEnv
private def wither := ModelId.mkCard "WITHER"
private def presence := ModelId.mkPower "WITHERING_PRESENCE_POWER"
private def send (s : Expedition) (a : ExpeditionAction) : Except String Expedition := s.step env a
private def turn (s : Expedition) : Except String Expedition := send s (.combatInput .endTurn)
private def state (s : Expedition) : Except String CombatState := s.combat.elim (.error "expected active Aeonglass fight") .ok
private def creature (cs : CombatState) (id : CreatureId) : Except String Creature :=
  (cs.findCreature id).elim (.error s!"missing Aeonglass participant {id}") .ok
private def piles (cs : CombatState) : Except String PlayerPiles :=
  ((cs.findPlayer 1).bind (·.combatState)).elim (.error "missing player piles") (fun p => .ok p.piles)
private def csv [ToString α] (xs : List α) : String := String.intercalate "," (xs.map toString)

private def opened (ascension hp : Nat) (deck : List CardInstance)
    (relics : List RelicInstance := []) : Except String Expedition := do
  let start : MapCoord := ⟨3, 0⟩
  let boss : MapCoord := ⟨3, 1⟩
  let roadmap : ActMap :=
    { startPoint := start, bossPoint := boss, points := [⟨start, .ancient, [boss]⟩, ⟨boss, .boss, []⟩] }
  let p : Player :=
    { playerId := 1, creatureId := 1, characterId := ModelId.mkCharacter "SILENT", deck
      relics := { modelId := ModelId.mkRelic "RING_OF_THE_SNAKE", rarity := .starter } :: relics }
  let nav : RunNavigationState :=
    { runState := { runSeed := 43, rngSet := RunRngSet.fromNativeSeed 43, players := [p]
                    currentActIndex := 2, ascensionLevel := ascension }, actMap := roadmap, currentCoord := start }
  let s : Expedition := { nav, currentHp := hp, maxHp := max 70 hp, actCount := 3 }
  let ancient ← send s (.enterPoint start .event)
  let room ← send (← send ancient .leaveRoom) (.enterPoint boss .boss)
  room.startAeonglassBoss env

private def play (s : Expedition) (c : CardInstance) : Except String Expedition :=
  send s (.combatInput (.playCard c.instanceId (if c.targetType == .anyEnemy then some 2 else none)))

private def slices (s : Expedition) (count : Nat) : Except String Expedition := do
  let mut run := s
  for _ in [:count] do
    let some c := (← piles (← state run)).hand.find? (·.modelId == ModelId.mkCard "SLICE") |
      throw "missing fixed opening Slice"
    run ← play run c
  return run

private def countdown (cs : CombatState) : Nat :=
  ((cs.findCreature 2).bind (·.getPower presence)).bind (fun p => p.internalData.getNat? InternalKey.playsUntilTrigger) |>.getD 0

private def damages (cs : CombatState) : Except String (List Int) := do
  let cards := (← piles cs).allCards.filter (·.modelId == wither)
  unless cards.all (fun c => c.upgradeLevel == 0 && c.deckVersionId.isNone && c.hasKeyword .unplayable) do
    throw "Wither performed a normal upgrade or entered the permanent deck"
  return cards.map (·.baseDamage.truncate)

def victoryDeck : Except String (List CardInstance) := do
  let accelerants ← (List.range 4).mapM fun i => do
    let card : CardInstance :=
      { instanceId := i + 1, ownerId := 1, modelId := ModelId.mkCard "ACCELERANT", cardType := .power
        rarity := .uncommon, targetType := .self, energyCost := CardEnergyCost.mkCanonical 1 }
    vanillaUpgradeCard card
  let poisons ← (List.range 14).mapM fun i => do vanillaUpgradeCard (← makeCard "DEADLY_POISON" (i + 5))
  return accelerants ++ poisons

def victoryRelics : List RelicInstance :=
  [
    { modelId := ModelId.mkRelic "BAG_OF_MARBLES", rarity := .common },
    { modelId := ModelId.mkRelic "RED_MASK", rarity := .common },
    { modelId := ModelId.mkRelic "TWISTED_FUNNEL", rarity := .uncommon },
    { modelId := ModelId.mkRelic "LANTERN", rarity := .common }]

/-- Continue a real Aeonglass encounter through the empty rewards screen and Architect terminal. -/
def finishVictory (start : Expedition) : Except String Expedition := do
  let some player := start.nav.runState.players.head? | throw "missing Aeonglass run player"
  let deck := player.deck
  let mut run := start
  for _ in [:6] do
    if run.phase != .combat then break
    for _ in [:4] do
      if run.phase != .combat then break
      let cs ← state run
      let some pcs := (cs.findPlayer 1).bind (·.combatState) | throw "missing victory player"
      if pcs.energy == 0 then break
      let attack := pcs.piles.hand.find? (·.modelId == ModelId.mkCard "DEADLY_POISON")
      let buff := pcs.piles.hand.find? (·.modelId == ModelId.mkCard "ACCELERANT")
      let c := if pcs.energy == 1 then attack.orElse (fun _ => buff) else buff.orElse (fun _ => attack)
      if let some c := c then run ← play run c
      else break
    if run.phase == .combat then run ← turn run
  unless run.phase == .rewards && run.currentHp > 0 && run.rewards.isEmpty &&
      !(send run (.claimGold 0)).isOk && !(send run .confirmVictory).isOk &&
      !(send run .enterFinalEvent).isOk do throw "fixed Aeonglass deck did not reach empty boss rewards"
  let next ← send run .leaveRewards
  let final ← send next .enterFinalEvent
  unless final.phase == .finalEvent && !(send next .confirmVictory).isOk do throw "Architect skipped"
  let won ← send final .confirmVictory
  unless won.phase == .terminal .victory && won.currentHp == run.currentHp && won.combat.isNone &&
      won.nav.runState.players.head?.any (fun p => p.deck == deck && p.combatState.isNone) &&
      won.nav.runState.gold == start.nav.runState.gold && won.nav.playerRngs == start.nav.playerRngs &&
      won.nav.potionOdds == start.nav.potionOdds && won.nav.rarityOdds == start.nav.rarityOdds &&
      won.nav.runState.rngSet == run.nav.runState.rngSet && !(send won .confirmVictory).isOk do
    throw "invalid Architect terminal state"
  return won

private def victoryCheck : Except String Unit := do
  let deck ← victoryDeck
  let _ ← finishVictory (← opened 0 70 deck victoryRelics)
  let ticket : RelicInstance := { modelId := ModelId.mkRelic "WONGOS_MYSTERY_TICKET", rarity := .ancient }
  match opened 0 70 deck [ticket] with
  | .error "unmodeled Aeonglass reward hook: WONGOS_MYSTERY_TICKET" => pure ()
  | _ => throw "Aeonglass assumed empty rewards despite an unmodeled reward relic"

def cycleVector (ascension : Nat) : Except String String := do
  if ascension == 0 then victoryCheck
  let deck ← (List.range 44).mapM (fun i => makeCard "SLICE" (i + 1))
  let start ← opened ascension 200 deck
  let original ← state start
  let enemy ← creature original 2
  let five ← slices start 5
  let fiveState ← state five
  let six ← slices five 1
  let sixState ← state six
  let hand ← piles sixState
  let some first := hand.hand.find? (·.modelId == wither) | throw "sixth play did not generate a Wither"
  let shielded := sixState.updateCreature 1 fun c => { c with block := 2 }
  let cleared := endPlayerTurnPhaseOne shielded (env.behaviorReg shielded)
  let blockHp := (← creature cleared 1).currentHp
  let mut run := six
  let mut health := []
  let mut blocks := []
  let mut strength := []
  let mut third := []
  for i in [:6] do
    run ← turn run
    let live ← state run
    let foe ← creature live 2
    health := health ++ [(← creature live 1).currentHp]
    blocks := blocks ++ [foe.block]
    strength := strength ++ [foe.getPowerAmount (ModelId.mkPower "STRENGTH_POWER")]
    if i == 2 then third ← damages live
  let late ← state run
  let latePiles ← piles late
  unless (latePiles.findCard first.instanceId).any (fun c => c.modelId == wither && c.baseDamage.truncate == 9) do
    throw "escalation replaced the original Wither"
  let lateEnemy ← creature late 2
  let wire : WireCreature ← fromJson? (toJson (encodeCreature lateEnemy))
  let recovered ← decodeCreature wire
  let some p := wire.powers.find? (·.modelEntry == presence.entry) | throw "missing Withering Presence snapshot"
  unless recovered.monster == lateEnemy.monster && countdown late == 6 &&
      !(decodeCreature { wire with monsterEscalation := none }).isOk &&
      !(decodePower 2 { p with playsUntilTrigger := none }).isOk do throw "incomplete Wither state accepted"
  let fragile ← opened ascension 30 deck
  let lost ← turn (← turn fragile)
  unless lost.phase == .terminal .defeat && !(send lost .enterFinalEvent).isOk do
    throw "Aeonglass defeat entered Architect"
  return s!"{enemy.maxHp}:{enemy.getPowerAmount (ModelId.mkPower "ARTIFACT_POWER")}:{start.nav.runState.rngSet.niche.counter}|{countdown original},{countdown fiveState},{countdown sixState}|{first.baseDamage.truncate}:{blockHp}|{csv health}|{csv blocks}|{csv strength}|{csv third}|{csv (← damages late)}|{lateEnemy.monster.elim 0 (·.escalation)}:{(late.shuffleRng.elim 0 (·.counter))}|{lost.currentHp}:defeat"

end Sts2Tests.Fixtures.AeonglassFixture
