import Sts2Model.Run.Expedition.Pickups
import Sts2Model.Run.RoomDecision.Selection

namespace Sts2Model.Run.Expedition

open Core Model Hook Combat Command

private def customer (env : EffectEnv) (s : Expedition) : Except String Player := do
  unless s.phase == .room && s.nav.runState.isBlitz do throw "not in a Blitz merchant room"
  s.standardRoomPlayer env .shop

/-- MerchantSynchronizer.cs:61–83 stocks each seat with its own Shops stream. -/
protected def stockBlitz (env : EffectEnv) (s : Expedition) : Except String Expedition := do
  let p ← customer env s
  unless s.blitzShop.isNone && s.merchantStock.isNone do throw "merchant stock already opened"
  let streams := s.nav.rngsFor p.playerId
  let some shops := streams.shops | throw "missing player Shops RNG"
  let (shop, next) ← rollBlitzShop p (env.unlockedClasses p) shops
  let visit : BlitzMerchantVisit := { act := s.nav.runState.currentActIndex, floor := s.nav.runState.totalFloors }
  return { s with blitzShop := some shop, blitzHistory := visit :: s.blitzHistory
                  nav := s.nav.setPlayerRngs p.playerId { streams with shops := some next } }

private def openBlitzShop (s : Expedition) : Except String BlitzShop := do
  let some shop := s.blitzShop | throw "missing Blitz merchant stock"
  if shop.pending.isSome then throw "Blitz purchase already in progress"
  return shop

private def enchantment (e : BlitzMerchantEntry) : Except String DeckEnchantment := do
  let some k := e.modelId.bind DeckEnchantment.fromModelId | throw "missing Blitz enchantment"
  return k

/-- CardSelectCmd.cs:365–380,419–434,505–524,573–611. Only the upgrade and
    removal prompts require confirmation even for a singleton. -/
private def targets (env : EffectEnv) (p : Player) (e : BlitzMerchantEntry) :
    Except String (Option (List CardInstanceId)) := do
  match e.kind with
  | .cardUpgrade => return some (RoomSelection.matching p (canOfferCardUpgradeWith env.upgradeSpec))
  | .cardRemoval => return some (RoomSelection.removable p)
  | .cardTransform => return some (RoomSelection.transformable p)
  | .cardEnchant | .glam =>
      let kind ← enchantment e
      return some (RoomSelection.matching p (kind.canEnchant ·))
  | _ => return none

private def prompt (e : BlitzMerchantEntry) (eligible : Option (List CardInstanceId)) : Option RoomSelection := do
  let ids ← eligible
  guard (!ids.isEmpty && (e.kind == .cardUpgrade || e.kind == .cardRemoval || ids.length > 1))
  return { candidates := ids, minCount := 1, maxCount := 1, canCancel := true }

/-- Preserve native slot IDs across purchases. Candidates are evaluated on the
    current deck; the two random constructor payloads stay fixed. -/
protected def blitzChoices (env : EffectEnv) (s : Expedition) :
    Except String (List (Nat × BlitzMerchantEntry × Option RoomSelection)) := do
  let p ← customer env s
  let shop ← openBlitzShop s
  -- NMerchantButton.cs:177–186: dead seats get dialogue, not the inventory.
  if s.currentHp == 0 then return []
  let mut choices := []
  for e in shop.entries, i in [:shop.entries.length] do
    if e.status == .available then
      let domain ← targets env p e
      if domain == some [] then continue
      if e.kind == .randomUpgrades && !(p.deck.any (canOfferCardUpgradeWith env.upgradeSpec)) then continue
      choices := (i, e, prompt e domain) :: choices
  return choices.reverse

private def specFor (s : Expedition) : Except String CharacterPoolSpec := do
  let some spec := s.nativeCharacterPools | throw "missing Blitz character pools"
  unless spec.blitz && spec.multiplayer == !s.companions.isEmpty do
    throw "wrong Blitz character pools"
  return spec

/-- BlitzMerchantEntry.cs:193–201 and CardPileCmd.cs:1268–1281. Sample from
    the ordered, run-eligible curse pool and settle all deck hooks first. -/
private def giveCurse (env : EffectEnv) (s : Expedition) (p : Player) : Except String Expedition := do
  let spec ← specFor s
  let streams := s.nav.rngsFor p.playerId
  let some shops := streams.shops | throw "missing player Shops RNG"
  let pool := env.curseModifierPool.filter (!spec.blitzBannedCards.contains ·)
  let (some id, next) := shops.nextItem pool | throw "empty Blitz curse pool"
  let some card := Expedition.pickupCardFactory env id p.playerId 0 | throw s!"unknown Blitz curse: {id}"
  unless card.cardType == .curse do throw s!"invalid Blitz curse: {id}"
  let gained ← (s.deckState p).add env.runRelic env.upgradeSpec card
  let nav := s.nav.setPlayerRngs p.playerId { streams with shops := some next }
  return Expedition.commitDeck { s with nav } gained

