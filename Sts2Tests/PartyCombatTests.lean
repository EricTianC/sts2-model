import Sts2Tests.Fixtures.RunFixture

namespace Sts2Tests.PartyCombatTests

open Sts2Model.Core Sts2Model.Model Sts2Model.Run Sts2Model.Content Sts2Model.Combat
open Sts2Model.Hook Sts2Model.Command
open Sts2Tests.RunFixture (env room first)

private def hand (b : PartyBattle) (slot : Nat) : Except String (List CardInstance) := do
  let some pcs := b.combat.players[slot]?.bind (·.combatState) | throw "missing player"
  return pcs.piles.hand

private def scaling (n : Nat) (mode : RunConfig) (hp : List Nat) (block : Nat) :
    Except String Bool := do
  let b ← first n mode
  let cs := b.combat
  let e :: _ := cs.enemies | throw "missing enemy"
  let reg := vanillaBehaviorRegistry cs
  let (after,_) := gainBlock cs reg e.id (Dec.ofNat 10) DamageProps.card
  let (flat,_) := gainBlock cs reg e.id (Dec.ofNat 10) DamageProps.cardUnpowered
  let clones := cs.players.flatMap fun p => p.combatState.toList.flatMap (·.piles.allCards)
  let originals := cs.players.flatMap (·.deck)
  let ids := (originals ++ clones).map (·.instanceId)
  return cs.players.length == n && (cs.allies.filter Creature.isPlayer).length == n &&
    ids.eraseDups == ids && cs.enemies.map (·.maxHp) == hp &&
    cs.nicheRng.map (·.counter) == some hp.length &&
    (after.findCreature e.id).any (·.block == e.block + block) &&
    (flat.findCreature e.id).any (·.block == e.block + 10) &&
    cs.runModels.contains multiplayerScalingId == decide (n > 1) &&
    cs.dominion == b.run.nav.runState.dominion &&
    clones.countP (·.modelId.entry == "BECKON") == (if mode == ⟨.dread,10⟩ && n == 1 then 1 else 0) &&
    (mode != ⟨.dread,10⟩ || n != 2 || cs.enemies.all (fun c => c.getPowerAmount (ModelId.mkPower "EXPLOSIVE_POWER") == 3))

private def endOrder : Except String Bool := do
  let b ← first 2 (.standard 10)
  let x ← b.act env 1 .endTurn
  let y ← x.act env 1 .undoEndTurn
  let z ← y.act env 0 .endTurn
  let t ← z.act env 1 .endTurn
  let barrier ← z.toDriver.step env 2 (.endPlayerTurn true)
  let after ← { barrier with queues := barrier.enemyReadyQueues }.advanceTurn env []
  return (PartyBattle.act { b with combat.shuffleRng := none } env 0 .endTurn).toOption.isNone &&
    (x.act env 1 .endTurn).toOption.isNone && (y.act env 1 .undoEndTurn).toOption.isNone &&
    barrier.awaitingFlush && !(barrier.step env 2 .undoEndPlayerTurn).isOk &&
    !(z.toDriver.advanceTurn env []).isOk && !(after.advanceTurn env []).isOk &&
    after == t.toDriver &&
    y.combat.allies == b.combat.allies && z.combat.roundNumber == b.combat.roundNumber &&
    t.combat.roundNumber == b.combat.roundNumber + 1 &&
    barrier.queues.nextActionId == b.queues.nextActionId + 4 &&
    t.queues.nextActionId == barrier.queues.nextActionId + b.combat.players.length &&
    t.combat.turnReady.isEmpty && t.queues.queues.all (·.actions.isEmpty) &&
    t.combat.allies.all (fun p => b.combat.allies.any fun a => a.id == p.id && a.currentHp > p.currentHp)

private def withDominion (entry : String) : Except String PartyBattle := do
  let r ← room 2 ⟨.dread,10⟩
  startPartyCombat { r with nav.runState.dominion := some (ModelId.mkDominion entry) }

