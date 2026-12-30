import Sts2Model.Run.Expedition.State

namespace Sts2Model.Run

open Core Model Combat Command Multiplayer

/-- A single reservation, not an enumeration of subsets. `cards` is in selector
    order; answer indexed offers by position, pile selections by instance ID.
    An optional offer uses `skipped`, an optional pile uses `cards []`. -/
structure CombatChoiceDomain where
  owner : PlayerId
  chooser : PlayerId
  choiceId : Nat
  cards : List CardInstance
  minimum : Nat
  maximum : Nat
  indexed : Bool
  canSkip : Bool
  deriving Repr, DecidableEq

namespace CombatChoiceDomain

def candidates (q : CombatChoiceDomain) := q.cards.map (·.instanceId)

/-- CardSelectCmd.cs:316–322,329–335 and CardModel.cs:2520–2573. Only the
    draw selector sorts. Equal cards keep their original relative order. -/
private def drawLE (cs : CombatState) (reg : Sts2Model.Hook.BehaviorRegistry)
    (a b : CardInstance) : Bool :=
  let model := (compare a.rarity.ctorIdx b.rarity.ctorIdx).then (compare a.modelId b.modelId)
  if model != .eq then model.isLE else
  let upgrade := (compare a.upgradeLevel b.upgradeLevel).then
    ((compare (a.enchantment.map EnchantmentInstance.modelId) (b.enchantment.map EnchantmentInstance.modelId)).then
      (compare (a.affliction.map AfflictionInstance.modelId) (b.affliction.map AfflictionInstance.modelId)))
  if upgrade != .eq then upgrade.isLE else
  let cost := fun (c : CardInstance) => if c.energyCost.costsX then c.energyCost.capturedXValue
    else (effectiveEnergyCost cs reg c).toNat
  let play := (compare (cost a) (cost b)).then (compare a.baseReplayCount b.baseReplayCount)
  if play != .eq then play.isLE
  else if Dec.eqVal a.baseBlock b.baseBlock then a.baseDamage ≤ b.baseDamage
  else a.baseBlock ≤ b.baseBlock

/-- A teammate can change the pile during a pause. Preserve reservation order
    and intersect with the current source and filter, just as `accepts` does. -/
def pileCards (cs : CombatState) (p : PendingCardChoice) : List CardInstance :=
  let source : PileType := match p.action with
    | .moveFromPile pile .. | .exhaustFromPile pile | .transformFromPile pile .. => pile
    | _ => .hand
  let pile := ((cs.findPlayer p.chooser).bind (·.combatState)).elim [] (·.piles.getPile source)
  let reg := p.behaviorReg cs
  let current := p.action.candidates reg p.upgradeSpec cs p.chooser
  let cards := p.candidates.filterMap fun id =>
    if current.contains id then pile.find? (·.instanceId == id) else none
  if source == .draw then cards.mergeSort (drawLE cs reg) else cards

def ofPending (cs : CombatState) (p : PendingCardChoice) : CombatChoiceDomain :=
  let offer := fun cards canSkip =>
    { owner := p.actionOwner, chooser := p.chooser, choiceId := p.choiceId, cards,
      minimum := if canSkip then 0 else 1, maximum := 1, indexed := true, canSkip : CombatChoiceDomain }
  match p.action with
  | .choosePower offers => offer (offers.map (·.1)) false
  | .chooseOfferedCard cards canSkip _ => offer cards canSkip
  | _ => { owner := p.actionOwner, chooser := p.chooser, choiceId := p.choiceId,
           cards := pileCards cs p, minimum := p.minimum, maximum := p.maximum,
           indexed := false, canSkip := p.minimum == 0 }

def accepts (q : CombatChoiceDomain) (result : ChoiceResult) : Bool :=
  match result with
  | .index i => q.indexed && i < q.cards.length
  | .skipped => q.indexed && q.canSkip
  | .cards ids =>
    let count := ids.length
    !q.indexed && q.minimum ≤ count && count ≤ q.maximum && ids.eraseDups.length == count &&
      ids.all (fun id => q.cards.any (·.instanceId == id))
  | .creature _ => false

end CombatChoiceDomain

/-- Legal external inputs at one driver boundary. Internal resumes and the
    BeforeFlush transition are not decisions made by a player. -/
structure CombatDecision where
  player : PlayerId
  creature : Option CreatureId := none
  actions : List ExpeditionCombatInput := []
  choices : List CombatChoiceDomain := []
  deriving Repr, DecidableEq

namespace CombatDecision