private def editTarget (env : EffectEnv) (s : Expedition) (p : Player) (e : BlitzMerchantEntry)
    (cid : CardInstanceId) (selected : Option (List Nat)) : Except String Expedition := do
  match e.kind with
  | .cardUpgrade =>
      return { s with nav.runState.players := [← smithRestSiteCard env.upgradeSpec p cid] }
  | .cardRemoval =>
      -- MerchantCardRemovalEntry.DoCardRemoval increments the permanent count,
      -- but the Blitz subclass never runs the ordinary gold-spending branch.
      let deck ← editDeckCard cid (fun _ => .ok none) p.deck
      return { s with nav.runState.players := [{ p with deck }], shopRemovals := s.shopRemovals + 1 }
  | .cardTransform =>
      let streams := s.nav.rngsFor p.playerId
      let some rng := streams.transformations | throw "missing player Transformations RNG"
      let spec ← specFor s
      let pool := fun owner src => do
        let entries ← env.transformationPool false (!s.companions.isEmpty) owner src
        return entries.filter (!spec.blitzBannedCards.contains ·)
      let (nav, result, next) ← transformDeckCardsWithRng env.runRelic env.upgradeSpec
        (Expedition.pickupCardFactory env) pool s.nav (s.deckState p) 1 rng selected
      let nav := nav.setPlayerRngs p.playerId { streams with transformations := some next }
      return Expedition.commitDeck { s with nav } result
  | .cardEnchant | .glam =>
      let kind ← enchantment e
      let deck ← editDeckCard cid (fun c => (kind.applyToDeckCard e.amount c).map some) p.deck
      return { s with nav.runState.players := [{ p with deck }] }
  | _ => throw "Blitz entry has no deck target"

/-- RelicFactory.cs:69–73. Pull from the back using the run filter, not
    IsAllowedInShops. A skipped offer is still gone from both bags. -/
private def offerRelics (s : Expedition) (p : Player) (count : Nat) : Except String Expedition := do
  let some bag := s.personalRelicBag | throw "missing personal Blitz relic bag"
  let spec ← specFor s
  let streams := s.nav.rngsFor p.playerId
  let some shops := streams.shops | throw "missing player Shops RNG"
  let mut rng := shops
  let mut personal := spec.pruneRelicBag s.nav.runState.totalFloors bag
  let mut shared := s.nav.grabBag
  let mut rows := []
  for _ in [:count] do
    let (sample, next) := CardRarityOddsF32.nextFloat rng
    let (after, picked) := personal.pullFromBack (rarityOfRelicSample sample)
    let mid := picked.getD fallbackRelic
    rows := ExpeditionReward.independent (.relic mid) :: rows
    personal := after
    shared := shared.removeRelic mid
    rng := next
  let nav := s.nav.setPlayerRngs p.playerId { streams with shops := some rng }
  let base := { s with personalRelicBag := some personal, nav := { nav with grabBag := shared } }
  return Expedition.showCustomRewards base rows.reverse

/-- BlitzMerchantPotionsEntry.cs:18–26. Two independent PotionReward rolls,
    unlike normal shop stock: a duplicate is possible and the slot is permanent. -/
private def offerPotions (s : Expedition) (p : Player) : Except String Expedition := do
  let spec ← specFor s
  unless validOrderedPotionPool spec.potions do throw "invalid Blitz potion pool"
  let streams := s.nav.rngsFor p.playerId
  let some shops := streams.shops | throw "missing player Shops RNG"
  let (first, next) ← rollPotionCandidate spec.potions shops
  let (second, next) ← rollPotionCandidate spec.potions next
  let nav := s.nav.setPlayerRngs p.playerId { streams with shops := some next }
  let owner := { p with potions := p.potions ++ [none] }
  return Expedition.showCustomRewards { s with nav := { nav with runState.players := [owner] } }
    [.independent (.potion first.modelId), .independent (.potion second.modelId)]

/-- PrismaticGem.cs:28–46 and DingyRug.cs:13–27. Both require IsCardReward;
    UpgradedRareCard calls the factory directly and a colorless pool stays colorless. -/
