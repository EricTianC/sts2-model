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
  unfold obtainRunRelicWithHp obtainRunRelicWithState at hOk
  cases hOwner : nav.runState.players.find? (·.playerId == pid) with
  | none =>
      simp [Except.map, hRarity, hOwner] at hOk
  | some owner =>
      simp only [Except.map, hRarity, hPickup, hOwner, bind, Except.bind, pure, Except.pure,
        Option.isNone_none, ↓reduceIte] at hOk
      cases hOk
      cases hp with
      | zero => simp
      | succ hp' => cases healFull <;> simp <;> omega

theorem juzuBracelet_blocks_monster_and_elite (p : Player) (r : RelicInstance)
    (base : List RoomType) (hActive : p.isActiveForHooks = true)
    (hMem : r ∈ p.relics) (hNotMelted : r.isMelted = false)
    (hId : r.modelId = ModelId.mkRelic "JUZU_BRACELET") :
    RoomType.monster ∈ effectiveUnknownRoomBlacklist vanillaRunRelicRegistry [p] base ∧
    RoomType.elite ∈ effectiveUnknownRoomBlacklist vanillaRunRelicRegistry [p] base := by
  have hJuzu : (vanillaRunRelicRegistry (ModelId.mkRelic "JUZU_BRACELET")).unknownRoomBlacklist =
      [.monster, .elite] := by decide
  have hSub : ∀ {acc : List RoomType} {xs : List RelicInstance},
      r ∈ xs → r.isMelted = false → r.modelId = ModelId.mkRelic "JUZU_BRACELET" →
      RoomType.monster ∈ xs.foldl (fun inner x =>
        if x.isMelted then inner else inner ++ (vanillaRunRelicRegistry x.modelId).unknownRoomBlacklist) acc ∧
      RoomType.elite ∈ xs.foldl (fun inner x =>
        if x.isMelted then inner else inner ++ (vanillaRunRelicRegistry x.modelId).unknownRoomBlacklist) acc := by
    intro acc xs hIn hNM hMid
    induction xs generalizing acc with
    | nil => cases hIn
    | cons x tx ih =>
        rcases List.mem_cons.mp hIn with rfl | hTail
        · simp only [List.foldl_cons, hNM, Bool.false_eq_true, ↓reduceIte, hMid, hJuzu]
          have hAccMon : RoomType.monster ∈ acc ++ [RoomType.monster, RoomType.elite] := by simp
          have hAccEl : RoomType.elite ∈ acc ++ [RoomType.monster, RoomType.elite] := by simp
          have hMono : ∀ (ys : List RelicInstance) (init : List RoomType) (rt : RoomType),
              rt ∈ init →
              rt ∈ ys.foldl (fun inner y =>
                if y.isMelted then inner else inner ++ (vanillaRunRelicRegistry y.modelId).unknownRoomBlacklist) init := by
            intro ys
            induction ys with
            | nil => intro init rt h; exact h
            | cons y ys' ihy =>
                intro init rt h
                apply ihy
                dsimp only
                split <;> simp [h]
          exact ⟨hMono tx _ _ hAccMon, hMono tx _ _ hAccEl⟩
        · exact ih hTail
  simpa [effectiveUnknownRoomBlacklist, hActive] using hSub hMem hNotMelted hId

