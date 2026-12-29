import Sts2Model.Content.Encounters.Decisions
import Sts2Sim.ReplayWorker.Projection
import Sts2Sim.RunProjection

/-! Network identities for live player actions. Each scalar offer carries its
    internal action, so the inverse never searches by card name or price. -/
namespace Sts2Sim.RunSession

open Lean Sts2Model.Core Sts2Model.Model Sts2Model.Run Sts2Model.Content Sts2Model.Combat
open Sts2Model.Multiplayer Sts2Sim.ReplayWorker

abbrev Fields := List (String × Json)

def field [FromJson α] (j : Json) (key : String) : Except String α := do
  fromJson? (← j.getObjVal? key)

private def action (kind : String) (args : Fields := []) := Json.mkObj (("kind", toJson kind) :: args)

inductive Reply where
  | scalar (a : PlayerAction)
  | deck (id : Nat)
  | offer (id : Nat)
  | bundle (id : Nat)
  | battle (c : CombatChoiceDomain)

structure Offer where
  json : Json
  reply : Reply

private def optionCard (card : CardInstance) (deck net : Option Nat) : Json :=
  Json.mkObj [("entry", toJson card.modelId.entry), ("upgrade", toJson card.upgradeLevel),
              ("deck_index", toJson deck), ("combat_card_index", toJson net)]

private def selector (reply : Reply) (id lo hi : Nat) (cancel : Bool) (cards : List Json) : Offer :=
  let extra := if cancel && lo > 0 then [("cancelable", toJson true)] else []
  ⟨action "answer_choice" ([("choice_id", toJson id), ("min_select", toJson lo),
    ("max_select", toJson (min hi cards.length)), ("options", toJson cards)] ++ extra), reply⟩

private def deckOffer (s : Expedition) (id : Nat) (sel : RoomSelection) : Except String Offer := do
  let deck := (← s.singlePlayer).deck
  let cards ← if sel.isGrid then do
      let cs ← match s.phase with
        | .ancient (.grid _ cs ..) | .relicCardGrid cs .. | .eventCardGrid cs .. => pure cs
        | _ => throw "missing generated grid"
      pure (cs.map fun c => optionCard c none none)
    else sel.candidates.mapM fun cid => do
      let some (c, i) := deck.zipIdx.find? (·.1.instanceId == cid) | throw s!"absent deck candidate: {cid}"
      pure (optionCard c (some i) none)
  return selector (.deck id) id sel.minCount sel.maxCount sel.canCancel cards

private def potion (p : Player) (slot : Nat) : Except String Fields := do
  let some pot := p.potions[slot]?.join | throw "empty potion slot"
  return [("slot", toJson slot), ("entry", toJson pot.modelId.entry)]

private def target : Option CreatureId → Fields
  | some id => [("target_id", toJson id)]
  | none => []

def battleOffers (fight : CombatSession) (q : CombatDecision) : Except String (List Offer) := do
  let some p := fight.combat.findPlayer q.player | throw "unknown combat player"
  let some pcs := p.combatState | throw "missing player combat state"
  let net := fight.cardIndex (indexCards fight.combat.enteredCardIds)
  let mut out := []
  for a in q.actions do
    let payload ← match a with
      | .playCard cid tid => do
        let some (c, i) := pcs.piles.hand.zipIdx.find? (·.1.instanceId == cid) | throw "card not in hand"
        pure (action "play_card" ([("entry", toJson c.modelId.entry), ("hand_index", toJson i),
          ("combat_card_index", toJson (← net cid))] ++ target tid))
      | .usePotion slot tid => do pure (action "use_potion" ((← potion p slot) ++ target tid))
      | .discardPotion slot => do pure (action "discard_potion" (← potion p slot))
      | .endTurn => pure (action "end_turn")
      | .undoEndTurn => pure (action "undo_end_turn")
      | _ => throw "invalid scalar combat input"
    out := (⟨payload, .scalar (.combat a)⟩ : Offer) :: out
  for c in q.choices do
    let cards ← c.cards.mapM fun x => do
      let idx ← if c.indexed then pure none else some <$> net x.instanceId
      pure (optionCard x none idx)
    out := selector (.battle c) c.choiceId c.minimum c.maximum c.canSkip cards :: out
  return out.reverse

private def cardCount (s : Expedition) (i j : Nat) : Except String Nat := do
  match ← (← s.rewardAt i).select j with
  | .cards cs .. => return cs.length
  | .rolledCards cs => return cs.length
  | _ => throw "expected card reward"

def quoteFields (id : Nat) (entry : String) (price : Nat) : Fields :=
  [("entry_id", toJson id), ("entry", toJson entry), ("cost", toJson price)]

def fakeQuote (vars : InternalData) (id : Nat) : Except String Fields := do
  let some entry := vars.getStr? s!"slot{id}" | throw "missing event merchandise"
  let some cost := vars.getNat? s!"price{id}" | throw "missing event price"
  return quoteFields id entry cost

def toolName : CrystalSphereTool → String
  | .small => "small"
  | .big => "big"

