import Sts2Model.Run.Expedition.Pickups

namespace Sts2Model.Run

open Sts2Model.Multiplayer
open Sts2Model.Core Sts2Model.Model Sts2Model.Hook Sts2Model.Combat Sts2Model.Command

namespace Expedition

protected def stockNative (env : EffectEnv) (s : Expedition) (pools : StandardMerchantPools) : Except String Expedition := do
  let p ← s.standardRoomPlayer env .shop
  unless s.merchantStock.isNone do throw "merchant stock already opened"
  unless s.nativeOddsMatch && s.actCount == 3 do
    throw "unmodeled native merchant context"
  let rngs := s.nav.rngsFor p.playerId
  let some shops := rngs.shops | throw "missing player Shops RNG"
  let some personal := s.personalRelicBag | throw "missing personal merchant relic bag"
  let (native, personal, shared, after) ←
    rollStandardMerchantStock pools s.nav.rarityOdds personal s.nav.grabBag shops
  let nav := { s.nav with grabBag := shared }.setPlayerRngs p.playerId { rngs with shops := some after }
  pure
    { s with
      nav := nav
      personalRelicBag := some personal
      merchantStock := some { native := some native, merchantPools := some pools } }

protected def stockCharacter (s : Expedition) (env : EffectEnv) : Except String Expedition := do
  let some spec := s.nativeCharacterPools | throw "missing initialized native character pools"
  s.stockNative env (spec.merchantPoolsForFloor s.nav.runState.totalFloors)

protected def purchaseCard (env : EffectEnv) (s : Expedition) (slot : Nat) (free : Bool) : Except String Expedition := do
  let p ← s.standardRoomPlayer env .shop
  let some stock := s.merchantStock | throw "missing merchant stock"
  let fresh := freshDeckId p.deck s.nextInstanceId
  let (p, stock, nav, gold) ← match stock.native with
    | none =>
        let (p, stock, gold) ← buyMerchantCard env.upgradeSpec p stock slot s.nav.runState.gold fresh env.runRelic free
        pure (p, stock, s.nav, gold)
    | some native => do
      let some (some quote) := native.cards[slot]? | throw "merchant card slot is not stocked"
      let (p, gold) ← buyMerchantDeckCard env.upgradeSpec p (if free then 0 else quote.price) s.nav.runState.gold fresh
        (fun _ => Expedition.materializeOfferedCard env p.playerId "merchant" quote.candidate) env.runRelic
      let (replacement, navAfter) ←
        if shouldRefillMerchantEntry env.runRelic p then
          match stock.merchantPools with
          | none => pure (none, s.nav)
          | some pools =>
              let rngs := s.nav.rngsFor p.playerId
              let some shops := rngs.shops | throw "missing player Shops RNG"
              let (rep, nextShops) ← restockMerchantCardSlot pools s.nav.rarityOdds native slot shops
              pure (rep, s.nav.setPlayerRngs p.playerId { rngs with shops := some nextShops })
        else pure (none, s.nav)
      let updated := { native with cards := native.cards.set slot replacement }
      pure (p, { stock with native := some updated }, navAfter, gold)
  let spent := s.nav.runState.gold - gold
  let result ← afterDeckCardAdded env.runRelic env.upgradeSpec ⟨p, gold, s.currentHp, s.maxHp, fresh + 1⟩
  let owner := afterMerchantPurchase env.runRelic result.owner spent
  pure { s with
    merchantStock := some stock, nextInstanceId := result.nextId
    currentHp := result.hp, maxHp := result.maxHp
    nav := { nav with runState.players := [owner], runState.gold := result.gold } }

protected def purchasePotion (env : EffectEnv) (s : Expedition) (slot : Nat) (free : Bool) : Except String Expedition := do
  let p ← s.standardRoomPlayer env .shop
  let some stock := s.merchantStock | throw "missing merchant stock"
  let some native := stock.native | throw "missing native merchant stock"
  let some (some quote) := native.potions[slot]? | throw "merchant potion slot is not stocked"
  let price := if free then 0 else effectiveMerchantPrice env.runRelic p quote.price
  unless price ≤ s.nav.runState.gold do throw "insufficient gold for merchant potion"
  if free then
    unless quote.modelId.category == ModelCategory.potion.slug &&
        (env.potionEffect quote.modelId).any (!·.isOpaque) do throw "unknown automatic merchant potion"
    if preventsPotionProcurement env.runRelic p || !p.potions.contains none then return s
  let p ← if free then do
      let some next := p.addPotionToFirstEmptySlot ⟨quote.modelId⟩ | throw "invalid potion slot"
      pure next
    else do (← s.procure env p quote.modelId).require
  let (replacement, navAfter) ←
    if shouldRefillMerchantEntry env.runRelic p then
      match stock.merchantPools with
      | none => pure (none, s.nav)
      | some pools =>
          let rngs := s.nav.rngsFor p.playerId
          let some shops := rngs.shops | throw "missing player Shops RNG"
          let (rep, nextShops) ← restockMerchantPotionSlot pools shops
          pure (rep, s.nav.setPlayerRngs p.playerId { rngs with shops := some nextShops })
    else pure (none, s.nav)
  let p := afterMerchantPurchase env.runRelic p price
  let updated := { native with potions := native.potions.set slot replacement }
  pure { s with
    merchantStock := some { stock with native := some updated }
    nav := { navAfter with runState.players := [p], runState.gold := s.nav.runState.gold - price } }