private def cardPool (env : EffectEnv) (s : Expedition) (p : Player) (e : BlitzMerchantEntry) :
    Except String (List RewardCardCandidate) := do
  let spec ← specFor s
  if e.kind == .colorlessCardReward then
    return spec.cardRewardPools [] (spec.colorlessCards.map (·.candidate))
  let character ← if e.kind == .prismaticCardReward then
      e.modelId.elim (.error "missing Blitz reward character") .ok
    else pure p.characterId
  let has := fun (check : RunRelicBehavior → Bool) =>
    e.kind != .upgradedRareCard && p.isActiveForHooks &&
    p.relics.any fun r => !r.isMelted && check (env.runRelic r.modelId)
  let classes ← if has (·.addClassesToCardRewards) then do
      let ids := env.unlockedClasses p
      if ids.isEmpty then throw "missing unlocked character pools"
      pure (if ids.contains character then ids else ids ++ [character])
    else pure [character]
  let groups ← classes.mapM fun id => do
    let some cards := spec.classCardPools.lookup id | throw s!"missing Blitz class reward pool: {id.entry}"
    return cards
  let cards := match groups with | [one] => one | _ => groups.flatten
  let cards := if has (·.addColorlessToCardRewards) then cards ++ spec.colorlessCards.map (·.candidate) else cards
  let cards := if e.kind == .upgradedRareCard then cards else spec.cardRewardPools classes cards
  return if e.kind == .rareCardReward || e.kind == .upgradedRareCardReward then
    cards.filter (·.rarity == .rare) else cards

/-- BlitzMerchantEnchantedCardRewardEntry.cs:33–43: later than the usual
    reward hooks. A pre-enchanted card consumes no additional Shops sample. -/
private def enchantReward (cards : List CardInstance) (shops : Rng) :
    Except String (List CardInstance × Rng) := do
  let mut rng := shops
  let mut result := []
  for c in cards do
    if c.enchantment.isSome then
      result := c :: result
    else
      let allowed := blitzEnchantments.filter fun (kind, _) => kind.canEnchant c false
      let (some (kind, amount), next) := rng.nextItem allowed | throw "no eligible Blitz reward enchantment"
      result := (← kind.applyToCard amount c false) :: result
      rng := next
  return (result.reverse, rng)

/-- CardFactory.cs:90–109,215–264. The override controls factory rolls but not
    a hook's own RNG (WingCharm uses Rewards). EachRarity has *no* override. -/
private def rollCards (env : EffectEnv) (s : Expedition) (p : Player) (kind : BlitzMerchantEntryType)
    (pool : List RewardCardCandidate) (rarity : Option CardRarity) (streams : PlayerRunRngs) :
    Except String (ExpeditionOffer × Player × PlayerRunRngs) := do
  let noUpgrades := kind == .upgradedCardReward
  let direct := kind == .upgradedRareCard
  let (rolled, streams) ← match rarity with
    | some tier => do
        let some rng := streams.rewards | throw "missing player Rewards RNG"
        let (cards, next) ← rollUniformCards pool tier 3 rng
        pure (cards, { streams with rewards := some next })
    | none => do
        let some shops := streams.shops | throw "missing player Shops RNG"
        let (cards, next) ← if direct then rollUniformCards pool .rare 1 shops else do
          let (cards, _, next) ← rollStandardCombatCardsCount env.upgradeSpec pool
            s.nav.runState.currentActIndex .blitz s.nav.rarityOdds shops 3 true (!noUpgrades)
          pure (cards, next)
        pure (cards, { streams with shops := some next })
  let upgrade := noUpgrades || direct || kind == .upgradedRareCardReward
  let enchant := kind == .enchantedCardReward
  if !upgrade && !enchant && !p.relics.any (fun r => !r.isMelted && (env.runRelic r.modelId).cardModifier != .none) then
    return (.rolledCards rolled, p, streams)
  let cards ← rolled.mapM fun c => Expedition.materializeOfferedCard env p.playerId "Blitz" c.candidate c.upgraded
  let result ← modifyRunCards env.runRelic env.upgradeSpec p (.reward noUpgrades (!direct) false false)
    cards streams.rewards
  let streams := { streams with rewards := result.rewardsRng }
  let owner := { p with relics := result.relics }
  if enchant then
    let some shops := streams.shops | throw "missing player Shops RNG"
    let (enchanted, next) ← enchantReward result.cards shops
    return (.cards enchanted, owner, { streams with shops := some next })
  let cards ← if upgrade then result.cards.mapM (upgradeCardWith env.upgradeSpec) else pure result.cards
  return (.cards cards noUpgrades, owner, streams)

private def offerCards (env : EffectEnv) (s : Expedition) (p : Player) (e : BlitzMerchantEntry) :
    Except String Expedition := do
  let pool ← cardPool env s p e
  let tiers : List (Option CardRarity) := match e.kind with
    | .cardRewardOfEachRarity => [some .common, some .uncommon, some .rare]
    | .cardRewards => [none, none]
    | _ => [none]
  let mut owner := p
  let mut streams := s.nav.rngsFor p.playerId
  let mut offers := []
  for tier in tiers do
    let (offer, updated, next) ← rollCards env s owner e.kind pool tier streams
    owner := updated
    streams := next
    offers := ExpeditionReward.independent offer :: offers
  let nav := s.nav.setPlayerRngs p.playerId streams
  let base := { s with nav := { nav with runState.players := [owner] } }
  if e.kind == .upgradedRareCard then
    let [.independent (.cards [card] ..) _] := offers | throw "missing direct Blitz rare card"
    return base.commitDeck (← (base.deckState owner).add env.runRelic env.upgradeSpec card)
  return Expedition.showCustomRewards base offers.reverse