theorem bowlerHat_and_dragonFruit_gold_gain (p : Player) (amount currentHp maxHp : Nat)
    (hActive : p.isActiveForHooks = true)
    (hRelics : p.relics =
      [{ modelId := ModelId.mkRelic "BOWLER_HAT", isMelted := false },
       { modelId := ModelId.mkRelic "DRAGON_FRUIT", isMelted := false }])
    (hAmt : 0 < amount) (hHp : 0 < currentHp) :
    applyRunGoldGain vanillaRunRelicRegistry p amount currentHp maxHp =
      (((Dec.ofNat amount).mul (Dec.ofScaled 125 2)).truncate.toNat,
       min (maxHp + 1) (currentHp + 1), maxHp + 1) := by
  have hBowlMul : (vanillaRunRelicRegistry (ModelId.mkRelic "BOWLER_HAT")).goldGainMultiplier =
      Dec.ofScaled 125 2 := by decide
  have hBowlHp : (vanillaRunRelicRegistry (ModelId.mkRelic "BOWLER_HAT")).afterGoldGainedMaxHp = 0 := by decide
  have hDragMul : (vanillaRunRelicRegistry (ModelId.mkRelic "DRAGON_FRUIT")).goldGainMultiplier =
      Dec.one := by decide
  have hDragHp : (vanillaRunRelicRegistry (ModelId.mkRelic "DRAGON_FRUIT")).afterGoldGainedMaxHp = 1 := by decide
  have hPos : Dec.zero < (Dec.ofNat amount).mul (Dec.ofScaled 125 2) := by
    have hPow : Dec.pow10 2 = 100 := by decide
    have hPow0 : Dec.pow10 0 = 1 := by decide
    change (Dec.zero.mantissa : Int) * Dec.pow10 2 <
      ((amount : Int) * 125) * Dec.pow10 0
    rw [hPow, hPow0]
    simp [Dec.zero]
    omega
  have hMulOne : ((Dec.ofNat amount).mul (Dec.ofScaled 125 2)).mul Dec.one =
      (Dec.ofNat amount).mul (Dec.ofScaled 125 2) := by
    simp [Dec.mul, Dec.one]
  have hNe : (currentHp == 0) = false := by
    cases currentHp with
    | zero => omega
    | succ _ => rfl
  simp only [applyRunGoldGain, hActive, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
    hRelics, List.foldl_cons, List.foldl_nil, hBowlMul, hDragMul, hBowlHp, hDragHp,
    Nat.zero_add, hMulOne, hPos, decide_true, Bool.not_true, ↓reduceIte, hNe]

theorem miniatureTent_keeps_remaining_rest_options (p : Player) (r : RelicInstance)
    (hActive : p.isActiveForHooks = true) (hMem : r ∈ p.relics) (hNotMelted : r.isMelted = false)
    (hId : r.modelId = ModelId.mkRelic "MINIATURE_TENT") :
    shouldDisableRemainingRestSiteOptions vanillaRunRelicRegistry p = false := by
  have hTent : (vanillaRunRelicRegistry (ModelId.mkRelic "MINIATURE_TENT")).keepRemainingRestSiteOptions =
      true := by decide
  have hAny : p.relics.any (fun x => !x.isMelted && (vanillaRunRelicRegistry x.modelId).keepRemainingRestSiteOptions) =
      true := by
    rw [List.any_eq_true]
    exact ⟨r, hMem, by simp [hNotMelted, hId, hTent]⟩
  simp [shouldDisableRemainingRestSiteOptions, hActive, hAny]

theorem girya_lift_bounded_by_three (p : Player) (r : RelicInstance)
    (hActive : p.isActiveForHooks = true) (hRelics : p.relics = [r])
    (hId : r.modelId = ModelId.mkRelic "GIRYA")
    (hMax : 3 ≤ r.internalData.getNatD InternalKey.giryaLifts 0) :
    liftRestSiteRelic vanillaRunRelicRegistry p = .error "rest site lift option is not available" := by
  have hGirya : (vanillaRunRelicRegistry (ModelId.mkRelic "GIRYA")).restSiteLiftMax =
      some (3, InternalKey.giryaLifts) := by decide
  have hNotLt : ¬ r.internalData.getNatD InternalKey.giryaLifts 0 < 3 := Nat.not_lt.mpr hMax
  unfold liftRestSiteRelic
  cases hMelted : r.isMelted <;>
    simp [hActive, hRelics, hId, hGirya, hMelted, hNotLt, List.findIdx?, List.findIdx?.go] <;>
    rfl

end Sts2Proofs