protected def purchaseRelic (env : EffectEnv) (s : Expedition) (slot : Nat) (free : Bool)
    (selected : Option (List CardInstanceId)) : Except String Expedition := do
  let p ← s.standardRoomPlayer env .shop
  let some stock := s.merchantStock | throw "missing merchant stock"
  let some native := stock.native | throw "missing native merchant stock"
  let some (some quote) := native.relics[slot]? | throw "merchant relic slot is not stocked"
  let price := if free then 0 else effectiveMerchantPrice env.runRelic p quote.price
  unless price ≤ s.nav.runState.gold do throw "insufficient gold for merchant relic"
  unless (env.runRelic quote.modelId).rarity.isSome do
    throw s!"unmodeled merchant relic purchase: {quote.modelId.entry}"
  let paid := { s.nav with runState.gold := s.nav.runState.gold - price }
  let basePicked ← Expedition.applyRelicPickupWithCustomRewards env { s with nav := paid } p.playerId quote.modelId selected
  let pAfter ← basePicked.singlePlayer
  let (replacement, personalAfter, navAfter) ←
    if shouldRefillMerchantEntry env.runRelic pAfter then
      match stock.merchantPools with
      | none => pure (none, basePicked.personalRelicBag, basePicked.nav)
      | some pools =>
          let rngs := basePicked.nav.rngsFor p.playerId
          let some shops := rngs.shops | throw "missing player Shops RNG"
          let bagIn := basePicked.personalRelicBag.getD basePicked.nav.grabBag
          let (rep, bagOut, sharedOut, nextShops) ←
            restockMerchantRelicSlot pools native bagIn basePicked.nav.grabBag shops
          let personal' := basePicked.personalRelicBag.map fun _ => bagOut
          let nav' := ({ basePicked.nav with grabBag := sharedOut }).setPlayerRngs p.playerId
            { rngs with shops := some nextShops }
          pure (rep, personal', nav')
    else pure (none, basePicked.personalRelicBag, basePicked.nav)
  let pFinal := afterMerchantPurchase env.runRelic pAfter price
  let navFinal := { navAfter with runState.players := navAfter.runState.players.map fun q =>
    if q.playerId == p.playerId then pFinal else q }
  let updated := { native with relics := native.relics.set slot replacement }
  pure { basePicked with
    nav := navFinal, personalRelicBag := personalAfter
    merchantStock := some { stock with native := some updated } }

protected def purchaseRemoval (env : EffectEnv) (s : Expedition) (cid : Nat) (free : Bool) : Except String Expedition := do
  let p ← s.standardRoomPlayer env .shop
  let some stock := s.merchantStock | throw "missing merchant stock"
  let (p, stock, gold) ← removeMerchantCardWithRelics env.runRelic p stock cid
    s.nav.runState.config s.shopRemovals s.nav.runState.gold free
  let p := afterMerchantPurchase env.runRelic p (s.nav.runState.gold - gold)
  pure { s with
    merchantStock := some stock, shopRemovals := s.shopRemovals + 1
    nav.runState.players := [p], nav.runState.gold := gold }

protected def autoShop (env : EffectEnv) (p : Player) : Bool :=
  p.isActiveForHooks && p.relics.any fun r => !r.isMelted && (env.runRelic r.modelId).purchaseAllOnShopEntry

private def needsShopSelection (pickup : RunRelicPickup) (p : Player) : Bool :=
  match pickup with
  | .enchantDeck kind _ (.range low _) | .enchantDeck kind _ (.shuffledRange low _) =>
      (p.deck.filter (kind.canEnchant ·)).length > low
  | .duplicateDeckCard => p.deck.any (·.cardType != .quest)
  | _ => false

/-- LordsParasol.cs:88–146. A suspended pickup resumes at the next slot.
    A refill never adds another iteration to the current pass. -/
protected def continueShop (env : EffectEnv) (s : Expedition) (first : Nat) : Except String Expedition := do
  let some stock := s.merchantStock | throw "missing automatic merchant stock"
  let mut next := s
  if let some native := stock.native then
    for i in [first:native.relics.length] do
      if let some (some q) := native.relics[i]? then
        if needsShopSelection (env.runRelic q.modelId).pickup (← next.singlePlayer) then
          return { next with phase := .merchantRelicSelection i }
        next ← Expedition.purchaseRelic env next i true none
        if next.phase == .rewards then return { next with resumeMerchantSlot := some (i + 1) }
    for (q,i) in native.potions.zipIdx do
      if q.isSome then next ← Expedition.purchasePotion env next i true
  let owner ← next.singlePlayer
  if stock.removalUsed || !owner.deck.any (·.isRemovable) then return next
  return { next with phase := .merchantRemoval }

/-- The inventory becomes available at the Expedition stock action. The native
    list already contains character slots before colorless slots. -/
protected def openShop (env : EffectEnv) (s : Expedition) : Except String Expedition := do
  unless Expedition.autoShop env (← s.singlePlayer) do return s
  let some stock := s.merchantStock | throw "missing automatic merchant stock"
  let stocked := match stock.native with
    | some native => native.cards.map Option.isSome
    | none => stock.cards.map Option.isSome
  let mut next := s
  for (available,i) in stocked.zipIdx do
    if available then next ← Expedition.purchaseCard env next i true
  Expedition.continueShop env next 0

protected def stockCards (env : EffectEnv) (s : Expedition) (cards : List MerchantCardOffer) :
    Except String Expedition := do
  let p ← s.standardRoomPlayer env .shop
  unless s.merchantStock.isNone do throw "merchant stock already opened"
  if let some spec := s.nativeCharacterPools then
    throw s!"native {spec.label} shop requires its original candidate pools"
  let modified ← modifyRunCards env.runRelic env.upgradeSpec p .merchant (cards.map (·.card))
  let offers := List.zipWith (fun (o : MerchantCardOffer) c => some { o with card := c }) cards modified.cards
  Expedition.openShop env { s with merchantStock := some { cards := offers } }

end Expedition
end Sts2Model.Run