private def opening : Except String Bool := do
  let s ← withDominion "KNOWLEDGE_DEMON_DOMINION"
  let [(_,a),(_,b)] := s.pending | throw "expected two independent opening choices"
  let x ← s.act env 1 (.answerCardChoice 2 0 (.index 1))
  let [(_,remaining)] := x.pending | throw "missing first choice"
  let y ← x.act env 0 (.answerCardChoice 1 0 (.index 0))
  return a.chooser == 1 && b.chooser == 2 && remaining.chooser == 1 &&
    (s.act env 1 (.answerCardChoice 1 0 (.index 0))).toOption.isNone &&
    (x.act env 1 (.answerCardChoice 2 0 (.index 1))).toOption.isNone && y.pending.isEmpty &&
    !(← hand x 1).isEmpty && (← hand x 0).isEmpty && y.queues.nextActionId == 4 &&
    y.sync.recordedChoices == [(2,0,.index 1),(1,0,.index 0)] &&
    y.combat.allies.any (fun c => c.playerId == some 1 && c.getPowerAmount (ModelId.mkPower "SLOTH_POWER") == 3) &&
    y.combat.allies.any (fun c => c.playerId == some 2 && c.hasPower (ModelId.mkPower "AMNESIA_POWER"))

private def sharedFight : Except String Bool := do
  let s ← (← prepareSeededRun "FJCF0ZF4J1M1" ⟨.dread,10⟩ ["SILENT","FOOL"]).begin
  let mut cur := s
  for i in [:2] do
    cur ← cur.choose env i (.chooseAncientRelic 0)
    cur ← cur.choose env i .leaveRoom
  let other ← prepareSeededRun "05MF1ERX5VEU" (.standard 10) ["SILENT","FOOL"]
  let updated := { cur with
    nav.actMap := linearActMap [.unknown], rooms.events := ["BRAIN_LEECH","DENSE_VEGETATION"]
    nav.runState.rngSet.unknownMap := other.rngSet.unknownMap }
  let event ← travelParty updated [⟨3,1⟩,⟨3,1⟩]
  let rest ← event.sharedEvent env [(1,none),(1,none)]
  let fight ← rest.sharedEvent env [(0,none),(0,none)]
  let b ← startPartyCombat fight
  return fight.encounter == some "DENSE_VEGETATION_EVENT_ENCOUNTER" &&
    fight.nav.runState.rngSet.niche.counter == rest.nav.runState.rngSet.niche.counter + 4 &&
    b.combat.nicheRng == some fight.nav.runState.rngSet.niche && b.combat.enemies.length == 4 &&
    b.combat.enemies.all (fun e => e.maxHp ≥ 39 && e.maxHp ≤ 48) && b.run.allAt .combat

private def interleaved : Except String Bool := do
  let b ← first 2 (.standard 10)
  let some card := (← hand b 0).find? (·.modelId.entry == "SURVIVOR") | throw "missing Survivor"
  let some atk := (← hand b 1).find? (·.modelId.entry == "STRIKE_FOOL") | throw "missing strike"
  let paused ← b.act env 0 (.playCard card.instanceId)
  let [(id,c)] := paused.pending | throw "missing discard"
  let target :: _ := c.candidates | throw "no discard options"
  let hit ← paused.act env 1 (.playCard atk.instanceId (some 104))
  let next ← hit.act env 0 (.answerCardChoice 1 c.choiceId (.cards [target]))
  return id == 0 && c.choiceId == 0 && paused.sync.getChoiceId 1 == 1 && paused.sync.getChoiceId 2 == 0 &&
    (paused.act env 0 .endTurn).toOption.isNone &&
    (paused.act env 1 (.playCard atk.instanceId (some 101))).toOption.isNone &&
    (hit.act env 0 (.answerCardChoice 1 c.choiceId (.cards [atk.instanceId]))).toOption.isNone &&
    next.queues.nextActionId == 3 && next.queues.queues.all (·.actions.isEmpty) && next.pending.isEmpty &&
    (next.combat.findCreature 104).any (·.currentHp < 50) && (next.combat.findCreature 103).any (·.currentHp == 50) &&
    (next.combat.findCreature 101).any (·.block == 8) &&
    !(← hand next 0).any (·.instanceId == target) && (← hand next 1).length == 4

/-- A remote empty Survivor resumes while the host's discard is still pending.
    Replaying the host's Survivor forces its second pick without a second answer. -/
