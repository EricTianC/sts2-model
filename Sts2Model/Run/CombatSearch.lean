import Sts2Model.Run.CombatDecision

/-! Bounded, omniscient search from a live solo combat boundary. The search can see
    the draw pile and RNGs by executing hypothetical inputs. Neither its ordering
    nor its pruning is part of the certificate checker. -/
namespace Sts2Model.Run.CombatSearch

open Core Model Combat Multiplayer

/-- The actor is determined by the combat, not supplied by the witness. A real
    suspended selector can still need an answer after the last enemy dies. -/
def solo (d : Driver) (env : EffectEnv) : Except String PlayerId := do
  let [p] := d.combat.players | throw "combat search requires exactly one player"
  d.checkInput
  if let some msg := d.combat.deathEffectError then throw msg
  if d.combat.isEnding || (d.pending.isEmpty && Hook.isCombatEnding d.combat (env.behaviorReg d.combat)) then
    throw "combat is ending"
  if d.pending.any (·.2.automatic) then throw "automatic combat choice before input"
  return p.playerId

/-- Replay a prefix. Unlike `check`, this deliberately allows a live last state.
    `submit` projects at *each* boundary, including after a choice or turn pump. -/
def replay (d : Driver) (env : EffectEnv) (pid : PlayerId) :
    List ExpeditionCombatInput → Except String Driver
  | [] => .ok d
  | a :: rest =>
    match CombatDecision.submit d env pid a with
    | .error e => .error e
    | .ok next => replay next env pid rest

/-- CombatManager.cs:1488–1501: pending loss beats a kill. Require the driver's
    completed victory, not a heuristic about enemy HP or attack damage. -/
def won (d : Driver) : Bool :=
  d.outcome == .victory && !d.combat.isInProgress && d.combat.isEnding &&
    d.combat.pendingLoss.isNone && d.combat.deathEffectError.isNone &&
    d.pending.isEmpty && !d.awaitingFlush

/-- A certificate consists only of external inputs. Terminal starts, empty
    certificates, extra inputs after termination, and unfinished lines all fail. -/
def check (d : Driver) (env : EffectEnv) (actions : List ExpeditionCombatInput) : Except String Driver :=
  match solo d env with
  | .error e => .error e
  | .ok pid =>
    if actions.isEmpty then .error "empty combat witness" else
    match replay d env pid actions with
    | .error e => .error e
    | .ok final => if won final then .ok final else .error "combat witness did not end in victory"

structure Limits where
  /-- Attempts to submit a candidate, including rejected inputs. The root is free. -/
  maxNodes : Nat
  /-- External actions, including each selector answer and end-turn command. -/
  maxDepth : Nat
  deriving Repr, DecidableEq

structure Stats where
  nodes : Nat := 0
  deepest : Nat := 0
  depthCuts : Nat := 0
  cycles : Nat := 0
  rejected : Nat := 0
  deadEnds : Nat := 0
  defeats : Nat := 0
  firstError : Option String := none
  deriving Repr, DecidableEq

/-- Even `.exhausted` only describes this enumerator's frontier, not UNSAT. -/
inductive Stop where
  | nodeLimit | depthLimit | executionError | noDecisions | exhausted
  deriving Repr, DecidableEq

inductive Result where
  | won (actions : List ExpeditionCombatInput) (final : Driver) (stats : Stats)
  | incomplete (reason : Stop) (stats : Stats)
  deriving Repr

-- A selector may have a nine-digit upper bound (GamblersBrew.cs:27) and a
-- factorial number of valid replies. Force one reply at a time, not one list
-- of replies per depth. Even sibling streams stay suspended during descent.
private inductive Moves where
  | done
  | more (input : ExpeditionCombatInput) (rest : Unit → Moves)

private def each {α : Type} (xs : List α)
    (visit : α → List α → (Unit → Moves) → Moves) (after : Unit → Moves) : Moves :=
  match xs with
  | [] => after ()
  | x :: tail => visit x tail (fun _ => each tail visit after)

private def picks (q : CombatChoiceDomain) (ordered : Bool) (ids rev : List CardInstanceId)
    (after : Unit → Moves) : Nat → Moves
  | 0 => .more (.answerCardChoice q.chooser q.choiceId (.cards rev.reverse)) after
  | n + 1 => each ids (fun id tail next =>
      -- In a combination, no later head can leave enough candidates either.
      if !ordered && tail.length < n then after () else
      let remaining := if ordered && n > 0 then ids.erase id else tail
      picks q ordered remaining (id :: rev) next n) after

