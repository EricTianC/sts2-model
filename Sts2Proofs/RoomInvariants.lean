/-
  Room action invariants moved out of `Sts2Model.Run.RoomActions`
  to keep `Sts2Model` strictly acyclic and free of proof dependencies.
-/
import Sts2Model.Run.Rooms
import Sts2Model.Content.Relics.Run
import Sts2Proofs.CardPiles

namespace Sts2Proofs

open Sts2Model.Core Sts2Model.Model Sts2Model.Hook Sts2Model.Run Sts2Model.Content

theorem merchantRemovalPrice_step (ascension times : Nat) :
    merchantRemovalPrice ascension (times + 1) =
      merchantRemovalPrice ascension times + (if ascension ≥ 6 then 50 else 25) := by
  by_cases h : ascension ≥ 6 <;> simp [merchantRemovalPrice, h, Nat.mul_add, Nat.add_assoc]

theorem removeMerchantCard_used (p : Player) (stock : MerchantStock) (cid : CardInstanceId)
    (ascension times gold : Nat) (h : stock.removalUsed = true) :
    removeMerchantCard p stock cid ascension times gold = .error "merchant removal already used" := by
  simp [removeMerchantCard, h]

theorem removeMerchantCard_insufficientGold (p : Player) (stock : MerchantStock) (cid : CardInstanceId)
    (ascension times gold : Nat) (unused : stock.removalUsed = false)
    (short : gold < merchantRemovalPrice ascension times) :
    removeMerchantCard p stock cid ascension times gold = .error "insufficient gold for merchant removal" := by
  simp [removeMerchantCard, unused, short]

theorem restSiteBaseHeal_le_maxHp (hp maxHp : Nat) : restSiteBaseHeal hp maxHp ≤ maxHp :=
  Nat.min_le_right _ _

private theorem upgradeCard_keeps_id (spec : CardUpgradeLookup) {card upgraded : CardInstance}
    (h : Sts2Model.Command.upgradeCardWith spec card = .ok upgraded) : upgraded.instanceId = card.instanceId := by
  simp only [Sts2Model.Command.upgradeCardWith, bind, Except.bind, pure, Except.pure] at h
  repeat' split at h
  all_goals cases h <;> first | rfl | exact congrArg Prod.fst (Sts2Proofs.upgradeProgram_preserves_card_identity _ _)

private theorem smithDeckCard_keeps_id (spec : CardUpgradeLookup) (card : CardInstance) (result : Option CardInstance)
    (h : smithDeckCard spec card = .ok result) :
    ∃ edited, result = some edited ∧ edited.instanceId = card.instanceId := by
  unfold smithDeckCard at h
  split at h
  · cases hc : Sts2Model.Command.upgradeCardWith spec card with
    | error err => rw [hc] at h; cases h
    | ok upgraded =>
        rw [hc] at h
        cases h
        exact ⟨upgraded, rfl, upgradeCard_keeps_id spec hc⟩
  · cases h

private theorem editDeckCard_keeps_ids (cid : CardInstanceId)
    (update : CardInstance → Except String (Option CardInstance))
    (keepId : ∀ card result, update card = .ok result →
      ∃ edited, result = some edited ∧ edited.instanceId = card.instanceId)
    (deck : List CardInstance) {editedDeck : List CardInstance}
    (h : editDeckCard cid update deck = .ok editedDeck) :
    editedDeck.map CardInstance.instanceId = deck.map CardInstance.instanceId := by
  induction deck generalizing editedDeck with
  | nil => simp [editDeckCard] at h
  | cons card cards ih =>
      rw [editDeckCard] at h
      split at h
      · cases hu : update card with
        | error err => rw [hu] at h; cases h
        | ok result =>
            obtain ⟨edited, hr, hid⟩ := keepId card result hu
            rw [hu, hr] at h
            cases h
            simp [hid]
      · cases ht : editDeckCard cid update cards with
        | error err => rw [ht] at h; cases h
        | ok tail =>
            rw [ht] at h
            cases h
            simp [ih ht]

/-- Smithing changes neither the permanent IDs nor their deck order. -/
theorem smithRestSiteCard_keeps_ids (spec : CardUpgradeLookup) (p p' : Player) (cid : CardInstanceId)
    (h : smithRestSiteCard spec p cid = .ok p') :
    p'.deck.map CardInstance.instanceId = p.deck.map CardInstance.instanceId := by
  cases hd : editDeckCard cid (smithDeckCard spec) p.deck with
  | error err => rw [smithRestSiteCard, hd] at h; cases h
  | ok deck =>
      rw [smithRestSiteCard, hd] at h
      cases h
      exact editDeckCard_keeps_ids cid (smithDeckCard spec) (smithDeckCard_keeps_id spec) p.deck hd

theorem restSiteHealWithRelics_le_maxHp (runRelics : RunRelicRegistry) (p : Player) (hp maxHp : Nat) :
    restSiteHealWithRelics runRelics p hp maxHp ≤ maxHp := by
  unfold restSiteHealWithRelics
  split
  · exact Nat.zero_le _
  · exact Nat.min_le_left _ _

theorem membershipCard_and_courier_discount_stack (p : Player) (base : Nat)
    (hActive : p.isActiveForHooks = true)
    (hRelics : p.relics =
      [{ modelId := ModelId.mkRelic "MEMBERSHIP_CARD", isMelted := false },
       { modelId := ModelId.mkRelic "THE_COURIER", isMelted := false }]) :
    effectiveMerchantPrice vanillaRunRelicRegistry p base =
      (((Dec.ofNat base).mul (Dec.ofScaled 5 1)).mul (Dec.ofScaled 8 1)).truncate.toNat := by
  have hMem : (vanillaRunRelicRegistry (ModelId.mkRelic "MEMBERSHIP_CARD")).merchantPriceMultiplier =
      Dec.ofScaled 5 1 := by decide
  have hCour : (vanillaRunRelicRegistry (ModelId.mkRelic "THE_COURIER")).merchantPriceMultiplier =
      Dec.ofScaled 8 1 := by decide
  simp [effectiveMerchantPrice, hActive, hRelics, hMem, hCour]

theorem obtainRunRelicWithHp_gainMaxHp_bounds (runRelics : RunRelicRegistry) (nav nextNav : RunNavigationState)
    (hp maxHp nextHp nextMaxHp delta : Nat) (healFull : Bool) (rarity : RelicRarity)
    (pid : PlayerId) (mid : ModelId)
    (hRarity : (runRelics mid).rarity = some rarity)
    (hPickup : (runRelics mid).pickup = .gainMaxHp delta healFull)
    (hOk : obtainRunRelicWithHp runRelics nav hp maxHp pid mid none = .ok (nextNav, nextHp, nextMaxHp)) :
    nextMaxHp = maxHp + delta ∧ nextHp ≤ nextMaxHp ∧ (hp = 0 → nextHp = 0) := by
  unfold obtainRunRelicWithHp at hOk
  cases hOwner : nav.runState.players.find? (·.playerId == pid) with
  | none =>
      simp [hRarity, hOwner] at hOk
  | some owner =>
      simp only [hRarity, hPickup, hOwner, bind, Except.bind, pure, Except.pure,
        Option.isNone_none, ↓reduceIte] at hOk
      cases hOk
      cases hp with
      | zero => simp
      | succ hp' => cases healFull <;> simp <;> omega

end Sts2Proofs