private def automaticDiscards : Except String Bool := do
  let b ← first 4 (.standard 10)
  let some host := instantiateCard "SURVIVOR" 1 1000 | throw "missing host Survivor"
  let some a := instantiateCard "WOUND" 1 1001 | throw "missing first discard"
  let some c := instantiateCard "WOUND" 1 1002 | throw "missing second discard"
  let some remote := instantiateCard "SURVIVOR" 2 2000 | throw "missing remote Survivor"
  let cs := b.combat.updatePlayer 1 fun p => { p with combatState := p.combatState.map fun pcs =>
    { pcs with piles.hand := [{ host with extraReplayThisTurn := 1 }, a, c] } }
  let cs := cs.updatePlayer 2 fun p => { p with combatState := p.combatState.map fun pcs =>
    { pcs with piles.hand := [remote] } }
  let paused ← PartyBattle.act { b with combat := cs } env 0 (.playCard 1000)
  let [(id, pick)] := paused.pending | throw "missing manual discard"
  let mid ← paused.act env 1 (.playCard 2000)
  let done ← mid.act env 0 (.answerCardChoice 1 pick.choiceId (.cards [1002]))
  let some pcs := (done.combat.findPlayer 1).bind (·.combatState) | throw "missing host"
  return id == b.queues.nextActionId && mid.pending == paused.pending &&
    mid.queues.nextActionId == id + 3 && mid.sync == (paused.sync.reserveChoiceId 2).1 &&
    (← hand mid 1).isEmpty && (mid.combat.findCreature 102).any (·.block == 8) &&
    done.queues.nextActionId == id + 5 && done.queues.nextHookId == b.queues.nextHookId &&
    done.pending.isEmpty && done.queues.queues.all (fun q => q.actions.isEmpty && q.cancellingPlayCardActionId.isNone) &&
    done.sync == ((mid.sync.recordChoice 1 pick.choiceId (.cards [1002])).reserveChoiceId 1).1 &&
    pcs.piles.hand.isEmpty && pcs.piles.discard.map (·.instanceId) == [1002,1001,1000] &&
    (done.combat.findCreature 101).any (·.block == 16)

/-- BranchingPlayerChoiceContext.cs:26–34, COOP67/COOP289. Two plays may
    target the same seat before it answers. Only the first grid opens; the
    second sees the remaining forced card. Empty piles still take a hook. -/
private def remoteDraw : Except String Bool := do
  let b ← first 2 (.standard 10)
  let some tutor := instantiateCard "TUTOR" 1 1000 | throw "missing Tutor"
  let some a := instantiateCard "DEFEND_FOOL" 2 2001 | throw "missing Defend"
  let some c := instantiateCard "STRIKE_FOOL" 2 2002 | throw "missing Strike"
  let cs := b.combat.updatePlayer 1 fun p => { p with combatState := p.combatState.map fun pcs =>
    { pcs with piles.hand := [tutor, { tutor with instanceId := 1001 }, { tutor with instanceId := 1002 }] } }
  let cs := cs.updatePlayer 2 fun p => { p with combatState := p.combatState.map fun pcs =>
    { pcs with piles.hand := [], piles.draw := [a, c] } }
  let paused ← PartyBattle.act { b with combat := cs } env 0 (.playCard 1000 (some 102))
  let [(id, choice)] := paused.pending | throw "missing remote selector"
  let queued ← paused.act env 0 (.playCard 1001 (some 102))
  let done ← queued.act env 1 (.answerCardChoice 2 choice.choiceId (.cards [2002]))
  let empty ← done.act env 0 (.playCard 1002 (some 102))
  return id == b.queues.nextActionId + 1 && choice.actionOwner == 2 && choice.chooser == 2 &&
    paused.queues.nextHookId == b.queues.nextHookId + 1 && !(paused.act env 1 .endTurn).isOk &&
    queued.pending == paused.pending && queued.waitingHooks.length == 1 &&
    done.pending.isEmpty && done.waitingHooks.isEmpty && (← hand done 1) == [c,a] &&
    empty.sync.getChoiceId 2 == choice.choiceId + 3 && empty.sync.recordedChoices == done.sync.recordedChoices &&
    empty.queues.nextActionId == b.queues.nextActionId + 9 && empty.queues.nextHookId == b.queues.nextHookId + 3 &&
    empty.queues.queues.all (·.actions.isEmpty) && empty.pending.isEmpty && (← hand empty 0).isEmpty

