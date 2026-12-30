/-
  Formal proofs of CardPile disjointness, total card conservation under moves/shuffles,
  Deck vs combat pile isolation, CanPlay resource sufficiency, and Canonical immutability.
  All theorems proved in Lean 4 kernel with zero `sorry`.
  Reference:
  - `reference/sts2/MegaCrit.Sts2.Core.Entities.Cards/CardPile.cs`
  - `reference/sts2/MegaCrit.Sts2.Core.Commands/CardPileCmd.cs`
  - `reference/sts2/MegaCrit.Sts2.Core.Models/CardModel.cs`
-/
import Sts2Model.Command.CardCmd
import Sts2Model.Content.Registry
import Sts2Model.Run.Acquisition

namespace Sts2Proofs

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Hook
open Sts2Model.Command
open Sts2Model.Content

/-- All 5 combat piles contain pairwise disjoint card instance IDs with no duplicates. -/
def CombatPileInvariant (p : PlayerPiles) : Prop :=
  (p.allCards.map (·.instanceId)).Nodup

/-- A live damage adjustment leaves both the combat identity and permanent link intact. -/
theorem addCombatBaseDamage_preserves_identity (card : CardInstance) (delta : Dec) :
    let next := card.addCombatBaseDamage delta
    (next.instanceId, next.modelId, next.ownerId, next.deckVersionId, next.upgradeLevel) =
      (card.instanceId, card.modelId, card.ownerId, card.deckVersionId, card.upgradeLevel) := rfl

/-- An upgrade cannot change the instance used by a reserved auto-play or card choice. -/
theorem upgradeProgram_preserves_card_identity (card : CardInstance) (ops : List UpgradeInstruction) :
    let next := card.applyUpgradeProgram ops
    (next.instanceId, next.modelId, next.ownerId) = (card.instanceId, card.modelId, card.ownerId) := by
  have h (c : CardInstance) : ∀ work : List UpgradeInstruction,
      let next := work.foldl CardInstance.applyUpgradeOp c
      (next.instanceId, next.modelId, next.ownerId) = (c.instanceId, c.modelId, c.ownerId) := by
    intro work
    induction work generalizing c with
    | nil => rfl
    | cons op rest ih =>
        simp only [List.foldl_cons]
        rw [ih]
        cases op <;> simp [CardInstance.applyUpgradeOp, CardInstance.addKeyword, CardInstance.removeKeyword]
        all_goals split <;> simp
  exact h { card with upgradeLevel := card.upgradeLevel + 1 } ops

/-- Restoring n levels accumulates the bonus at each *new* level, starting
    from the current damage (including any prior integral adjustments). -/
theorem damageByLevel_accumulates (card : CardInstance) (damage base n : Nat)
    (initial : card.baseDamage = Dec.ofNat damage) :
    let next := (List.range n).foldl (fun (c : CardInstance) _ => c.applyUpgradeProgram [.damageByLevel base]) card
    next.upgradeLevel = card.upgradeLevel + n ∧
      next.baseDamage = Dec.ofNat (damage + ((List.range n).map fun i => base + (card.upgradeLevel + i + 1)).sum) := by
  induction n with
  | zero => simp [initial]
  | succ n ih =>
      obtain ⟨level, value⟩ := ih
      simp only [List.range_succ, List.foldl_append, List.foldl_cons, List.foldl_nil]
      generalize List.foldl _ card (List.range n) = prior at level value ⊢
      simp only [CardInstance.applyUpgradeProgram, List.foldl_cons, List.foldl_nil,
        CardInstance.applyUpgradeOp, level, value]
      simp [Dec.add, Dec.ofNat, Dec.pow10, Nat.add_assoc, Int.add_assoc]

/-- The terminal check wins even when a selected card's upgrade rule is missing. -/
theorem upgradeCombatPileCards_ending (cs : CombatState) (reg : BehaviorRegistry) (pid : PlayerId)
    (piles : List PileType) (select : CardInstance → Bool) (ending : isCombatEnding cs reg = true) :
    upgradeCombatPileCards cs reg pid piles select = .ok cs := by
  simp [upgradeCombatPileCards, ending]
  rfl

/-- Characterize *exactly* when an insertion changes the owner's arrows. In particular,
    an occupied slot does not become eligible just because its arrow is away. -/
theorem addToCombatPile_changes_arrows_iff (cs : CombatState) (owner : Player)
    (pcs : PlayerCombatState) (dest : PileType) (addition : PileAddition) :
    (addToCombatPile cs owner pcs dest addition).arrows ≠ pcs.arrows ↔
      pcs.arrows = [] ∧ owner.baseArrowSlots = 0 ∧ cs.isInProgress = true ∧
        dest.isCombatPile = true ∧ addition.hasShoot = true := by
  cases h : pcs.arrows with
  | nil =>
      simp [addToCombatPile, PlayerCombatState.gainArrow, h, and_assoc]
  | cons => simp [addToCombatPile, h]

/-- Re-adding a shuffled batch preserves its order and grants exactly one ready slot
    even when multiple cards carry Shoot. -/
theorem addToCombatPile_shuffled_shoot (cs : CombatState) (owner : Player)
    (pcs : PlayerCombatState) (cards : List CardInstance)
    (live : cs.isInProgress = true) (base : owner.baseArrowSlots = 0)
    (empty : pcs.arrows = []) (shoot : ∃ c ∈ cards, CardTag.shoot ∈ c.tags) :
    let added := addToCombatPile cs owner { pcs with piles.draw := [], piles.discard := [] } .draw (.batch cards)
    added.piles.draw = cards ∧ added.piles.discard = [] ∧ added.arrows = [{ status := .retrieved }] := by
  simp [addToCombatPile, PileAddition.hasShoot, PlayerPiles.setPile, PlayerPiles.getPile,
    PileType.isCombatPile, PlayerCombatState.gainArrow, empty, base, live, shoot]

/-- The batch is already underway. Even a rejected insertion records its creator,
    without registering the card, running listeners or consuming a random position. -/
