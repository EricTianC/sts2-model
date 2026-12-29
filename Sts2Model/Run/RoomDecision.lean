import Sts2Model.Run.RoomDecision.Domain

namespace Sts2Model.Run.PartyRun

open Core Model Combat Hook

private def mapVote : RoomAction → Except String MapCoord
  | .map coord => .ok coord
  | _ => .error "expected a map vote"

private def eventVote : RoomAction → Except String Nat
  | .event index _ _ _ true => .ok index
  | _ => .error "expected a shared event vote"

private def treasureVote : RoomAction → Except String (Option Nat)
  | .treasure index => .ok index
  | _ => .error "expected a treasure vote"

/-- Resolve the synchronizer on a persistent snapshot, without committing its
    stream. One result per slot, including losers receiving consolation relics.
    Ballot actions are still the original votes, not the winning option. -/
def ballotSelections (run : PartyRun) (env : EffectEnv) (actions : List RoomAction) :
    Except String (List (Option RoomSelection)) := do
  unless actions.length == run.seats.length do throw "expected one room vote per seat"
  let first :: _ := actions | throw "empty room ballot"
  for (action, slot) in actions.zipIdx do
    unless (← run.roomDecisions env slot).any (·.action == action) do throw "unavailable room vote"
  match first with
  | .map _ =>
    unless actions.all (fun a => (mapVote a).isOk) do throw "expected a map vote"
    return List.replicate actions.length none
  | .event _ _ _ _ true =>
    let (winner, _) ← run.eventBallot env (← actions.mapM eventVote)
    (List.range actions.length).mapM fun slot => do
      let s ← run.atSeat slot
      let view ← s.eventPage env
      RoomDecision.eventSelection env s view.rng (← view.unlocked winner).effects
  | .treasure _ =>
    let ⟨awards, _, _⟩ ← run.treasureAwards (← actions.mapM treasureVote)
    let mut prompts := List.replicate actions.length none
    for (mid, recipient) in awards do
      let some slot := recipient | continue
      let s ← run.atSeat slot
      prompts := prompts.set slot (← RoomSelection.pickup env s (← s.singlePlayer) mid)
    return prompts
  | _ => throw "not a ballot action"

/-- Submit the complete ballot in native seat order. The selection at index i
    belongs to seat i regardless of which seat cast the winning vote. -/
def applyBallot (run : PartyRun) (env : EffectEnv) (hooks : RoomHooks)
    (votes : List (RoomAction × Option (List Nat))) : Except String PartyRun := do
  let decks ← run.ballotSelections env (votes.map Prod.fst)
  for (action, selection) in votes, deck in decks do
    unless (RoomDecision.mk action deck).accepts selection do throw "invalid ballot selection"
  match votes with
  | (.map _, _) :: _ => hooks.travel run (← votes.mapM fun (a, _) => mapVote a)
  | (.event _ _ _ _ true, _) :: _ =>
    run.sharedEvent env (← votes.mapM fun (a, cards) => do pure (← eventVote a, cards))
  | (.treasure _, _) :: _ =>
    run.resolveTreasure env (← votes.mapM fun (a, cards) => do pure (← treasureVote a, cards))
  | _ => throw "expected a room ballot"

/-- Recheck the live offer, including event page, price and item identity.
    Neither a stale menu nor arbitrary ExpeditionActions grant authority. -/
def validateRoom (run : PartyRun) (env : EffectEnv) (slot : Nat) (action : RoomAction)
    (selection : Option (List Nat) := none) : Except String Unit := do
  let options ← run.roomDecisions env slot
  unless options.any (fun d => d.action == action && d.accepts selection) do
    throw "unavailable room action or invalid selection"
  match action with
  | .terminal _ => throw "run already ended"
  | .startCombat _ => throw "start combat with the battle driver"
  | .map _ | .event _ _ _ _ true | .treasure _ =>
    unless run.seats.length == 1 do throw "expected a complete party ballot"
  | _ => pure ()

private def rest (run : PartyRun) (env : EffectEnv) (slot : Nat) (option : RestSiteOptionKind)
    (cards : Option (List Nat)) : Except String PartyRun := do
  let choose := run.choose env slot
  match option, cards with
  | .smith, some [cid] => choose (.restSmith cid)
  | .smith, some [] => choose .cancelSmith
  | .cook, some [] => return run -- CookRestSiteOption.cs:48–51, canceled without spending.
  | .cook, some ids => choose (.restCook ids)
  | .dig, _ => choose (.restDig cards)
  | .heal, _ => choose .restHeal
  | .lift, _ => choose .restLift
  | .clone, _ => choose .restClone
  | .kindle, _ => choose .restKindle
  | .evolve, _ => choose .restEvolve
  | .restore, _ => choose .restRestore
  | .hatch, _ => choose .restHatch
  | _, _ => throw "incomplete rest site choice"