private def down : Except String Bool := do
  let mut b ← first 2 ⟨.dread,10⟩
  for _ in [:5] do
    b ← b.act env 0 .endTurn
    b ← b.act env 1 .endTurn
  let lost ← b.act env 1 .endTurn
  return b.outcome == .ongoing && b.combat.allies.map (·.currentHp) == [0,12] &&
    b.combat.players.map (·.isActiveForHooks) == [false, true] &&
    b.combat.turnReady.any (fun r => r.playerId == 1 && r.readyToEnd && !r.canBackOut) &&
    (b.act env 0 .undoEndTurn).toOption.isNone && (b.act env 0 .endTurn).toOption.isNone &&
    -- Only one player presses End, but both peers still join phase two.
    lost.queues.nextActionId == b.queues.nextActionId + 1 + b.combat.players.length &&
    lost.outcome == .defeat && lost.combat.allies.all Creature.isDead && !lost.queues.isInCombat &&
    lost.combat.players.all (!·.isActiveForHooks) &&
    (lost.act env 1 .endTurn).toOption.isNone

/-- A lethal enemy turn empties only the fallen seat. The next round still
    advances its turn counter and locks its vote, without refilling it. -/
private def partialDeath : Except String Bool := do
  let b ← first 2 (.standard 10)
  let some p := b.combat.findPlayer 2 | throw "missing second player"
  let some pcs := p.combatState | throw "missing second combat state"
  let a :: d :: hand := pcs.piles.hand | throw "missing opening hand"
  let injured := b.combat.updateCreature p.creatureId fun c => { c with currentHp := 1 }
  let prepared := { pcs with stars := 4, piles.hand := hand, piles.exhaust := [a], piles.discard := [d] }
  let cs := injured.updatePlayer 2 fun x => { x with combatState := some prepared }
  let one ← PartyBattle.act { b with combat := cs } env 0 .endTurn
  let downed ← one.act env 1 .endTurn
  let again ← downed.act env 0 .endTurn
  let some left := (again.combat.findPlayer 1).bind (·.combatState) | throw "missing survivor"
  let (won, outcome) := checkWinCondition { again.combat with enemies := [] } (env.behaviorReg again.combat)
  return [downed, again].all (fun state =>
      state.outcome == .ongoing && state.combat.playerIsDead 2 &&
      state.combat.turnReady.any (fun v => v.playerId == 2 && v.readyToEnd && !v.canBackOut) &&
      (state.combat.findPlayer 2).any fun x => !x.isActiveForHooks && x.deck == p.deck &&
        x.combatState.any fun st => st.phase == .start && st.turnNumber == state.combat.roundNumber &&
          st.energy == 0 && st.stars == 0 && st.piles == {}) &&
    again.combat.roundNumber == cs.roundNumber + 2 && left.phase == .play && !left.piles.hand.isEmpty &&
    outcome == .victory && (won.findCreature p.creatureId).any (·.currentHp == 1) &&
    (won.findPlayer 2).any (fun x => x.isActiveForHooks && x.combatState.any (·.piles == {}))

/-- Distilled Chaos belongs to the teammate. The lethal Bloodletting gains
    energy *after* the reset; only a suspended play of the victim delays removal. -/