private def sizes (q : CombatChoiceDomain) (ordered : Bool) (ids : List CardInstanceId)
    (after : Unit → Moves) (count : Nat) : Nat → Moves
  | 0 => after ()
  | n + 1 => picks q ordered ids [] (fun _ => sizes q ordered ids after (count + 1) n) count

private def offers (q : CombatChoiceDomain) (after : Unit → Moves) (index : Nat) : Nat → Moves
  | 0 => if q.canSkip then .more (.answerCardChoice q.chooser q.choiceId .skipped) after else after ()
  | n + 1 => .more (.answerCardChoice q.chooser q.choiceId (.index index))
      (fun _ => offers q after (index + 1) n)

/-- CardSelectCmd.cs:316–350,675–704 preserves selection order. Only membership
    operations in `applyCardChoice` use combinations. Moves, discard/exhaust,
    transforms, and opaque continuations can distinguish permutations. -/
private def answers (d : Driver) (q : CombatChoiceDomain) (after : Unit → Moves)
    (sample : Bool := false) : Moves :=
  if q.indexed then offers q after 0 q.cards.length else
  let ordered := !d.pending.any fun (_, p) =>
    p.chooser == q.chooser && p.choiceId == q.choiceId && match p.action with
      | .upgradeHand | .addKeywordToHand _ => true
      | _ => false
  let ids := q.candidates.eraseDups
  let hi := min q.maximum ids.length
  -- With a bounded sample, also try a full redraw before permutations of
  -- small selections crowd it out. DFS still sees every reply in size order.
  if sample && hi == ids.length && hi > q.minimum + 1 then
    .more (.answerCardChoice q.chooser q.choiceId (.cards ids))
      (fun _ => sizes q ordered ids after q.minimum (hi - q.minimum))
  else sizes q ordered ids after q.minimum (hi + 1 - q.minimum)

private def selectors (d : Driver) (q : CombatDecision) (sample : Bool) : Moves :=
  each q.choices (fun c _ next => answers d c next sample) (fun _ => .done)

/-- Try enemy-directed actions first. Put ending a turn before throwing away
    a potion, but keep both. Ties retain the projector's hand and slot order. -/
private def priority (cs : CombatState) : ExpeditionCombatInput → Nat
  | .usePotion _ (some id) | .playCard _ (some id) => if cs.enemies.any (·.id == id) then 0 else 1
  | .endTurn => 2
  | .discardPotion _ => 3
  | _ => 1

private def moves (d : Driver) (env : EffectEnv) (pid : PlayerId) : Moves :=
  let q := CombatDecision.project d env pid
  -- Use only canonical projected commands; don't add implicit self targets or
  -- the empty `endTurnWithChoices` synonym admitted for external callers.
  let actions := q.actions.eraseDups.mergeSort (fun a b => priority d.combat a ≤ priority d.combat b)
  each actions (fun a _ next => .more a next) (fun _ => selectors d q false)

private structure Frame where
  driver : Driver
  rev : List ExpeditionCombatInput
  depth : Nat
  remaining : Unit → Moves

/-- Empty sibling streams are popped without charging another search node. -/
private def pop : List Frame → Option (ExpeditionCombatInput × Frame × List Frame)
  | [] => none
  | f :: rest => match f.remaining () with
    | .done => pop rest
    | .more a more => some (a, { f with remaining := more }, rest)

-- Never identify suspended tasks by BEq: their closures aren't comparable.
-- At settled input boundaries compare the whole combat, including private piles,
-- RNGs and history. Queue serial numbers alone needn't justify another loop.
private def repeats (next prev : Driver) : Bool :=
  next.pending.isEmpty && prev.pending.isEmpty && prev.combat.roundNumber == next.combat.roundNumber &&
    prev.combat.history.size == next.combat.history.size && prev.combat == next.combat && prev.sync == next.sync

private inductive Draft where
  | candidate (actions : List ExpeditionCombatInput) (stats : Stats)
  | stopped (reason : Stop) (stats : Stats)