private def claim (run : PartyRun) (env : EffectEnv) (slot i j : Nat) (card : Option Nat)
    (cards : Option (List Nat)) : Except String PartyRun := do
  let choose := run.choose env slot
  let s ← run.atSeat slot
  let offer ← (← s.rewardAt i).select j
  match offer, card, cards with
  | .gold _, _, _ => choose (.claimGold i j)
  | .potion _, _, _ => choose (.selectPotion i j)
  | .relic _, _, _ | .waxRelic _, _, _ => choose (.claimRelic i j cards)
  | .cards .., some k, _ | .rolledCards _, some k, _ => choose (.chooseCard i k j)
  | .cardRemoval, _, some [cid] => choose (.claimCardRemoval i cid j)
  | .cardRemoval, _, some [] => return run -- RewardSynchronizer.cs:326–339.
  | _, _, _ => throw "incomplete reward choice"

private def proceed (run : PartyRun) (env : EffectEnv) (slot : Nat) : Except String PartyRun := do
  let mut current := run
  for (reward, i) in (← run.atSeat slot).rewards.zipIdx do
    if reward.status == .pending then current ← current.choose env slot (.skipReward i)
  current.choose env slot .leaveRewards

/-- Reroll never returns to the reward list. Only the next card choice or
    alternative can complete this invocation of CardReward.OnSelect. -/
private def cardSelector (run : PartyRun) (slot : Nat) (active : Option Nat) : PartyRun :=
  if (run.seats[slot]?.bind (·.progress.activeCardReward)) == active then run
  else { run with seats := run.seats.modify slot fun seat => { seat with progress.activeCardReward := active } }

private def dispatch (run : PartyRun) (env : EffectEnv) (hooks : RoomHooks) (slot : Nat)
    (action : RoomAction) (selection : Option (List Nat)) : Except String PartyRun := do
  let choose := run.choose env slot
  match action with
  | .ancient i _ => choose (.chooseAncientRelic i selection)
  | .grant _ => choose .chooseGrant
  | .buyBlitz index kind => choose (.buyBlitz index kind selection)
  | .map coord => hooks.travel run [coord]
  | .event i _ _ _ true => run.sharedEvent env [(i, selection)]
  | .event i _ _ _ false => choose (.chooseEventOption i selection)
  | .eventExit .. => run.soloEvent env none none
  | .relicCard i => choose (.chooseRelicCard i)
  | .bundle i => choose (.chooseRelicBundle i)
  | .grid =>
    let some indices := selection | throw "missing grid indices"
    choose (.chooseRelicCards indices)
  | .buy id item _ =>
    -- MerchantCardRemovalEntry.cs:47–78: cancellation neither pays nor sells.
    if item.isNone && selection == some [] then return run
    run.buy env slot id selection
  | .rest option => rest run env slot option selection
  | .mend target => run.mend env slot target
  | .openChest => run.openTreasureAt env slot
  | .treasure i => run.resolveTreasure env [(i, selection)]
  | .tool tool => choose (.crystalSphereSetTool tool)
  | .click x y => choose (.crystalSphereClick x y)
  | .claim i j card => return (← claim run env slot i j card selection).cardSelector slot none
  | .cardBack .. => return run.cardSelector slot none
  | .sacrifice i j => return (← choose (.sacrificeCardReward i j selection)).cardSelector slot none
  | .reroll i => return (← choose (.rerollCardReward i)).cardSelector slot (some i)
  | .skip i => choose (.skipReward i)
  | .proceedRewards => proceed run env slot
  | .discardPotion i => choose (.discardPotion i)
  | .leaveRoom => choose .leaveRoom
  | .advanceAct => hooks.advance run
  | .confirmVictory => hooks.confirm run
  | .startCombat _ | .terminal _ => throw "not a room input"

/-- Submit permanent IDs or generated grid slots, not candidate positions.
    The caller owns any explicit synchronizer reservations; `mend` already
    reserves its own target. A failed validation returns no successor. -/
def applyRoom (run : PartyRun) (env : EffectEnv) (hooks : RoomHooks) (slot : Nat) (action : RoomAction)
    (selection : Option (List Nat) := none) : Except String PartyRun := do
  run.validateRoom env slot action selection
  dispatch run env hooks slot action selection

end Sts2Model.Run.PartyRun