private def deferredDeath : Except String Bool := do
  let b ← first 2 (.standard 10)
  let some survivor := (← hand b 0).find? (·.modelId.entry == "SURVIVOR") | throw "missing Survivor"
  let some blood := instantiateCard "BLOODLETTING" 1 1000 | throw "missing Bloodletting"
  let cs := b.combat.updateCreature 101 fun c => { c with currentHp := 3 }
  let cs := cs.updatePlayer 1 fun p => { p with combatState := p.combatState.map fun pcs =>
    { pcs with stars := 4, piles.draw := blood :: pcs.piles.draw } }
  let cs := cs.updatePlayer 2 fun p => { p with potions := [some { modelId := .mkPotion "DISTILLED_CHAOS" }] }
  let ready := { b with combat := cs }
  let direct ← ready.act env 1 (.usePotion 0 (some 101))
  let paused ← ready.act env 0 (.playCard survivor.instanceId)
  let [(_, pick)] := paused.pending | throw "missing Survivor choice"
  let chosen :: _ := pick.candidates | throw "missing discard candidate"
  let mid ← paused.act env 1 (.usePotion 0 (some 101))
  let some held := (mid.combat.findPlayer 1).bind (·.combatState) | throw "missing downed owner"
  let done ← mid.act env 0 (.answerCardChoice 1 pick.choiceId (.cards [chosen]))
  return held.piles.play.any (·.instanceId == survivor.instanceId) &&
    held.piles.play.any (·.instanceId == blood.instanceId) && held.energy == 2 && held.stars == 0 &&
    Driver.ready mid.combat 1 && !(tryUndoReadyToEndTurn mid.combat 1).2 &&
    [direct, done].all (fun state =>
      state.outcome == .ongoing && state.pending.isEmpty && state.combat.playerIsDead 1 &&
      ((state.combat.findPlayer 2).bind (·.combatState)) == ((cs.findPlayer 2).bind (·.combatState)) &&
      ((state.combat.findPlayer 1).bind (·.combatState)).any (fun st =>
        st.piles == {} && st.energy == 2 && st.stars == 0) &&
      state.combat.history.any fun e => match e with
        | .starsModified _ 1 (-4) => true
        | _ => false)

/-- Flyconid's attack skips a previously fallen player, but both spore moves
    affect that player and the one killed by the attack. Inactive powers don't tick. -/
private def sporesAfterDeath : Except String Bool := do
  let b ← first 4 (.standard 10)
  let mid := ModelId.mkMonster "FLYCONID"
  let fly : Creature :=
    { id := 200, modelId := mid, side := .enemy, currentHp := 211, maxHp := 211,
      monster := some { modelId := mid, nextMoveId := "FRAIL_SPORES_MOVE" } }
  let cs := { b.combat with enemies := [fly] }
  let (fallen, true) := kill cs (env.behaviorReg cs) 102 | throw "first death prevented"
  let injured := fallen.updateCreature 104 fun c => { c with currentHp := 1 }
  let (hit, _, damage, _, .ongoing) ← execEnemyTurnHeadless env injured | throw "expected surviving players"
  let ready := hit.updateCreature 200 fun c => { c with monster := c.monster.map fun m =>
    { m with nextMoveId := "VULNERABLE_SPORES_MOVE" } }
  let (after, history, _, _, .ongoing) ← execEnemyTurnHeadless env ready | throw "unexpected combat end"
  -- DieForYouPower.cs:35–38 vetoes every dead target, not just Osty.
  -- This changes PowerCmd's recipients, not the move's player list.
  let (pets, summon) := summonOsty ready (env.behaviorReg ready) 1 (Dec.ofNat 2)
  let some pet := summon.creatureId | throw "missing Osty"
  let (vetoed, withPet, _, _, .ongoing) ← execEnemyTurnHeadless env pets | throw "unexpected combat end with Osty"
  let vulnerable := ModelId.mkPower "VULNERABLE_POWER"
  let frail := ModelId.mkPower "FRAIL_POWER"
  let targets := fun (entries : List CombatHistoryEntryEx) => entries.filterMap fun
    | .powerReceived _ .enemy power cid (some 200) 2 => if power == vulnerable then some cid else none
    | _ => none
  let seats := after.allies.filter Creature.isPlayer
  return (damage.filter (·.dealerId == some 200)).map (·.targetId) == [101,103,104] &&
    hit.playerIsDead 2 && hit.playerIsDead 4 &&
    (hit.allies.filter Creature.isPlayer).all (fun c => c.getPowerAmount frail == 2) &&
    targets history == [101,102,103,104] && seats.all (fun c => c.getPowerAmount vulnerable == 2) &&
    seats.map (·.getPowerAmount frail) == [1,2,1,2] &&
    targets withPet == [101,103] && (vetoed.findCreature pet).any (fun c => c.isAlive && !c.hasPower vulnerable) &&
    (withPet.any fun
      | .monsterPerformedMove _ .enemy 200 _ "VULNERABLE_SPORES_MOVE" ids => ids == [101,102,103,104]
      | _ => false) &&
    [2,4].all (fun pid => (after.findPlayer pid).any fun p =>
      !p.isActiveForHooks && p.combatState.any (·.piles == {}))