private def finish (stats : Stats) : Draft :=
  let reason := if stats.rejected > 0 then Stop.executionError else if stats.depthCuts > 0 then .depthLimit
    else if stats.deadEnds > 0 then .noDecisions else .exhausted
  .stopped reason stats

private def descend (d : Driver) (env : EffectEnv) (pid : PlayerId) (rev : List ExpeditionCombatInput)
    (depth : Nat) (stack : List Frame) (stats : Stats) : List Frame × Stats :=
  match moves d env pid with
  | .done => (stack, { stats with deadEnds := stats.deadEnds + 1 })
  | .more a tail => (⟨d, rev, depth, fun _ => .more a tail⟩ :: stack, stats)

/-- Tail-recursive DFS with a shared global fuel supply. A failed submission
    costs one node too; it is never treated as a successor or as a defeat. -/
private def walk (env : EffectEnv) (pid : PlayerId) (maxDepth : Nat)
    (stack : List Frame) (stats : Stats) (fuel : Nat) : Draft :=
  match pop stack with
  | none => finish stats
  | some (a, f, parents) => match fuel with
    | 0 => .stopped .nodeLimit stats
    | n + 1 =>
      let depth := f.depth + 1
      let stats := { stats with nodes := stats.nodes + 1, deepest := max stats.deepest depth }
      let stack := f :: parents
      match CombatDecision.submit f.driver env pid a with
      | .error e =>
        let stats := { stats with rejected := stats.rejected + 1, firstError := stats.firstError <|> some e }
        walk env pid maxDepth stack stats n
      | .ok next =>
        match next.outcome with
        | .victory => .candidate (a :: f.rev).reverse stats
        | .defeat => walk env pid maxDepth stack { stats with defeats := stats.defeats + 1 } n
        | .ongoing =>
          let (stack, stats) :=
            if depth ≥ maxDepth then (stack, { stats with depthCuts := stats.depthCuts + 1 })
            else if stack.any (fun f => repeats next f.driver) then (stack, { stats with cycles := stats.cycles + 1 })
            else descend next env pid (a :: f.rev) depth stack stats
          walk env pid maxDepth stack stats n

private def explore (d : Driver) (env : EffectEnv) (pid : PlayerId) (limits : Limits) : Draft :=
  if limits.maxDepth == 0 then .stopped .depthLimit { depthCuts := 1 }
  else if limits.maxNodes == 0 then .stopped .nodeLimit {}
  else
    let (stack, stats) := descend d env pid [] 0 [] {}
    walk env pid limits.maxDepth stack stats limits.maxNodes

/-- Only the independent checker can produce the returned final state. Its
    one replay of the winning line is separate from the exploration budget. -/
private def certify (d : Driver) (env : EffectEnv) (run : PlayerId → Draft) : Except String Result :=
  match solo d env with
  | .error e => .error e
  | .ok pid => match run pid with
    | .stopped reason stats => .ok (.incomplete reason stats)
    | .candidate actions stats => match check d env actions with
      | .error e => .error e
      | .ok final => .ok (.won actions final stats)

/-- Depth-first, first witness. Useful for short exact lines and for inspecting
    all orders of small selectors without the strategic planner's pruning. -/
def search (d : Driver) (env : EffectEnv) (limits : Limits) : Except String Result :=
  certify d env fun pid => explore d env pid limits

private def sampleMoves : Nat → Moves → List ExpeditionCombatInput
  | 0, _ | _, .done => []
  | 1, .more a _ => [a]
  | k + 2, .more a next => a :: sampleMoves (k + 1) (next ())

/-- Heuristic pruning only: don't discard potions, or spend most of a layer
    on interchangeable copies of the same card against the same target. Keep
    the actual projected ID. A selector gets its own bounded reply stream. -/
private def options (d : Driver) (env : EffectEnv) (pid : PlayerId) : List ExpeditionCombatInput :=
  let q := CombatDecision.project d env pid
  if !q.choices.isEmpty then sampleMoves 12 (selectors d q true) else
  let hand := ((d.combat.findPlayer pid).bind (·.combatState)).elim [] (·.piles.hand)
  let actions := q.actions.filter fun a => match a with
    | .discardPotion _ => false
    | _ => true
  actions.eraseDupsBy fun a b => match a, b with
    | .playCard i x, .playCard j y =>
      x == y && (hand.find? (·.instanceId == i)).any fun c =>
        (hand.find? (·.instanceId == j)).any fun e =>
          c.modelId == e.modelId && c == { e with instanceId := i, deckVersionId := c.deckVersionId }
    | _, _ => a == b

