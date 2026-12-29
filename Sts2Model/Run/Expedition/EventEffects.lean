import Sts2Model.Run.Expedition.RestSite

namespace Sts2Model.Run

open Sts2Model.Multiplayer
open Sts2Model.Core Sts2Model.Model Sts2Model.Hook Sts2Model.Combat Sts2Model.Command

namespace Expedition

/-- A permanent card can itself be a map quest. The owner's gold, HP,
    allocator and the marker must all describe the same post-hook deck. -/
private def commitEventDeck (s : Expedition) (result : DeckAcquisition) : Expedition :=
  let after := s.commitDeck result
  let (players, map) := attachSpoilsMapToActMap after.nav.runState.players s.nav.actMap s.nav.runState.currentActIndex
  { after with nav.runState.players := players, nav.actMap := map }

private def grantEventCard (env : EffectEnv) (s : Expedition) (entry : String)
    (configure : CardInstance → CardInstance := id) : Except String Expedition := do
  let state := s.deckState (← s.singlePlayer)
  let some card := Expedition.pickupCardFactory env entry state.owner.playerId state.nextId
    | throw s!"unknown event card: {entry}"
  return commitEventDeck s (← state.add env.runRelic env.upgradeSpec (configure card))

/-- Repeated NextItem + removal, not a shuffle. Preserve the order of the
    remaining deck and consume no draws after the last eligible instance. -/
private def drawDeckTargets (cards : List CardInstance) (count : Nat) (rng : Rng) : List CardInstanceId × Rng := Id.run do
  let mut pool := cards
  let mut stream := rng
  let mut ids := []
  for _ in [:count] do
    let (some card, next) := stream.nextItem pool | break
    stream := next
    ids := card.instanceId :: ids
    pool := pool.filter (·.instanceId != card.instanceId)
  return (ids.reverse, stream)

/-- Execute one declarative `EventEffect` inside an active ordinary/shared event, threading
    the per-event `Rng` and an early-halt flag (`TabletOfTruth.cs:103–108` kill return). -/