private def revive : Except String Bool := do
  let b ← first 2 (.standard 10)
  let some atk := (← hand b 1).find? (·.modelId.entry == "STRIKE_FOOL") | throw "missing strike"
  let injured := b.combat.updateCreature 101 fun c => { c with currentHp := 0 }
  let last := { injured with enemies := injured.enemies.take 1 |>.map fun c => { c with currentHp := 1 } }
  let won ← PartyBattle.act { b with combat := last } env 1 (.playCard atk.instanceId (some 103))
  return won.outcome == .victory && !won.queues.isInCombat &&
    (won.combat.findCreature 101).any (·.currentHp == 1) && won.combat.players.all (·.isActiveForHooks)

/-- Poison wins at enemy start, Doom during EndEnemyTurn. Both record the
    same combat turn; only the latter switches sides before rewards. -/
private def enemyExitTurns : Except String Bool := do
  let b ← first 2 (.standard 10)
  let cs := b.combat.updatePlayer 2 fun p => { p with combatState := p.combatState.map fun pcs =>
    { pcs with turnNumber := 3 } }
  let finish := fun (name : String) => do
    let power := mkGenPower name .debuff .counter .none false
    let marked := cs.enemies.foldl (fun s c =>
      (applyPower s (env.behaviorReg s) power c.id (Dec.ofNat c.currentHp) none).1) cs
    let one ← PartyBattle.act { b with combat := marked } env 0 .endTurn
    let won ← one.act env 1 .endTurn
    unless won.outcome == .victory && won.combat.currentSide == .enemy && won.combat.roundNumber == 1 &&
        won.combat.players.filterMap (fun p => p.combatState.map (·.turnNumber)) == [1,3] do
      throw s!"unexpected combat checkpoint for {name}"
    let run ← won.settle env
    return run.seats.map (·.progress.lastCombatTurn)
  let poison ← finish "POISON_POWER"
  let doom ← finish "DOOM_POWER"
  return poison == [1,3] && doom == [2,4]

private def powers : Except String Bool := do
  let b ← withDominion "KAISER_CRAB_DOMINION"
  let e :: _ := b.combat.enemies | throw "no enemies"
  let id := ModelId.mkPower "PLATING_POWER"
  let (stacked,_) := applyPower b.combat (env.behaviorReg b.combat)
    (mkGenPower "PLATING_POWER" .buff .counter .none false) e.id (Dec.ofNat 2) none
  let queen ← withDominion "QUEEN_DOMINION"
  let t ← (← queen.act env 0 .endTurn).act env 1 .endTurn
  return e.getPowerAmount id == 21 && (stacked.findCreature e.id).any (·.getPowerAmount id == 23) &&
    queen.combat.allies.all (fun p => p.getPowerAmount (ModelId.mkPower "YOU_ARE_MINE_POWER") == 3) &&
    t.combat.allies.all (fun p => !p.hasPower (ModelId.mkPower "YOU_ARE_MINE_POWER") &&
      p.getPowerAmount (ModelId.mkPower "WEAK_POWER") == 3)

private def finalBoss : Except String Bool := do
  let r ← room 3 (.standard 10)
  let r := { r with
             actId := "GLORY", nav.runState.currentActIndex := 2,
             nav.runState.currentRoom := .boss, encounter := some "QUEEN_BOSS" }
  let b ← startPartyCombat r
  let e :: _ := b.combat.enemies | throw "missing boss"
  let (cs,_) := gainBlock b.combat (env.behaviorReg b.combat) e.id (Dec.ofNat 10) DamageProps.card
  return (cs.findCreature e.id).any (·.block == e.block + 39) &&
    (startPartyCombat { r with encounter := some "TOADPOLES_WEAK" }).toOption.isNone &&
    (startPartyCombat { r with nav.runState.dominion := some (ModelId.mkDominion "UNKNOWN") }).toOption.isNone

/-- Simpleton re-reads the hand after Survivor; both hook contexts can be
    waiting at once. Discarding Bulwark vs Wound changes the second play. -/
