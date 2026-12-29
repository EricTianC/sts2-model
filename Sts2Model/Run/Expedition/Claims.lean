import Sts2Model.Run.Expedition.Navigation
import Sts2Model.Run.Expedition.Merchant

namespace Sts2Model.Run

open Sts2Model.Multiplayer
open Sts2Model.Core Sts2Model.Model Sts2Model.Hook Sts2Model.Combat Sts2Model.Command

namespace Expedition

private def selectRewardCard (env : EffectEnv) (owner : PlayerId) (offer : ExpeditionOffer)
    (slot : Nat) : Except String CardInstance := do
  match offer with
  | .cards choices .. =>
      choices[slot]?.elim (.error "card reward index out of range") .ok
  | .rolledCards choices =>
      let some picked := choices[slot]? | throw "card reward index out of range"
      Expedition.materializeOfferedCard env owner "reward" picked.candidate picked.upgraded
  | _ => throw "reward is not a card reward"

protected def claimGold (env : EffectEnv) (s : Expedition) (i j : Nat) : Except String Expedition := do
  let r ← s.rewardAt i
  match ← r.select j with
  | .gold n =>
      let p ← s.singlePlayer
      let (gained, nextHp, nextMaxHp) := applyRunGoldGain env.runRelic p n s.currentHp s.maxHp
      let settled := s.settle i r (.claimed j none)
      pure
        { settled with
          nav.runState.gold := settled.nav.runState.gold + gained
          currentHp := nextHp
          maxHp := nextMaxHp }
  | _ => throw "reward is not gold"

protected def claimCard (env : EffectEnv) (s : Expedition) (i k j : Nat) : Except String Expedition := do
  let r ← s.rewardAt i
  let offer ← r.select j
  let p ← s.singlePlayer
  let card ← selectRewardCard env p.playerId offer k
  let state := s.deckState p
  let result ← if Expedition.isSpecialCard offer then do
      -- SpecialCardReward.OnSelect adds the card itself; only hook-created copies need new IDs.
      unless card.ownerId == p.playerId do throw "special card belongs to another player"
      if p.deck.any (·.instanceId == card.instanceId) then throw "special card is already in the deck"
      let owner ← addNewCardToDeck env.runRelic env.upgradeSpec p card card.instanceId
      afterDeckCardAdded env.runRelic env.upgradeSpec
        { state with owner, nextId := max state.nextId (card.instanceId + 1) }
    else state.add env.runRelic env.upgradeSpec card
  return (s.settle i r (.claimed j (some k))).commitDeck result

/-- PaelsWing.cs:73–93: the alternative is present before its next relic
    threshold. Only a triggering sacrifice can open a nested selector. -/
def sacrificeSource (env : EffectEnv) (p : Player) : Option (Nat × RelicInstance × Bool) := do
  guard p.isActiveForHooks
  let idx ← p.relics.findIdx? fun r => !r.isMelted && (env.runRelic r.modelId).sacrificeCardsForRelicEvery.isSome
  let relic ← p.relics[idx]?
  let every ← (env.runRelic relic.modelId).sacrificeCardsForRelicEvery
  return (idx, relic, (relic.counter + 1) % Int.ofNat every == 0)

protected def sacrificeCardReward (env : EffectEnv) (s : Expedition) (i j : Nat)
    (selected : Option (List CardInstanceId)) : Except String Expedition := do
  let r ← s.rewardAt i
  let offer ← r.select j
  if Expedition.isSpecialCard offer then throw "special cards cannot be sacrificed"
  match offer with
  | .cards .. | .rolledCards .. => pure ()
  | _ => throw "reward is not a card reward"
  let p ← s.singlePlayer
  let some (idx, relic, triggers) := sacrificeSource env p | throw "sacrifice alternative unavailable"
  let counter := relic.counter + 1
  let owner := { p with relics := p.relics.set idx { relic with counter } }
  let base := { s.settle i r (.claimed j none) with nav.runState.players := [owner] }
  if !triggers then
    unless selected.isNone do throw "unexpected sacrifice pickup selection"
    return base
  let (mid, next) ← Expedition.drawRelic base p.playerId
  Expedition.applyRelicPickupWithCustomRewards env next p.playerId mid selected

/-- PotionReward.cs:78–91: a full belt leaves the original offer pending.
    NotAllowed consumes it without inserting anything. Explicit, resolved
    claims and merchant purchases require an actual insertion. -/
protected def claimPotion (env : EffectEnv) (s : Expedition) (i j : Nat) (interactive : Bool) :
    Except String Expedition := do
  let r ← s.rewardAt i
  let .potion mid ← r.select j | throw "reward is not a potion"
  let result ← s.procure env (← s.singlePlayer) mid
  if interactive then
    match result with
    | .tooFull => return s
    | .notAllowed => return s.settle i r (.claimed j none)
    | .added _ => pure ()
  let p ← result.require
  pure { s.settle i r (.claimed j none) with nav.runState.players := [p] }

protected def claimRelic (env : EffectEnv) (s : Expedition) (i j : Nat)
    (selected : Option (List CardInstanceId)) : Except String Expedition := do
  let r ← s.rewardAt i
  let (mid, wax) ← match ← r.select j with
    | .relic id => pure (id, false)
    | .waxRelic id => pure (id, true)
    | _ => throw "reward is not a relic"
  let p ← s.singlePlayer
  let settled := s.settle i r (.claimed j none)
  Expedition.applyRelicPickupWithCustomRewards env settled p.playerId mid selected (isWax := wax)

protected def claimRemoval (s : Expedition) (i : Nat) (cid : CardInstanceId) (j : Nat) :
    Except String Expedition := do
  let r ← s.rewardAt i
  match ← r.select j with
  | .cardRemoval =>
      let p ← s.singlePlayer
      let some card := p.deck.find? (·.instanceId == cid) | throw "card to remove is not in deck"
      unless card.isRemovable do throw "card cannot be removed from deck"
      let owner := { p with deck := p.deck.filter (·.instanceId != cid) }
      pure { s.settle i r (.claimed j none) with nav.runState.players := [owner] }
  | _ => throw "reward is not a card removal"

protected def leaveRewards (env : EffectEnv) (s : Expedition) : Except String Expedition := do
  if s.rewards.any (fun r => r.status == .pending) then throw "unresolved combat rewards"
  let s ← match s.requiredRewardCurse with
    | none => pure s
    | some pool => do
        let p ← s.singlePlayer
        Expedition.grantSampledCards env { s with requiredRewardCurse := none } p.playerId pool 1 []
  if let (outer, curse) :: rest := s.suspendedRewards then
    pure { s with rewards := outer, requiredRewardCurse := curse, suspendedRewards := rest }
  else if s.resumeAncient then
    pure { s with phase := .ancient .settled, resumeAncient := false, rewards := [] }
  else if let some evPhase := s.resumeEvent then
    let parentRest := match s.parentRooms with | .event :: rest => rest | rest => rest
    pure { s.setRoom .event with
      phase := .event evPhase, resumeEvent := none, rewards := [], eventRewardRng := none
      encounter := none, parentRooms := parentRest }
  else if s.resumeParent then
    match s.parentRooms with
    | room :: rest => do
      let parent := s.resumeParentRoom room rest
      if let some slot := parent.resumeMerchantSlot then
        Expedition.continueShop env { parent with resumeMerchantSlot := none } slot
      else pure parent
    | [] => throw "missing parent room"
  else pure s.resolved

end Expedition
end Sts2Model.Run