private def roomPayload (s : Expedition) (a : RoomAction) : Except String (Option Json) := do
  let claim := fun (i : Nat) (card : Option Nat) => action "claim_reward" (("reward_index", toJson i) ::
    match card with | some k => [("card_index", toJson k)] | none => [])
  match a with
  | .tool t => return some (action "sphere_tool" [("tool", toJson (toolName t))])
  | .click x y => return some (action "sphere_click" [("x", toJson x), ("y", toJson y)])
  | .map c =>
    let some pt := s.nav.actMap.getPoint c | throw "missing destination"
    return some (action "select_map_node" [("col", toJson c.col), ("row", toJson c.row),
      ("point_type", toJson (RunProjection.pointType pt.pointType))])
  | .event _ "FAKE_MERCHANT" _ opt _ =>
    let .event (.active _ _ _ vars) := s.phase | throw "missing event data"
    if opt == "THROW_FOUL_POTION" then return some (action "throw_foul_potion")
    let some id := (opt.drop 4).toString.toNat? | throw s!"unknown merchant command: {opt}"
    return some (action "buy" (← fakeQuote vars id))
  | .grant _ => return some (action "choose_event_option" [("index", toJson 0)])
  | .buyBlitz i kind => return some (action "buy" (quoteFields i kind.name 0))
  | .ancient i _ | .event i .. => return some (action "choose_event_option" [("index", toJson i)])
  | .eventExit .. | .leaveRoom => return some (action "leave_room")
  | .buy i item price => return some (action "buy" (quoteFields i (item.elim "CARD_REMOVAL" (·.entry)) price))
  | .rest opt => return some (action "rest" [("option", toJson (RoomAction.restOptionId opt))])
  | .openChest => return some (action "open_chest")
  | .treasure i => return some (action "take_treasure" [("index", toJson i)])
  | .claim i j k =>
    if j != 0 then throw "linked reward selection needs an alternative index"
    let offer ← (← s.rewardAt i).select j
    return some (claim i (if Expedition.isSpecialCard offer then none else k))
  | .cardBack i j => return some (claim i (some (← cardCount s i j)))
  | .sacrifice i j => return some (claim i (some ((← cardCount s i j) + 1)))
  | .reroll i => return some (claim i (some ((← cardCount s i 0) + 1)))
  | .proceedRewards => return some (action "proceed_rewards")
  | .discardPotion i =>
    -- The vote and final confirmation are modal.
    if s.phase == .nextAct || s.phase == .finalEvent then return none
    return some (action "discard_potion" (← potion (← s.singlePlayer) i))
  | .advanceAct => return some (action "advance_act")
  | .confirmVictory => return some (action "confirm_victory")
  | .skip _ | .terminal _ => return none -- decline is a component of Proceed, not a button
  | _ => throw s!"unsupported solo room command: {repr a}"

def offers (s : Expedition) (fight : Option CombatSession) (ob : Observation) (choice : Nat) :
    Except String (List Offer) := do
  match ob.domain with
  | .combat q =>
    let some cs := fight | throw "missing combat session"
    battleOffers cs q
  | .selection id sel => return [← deckOffer s id sel]
  | .room ds =>
    if let .relicCardChoice cards .. := s.phase then
      return [selector (.offer choice) choice 0 1 true (cards.map fun c => optionCard c none none)]
    if let .relicBundleChoice bundles _ := s.phase then
      let encode := fun (c : CardInstance) =>
        Json.mkObj [("entry", toJson c.modelId.entry), ("upgrade", toJson c.upgradeLevel)]
      let rows := bundles.map fun pack => Json.mkObj [("bundle", toJson (pack.map encode))]
      return [selector (.bundle choice) choice 1 1 false rows]
    let mut out := []
    for d in ds do
      let some json ← roomPayload s d.action | continue
      out := (⟨json, .scalar (.room d.action)⟩ : Offer) :: out
    return out.reverse

private def answer (reply : Reply) (id : Nat) (indices : List Nat) : Except String PlayerAction := do
  match reply with
  | .scalar .. => throw "not a selector"
  | .deck _ => return .selection id indices
  | .offer _ =>
    if indices.length > 1 then throw "expected a single card or skip"
    return .room (.relicCard indices.head?)
  | .bundle _ =>
    let [index] := indices | throw "expected exactly one bundle"
    return .room (.bundle index)
  | .battle c =>
    let result ← if c.indexed then do
        match indices with
        | [] => pure ChoiceResult.skipped
        | [i] => pure (.index i)
        | _ => throw "expected one combat offer"
      else do
        let ids ← indices.mapM fun i => do
          let some card := c.cards[i]? | throw "combat choice out of range"
          pure card.instanceId
        pure (.cards ids)
    return .combat (.answerCardChoice c.chooser id result)

def decode (options : List Offer) (input : Json) : Except String PlayerAction := do
  if (← field input "kind" : String) == "answer_choice" then
    let id : Nat ← field input "choice_id"
    let indices : List Nat ← field input "option_indices"
    unless input == action "answer_choice" [("choice_id", toJson id), ("option_indices", toJson indices)] do
      throw "unexpected choice fields"
    for opt in options do
      match opt.reply with
      | .deck k | .offer k | .bundle k => if k == id then return ← answer opt.reply id indices
      | .battle c => if c.choiceId == id then return ← answer opt.reply id indices
      | .scalar _ => continue
    throw "no such reservation"
  let some ⟨_, .scalar a⟩ := options.find? (·.json == input) | throw "unknown or stale decision"
  return a

end Sts2Sim.RunSession