theorem finishGeneratedCard_ending_records_only (reg : CombatState → BehaviorRegistry)
    (cs : CombatState) (card : CardInstance) (creator : Option PlayerId) (pile : PileType)
    (pos : CardPilePosition) (subs : List (ModId × ModelId)) (clone : Bool)
    (combat : pile.isCombatPile = true) (ending : cs.isEnding = true) :
    finishGeneratedCard reg cs card creator pile pos subs clone =
      cs.recordHistory (.cardGenerated cs.roundNumber cs.currentSide card.modelId creator) := by
  cases cs
  cases ending
  cases pile <;> first | rfl | cases combat

/-- A stopped combat still samples and allocates its chosen card, but cannot
    record a generation, enter a pile, or run a listener. -/
theorem generateSampledCards_stopped (cs : CombatState) (reg : BehaviorRegistry)
    (pid : PlayerId) (entries : List String) (pile : PileType) (pos : CardPilePosition)
    (subs : List (ModId × ModelId)) (rng next : Rng) (entry : String) (card : CardInstance)
    (stopped : cs.isInProgress = false) (stream : cs.combatCardGenerationRng = some rng)
    (pool : entries.isEmpty = false) (sample : Rng.takeRandom entries 1 rng = ([entry], next))
    (known : makeCardFromReg reg entry pid cs.nextInstanceId = some card) :
    generateSampledCards cs reg pid entries 1 pile pos subs =
      { cs with combatCardGenerationRng := some next, nextInstanceId := cs.nextInstanceId + 1 } := by
  simp [generateSampledCards, pool, stream, sample, known, CombatState.allocInstanceId, stopped]

/-- `TransformTo` allocates before `CardCmd.Transform` rejects the ending battle. -/
theorem transformCombatCard_ending_allocates_without_inserting
    (reg : CombatState → BehaviorRegistry) (cs : CombatState) (pid : PlayerId) (cid : CardInstanceId)
    (entry : String) (upgrade : ReplacementUpgrade) (replacement : CardInstance)
    (known : makeCardFromReg (reg cs.allocInstanceId.2) entry pid cs.nextInstanceId = some replacement)
    (ending : cs.isEnding = true) :
    transformCombatCard reg cs pid cid entry upgrade = .ok (cs.allocInstanceId.2, none) := by
  simp only [CombatState.allocInstanceId, makeCardFromReg, Option.map_eq_some_iff] at known
  obtain ⟨make, registered, _⟩ := known
  simp only [transformCombatCard, transformCombatCards, List.isEmpty_cons, List.length_cons,
    List.length_nil, registered, Bool.false_eq_true, ↓reduceIte]
  cases cs
  cases ending
  rfl

/-- A disabled Swift or Sown cannot run a draw or energy command. -/
theorem disabled_resourceEnchantments_skip_command (cs : CombatState) (reg : BehaviorRegistry)
    (card : CardInstance) (play : CardPlay) (subs : List (ModId × ModelId))
    (entry : String) (hEntry : entry = "SWIFT" ∨ entry = "SOWN") (amount : Int) :
    (runCardEnchantmentOnPlay cs reg
      { card with enchantment := some { modelId := ModelId.mkEnchantment entry, amount, disabled := true } }
      play subs) = (cs, none) := by
  rcases hEntry with rfl | rfl <;> rfl

/-- Swift always delegates one whole batch. Even a seemingly ordinary batch can
    suspend when an earlier listener adds a power or changes the draw pile. -/
theorem swift_defers_entire_draw (cs : CombatState) (reg : BehaviorRegistry)
    (card : CardInstance) (play : CardPlay) (subs : List (ModId × ModelId)) (amount : Int) :
    runCardEnchantmentOnPlay cs reg
      { card with enchantment := some { modelId := ModelId.mkEnchantment "SWIFT", amount } } play subs =
      (cs, some (.draw card.ownerId amount.toNat)) := by
  simp [runCardEnchantmentOnPlay]

/-- A full hand prevents even the shuffle callback: no RNG use, choice or history. -/
theorem drawOneM_full_hand {m : Type → Type} [Monad m] (cs : CombatState) (pid : PlayerId)
    (turn : CombatTurnStamp) (opening : Bool) (shuffle : PlayerPiles → m CombatState)
    (pcs : PlayerCombatState) (found : (cs.findPlayer pid).bind (·.combatState) = some pcs)
    (full : pcs.piles.hand.length ≥ PlayerPiles.maxCardsInHand) :
    drawOneM cs pid turn opening shuffle = pure (cs, none) := by
  have skip : takeDrawTop cs pid turn opening pcs.piles = (cs, none) := by
    unfold takeDrawTop
    split <;> simp [full]
  simp [drawOneM, found, full, skip]

/-- A successful take publishes exactly the returned identity, preserving the
    network registry and both RNG streams. A failed take publishes nothing. -/
theorem takeDrawTop_receipt (cs : CombatState) (pid : PlayerId)
    (turn : CombatTurnStamp) (opening : Bool) (piles : PlayerPiles) :
    let (next, drawn) := takeDrawTop cs pid turn opening piles
    next.enteredCardIds = cs.enteredCardIds ∧ next.rng = cs.rng ∧ next.shuffleRng = cs.shuffleRng ∧
      next.history = match drawn with
        | none => cs.history
        | some c => cs.history.push (.cardDrawn turn pid c.instanceId opening c.cardType) := by
  cases top : piles.draw with
  | nil => simp [takeDrawTop, top]
  | cons card rest =>
    by_cases full : piles.hand.length ≥ PlayerPiles.maxCardsInHand <;>
      simp [takeDrawTop, top, full, CombatState.recordHistory, CombatState.updatePlayer]

theorem countMatching_eq_allCards (p : PlayerPiles) (pred : CardInstance → Bool) :
    p.countMatching pred = p.allCards.countP pred := by
  simp [PlayerPiles.countMatching, PlayerPiles.allCards, List.countP_append, Nat.add_assoc]

theorem removeCardById_none {cid : CardInstanceId} {xs : List CardInstance}
    (h : (removeCardById cid xs).1 = none) :
    (removeCardById cid xs).2 = xs := by
  induction xs with
  | nil => rfl
  | cons hd tl ih =>
      unfold removeCardById at h ⊢
      split at h
      · cases h
      · rename_i hne
        simp only [hne, Bool.false_eq_true, ↓reduceIte]
        rw [ih h]