protected def applyEventEffect (env : EffectEnv) (s : Expedition) (rng : Rng)
    (selected : Option (List CardInstanceId)) :
    EventEffect → Except String (Expedition × Rng × Bool)
  | .gainGold amount => do
      let p ← s.singlePlayer
      let (gained, hp', maxHp') := applyRunGoldGain env.runRelic p amount s.currentHp s.maxHp
      pure ({ s with nav.runState.gold := s.nav.runState.gold + gained, currentHp := hp', maxHp := maxHp' }, rng, false)
  | .gainGoldDec amount => do
      let p ← s.singlePlayer
      let (gained, hp', maxHp') := applyRunGoldGainDec env.runRelic p amount s.currentHp s.maxHp
      pure ({ s with nav.runState.gold := s.nav.runState.gold + gained, currentHp := hp', maxHp := maxHp' }, rng, false)
  | .loseGold amount =>
      pure ({ s with nav.runState.gold := s.nav.runState.gold - amount }, rng, false)
  | .loseAllGold =>
      pure ({ s with nav.runState.gold := 0 }, rng, false)
  | .gainMaxHp amount =>
      let newMax := s.maxHp + amount
      let newHp := if s.currentHp == 0 then 0 else min newMax (s.currentHp + amount)
      pure ({ s with currentHp := newHp, maxHp := newMax }, rng, false)
  | .loseMaxHp amount => do
      let p ← s.singlePlayer
      let acc : DeckAcquisition := ⟨p, s.nav.runState.gold, s.currentHp, s.maxHp, s.nextInstanceId⟩
      let after ← loseRunMaxHp (some env.behaviorReg) s.nav.runState acc amount
      let base := { s with nav.runState.players := [after.owner], currentHp := after.hp, maxHp := after.maxHp }
      if after.hp == 0 && s.currentHp > 0 then pure ({ base with phase := .terminal .defeat, rewards := [] }, rng, false)
      else pure (base, rng, false)
  | .loseMaxHpOrKill amount => do
      let p ← s.singlePlayer
      let acc : DeckAcquisition := ⟨p, s.nav.runState.gold, s.currentHp, s.maxHp, s.nextInstanceId⟩
      if amount < s.maxHp then
        let after ← loseRunMaxHp (some env.behaviorReg) s.nav.runState acc amount
        let base := { s with nav.runState.players := [after.owner], currentHp := after.hp, maxHp := after.maxHp }
        if after.hp == 0 && s.currentHp > 0 then pure ({ base with phase := .terminal .defeat, rewards := [] }, rng, false)
        else pure (base, rng, false)
      else
        let after ← loseRunMaxHp (some env.behaviorReg) s.nav.runState acc (s.maxHp - 1)
        if after.hp == 0 && s.currentHp > 0 then
          pure ({ s with nav.runState.players := [after.owner], currentHp := 0, maxHp := after.maxHp
                         phase := .terminal .defeat, rewards := [] }, rng, true)
        else if after.hp > 0 then
          let (owner', hp', maxHp') ← applyRunDamage (some env.behaviorReg) s.nav.runState after.owner
            after.hp after.maxHp after.hp DamageProps.nonCardHpLoss
          let base := { s with nav.runState.players := [owner'], currentHp := hp', maxHp := maxHp' }
          if hp' == 0 then pure ({ base with phase := .terminal .defeat, rewards := [] }, rng, true)
          else pure (base, rng, true)
        else
          pure ({ s with nav.runState.players := [after.owner], currentHp := after.hp, maxHp := after.maxHp }, rng, true)
  | .heal amount =>
      let newHp := if s.currentHp == 0 then 0 else min s.maxHp (s.currentHp + amount)
      pure ({ s with currentHp := newHp }, rng, false)
  | .mimicRestSiteHeal => do
      let p ← s.singlePlayer
      let next ← Expedition.offerRunRewards env (← s.healAtRest env p true)
        (restSiteHealRewards env.runRelic p)
      pure (next, rng, false)
  | .dealDamage amount props => do
      let p ← s.singlePlayer
      let (owner, hp', maxHp') ← applyRunDamage (some env.behaviorReg) s.nav.runState p s.currentHp s.maxHp amount props
      let base := { s with nav.runState.players := [owner], currentHp := hp', maxHp := maxHp' }
      if hp' == 0 && s.currentHp > 0 then pure ({ base with phase := .terminal .defeat, rewards := [] }, rng, false)
      else pure (base, rng, false)
  | .addCard entry => do
      pure (← grantEventCard env s entry, rng, false)
  | .addRandomCard entries => do
      let (some entry, rng') := rng.nextItem entries | throw "empty event card pool"
      pure (← grantEventCard env s entry, rng', false)
  | .addGeneratedRewardCard kind => do
      let p ← s.singlePlayer
      let streams := s.nav.rngsFor p.playerId
      let some rewRng := streams.rewards | throw "missing player Rewards RNG"
      let some pool := s.standardRewardPools | throw "missing standard reward pools for event card"
      let (rolled, nextRew) ← match kind with
        | .colorlessDefaultOdds => do
            let (cards, _, next) ← rollStandardCombatCardsCount env.upgradeSpec pool.colorlessCards
              s.nav.runState.currentActIndex .regularEncounter s.nav.rarityOdds rewRng 1 true (rollUpgrade := false)
            pure (cards, next)
        | .classRareUniformNoUpgrade =>
            rollUniformCards pool.cards .rare 1 rewRng
        | .classPowerDefaultOdds => do
            let filtered ← pool.cards.filterM fun cand => do
              let some prefab := cand.template.orElse (fun _ => env.cardFactory cand.modelId.entry p.playerId 0)
                | throw s!"unknown reward card: {cand.modelId.entry}"
              return prefab.cardType == .power
            let (cards, _, next) ← rollStandardCombatCardsCount env.upgradeSpec filtered
              s.nav.runState.currentActIndex .regularEncounter s.nav.rarityOdds rewRng 1 true (rollUpgrade := false)
            pure (cards, next)
        | .classZeroCostDefaultOdds => do
            let filtered ← pool.cards.filterM fun cand => do
              let some prefab := cand.template.orElse (fun _ => env.cardFactory cand.modelId.entry p.playerId 0)
                | throw s!"unknown reward card: {cand.modelId.entry}"
              return prefab.energyCost.canonical == 0 && !prefab.energyCost.costsX
            let (cards, _, next) ← rollStandardCombatCardsCount env.upgradeSpec filtered
              s.nav.runState.currentActIndex .regularEncounter s.nav.rarityOdds rewRng 1 true (rollUpgrade := false)
            pure (cards, next)
      let cards ← rolled.mapM fun c => Expedition.materializeOfferedCard env p.playerId "event" c.candidate c.upgraded
      let result ← modifyRunCards env.runRelic env.upgradeSpec p (.reward false false false false) cards (some nextRew)
      let some finalRew := result.rewardsRng | throw "lost player Rewards RNG"
      let nav1 := s.nav.setPlayerRngs p.playerId { streams with rewards := some finalRew }
      let owner1 := { p with relics := result.relics }
      let base1 := { s with nav := { nav1 with runState.players := [owner1] } }
      let added ← Expedition.addPickupCards env base1 result.cards
      pure (added, rng, false)
  | .addConfiguredCard entry cardType targetType gainsBlock key value => do
      let next ← grantEventCard env s entry fun card =>
        { card with cardType, targetType, gainsBlock, internalData := card.internalData.set key (.str value) }
      pure (next, rng, false)
  | .addRandomCurse => do
      let p ← s.singlePlayer
      let streams := s.nav.rngsFor p.playerId
      let some ncg := streams.nonCombatGeneration | throw "missing player NonCombatGeneration RNG"
      let (picked?, ncg') := ncg.nextItem env.curseModifierPool
      let some entry := picked? | throw "empty curse modifier pool"
      let nav := s.nav.setPlayerRngs p.playerId { streams with nonCombatGeneration := some ncg' }
      pure (← grantEventCard env { s with nav } entry, rng, false)
  | .removeChosenCards count => do
      let p ← s.singlePlayer
      let deck ← removeSelectedCards p.deck count selected
      pure ({ s with nav.runState.players := [{ p with deck }] }, rng, false)
  | .removeChosenCardsMatching tag basicOnly count => do
      let p ← s.singlePlayer
      let deck ← removeSelectedCardsMatching tag basicOnly count p.deck selected
      pure ({ s with nav.runState.players := [{ p with deck }] }, rng, false)
  | .removeCardByInstanceId cid => do
      let p ← s.singlePlayer
      let deck := p.deck.filter (·.instanceId != cid)
      pure ({ s with nav.runState.players := [{ p with deck }] }, rng, false)
  | .upgradeChosenCards count => do
      let p ← s.singlePlayer
      let eligible := p.deck.filter (Command.canOfferCardUpgradeWith env.upgradeSpec)
      let ids ← selectDeckInstances (eligible.map (·.instanceId)) count selected
      let deck ← upgradeDeckInstances env.upgradeSpec p.deck ids
      pure ({ s with nav.runState.players := [{ p with deck }] }, rng, false)
  | .upgradeRandomDeckCard upgradeAll => do
      let p ← s.singlePlayer
      let eligible := p.deck.filter (Command.canOfferCardUpgradeWith env.upgradeSpec)
      let (ids, next) := if upgradeAll then (eligible.map (·.instanceId), rng)
        else drawDeckTargets eligible 1 rng
      let deck ← upgradeDeckInstances env.upgradeSpec p.deck ids
      pure ({ s with nav.runState.players := [{ p with deck }] }, next, false)
  | .upgradeRandomDeckCardsStable count => do
      let p ← s.singlePlayer
      let eligible := p.deck.filter (Command.canOfferCardUpgradeWith env.upgradeSpec)
      let (ids, rng') := stableUpgradeTargets eligible count rng
      let deck ← upgradeDeckInstances env.upgradeSpec p.deck ids
      pure ({ s with nav.runState.players := [{ p with deck }] }, rng', false)
  | .upgradeRandomDeckCardsDistinct count => do
      let p ← s.singlePlayer
      let (pickedIds, curRng) := drawDeckTargets (p.deck.filter (canOfferCardUpgradeWith env.upgradeSpec)) count rng
      let deck ← upgradeDeckInstances env.upgradeSpec p.deck pickedIds
      pure ({ s with nav.runState.players := [{ p with deck }] }, curRng, false)
  | .downgradeRandomDeckCards count => do
      let p ← s.singlePlayer
      let (pickedIds, curRng) := drawDeckTargets (p.deck.filter (·.upgradeLevel > 0)) count rng
      let deck ← p.deck.mapM fun c =>
        if pickedIds.contains c.instanceId then
          Command.downgradeCardWith (Expedition.pickupCardFactory env) env.upgradeSpec c
        else pure c
      pure ({ s with nav.runState.players := [{ p with deck }] }, curRng, false)
  | .cloneEntireDeck => do
      let p ← s.singlePlayer
      let mut state := s.deckState p
      for src in p.deck do
        state ← state.add env.runRelic env.upgradeSpec { src with instanceId := state.nextId, deckVersionId := none }
      pure (commitEventDeck s state, rng, false)
  | .transformChosenCardsRandom count => do
      let p ← s.singlePlayer
      let state : DeckAcquisition := ⟨p, s.nav.runState.gold, s.currentHp, s.maxHp, s.nextInstanceId⟩
      let (nav', res, rng') ← transformDeckCardsWithRng env.runRelic env.upgradeSpec (Expedition.pickupCardFactory env)
        (env.transformationPool false (!s.companions.isEmpty)) s.nav state count rng selected
      pure (commitEventDeck { s with nav := nav' } res, rng', false)
  | .transformChosenBasicTo entry => do
      let p ← s.singlePlayer
      let state : DeckAcquisition := ⟨p, s.nav.runState.gold, s.currentHp, s.maxHp, s.nextInstanceId⟩
      let (nav', res) ← transformDeckCardToFresh env.runRelic env.upgradeSpec (Expedition.pickupCardFactory env)
        s.nav state entry selected
      pure (commitEventDeck { s with nav := nav' } res, rng, false)
  | .enchantChosenCards kind amount count => do
      let p ← s.singlePlayer
      let deck ← enchantSelectedDeckCards kind amount count p.deck selected
      pure ({ s with nav.runState.players := [{ p with deck }] }, rng, false)
  | .enchantChosenCardsFiltered kind amount count cardType => do
      let p ← s.singlePlayer
      let deck ← enchantSelectedDeckCardsFiltered kind amount count cardType p.deck selected
      pure ({ s with nav.runState.players := [{ p with deck }] }, rng, false)
  | .obtainRelic mid => do
      let p ← s.singlePlayer
      pure (← Expedition.applyRelicPickupWithCustomRewards env s p.playerId mid selected, rng, false)
  | .obtainRelicWithData mid initialData => do
      let p ← s.singlePlayer
      pure (← Expedition.applyRelicPickupWithCustomRewards env s p.playerId mid selected none false initialData, rng, false)
  | .obtainRandomRelic entries => do
      let (picked?, rng') := rng.nextItem entries
      let some entry := picked? | throw "empty event relic pool"
      let p ← s.singlePlayer
      pure (← Expedition.applyRelicPickupWithCustomRewards env s p.playerId (ModelId.mkRelic entry) selected, rng', false)
  | .pullAndObtainRelic => do
      let p ← s.singlePlayer
      let (mid, shared1, personal1, rng') := Expedition.pullRewardRelic s s.nav.grabBag s.personalRelicBag rng
      let sMid := { s with nav.grabBag := shared1, personalRelicBag := personal1 }
      pure (← Expedition.applyRelicPickupWithCustomRewards env sMid p.playerId mid selected, rng', false)
  | .pullAndObtainShopRelic rarity => do
      let p ← s.singlePlayer
      let (mid, shared1, personal1) := Expedition.pullRelicOfRarity s s.nav.grabBag s.personalRelicBag rarity
        env.isRelicAllowedInShops
      let sMid := { s with nav.grabBag := shared1, personalRelicBag := personal1 }
      pure (← Expedition.applyRelicPickupWithCustomRewards env sMid p.playerId mid selected, rng, false)
  | .removeRelicAt idx => do
      let p ← s.singlePlayer
      unless idx < p.relics.length do throw "event relic removal index out of range"
      pure ({ s with nav.runState.players := [{ p with relics := p.relics.eraseIdx idx }] }, rng, false)
  | .discardPotionAt slot => do
      let p ← s.singlePlayer
      let some (some _) := p.potions[slot]? | throw "empty event potion slot"
      pure ({ s with nav.runState.players := [{ p with potions := p.potions.set slot none }] }, rng, false)
  | .offerRewards specs => do
      pure (← Expedition.offerRunRewards env s specs, rng, false)
  | .offerUniformPotion => do
      let p ← s.singlePlayer
      let streams := s.nav.rngsFor p.playerId
      let some rewRng := streams.rewards | throw "missing player Rewards RNG"
      let some pool := s.standardRewardPools | throw "missing standard reward pools for event potion"
      unless validOrderedPotionPool pool.potions do throw "invalid ordered potion reward pool"
      match rewRng.nextItem pool.potions with
      | (none, nextRng) =>
          pure ({ s with nav := s.nav.setPlayerRngs p.playerId { streams with rewards := some nextRng } }, rng, false)
      | (some candidate, nextRng) =>
          let nav := s.nav.setPlayerRngs p.playerId { streams with rewards := some nextRng }
          pure (Expedition.showCustomRewards { s with nav } [.independent (.potion candidate.modelId)], rng, false)
  | .offerSpecificPotion entry count => do
      let offers := List.replicate count (ExpeditionReward.independent (.potion (ModelId.mkPotion entry)))
      pure (if offers.isEmpty then s else Expedition.showCustomRewards s offers, rng, false)
  | .offerPotionOfRarity rarity => do
      let p ← s.singlePlayer
      let streams := s.nav.rngsFor p.playerId
      let some rewRng := streams.rewards | throw "missing player Rewards RNG"
      let matching := (env.outOfCombatPotionPool p).filter (·.2 == rarity)
      match rewRng.nextItem matching with
      | (none, nextRng) =>
          pure ({ s with nav := s.nav.setPlayerRngs p.playerId { streams with rewards := some nextRng } }, rng, false)
      | (some (entry, _), nextRng) =>
          let nav := s.nav.setPlayerRngs p.playerId { streams with rewards := some nextRng }
          pure (Expedition.showCustomRewards { s with nav } [.independent (.potion (ModelId.mkPotion entry))], rng, false)
  | .offerEventRngRelic => do
      let (mid, shared1, personal1, rng') := Expedition.pullRewardRelic s s.nav.grabBag s.personalRelicBag rng
      let sMid := { s with nav.grabBag := shared1, personalRelicBag := personal1 }
      pure (Expedition.showCustomRewards sMid [.independent (.relic mid)], rng', false)
  | .chooseGeneratedCardsGrid kind generatedCount pickCount => do
      let p ← s.singlePlayer
      let streams := s.nav.rngsFor p.playerId
      let some rewRng := streams.rewards | throw "missing player Rewards RNG"
      let some pool := s.standardRewardPools | throw "missing standard reward pools for event card grid"
      let (rolled, nextRew) ← match kind with
        | .classDefaultOdds => do
            let (cards, _, next) ← rollStandardCombatCardsCount env.upgradeSpec pool.cards
              s.nav.runState.currentActIndex .regularEncounter s.nav.rarityOdds rewRng generatedCount true (rollUpgrade := false)
            pure (cards, next)
        | .classCommonUniform =>
            rollUniformCards pool.cards .common generatedCount rewRng
      let cards ← rolled.mapM fun c => Expedition.materializeOfferedCard env p.playerId "event" c.candidate c.upgraded
      let result ← modifyRunCards env.runRelic env.upgradeSpec p (.reward false false false false) cards (some nextRew)
      let some finalRew := result.rewardsRng | throw "lost player Rewards RNG"
      let nav1 := s.nav.setPlayerRngs p.playerId { streams with rewards := some finalRew }
      let owner1 := { p with relics := result.relics }
      pure ({ s with
        nav := { nav1 with runState.players := [owner1] }
        phase := .eventCardGrid result.cards pickCount s.phase }, rng, false)
  | .startCrystalSphere divinationCount curse => do
      let .event (.active evId ..) := s.phase | throw "no active event for divination"
      let game := CrystalSphereState.init rng divinationCount curse
      pure ({ s with phase := .crystalSphere game evId }, game.rng, false)
  | .addWongoPoints points reward => do
      let oldPts := s.nav.runState.wongoPoints
      let rem := oldPts % 2000
      let nextPts := oldPts + points
      let base := { s with nav.runState.wongoPoints := nextPts, nav.runState.earnedWongoPoints := points }
      if rem + points ≥ 2000 then
        let p ← base.singlePlayer
        let obtained ← Expedition.applyRelicPickupWithCustomRewards env base p.playerId reward none
        pure (obtained, rng, false)
      else
        pure (base, rng, false)
  | .abandonRun =>
      pure ({ s with phase := .terminal .abandoned, battle := none, rewards := [] }, rng, true)
  | .completeAndRemoveDeckCards mid firstOnly => do
      let p ← s.singlePlayer
      let act := s.nav.runState.currentActIndex
      let floor := s.nav.runState.totalFloors
      if firstOnly then
        match p.deck.findIdx? (·.modelId == mid) with
        | none => pure (s, rng, false)
        | some idx =>
            let deck' := p.deck.eraseIdx idx
            pure ({ s with
              nav.runState.players := [{ p with deck := deck' }]
              nav.completedQuests := s.nav.completedQuests ++ [(act, floor, p.playerId, mid)] }, rng, false)
      else
        let matching := p.deck.filter (·.modelId == mid)
        let deck' := p.deck.filter (·.modelId != mid)
        let records := matching.map fun _ => (act, floor, p.playerId, mid)
        pure ({ s with
          nav.runState.players := [{ p with deck := deck' }]
          nav.completedQuests := s.nav.completedQuests ++ records }, rng, false)
  | .setExtraFlag flag =>
      pure ({ s with nav.runState := s.nav.runState.setExtraFlag flag }, rng, false)

end Expedition
end Sts2Model.Run