private def autoPostReverseFlush : Except String Bool := do
  let b ← first 2 (.standard 10)
  let mut cs := b.combat
  for p in b.combat.players do
    let pid := p.playerId
    let base := pid * 1000
    let some survivor := instantiateCard "SURVIVOR" pid base | throw "missing Survivor"
    let some block := instantiateCard "BULWARK" pid (base + 1) | throw "missing Bulwark"
    let some wound := instantiateCard "WOUND" pid (base + 2) | throw "missing Wound"
    cs := cs.updatePlayer pid fun x => { x with combatState := x.combatState.map fun pcs =>
      { pcs with piles.hand := [survivor, block, wound] } }
    cs := (applyPower cs (env.behaviorReg cs) (mkGenPower "SIMPLETON_POWER" .buff .counter .none false)
      p.creatureId (Dec.ofNat 2) none).1
  let d := Driver.init cs b.sync
  let one ← d.step env 1 (.endPlayerTurn true)
  let paused ← one.step env 2 (.endPlayerTurn true)
  let [(_,a),(_,c)] := paused.pending | throw "expected two suspended post-play actions"
  let mid ← paused.answer env 2 c.choiceId (.cards [2001])
  let done ← mid.answer env 1 a.choiceId (.cards [1002])
  let after ← done.advanceTurn env []
  -- A whole-round caller may stage the same answers or submit both up front.
  let answers : Sts2Model.Multiplayer.ChoiceStream := [(2,0,.cards [2001]), (1,0,.cards [1002])]
  let (whole, _, _, unused, outcome) ← execEnemyTurnHeadless env cs 0 answers
  let start ← execEnemyTurnResumable env cs
  let some firstPause := start.pending | throw "missing first round pause"
  let second ← resumeCardPlay env start.combat firstPause 0 [(1,0,.cards [1002])] start.sync
  let some secondPause := second.pending | throw "missing second round pause"
  let resumed ← resumeCardPlay env second.combat secondPause 0 [(2,0,.cards [2001])] second.sync
  -- One forced discard, one manual. The forced pick is a hook continuation,
  -- never an answer, and cannot flush while the other seat is suspended.
  let short := cs.updatePlayer 1 fun p => { p with combatState := p.combatState.map fun pcs =>
    { pcs with piles.hand := pcs.piles.hand.filter (·.instanceId != 1001) } }
  let firstVote ← (Driver.init short b.sync).step env 1 (.endPlayerTurn true)
  let both ← firstVote.step env 2 (.endPlayerTurn true)
  let [(_,forced),(_,manual)] := both.pending | throw "missing post-play reservations"
  let some before := (both.combat.findPlayer 1).bind (·.combatState) | throw "missing auto owner"
  let waiting ← both.resumeAutomatic env 1 forced.choiceId
  let completed ← waiting.answer env 2 manual.choiceId (.cards [2001])
  let autoOk := before.phase == .autoPostPlay && before.piles.play.map (·.instanceId) == [1000] &&
    before.piles.hand.map (·.instanceId) == [1002] && !Driver.ready both.combat 1 &&
    !(both.answer env 1 forced.choiceId (.cards [1002])).isOk &&
    !(both.resumeAutomatic env 2 manual.choiceId).isOk &&
    !(waiting.resumeAutomatic env 1 forced.choiceId).isOk && !(waiting.advanceTurn env []).isOk &&
    waiting.sync == both.sync && completed.awaitingFlush && completed.pending.isEmpty &&
    completed.sync.recordedChoices == [(2, manual.choiceId, .cards [2001])]
  return autoOk && a.chooser == 1 && c.chooser == 2 && one.pending.isEmpty &&
    unused.isEmpty && outcome == .ongoing && resumed.pending.isNone && resumed.combat == whole &&
    whole.roundNumber == cs.roundNumber + 1 && second.combat.roundNumber == cs.roundNumber &&
    !(execEnemyTurnHeadless env cs 0 ((1,0,.cards [1002]) :: answers)).isOk &&
    !paused.awaitingFlush && !(paused.advanceTurn env []).isOk &&
    !(paused.step env 1 .undoEndPlayerTurn).isOk && mid.pending.length == 1 &&
    !mid.awaitingFlush && !(mid.answer env 2 c.choiceId (.cards [2001])).isOk &&
    done.pending.isEmpty && done.awaitingFlush && done.queues.queues.all (·.actions.isEmpty) &&
    done.sync.recordedChoices == [(2,c.choiceId,.cards [2001]), (1,a.choiceId,.cards [1002])] &&
    (done.combat.findCreature 101).any (·.block == 20) &&
    (done.combat.findCreature 102).any (·.block == 8) &&
    after.combat.roundNumber == cs.roundNumber + 1 && !(after.advanceTurn env []).isOk