private structure Line where
  driver : Driver
  rev : List ExpeditionCombatInput
  depth : Nat
  turn : Nat
  hp : Nat
  stock : Nat
  value : Int
  pressure : Int

private def powers (c : Creature) : Int :=
  c.powers.foldl (fun score p =>
    let magnitude : Int := 3 + min 6 p.amount.natAbs
    match p.typeForCurrentAmount with
    | .buff => score + magnitude
    | .debuff => score - magnitude
    | .none => score) 0

private def danger (cs : CombatState) : Nat :=
  cs.enemies.foldl (fun n c =>
    if !c.isAlive then n else
    let hp := c.currentHp - (c.getPowerAmount Command.doomPowerModelId).toNat
    let burden := hp + c.block / 2 + 2 * hp.log2 + 8
    n + if c.isSecondaryEnemy then burden / 2 else burden) 0

/-- Comparable only *within* a layer. Block is speculative during play; after
    crossing the turn boundary the driver accounts for the real incoming hits,
    enemy deaths, extra turns, power ticks and draws. Keep an offensive score
    too so a lethal combo needn't compete on temporary block alone. -/
private def evaluate (d : Driver) (rev : List ExpeditionCombatInput) (depth : Nat) : Line :=
  let cs := d.combat
  let hp := cs.allies.foldl (fun n c => if c.isPlayer then n + c.currentHp else n) 0
  let stock := cs.players.foldl (fun n p => n + p.potions.countP Option.isSome) 0
  let pcs := cs.players.head?.bind (·.combatState)
  let turn := pcs.elim cs.roundNumber (·.turnNumber)
  let attacking := cs.enemies.any fun e => e.isAlive && e.monster.any (·.intendsToAttack)
  let guard := cs.allies.foldl (fun n c =>
    n + (if attacking then min 24 c.block else 0) + if c.isPet then min 20 c.currentHp else 0) 0
  let resources := pcs.elim 0 fun p =>
    4 * p.energy + 2 * min 8 p.stars + 6 * p.orbQueue.orbs.length + 2 * p.availableArrowCount +
      p.piles.hand.countP (fun c => c.cardType == .attack || c.cardType == .skill || c.cardType == .power)
  let setup := cs.allies.foldl (fun n c => n + powers c) 0 -
    cs.enemies.foldl (fun n c => n + powers c) 0
  let attack := setup + resources + (if d.pending.isEmpty then 0 else 6) - (danger cs : Int)
  let reserve := if cs.roomType == .boss || hp ≤ 15 then 10 else 22
  let value := attack + (3 * hp + 2 * guard + reserve * stock : Nat)
  let pressure := attack + (hp + 4 * stock : Nat)
  ⟨d, rev, depth, turn, hp, stock, value, pressure⟩

private def healthier (x y : Line) : Bool :=
  x.hp > y.hp || (x.hp == y.hp && x.stock > y.stock)

/-- Keep a fast damage line alongside the survival beam. Equal tactical
    scores need not be equivalent states: this is a diversity heuristic,
    never a cycle proof or a reason to reject a witness. -/
private def select (xs : List Line) (width : Nat) : List Line := Id.run do
  let sorted := xs.reverse.mergeSort (fun a b => a.value ≥ b.value)
  let best :: rest := sorted | return []
  if width == 1 then return [best]
  let some fast := sorted.maxOn? (·.pressure) | return [best]
  let hand := fun (x : Line) => (x.driver.combat.players.head?.bind (·.combatState)).elim [] (·.piles.hand)
  let mut kept := [best]
  for x in fast :: rest do
    if kept.any (fun y =>
        x.value == y.value && x.pressure == y.pressure && x.hp == y.hp && x.stock == y.stock &&
        x.driver.combat.enemies == y.driver.combat.enemies && hand x == hand y) then continue
    kept := x :: kept
    if kept.length == width then break
  return kept.reverse

private structure Wave where
  stats : Stats := {}
  current : List Line := []
  future : List Line := []
  winner : Option Line := none
  truncated : Bool := false

/-- One more external input, including a possible real end-turn simulation,
    from each branch of the beam. Depth and node budgets span *all* turns. -/