theorem removeCardById_some_perm {cid : CardInstanceId} {xs : List CardInstance} {c : CardInstance}
    (h : (removeCardById cid xs).1 = some c) :
    xs.Perm (c :: (removeCardById cid xs).2) ∧ c.instanceId = cid := by
  induction xs with
  | nil => cases h
  | cons hd tl ih =>
      unfold removeCardById at h ⊢
      split at h
      · rename_i heq
        simp only [heq, ↓reduceIte]
        cases h
        exact ⟨List.Perm.refl _, beq_iff_eq.mp heq⟩
      · rename_i hne
        simp only [hne, Bool.false_eq_true, ↓reduceIte]
        have ih' := ih h
        refine ⟨?_, ih'.2⟩
        exact (ih'.1.cons hd).trans (List.Perm.swap c hd _)

theorem removeCardById_some_length {cid : CardInstanceId} {xs : List CardInstance} {c : CardInstance}
    (h : (removeCardById cid xs).1 = some c) :
    (removeCardById cid xs).2.length + 1 = xs.length := by
  have hp := (removeCardById_some_perm h).1.length_eq
  simp only [List.length_cons] at hp
  omega

theorem insertIntoPileList_perm (pos : CardPilePosition) (c : CardInstance) (xs : List CardInstance) :
    (insertIntoPileList pos c xs).Perm (c :: xs) := by
  cases pos with
  | top => exact List.Perm.refl _
  | none => exact List.perm_append_singleton c xs
  | bottom => exact List.perm_append_singleton c xs
  | random => exact List.perm_append_singleton c xs

theorem insertIntoPileList_length (pos : CardPilePosition) (c : CardInstance) (xs : List CardInstance) :
    (insertIntoPileList pos c xs).length = xs.length + 1 := by
  cases pos <;> simp [insertIntoPileList]

private theorem setPile_getPile_perm (p : PlayerPiles) (pt : PileType) (cs : List CardInstance)
    (hCombat : pt.isCombatPile = true) :
    (p.setPile pt cs).allCards.Perm (cs ++ (p.setPile pt []).allCards) := by
  cases pt <;> try cases hCombat
  · -- draw
    simp only [PlayerPiles.setPile, PlayerPiles.allCards]
    have h1 : (p.hand ++ cs ++ p.discard ++ p.exhaust ++ p.play).Perm
              ((p.hand ++ cs) ++ (p.discard ++ p.exhaust ++ p.play)) := by
      simp only [List.append_assoc]; exact List.Perm.refl _
    have h2 : ((p.hand ++ cs) ++ (p.discard ++ p.exhaust ++ p.play)).Perm
              ((cs ++ p.hand) ++ (p.discard ++ p.exhaust ++ p.play)) :=
      List.Perm.append_right _ List.perm_append_comm
    have h3 : ((cs ++ p.hand) ++ (p.discard ++ p.exhaust ++ p.play)).Perm
              (cs ++ (p.hand ++ [] ++ p.discard ++ p.exhaust ++ p.play)) := by
      simp only [List.append_nil, List.append_assoc]; exact List.Perm.refl _
    exact h1.trans (h2.trans h3)
  · -- hand
    simp only [PlayerPiles.setPile, PlayerPiles.allCards, List.nil_append, List.append_assoc]
    exact List.Perm.refl _
  · -- discard
    simp only [PlayerPiles.setPile, PlayerPiles.allCards]
    have h1 : (p.hand ++ p.draw ++ cs ++ p.exhaust ++ p.play).Perm
              ((p.hand ++ p.draw ++ cs) ++ (p.exhaust ++ p.play)) := by
      simp only [List.append_assoc]; exact List.Perm.refl _
    have h2 : ((p.hand ++ p.draw ++ cs) ++ (p.exhaust ++ p.play)).Perm
              ((cs ++ (p.hand ++ p.draw)) ++ (p.exhaust ++ p.play)) := by
      apply List.Perm.append_right
      simpa only [List.append_assoc] using (List.perm_append_comm : ((p.hand ++ p.draw) ++ cs).Perm (cs ++ (p.hand ++ p.draw)))
    have h3 : ((cs ++ (p.hand ++ p.draw)) ++ (p.exhaust ++ p.play)).Perm
              (cs ++ (p.hand ++ p.draw ++ [] ++ p.exhaust ++ p.play)) := by
      simp only [List.append_nil, List.append_assoc]; exact List.Perm.refl _
    exact h1.trans (h2.trans h3)
  · -- exhaust
    simp only [PlayerPiles.setPile, PlayerPiles.allCards]
    have h1 : (p.hand ++ p.draw ++ p.discard ++ cs ++ p.play).Perm
              ((p.hand ++ p.draw ++ p.discard ++ cs) ++ p.play) := by
      simp only [List.append_assoc]; exact List.Perm.refl _
    have h2 : ((p.hand ++ p.draw ++ p.discard ++ cs) ++ p.play).Perm
              ((cs ++ (p.hand ++ p.draw ++ p.discard)) ++ p.play) := by
      apply List.Perm.append_right
      simpa only [List.append_assoc] using (List.perm_append_comm : ((p.hand ++ p.draw ++ p.discard) ++ cs).Perm (cs ++ (p.hand ++ p.draw ++ p.discard)))
    have h3 : ((cs ++ (p.hand ++ p.draw ++ p.discard)) ++ p.play).Perm
              (cs ++ (p.hand ++ p.draw ++ p.discard ++ [] ++ p.play)) := by
      simp only [List.append_nil, List.append_assoc]; exact List.Perm.refl _
    exact h1.trans (h2.trans h3)
  · -- play
    simp only [PlayerPiles.setPile, PlayerPiles.allCards]
    have h1 : (p.hand ++ p.draw ++ p.discard ++ p.exhaust ++ cs).Perm
              (cs ++ (p.hand ++ p.draw ++ p.discard ++ p.exhaust)) :=
      List.perm_append_comm
    simpa [List.append_nil, List.append_assoc] using h1

private theorem allCards_perm_of_setPile (p : PlayerPiles) (pt : PileType)
    (hCombat : pt.isCombatPile = true) :
    p.allCards.Perm (p.getPile pt ++ (p.setPile pt []).allCards) := by
  have h := setPile_getPile_perm p pt (p.getPile pt) hCombat
  have hid : p.setPile pt (p.getPile pt) = p := by
    cases pt <;> first | rfl | cases hCombat
  rw [hid] at h
  exact h

private theorem setPile_setPile_empty (p : PlayerPiles) (pt : PileType) (cs : List CardInstance) :
    (p.setPile pt cs).setPile pt [] = p.setPile pt [] := by
  cases pt <;> rfl

/-- Moving a card between combat piles preserves `totalCount`.
    Ref: `CardPileCmd.Add` + `RemoveFromCurrentPile`. -/
theorem moveCard_totalCount (piles : PlayerPiles) (cid : CardInstanceId) (destPile : PileType)
    (pos : CardPilePosition) (tr : CardInstance → CardInstance)
    (hDest : destPile.isCombatPile = true)
    (hFound : (moveCard piles cid destPile pos tr).2.isSome = true) :
    (moveCard piles cid destPile pos tr).1.totalCount = piles.totalCount := by
  unfold moveCard at hFound ⊢
  cases hFind : piles.findPileOf cid with
  | none => rw [hFind] at hFound
  | some srcPile =>
      rw [hFind] at hFound
      dsimp only at hFound ⊢
      cases hRem : (removeCardById cid (piles.getPile srcPile)).1 with
      | none => rw [hRem] at hFound
      | some card =>
          dsimp only
          have hSrcCombat : srcPile.isCombatPile = true := by
            unfold PlayerPiles.findPileOf at hFind
            split at hFind
            · cases hFind; rfl
            · split at hFind
              · cases hFind; rfl
              · split at hFind
                · cases hFind; rfl
                · split at hFind
                  · cases hFind; rfl
                  · split at hFind
                    · cases hFind; rfl
                    · cases hFind
          have hCond : (destPile == .none || destPile == .deck) = false := by
            cases destPile <;> first | rfl | cases hDest
          rw [hCond]
          simp only [Bool.false_eq_true, ↓reduceIte]
          have hpSrc := (allCards_perm_of_setPile piles srcPile hSrcCombat).length_eq
          have hp1 := (setPile_getPile_perm piles srcPile (removeCardById cid (piles.getPile srcPile)).2 hSrcCombat).length_eq
          have hpDst := (allCards_perm_of_setPile (piles.setPile srcPile (removeCardById cid (piles.getPile srcPile)).2) destPile hDest).length_eq
          have hp2 := (setPile_getPile_perm (piles.setPile srcPile (removeCardById cid (piles.getPile srcPile)).2) destPile (insertIntoPileList pos (tr card) ((piles.setPile srcPile (removeCardById cid (piles.getPile srcPile)).2).getPile destPile)) hDest).length_eq
          have hRemLen := removeCardById_some_length hRem
          have hInsLen := insertIntoPileList_length pos (tr card) ((piles.setPile srcPile (removeCardById cid (piles.getPile srcPile)).2).getPile destPile)
          have hTotal : ∀ q : PlayerPiles, q.totalCount = q.allCards.length := by
            intro q; simp [PlayerPiles.totalCount, PlayerPiles.allCards, List.length_append, Nat.add_assoc]
          rw [hTotal, hTotal]
          simp only [List.length_append] at hpSrc hp1 hpDst hp2
          omega

/-- The executable move refines the pure permutation used in the conservation proofs,
    including full-hand redirection, removals and missing instances. -/
theorem moveCombatCard_piles (cs : CombatState) (owner : Player) (pcs : PlayerCombatState)
    (cid : CardInstanceId) (pile : PileType) (pos : CardPilePosition) (tr : CardInstance → CardInstance) :
    (moveCombatCard cs owner pcs cid pile pos tr).piles =
      (moveCard pcs.piles cid (combatPileDestination pcs pile) pos tr).1 := by
  unfold moveCombatCard moveCard
  cases pcs.piles.findPileOf cid with
  | none => rfl
  | some src =>
      dsimp only
      cases (removeCardById cid (pcs.piles.getPile src)).1 with
      | none => rfl
      | some card =>
          cases combatPileDestination pcs pile <;> cases pos <;> rfl

theorem moveExistingCardToHand_totalCount (piles : PlayerPiles) (cid : CardInstanceId)
    (found : (moveExistingCardToHand piles cid).2.isSome = true) :
    (moveExistingCardToHand piles cid).1.totalCount = piles.totalCount := by
  by_cases room : piles.hand.length < PlayerPiles.maxCardsInHand
  · simp [moveExistingCardToHand, room] at found ⊢
    exact moveCard_totalCount piles cid .hand .bottom id rfl found
  · simp [moveExistingCardToHand, room] at found ⊢
    exact moveCard_totalCount piles cid .discard .bottom id rfl found

/-- Moving a card between combat piles with an ID-preserving transform preserves `CombatPileInvariant`. -/
theorem moveCard_preserves_invariant (piles : PlayerPiles) (cid : CardInstanceId) (destPile : PileType)
    (pos : CardPilePosition) (tr : CardInstance → CardInstance)
    (hId : ∀ c, (tr c).instanceId = c.instanceId)
    (hDest : destPile.isCombatPile = true)
    (hInv : CombatPileInvariant piles) :
    CombatPileInvariant (moveCard piles cid destPile pos tr).1 := by
  unfold CombatPileInvariant at *
  unfold moveCard
  cases hFind : piles.findPileOf cid with
  | none => exact hInv
  | some srcPile =>
      dsimp only
      cases hRem : (removeCardById cid (piles.getPile srcPile)).1 with
      | none => exact hInv
      | some card =>
          dsimp only
          have hSrcCombat : srcPile.isCombatPile = true := by
            unfold PlayerPiles.findPileOf at hFind
            split at hFind
            · cases hFind; rfl
            · split at hFind
              · cases hFind; rfl
              · split at hFind
                · cases hFind; rfl
                · split at hFind
                  · cases hFind; rfl
                  · split at hFind
                    · cases hFind; rfl
                    · cases hFind
          have hCond : (destPile == .none || destPile == .deck) = false := by
            cases destPile <;> first | rfl | cases hDest
          rw [hCond]
          simp only [Bool.false_eq_true, ↓reduceIte]
          let piles1 := piles.setPile srcPile (removeCardById cid (piles.getPile srcPile)).2
          let dstList := insertIntoPileList pos (tr card) (piles1.getPile destPile)
          have hpSrc := allCards_perm_of_setPile piles srcPile hSrcCombat
          have hp1 := setPile_getPile_perm piles srcPile (removeCardById cid (piles.getPile srcPile)).2 hSrcCombat
          have hpRem := (removeCardById_some_perm hRem).1
          -- piles.allCards ~ card :: piles1.allCards
          have hCardPiles1 : piles.allCards.Perm (card :: piles1.allCards) := by
            have ha := hpSrc.trans (List.Perm.append_right _ hpRem)
            have hb : (card :: (removeCardById cid (piles.getPile srcPile)).2 ++ (piles.setPile srcPile []).allCards).Perm
                      (card :: piles1.allCards) := by
              change (card :: ((removeCardById cid (piles.getPile srcPile)).2 ++ (piles.setPile srcPile []).allCards)).Perm (card :: piles1.allCards)
              exact List.Perm.cons card hp1.symm
            exact ha.trans hb
          have hpDst := allCards_perm_of_setPile piles1 destPile hDest
          have hp2 := setPile_getPile_perm piles1 destPile dstList hDest
          have hInsPerm := insertIntoPileList_perm pos (tr card) (piles1.getPile destPile)
          have hpOut : (piles1.setPile destPile dstList).allCards.Perm (tr card :: piles1.allCards) := by
            have hA := hp2.trans (List.Perm.append_right _ hInsPerm)
            have hB : ((tr card :: piles1.getPile destPile) ++ (piles1.setPile destPile []).allCards).Perm
                      (tr card :: piles1.allCards) :=
              List.Perm.cons (tr card) hpDst.symm
            exact hA.trans hB
          have hIdsIn : (piles.allCards.map (·.instanceId)).Perm (card.instanceId :: piles1.allCards.map (·.instanceId)) :=
            hCardPiles1.map (·.instanceId)
          have hIdsOut : ((piles1.setPile destPile dstList).allCards.map (·.instanceId)).Perm
              ((tr card).instanceId :: piles1.allCards.map (·.instanceId)) :=
            hpOut.map (·.instanceId)
          rw [hId card] at hIdsOut
          have hNodupMid : (card.instanceId :: piles1.allCards.map (·.instanceId)).Nodup :=
            hIdsIn.nodup_iff.mp hInv
          exact hIdsOut.nodup_iff.mpr hNodupMid

/-- Shuffling discard into draw preserves total combat card count and `CombatPileInvariant`.
    Ref: `CardPileCmd.Shuffle`. -/
theorem shuffleDiscardIntoDraw_totalCount (piles : PlayerPiles) (rng : Rng) (stable : Bool := false) :
    (shuffleDiscardIntoDraw piles rng stable).1.totalCount = piles.totalCount := by
  cases stable
  · simp [shuffleDiscardIntoDraw, PlayerPiles.totalCount, Rng.unstableShuffle_length]; omega
  · simp [shuffleDiscardIntoDraw, PlayerPiles.totalCount]; omega

theorem shuffleDiscardIntoDraw_preserves_invariant (piles : PlayerPiles) (rng : Rng)
    (hInv : CombatPileInvariant piles) (stable : Bool := false) :
    CombatPileInvariant (shuffleDiscardIntoDraw piles rng stable).1 := by
  have hShuf : (shuffleDiscardIntoDraw piles rng stable).1.draw.Perm (piles.draw ++ piles.discard) := by
    cases stable
    · exact Rng.unstableShuffle_perm _ _
    · exact (stableShuffleCards_perm _ _).trans List.perm_append_comm
  have hAllPerm : (shuffleDiscardIntoDraw piles rng stable).1.allCards.Perm piles.allCards := by
    have hMid := List.Perm.append_right (piles.exhaust ++ piles.play) hShuf
    have hLeft := List.Perm.append_left piles.hand hMid
    simpa only [PlayerPiles.allCards, shuffleDiscardIntoDraw, List.append_nil, List.append_assoc] using hLeft
  exact (hAllPerm.map CardInstance.instanceId).nodup_iff.mpr hInv

/-- Entry assigns the next index, never the physical insertion position. -/
theorem enterCombatPile_index (cs : CombatState) (pid : PlayerId) (dest : PileType)
    (pos : CardPilePosition) (pcs : PlayerCombatState) (card : CardInstance) :
    let (next, op) := resolvePileAddition cs pcs dest card pos
    (enterCombatPile next pid dest op).enteredCardIds[cs.enteredCardIds.size]? = some card.instanceId := by
  cases pos <;> simp [resolvePileAddition, enterCombatPile, CombatState.updatePlayer] <;>
    split <;> simp

/-- Removing adjacent originals leaves the same insertion index twice.
    Only the two replacements swap; both untouched segments retain order. -/
theorem transform_adjacent_order (before after : List CardInstance) (a b : CardInstance) :
    let i := before.length
    let removed := ((before ++ a :: b :: after).eraseIdx i).eraseIdx i
    ∀ x y, (removed.insertIdx i x).insertIdx i y = before ++ y :: x :: after := by
  dsimp only
  induction before with
  | nil => intros; rfl
  | cons c cs ih =>
      intro x y
      exact congrArg (List.cons c) (ih x y)

/-- A transform issues a new index without recycling the old assignment. -/
theorem transform_preserves_card_index (cs : CombatState) (pid : PlayerId) (dest : PileType)
    (slot i : Nat) (card : CardInstance) (h : i < cs.enteredCardIds.size) :
    (enterCombatPile cs pid dest (.insertAt slot card)).enteredCardIds[i]? = cs.enteredCardIds[i]? := by
  simp [enterCombatPile, CombatState.updatePlayer, Array.getElem?_push, h, Nat.ne_of_lt h]

/-- Population creates one combat instance per deck card, linking in original deck order. -/
theorem cloneDeckForCombat_preserves_deck (player : Player) (baseId : Nat) :
    (cloneDeckForCombat player baseId).1.draw.length = player.deck.length ∧
    (cloneDeckForCombat player baseId).1.hand = [] ∧
    (cloneDeckForCombat player baseId).1.discard = [] ∧
    (cloneDeckForCombat player baseId).1.exhaust = [] ∧
    (cloneDeckForCombat player baseId).1.play = [] := by
  simp [cloneDeckForCombat]

/-- An ordinary clone preserves the attached enchantment, not its link to a permanent card. -/
theorem combatClone_keeps_enchantment_without_deckVersion (cs : CombatState)
    (card : CardInstance) (cost : Option Int) :
    let clone := (allocCombatCardClone cs card cost).1
    clone.enchantment = card.enchantment ∧ clone.deckVersionId = none :=
  ⟨rfl, rfl⟩

/-- A free play does not discard older star modifiers that survive the corresponding expiry event. -/
theorem freeCardCleanup_preserves_older_star_costs (card : CardInstance) :
    card.setToFreeThisTurn.endOfTurnCleanup.temporaryStarCosts = card.endOfTurnCleanup.temporaryStarCosts ∧
    card.setToFreeThisTurn.afterCardPlayedCleanup.temporaryStarCosts = card.afterCardPlayedCleanup.temporaryStarCosts :=
  ⟨rfl, rfl⟩

/-- The non-X ranking key agrees with GetResolved, including the final clamp
    when a negative base cost bypasses the modifier pipeline. -/
theorem effectiveEnergyCost_toNat_eq_resolved (cs : CombatState) (reg : BehaviorRegistry)
    (card : CardInstance) (nonX : card.energyCost.costsX = false) :
    (effectiveEnergyCost cs reg card).toNat = card.energyCost.getResolved card.isCanonical
      (fun n => (modifyEnergyCostInCombat cs reg card (Dec.ofInt n)).truncate) := by
  unfold effectiveEnergyCost CardEnergyCost.getResolved
  rw [ite_eq_right (by simp [nonX])]
  omega

/-- If the combat hook leaves the post-local amount unchanged, selection
    preserves the original local ranking even with temporary modifiers. -/
theorem effectiveEnergyCost_preserves_local_rank (cs : CombatState) (reg : BehaviorRegistry)
    (card : CardInstance) (nonX : card.energyCost.costsX = false)
    (unchanged : let n := card.energyCost.localModifiers.foldl (fun cost m => m.modify cost) card.energyCost.baseCost
                 (modifyEnergyCostInCombat cs reg card (Dec.ofInt n)).truncate = n) :
    (effectiveEnergyCost cs reg card).toNat = card.energyCost.getResolved card.isCanonical := by
  rw [effectiveEnergyCost_toNat_eq_resolved cs reg card nonX]
  dsimp only at unchanged
  simp [CardEnergyCost.getResolved, CardEnergyCost.getWithModifiers, CostModifiers.all, unchanged]

/-- At admission the amounts passed to `beginPaidPlay` do not exceed either
    balance. A queued action must establish this again in its execution state. -/
theorem canPlay_implies_sufficient_resources (cs : CombatState) (reg : BehaviorRegistry)
    (pid : PlayerId) (card : CardInstance) (autoPlay : AutoPlayType)
    (modSubscribers : List (ModId × ModelId))
    (player : Player) (pcs : PlayerCombatState)
    (hFind : cs.findPlayer pid = some player)
    (hPcs : player.combatState = some pcs)
    (hCan : (canPlay cs reg pid card autoPlay modSubscribers).1 = true) :
    let pay := (quoteCardPlay cs reg player pcs card autoPlay modSubscribers).1
    pay.energy ≤ pcs.energy ∧ pay.stars ≤ pcs.stars := by
  unfold canPlay at hCan
  rw [hFind] at hCan
  dsimp only at hCan
  rw [hPcs] at hCan
  dsimp only at hCan
  unfold UnplayableReason.isPlayable UnplayableReason.none at hCan
  have heq := beq_iff_eq.mp hCan
  simp only [quoteCardPlay, PlayerCombatState.checkResourcesFor] at heq ⊢
  injection heq with _ _ _ hE hS _
  constructor
  · exact Nat.le_of_not_gt (fun h => by rw [decide_eq_true h] at hE; cases hE)
  · exact Nat.le_of_not_gt (fun h => by rw [decide_eq_true h] at hS; cases hS)

/-- Regardless of the old captures and the star quote, the first payment
    window exposes the *new* energy X and the *previous* star X. -/
theorem chargeEnergy_capture_window (pay : CardPayment) (cs : CombatState) (card : CardInstance)
    (x : card.energyCost.costsX = true) :
    let (charged, live) := pay.chargeEnergy cs card
    live.energyCost.capturedXValue = pay.energy ∧ live.lastStarsSpent = card.lastStarsSpent ∧
    charged.history = if pay.energy == 0 then cs.history
      else cs.history.push (.energySpent cs.turnStamp card.ownerId pay.energy) := by
  by_cases same : card.energyCost.capturedXValue = pay.energy <;>
    simp [CardPayment.chargeEnergy, x, same, CardInstance.capturePayments,
      modifyCardInPiles, CombatState.updatePlayer, CombatState.recordHistory] <;> split <;> simp_all

/-- `AutoPlay` prices X from the current balance even when a previous
    `SpendResources` captured a different amount. Neither capture is overwritten. -/
theorem autoplay_energy_value_after_payment (cs : CombatState) (reg : BehaviorRegistry)
    (pcs : PlayerCombatState) (card : CardInstance) (pay : CardPayment)
    (x : card.energyCost.costsX = true) :
    let captured := card.capturePayments pay.energy pay.stars
    energyToSpend cs reg pcs captured = pcs.energy ∧
      captured.energyCost.getResolved captured.isCanonical = pay.energy ∧
      captured.lastStarsSpent = pay.stars := by
  by_cases same : card.lastStarsSpent = pay.stars <;>
    simp [energyToSpend, CardInstance.capturePayments, CardEnergyCost.getAmountToSpend,
      CardEnergyCost.getResolved, same, x]

/-- `CanonicalModel` can never be marked mutable; cloning via `.toMutable` produces a distinct `MutableModel`
    preserving `modelId`. Ref: `AbstractModel.IsCanonical` / `ToMutable`. -/
theorem canonicalModel_toMutable_preserves_id {α : Type} (c : CanonicalModel α) :
    c.isCanonical = true ∧
    c.isMutable = false ∧
    c.toMutable.isMutable = true ∧
    c.toMutable.isCanonical = false ∧
    c.toMutable.modelId = c.modelId := by
  exact ⟨rfl, rfl, rfl, rfl, rfl⟩

/-- Closing combat prevents both the pile move and all after-exhaust effects. -/
theorem exhaustCard_stopped_noop (cs : CombatState) (reg : BehaviorRegistry)
    (pid : PlayerId) (cid : CardInstanceId) (ethereal : Bool)
    (mods : List (ModId × ModelId))
    (h : cs.isInProgress = false ∨ isCombatEnding cs reg mods = true) :
    exhaustCard cs reg pid cid ethereal mods = (cs, none) := by
  rcases h with stopped | ending
  · simp [exhaustCard, stopped]
  · simp [exhaustCard, ending]

/-- With no combat piles to receive the card, finalization cannot move it or advance RNG. -/
theorem movePlayedCard_missing_combat_noop (cs : CombatState) (reg : BehaviorRegistry) (play : CardPlay)
    (subs : List (ModId × ModelId))
    (h : (cs.findPlayer play.playerId).bind (·.combatState) = none) :
    movePlayedCard cs reg play subs = (cs, none) := by
  cases found : cs.findPlayer play.playerId with
  | none => simp [movePlayedCard, found]
  | some p =>
      simp [found] at h
      simp [movePlayedCard, found, h]

/-- A completed play cannot fire observers after the combat stopped. -/
theorem dispatchAfterCardPlayed_stopped_noop (cs : CombatState) (reg : BehaviorRegistry)
    (card : CardInstance) (play : CardPlay) (mods : List (ModId × ModelId))
    (h : cs.isInProgress = false) :
    dispatchAfterCardPlayed cs reg card play mods = .ok cs := by
  simp [dispatchAfterCardPlayed, h] <;> rfl

/-- A generation event contributes only to its creator and for its own card model. -/
theorem countGeneratedCards_record (cs : CombatState) (model newModel : ModelId)
    (player : PlayerId) (creator : Option PlayerId) :
    (cs.recordHistory (.cardGenerated cs.roundNumber cs.currentSide newModel creator)).countGeneratedCards player (some model) =
      cs.countGeneratedCards player (some model) + if creator == some player && model == newModel then 1 else 0 := by
  simp [CombatState.recordHistory, CombatState.countGeneratedCards, Array.countP_push]

/-- A turn stamp cannot match after a tracked player advances an extra turn,
    even when the global round and side have not changed. -/
theorem matchesTurnStamp_player_turn_changed (cs : CombatState) (stamp : CombatTurnStamp)
    (pid : PlayerId) (old : Nat) (pcs : PlayerCombatState)
    (hRound : cs.roundNumber = stamp.round) (hSide : cs.currentSide = stamp.side)
    (hMember : (pid, old) ∈ stamp.playerTurns)
    (hState : (cs.findPlayer pid).bind (·.combatState) = some pcs) (hChanged : pcs.turnNumber ≠ old) :
    cs.matchesTurnStamp stamp = false := by
  cases h : cs.matchesTurnStamp stamp with
  | false => rfl
  | true =>
      have hTurns : stamp.playerTurns.all (fun (p, t) =>
          ((cs.findPlayer p).bind (·.combatState)).any (·.turnNumber == t)) = true := by
        simpa [CombatState.matchesTurnStamp, hRound, hSide] using h
      have hMatch := List.all_eq_true.mp hTurns (pid, old) hMember
      simp [hState, hChanged] at hMatch

/-- Cards always carry the actual star payment into their effect, including a new zero payment. -/
theorem capturePayments_lastStarsSpent (card : CardInstance) (energy stars : Nat) :
    (card.capturePayments energy stars).lastStarsSpent = stars := by
  by_cases h : card.lastStarsSpent = stars <;>
    simp [CardInstance.capturePayments, h] <;> split <;> simp [h]

/-- A combat clone gets the next ID and copies upgrade and local costs.
    Its permanent deck reference and one-shot exhaust flag are cleared. -/
theorem allocCombatCardClone_preserves_card (cs : CombatState) (card : CardInstance) :
    allocCombatCardClone cs card =
      ({ card with instanceId := cs.nextInstanceId, deckVersionId := none, exhaustOnNextPlay := false },
       { cs with nextInstanceId := cs.nextInstanceId + 1 }) := rfl

theorem unexhaustedCardIds_exhaust_irrelevant (p : PlayerPiles) (pred : CardInstance → Bool)
    (cards : List CardInstance) :
    ({ p with exhaust := cards } : PlayerPiles).unexhaustedCardIds pred =
      p.unexhaustedCardIds pred := rfl

/-- Turn cleanup drops only temporary Sly; the canonical keyword remains. -/
theorem isSlyAfterTurnCleanup (card : CardInstance) :
    card.endOfTurnCleanup.isSlyThisTurn = card.hasKeyword .sly := rfl

/-- In v0.115.0 `TrickShot` no longer overrides `GetResultLocationForCardPlay`. -/
theorem trickShot_preserves_nonDiscard (cs : CombatState) (play : CardPlay)
    (_h : play.resultPile ≠ .discard) :
    (vanillaBehaviorRegistry cs (ModelId.mkCard "TRICK_SHOT")).getCardPlayResultLocation cs play = (cs, play) := rfl

/-- Even when distinct saved properties compare equal, a return consumes exactly
    one snapshot and synchronizes the relic display with the remaining count. -/
theorem removeStoredCard_consumes_one (relic : RelicInstance) (chosen : CardInstance)
    (present : chosen ∈ relic.storedCards) :
    let next := Sts2Model.Run.removeStoredCard relic chosen
    next.storedCards.length + 1 = relic.storedCards.length ∧
      next.counter = Int.ofNat next.storedCards.length := by
  refine ⟨?_, rfl⟩
  simp only [Sts2Model.Run.removeStoredCard]
  rw [List.length_eraseP_of_mem present]
  · have := List.length_pos_of_mem present
    omega
  · simp

/-- At a shuffle pause the unmodified prefix is already in Play, in order.
    Recovering the old draw stack does not require the choice or any RNG state. -/
theorem reserveDrawPrefix_partition (cs : CombatState) (p : Player) (pcs next : PlayerCombatState)
    (n : Nat) (cards : List CardInstance)
    (h : reserveDrawPrefix cs p pcs n none = .ok (next, cards)) :
    cards = pcs.piles.draw.take n ∧ next.piles.play = pcs.piles.play ++ cards ∧
    cards ++ next.piles.draw = pcs.piles.draw ∧ next.piles.hand = pcs.piles.hand ∧
    next.piles.discard = pcs.piles.discard := by
  simp [reserveDrawPrefix, List.splitAt_eq] at h
  obtain ⟨rfl, rfl⟩ := h
  exact ⟨rfl, rfl, List.take_append_drop _ _, rfl, rfl⟩

/-- A short reservation really exhausts Draw, and the next request is exactly
    the shortfall, independent of the size of the pre-existing Play pile. -/
theorem reserveDrawPrefix_shortfall (cs : CombatState) (p : Player) (pcs next : PlayerCombatState)
    (n : Nat) (cards : List CardInstance)
    (h : reserveDrawPrefix cs p pcs n none = .ok (next, cards)) (short : cards.length < n) :
    next.piles.draw = [] ∧ cards = pcs.piles.draw ∧ n - cards.length = n - pcs.piles.draw.length := by
  obtain ⟨prefixEq, _, partition, _⟩ := reserveDrawPrefix_partition cs p pcs next n cards h
  have len := congrArg List.length prefixEq
  rw [List.length_take] at len
  have full : cards = pcs.piles.draw := prefixEq.trans (List.take_of_length_le (by omega))
  rw [full] at partition ⊢
  exact ⟨List.append_cancel_left (partition.trans (List.append_nil _).symm), rfl, rfl⟩

/-- Both a one-level downgrade and Dampen's complete reset keep the original
    instance, model and owner, even when the retained levels edit keywords. -/
theorem rebuildUpgradeLevel_preserves_card_identity (card base : CardInstance)
    (ops : List UpgradeInstruction) (growth : DowngradeGrowth) (levels : Nat) :
    let next := card.rebuildUpgradeLevel base ops growth levels
    (next.instanceId, next.modelId, next.ownerId) = (card.instanceId, card.modelId, card.ownerId) := by
  have retained (c : CardInstance) (n : Nat) :
      let next := Nat.repeat (fun x : CardInstance => x.applyUpgradeProgram ops) n c
      (next.instanceId, next.modelId, next.ownerId) = (c.instanceId, c.modelId, c.ownerId) := by
    induction n generalizing c with
    | zero => rfl
    | succ n ih =>
        exact (upgradeProgram_preserves_card_identity _ ops).trans (ih c)
  unfold CardInstance.rebuildUpgradeLevel
  exact (CardInstance.refreshEnchantment_preserves_identity _).trans (retained _ levels)

/-- Removing the printed damage upgrade subtracts only that bonus. Damage
    earned from plays (e.g. Claw) survives, unlike a transient modifier. -/
theorem downgrade_keeps_earned_damage (card base : CardInstance) (printed bonus earned : Int)
    (level : card.upgradeLevel = 1) (plain : card.enchantment = none)
    (start : base.baseDamage = Dec.ofInt printed)
    (live : card.baseDamage = Dec.ofInt (printed + bonus + earned)) :
    let ops := [UpgradeInstruction.damage (Dec.ofInt bonus)]
    (card.rebuildUpgradeLevel base ops .damage 0).baseDamage = Dec.ofInt (printed + earned) := by
  simp [CardInstance.rebuildUpgradeLevel, CardInstance.refreshEnchantment, plain, level,
    Nat.repeat, CardInstance.applyUpgradeProgram, CardInstance.applyUpgradeOp, start, live,
    Dec.ofInt, Dec.add, Dec.sub, Dec.neg, Dec.pow10]
  omega

/-- The recorded value, not the amount of energy removed, determines the
    increment. This applies equally to paid, auto-played and repeated attacks. -/
theorem zeroCostAttacks_record_start (cs : CombatState) (pid : PlayerId) (turn : CombatTurnStamp)
    (play : CardPlay) (tags : List CardTag) :
    (cs.recordHistory (.cardPlayStarted turn play tags)).countStartedZeroCostAttacksThisTurn pid =
      cs.countStartedZeroCostAttacksThisTurn pid +
        if cs.matchesTurnStamp turn && play.playerId == pid && play.kind == .attack &&
            play.energyValue.getD play.energySpent == 0 then 1 else 0 := by
  unfold CombatState.countStartedZeroCostAttacksThisTurn CombatState.recordHistory
  exact Array.countP_push

/-- No history, including a multiplayer or multi-play history, can charge
    more zero-cost attack slots than this player started in this turn. -/
theorem zeroCostAttacks_le_started (cs : CombatState) (pid : PlayerId) :
    cs.countStartedZeroCostAttacksThisTurn pid ≤ cs.countStartedAttacksThisTurn pid := by
  unfold CombatState.countStartedZeroCostAttacksThisTurn CombatState.countStartedAttacksThisTurn
  apply Array.countP_mono_left
  intro entry _ h
  cases entry <;> simp only [Bool.and_eq_true, Bool.false_eq_true] at h ⊢
  all_goals first | contradiction | exact h.1

end Sts2Proofs