/-- A lethal Mayhem play must not be overwritten by a second victory check.
    A nonlethal choice resumes within the batch rather than starting it over. -/
private def autoPreBatch : Except String Bool := do
  let b ← first 1 (.standard 10)
  let some spray := instantiateCard "DAGGER_SPRAY" 1 1000 | throw "missing Dagger Spray"
  let some survivor := instantiateCard "SURVIVOR" 1 1001 | throw "missing Survivor"
  let some extra := instantiateCard "DEFEND_SILENT" 1 1002 | throw "missing Defend"
  let start := fun (cards : List CardInstance) =>
    let cs := b.combat.updatePlayer 1 fun x => { x with combatState := x.combatState.map fun pcs =>
      { pcs with piles.draw := cards } }
    let cs := { cs with enemies := cs.enemies.map fun e => { e with currentHp := 1 } }
    (applyPower cs (env.behaviorReg cs) (mkGenPower "MAYHEM_POWER" .buff .counter .none false)
      101 (Dec.ofNat 2) none).1
  let killed ← runAutoPhase env (start [spray, survivor]) 1 false 0 b.sync
  let waiting ← runAutoPhase env (start [survivor, extra, spray]) 1 false 0 b.sync
  let some choice := waiting.pending | throw "expected a Mayhem discard"
  let option :: _ := choice.candidates | throw "missing discard candidates"
  let ready ← resumeCardPlay env waiting.combat choice 1 [(1,choice.choiceId,.cards [option])] waiting.sync
  let some pcs := (ready.combat.findPlayer 1).bind (·.combatState) | throw "missing phase owner"
  return killed.outcome == .victory && !killed.combat.isInProgress && killed.pending.isNone &&
    killed.sync == b.sync && ready.pending.isNone && ready.outcome == .ongoing &&
    pcs.phase == .play && pcs.piles.draw.map (·.instanceId) == [1000] &&
    (ready.combat.findCreature 101).any (·.block == 13) && ready.sync.getChoiceId 1 == choice.choiceId + 1

def allPartyCombatTests : List (String × Bool) :=
  [ ("party_standard_solo", scaling 1 (.standard 10) [27,28] 10)
  , ("party_dread_solo_beckon", scaling 1 ⟨.dread,10⟩ [27,28] 10)
  , ("party_two_enemy_hp_and_block", scaling 2 (.standard 10) [50,50] 20)
  , ("party_explosive_dominion", scaling 2 ⟨.dread,10⟩ [50,50] 20)
  , ("party_three_enemy_hp_and_block", scaling 3 (.standard 10) [75,75] 33)
  , ("party_four_dread_enemy_hp_and_block", scaling 4 ⟨.dread,10⟩ [118,123] 44)
  , ("party_end_undo_and_last_ready", endOrder)
  , ("party_dominion_reservations", opening)
  , ("party_postplay_reverse_flush", autoPostReverseFlush)
  , ("party_preplay_terminal_or_resume", autoPreBatch)
  , ("party_shared_event_fight_once", sharedFight)
  , ("party_discard_while_peer_targets", interleaved)
  , ("party_automatic_discard_resumes", automaticDiscards)
  , ("party_remote_choice_releases_owner_and_serializes_hooks", remoteDraw)
  , ("party_downed_player_and_defeat", down)
  , ("party_dead_seat_skips_setup_until_victory", partialDeath)
  , ("party_only_downed_owners_effect_defers_cleanup", deferredDeath)
  , ("party_spores_include_downed_players_not_pets", sporesAfterDeath)
  , ("party_victory_revives_downed", revive)
  , ("party_doom_switches_after_checkpoint_but_poison_does_not", enemyExitTurns)
  , ("party_first_application_and_queen", powers)
  , ("party_final_act_boss", finalBoss) ]
    |>.map fun (name,result) => (name,result.toOption == some true)

end Sts2Tests.PartyCombatTests