private def expand (env : EffectEnv) (pid : PlayerId) (limits : Limits)
    (wave : Wave) (line : Line) : Wave := Id.run do
  let mut w := wave
  let actions := options line.driver env pid
  if actions.isEmpty then
    return { w with stats.deadEnds := w.stats.deadEnds + 1 }
  let depth := line.depth + 1
  for a in actions do
    if w.stats.nodes ≥ limits.maxNodes then return { w with truncated := true }
    w := { w with stats := { w.stats with nodes := w.stats.nodes + 1, deepest := max depth w.stats.deepest } }
    match CombatDecision.submit line.driver env pid a with
    | .error e =>
      w := { w with stats := { w.stats with
        rejected := w.stats.rejected + 1, firstError := w.stats.firstError <|> some e } }
    | .ok next =>
      match next.outcome with
      | .defeat => w := { w with stats.defeats := w.stats.defeats + 1 }
      | .victory =>
        let win := evaluate next (a :: line.rev) depth
        if w.winner.all (fun old => healthier win old ||
            (win.hp == old.hp && win.stock == old.stock && depth < old.depth)) then
          w := { w with winner := some win }
      | .ongoing =>
        if depth ≥ limits.maxDepth then
          w := { w with stats.depthCuts := w.stats.depthCuts + 1 }
        else if repeats next line.driver then
          w := { w with stats.cycles := w.stats.cycles + 1 }
        else
          let child := evaluate next (a :: line.rev) depth
          if child.turn != line.turn then w := { w with future := child :: w.future }
          else w := { w with current := child :: w.current }
  return w

private def beam (d : Driver) (env : EffectEnv) (pid : PlayerId) (limits : Limits) : Draft := Id.run do
  if limits.maxDepth == 0 then return .stopped .depthLimit { depthCuts := 1 }
  let root := evaluate d [] 0
  let mut active := [root]
  let mut scale := 1
  let mut pruned := false
  let mut w : Wave := {}
  let mut start := 0
  let mut layer := 0
  -- Each nonempty expansion spends at least one submission. Narrow the
  -- beam for long fights and bank completed turns separately so a cheap
  -- chain of plays can't starve all subsequent draws.
  for _ in [:limits.maxNodes] do
    let first :: _ := active | break
    let turns := 1 + danger first.driver.combat / 16
    let slice := min 160 (max 16 ((limits.maxNodes - start) / turns))
    let width := min 6 (slice / 16) * scale
    let quota := slice * scale * scale
    for line in active do
      if w.stats.nodes ≥ limits.maxNodes then
        w := { w with truncated := true }
        break
      w := expand env pid limits w line
    if w.truncated then break
    layer := layer + 1
    let (same, later) := match w.winner with
      | none => (w.current, w.future)
      | some win => (w.current.filter (healthier · win), w.future.filter (healthier · win))
    if same.isEmpty || (!later.isEmpty && layer ≥ 4 && w.stats.nodes - start ≥ quota) then
      let carry := (width + 1) / 2
      pruned := pruned || !same.isEmpty || later.length > carry
      active := select later carry
      w := { w with current := [], future := [] }
      start := w.stats.nodes
      layer := 0
      -- A narrow frontier can die with most of the budget unused. Reopen
      -- only a pruned search, with more siblings and longer within-turn
      -- chains. Keep the cumulative node charge, not the discarded states.
      if active.isEmpty && w.winner.isNone && pruned && 2 * start ≤ limits.maxNodes &&
          w.stats.depthCuts == 0 && w.stats.rejected == 0 && w.stats.deadEnds == 0 then
        active := [root]
        scale := scale * 2
        pruned := false
    else
      pruned := pruned || same.length > width
      active := select same width
      w := { w with current := [], future := later }
    if w.stats.nodes ≥ limits.maxNodes then break
  if let some best := w.winner then return .candidate best.rev.reverse w.stats
  if !active.isEmpty && w.stats.nodes ≥ limits.maxNodes then return .stopped .nodeLimit w.stats
  return finish w.stats

/-- Turn-aware heuristic search. A win is independently replayed; an
    incomplete result makes no claim about pruned or unexplored branches. -/
def plan (d : Driver) (env : EffectEnv) (limits : Limits) : Except String Result :=
  certify d env fun pid => beam d env pid limits

end Sts2Model.Run.CombatSearch