private def plays (cs : CombatState) (env : EffectEnv) (p : Player) (pcs : PlayerCombatState)
    (card : CardInstance) : List ExpeditionCombatInput :=
  match preflightCardPlay env cs p pcs card with
  | .ok (some _) =>
    let kind := (env.behaviorReg cs card.modelId).cardTargetType cs card
    let targeted := fun (creatures : List Creature) => creatures.filterMap fun c =>
      if Driver.legalTarget cs p kind (some c.id) then some (ExpeditionCombatInput.playCard card.instanceId (some c.id))
      else none
    match kind with
    | .anyEnemy => targeted cs.enemies
    | .anyAlly => targeted cs.allies
    | _ => [.playCard card.instanceId]
  | _ => []

/-- PotionModel.cs:264–299, UsePotionAction.cs:113–126. The potion target
    is explicit even for the owner, unlike a self card. Automatic potions
    can still be discarded. -/
private def potions (cs : CombatState) (env : EffectEnv) (p : Player) : List ExpeditionCombatInput :=
  p.potions.zipIdx.flatMap fun (slot, i) => Id.run do
    let some pot := slot | return []
    let discard := ExpeditionCombatInput.discardPotion i
    let some prog := env.potionEffect pot.modelId | return [discard]
    if prog.usage == .automatic then return [discard]
    let targeted := fun (creatures : List Creature) => creatures.filterMap fun c =>
      if (resolvePotionTarget cs p.creatureId prog.targetType (some c.id)).isSome then
        some (ExpeditionCombatInput.usePotion i (some c.id))
      else none
    let uses := match prog.targetType with
      | .self => [.usePotion i (some p.creatureId)]
      | .anyEnemy => targeted cs.enemies
      | .anyAlly | .anyPlayer => targeted cs.allies
      | _ => [.usePotion i]
    return uses ++ [discard]

/-- Queue cancellation, phase, life, and turn participation are shared with
    `Driver.step`. Only card actions have the additional choice-cancel guard
    (ActionQueueSet.EnqueueWithoutSynchronizing). -/
private def actionsFor (d : Driver) (env : EffectEnv) (pid : PlayerId) : List ExpeditionCombatInput := Id.run do
  let cs := d.combat
  if Driver.ready cs pid then
    if (tryUndoReadyToEndTurn cs pid).2 && (d.prepareAction pid .undoEndPlayerTurn).isOk then
      return [.undoEndTurn]
    return []
  let .ok (p, pcs, _, _) := d.prepareAction pid (.endPlayerTurn true) | return []
  let env := Driver.executable env
  let cards := if d.queues.queues.any (fun q => q.ownerId == pid && q.cancellingPlayCardActionId.isSome)
    then [] else pcs.piles.hand.flatMap (plays cs env p pcs)
  return cards ++ potions cs env p ++ [.endTurn]

def choiceFor (d : Driver) (pid : PlayerId) (item : Nat × PendingCardChoice) : Option CombatChoiceDomain :=
  let (old, p) := item
  if p.chooser == pid && !p.automatic && (d.prepareResume old).isOk then
    some (.ofPending d.combat p)
  else none

/-- Project before a replay input or on a live expedition driver. A selector
    blocks its chooser and the paused action's owner, not the whole party.
    Enemy-side choices are answerable outside the player's play phase. -/
def project (d : Driver) (env : EffectEnv) (pid : PlayerId) : CombatDecision :=
  if !d.checkInput.isOk || d.combat.isEnding then { player := pid }
  else if d.pending.any (fun item => item.2.chooser == pid) then
    { player := pid, choices := d.pending.filterMap (choiceFor d pid) }
  else
    { player := pid, creature := (d.combat.findPlayer pid).map (·.creatureId), actions := actionsFor d env pid }

def all (d : Driver) (env : EffectEnv) : List CombatDecision :=
  d.combat.players.map fun p => project d env p.playerId

/-- Only choices visible now can be submitted. Do not speculate about
    answers hidden in a future enemy turn. An omitted single-target potion
    target defaults to the user, as in UsePotionAction.cs:115. -/
def canSubmit (q : CombatDecision) (input : ExpeditionCombatInput) : Bool :=
  match input with
  | .answerCardChoice pid id result =>
    pid == q.player && q.choices.any fun c => c.chooser == pid && c.choiceId == id && c.accepts result
  | .usePotion slot none => q.actions.contains input || q.actions.contains (.usePotion slot q.creature)
  | .endTurnWithChoices xs => xs.isEmpty && q.actions.contains .endTurn
  | _ => q.actions.contains input

/-- Project against the current boundary, then run the real queue, synchronizer
    and turn pump once. Execution errors are not converted into legal no-ops. -/
def submit (d : Driver) (env : EffectEnv) (pid : PlayerId) (input : ExpeditionCombatInput) :
    Except String Driver := do
  unless (project d env pid).canSubmit input do throw s!"illegal combat decision for player {pid}"
  input.apply d env pid

end CombatDecision
end Sts2Model.Run