/-- MerchantEntry.cs:93–124 and MerchantInventory.cs:265–284. This runs
    exactly once after all nested choices, even if every reward was skipped. -/
protected def resumeBlitz (env : EffectEnv) (s : Expedition) : Except String Expedition := do
  let p ← customer env s
  let some shop := s.blitzShop | throw "missing Blitz merchant stock"
  let some slot := shop.pending | throw "no pending Blitz purchase"
  let some e := shop.entries[slot]? | throw "missing pending Blitz entry"
  let visit :: prior := s.blitzHistory | throw "missing Blitz visit history"
  let history := { visit with choices := visit.choices ++ [e.history true] } :: prior
  let owner := afterMerchantPurchase env.runRelic p 0
  return { s with nav.runState.players := [owner], blitzShop := some (shop.complete slot), blitzHistory := history }

/-- A cancellation is not a purchase. In particular Glam asks for an eligible
    card *before* charging its curse. -/
protected def purchaseBlitz (env : EffectEnv) (s : Expedition) (slot : Nat) (kind : BlitzMerchantEntryType)
    (selected : Option (List Nat) := none) : Except String Expedition := do
  let p ← customer env s
  let shop ← openBlitzShop s
  let some e := shop.entries[slot]? | throw "Blitz merchant slot out of range"
  unless s.currentHp > 0 && e.kind == kind && e.status == .available && shop.choicesRemaining > 0 do
    throw "Blitz merchant entry not available"
  let eligible ← targets env p e
  if let some domain := prompt e eligible then
    let some ids := selected | throw "missing Blitz selection"
    unless domain.accepts ids do throw "invalid Blitz selection"
    if ids.isEmpty then return s
  else if selected.isSome then throw "unexpected Blitz selection"
  if eligible == some [] then return s
  let base ← if kind.isCursed then giveCurse env s p else pure s
  let owner ← base.singlePlayer
  let pending := { shop with pending := some slot }
  let base := { base with blitzShop := some pending }
  let next ← match kind with
    | .cardUpgrade | .cardRemoval | .cardTransform | .cardEnchant | .glam => do
        let some [cid] := selected.orElse (fun _ => eligible) | throw "missing Blitz deck target"
        editTarget env base owner e cid selected
    | .randomUpgrades => do
        let streams := s.nav.rngsFor p.playerId
        let some shops := streams.shops | throw "missing player Shops RNG"
        let (ids, next) := stableUpgradeTargets (p.deck.filter (canOfferCardUpgradeWith env.upgradeSpec)) 2 shops
        let nav := s.nav.setPlayerRngs p.playerId { streams with shops := some next }
        -- StableShuffle consumes one parent sample even when OnTrySelect fails.
        if ids.isEmpty then return { s with nav }
        let deck ← upgradeDeckInstances env.upgradeSpec p.deck ids
        pure { base with nav := { nav with runState.players := [{ p with deck }] } }
    | .twoMoreChoices => pure { base with blitzShop := some { pending with choicesRemaining := shop.choicesRemaining + 2 } }
    | .fullHealAndMaxHp =>
        let cap := min Creature.statCap (base.maxHp + 6)
        pure { base with maxHp := cap, currentHp := cap }
    | .potions => offerPotions base owner
    | .relic | .twoRelics => offerRelics base owner (if kind == .twoRelics then 2 else 1)
    | .cardRewards | .upgradedCardReward | .colorlessCardReward | .enchantedCardReward
    | .prismaticCardReward | .upgradedRareCard | .rareCardReward | .cardRewardOfEachRarity
    | .upgradedRareCardReward => offerCards env base owner e
  if next.phase == .rewards || (next.blitzShop.bind (·.pending)).isNone then return next
  Expedition.resumeBlitz env next

/-- MerchantSynchronizer.OnMerchantExited (278–286) records both disabled and
    available entries in slot order, after all picked entries in purchase order. -/
protected def leaveBlitz (s : Expedition) : Except String Expedition := do
  unless s.phase == .room && s.nav.runState.currentRoom == .shop && s.nav.runState.isBlitz do
    throw "not in a Blitz merchant room"
  let shop ← openBlitzShop s
  let visit :: prior := s.blitzHistory | throw "missing Blitz visit history"
  let skipped := shop.entries.filterMap fun e => if e.status == .used then none else some (e.history false)
  return { s with blitzShop := none, blitzHistory := { visit with choices := visit.choices ++ skipped } :: prior }

end Sts2Model.Run.Expedition
