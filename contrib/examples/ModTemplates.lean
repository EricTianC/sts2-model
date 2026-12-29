/-
  Downstream hook, payment and registration contracts; executable scenarios below.
  Original rules under reference/sts2/MegaCrit.Sts2.Core.*:
  Hooks/Hook.cs, Commands/CreatureCmd.cs, Models/CardModel.cs, Modding/ModHelper.cs.
-/
import Sts2Proofs.HookSafety
import Sts2Proofs.CardPiles

namespace Sts2Model.Examples

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Hook
open Sts2Model.Command
open Sts2Model.Combat
open Sts2Model.Content
open Sts2Proofs

-- 1. A multiplier, not the final damage.
def modBloodthirstPowerId := ModelId.mkPower "MOD_EXAMPLE_BLOODTHIRST_POWER"

/-- Boosts powered attack damage by `1.5x` when dealer (`owner`) is at or below half max HP. -/
def modBloodthirstBehavior : HookBehavior :=
  { HookBehavior.neutral with
    modifyDamageMultiplicative := fun ctx _ _ props dealer _ =>
      match dealer, ctx.ownerId with
      | some d, some oid =>
          if d.id == oid && props.isPoweredAttack && d.currentHp * 2 ≤ d.maxHp then
            Dec.ofScaled 15 1
          else Dec.one
      | _, _ => Dec.one }

/-- An unpowered hit gets the neutral multiplier. -/
theorem modBloodthirst_unpowered_safe (ctx : ListenerCtx) (target : Option Creature)
    (amt : Dec) (props : ValueProp) (dealer : Option Creature) (card : Option CardInstance)
    (hUnpow : props.isPoweredAttack = false) :
    modBloodthirstBehavior.modifyDamageMultiplicative ctx target amt props dealer card = Dec.one := by
  unfold modBloodthirstBehavior
  dsimp only
  cases dealer <;> cases ctx.ownerId <;> simp [hUnpow]

/-- This hook cannot return a negative factor. -/
theorem modBloodthirst_factor_nonneg (ctx : ListenerCtx) (target : Option Creature)
    (amt : Dec) (props : ValueProp) (dealer : Option Creature) (card : Option CardInstance) :
    Dec.nonneg (modBloodthirstBehavior.modifyDamageMultiplicative ctx target amt props dealer card) := by
  unfold modBloodthirstBehavior
  dsimp only
  cases dealer with
  | none => exact Dec.nonneg_one
  | some d =>
      cases ctx.ownerId with
      | none => exact Dec.nonneg_one
      | some oid =>
          dsimp only
          split
          · simp [Dec.nonneg, Dec.ofScaled]
          · exact Dec.nonneg_one

-- 2. A cap on the owner's loss at this stage, not on the entire attack.
def modAegisWardRelicId := ModelId.mkRelic "MOD_EXAMPLE_AEGIS_WARD"

/-- Caps incoming after-Osty HP loss on the relic owner at `5m`. -/
def modAegisWardBehavior : HookBehavior :=
  { HookBehavior.neutral with
    modifyHpLostAfterOsty := fun ctx _ target amt _ _ _ =>
      match ctx.ownerId with
      | some oid => if target.id == oid then Dec.min amt (Dec.ofNat 5) else amt
      | none => amt }

theorem modAegisWard_caps_at_five (ctx : ListenerCtx) (cs : CombatState) (target : Creature)
    (amt : Dec) (props : ValueProp) (dealer : Option Creature) (card : Option CardInstance)
    (hOwn : ctx.ownerId = some target.id) :
    modAegisWardBehavior.modifyHpLostAfterOsty ctx cs target amt props dealer card ≤ Dec.ofNat 5 := by
  unfold modAegisWardBehavior
  simp [hOwn, Dec.min_le_right]

theorem modAegisWard_monotone_le (ctx : ListenerCtx) (cs : CombatState) (target : Creature)
    (amt : Dec) (props : ValueProp) (dealer : Option Creature) (card : Option CardInstance) :
    modAegisWardBehavior.modifyHpLostAfterOsty ctx cs target amt props dealer card ≤ amt := by
  unfold modAegisWardBehavior
  dsimp only
  cases ctx.ownerId with
  | none => exact Dec.le_refl amt
  | some oid =>
      dsimp only
      split
      · exact Dec.min_le_left amt _
      · exact Dec.le_refl amt

-- 3. One source of truth for the instance, upgrade and attack.
def modStarStrike : CardDef :=
  { id := "MOD_EXAMPLE_STAR_STRIKE", className := "ModStarStrike"
    cardType := .attack, rarity := .common, targetType := .anyEnemy, tags := [.strike]
    baseCost := 1, baseStarCost := 2, baseDamage := Dec.ofNat 14
    upgradeOps := some [.damage (Dec.ofNat 4)]
    onPlay := some (constSpec EffectM.attackWithSourceDamage) }

def modStarStrikeCardId := ModelId.mkCard modStarStrike.id

/-- Override only our own IDs. Global registration and reward generation are separate. -/
def modEffectEnv : EffectEnv :=
  let upgrade := (modStarStrike.maxUpgradeLevel, modStarStrike.upgradeOps)
  { vanillaEffectEnv with
    behaviorReg := fun cs mid =>
      if mid == modBloodthirstPowerId then modBloodthirstBehavior
      else if mid == modAegisWardRelicId then modAegisWardBehavior
      else if mid == modStarStrikeCardId then
        { instantiateCard := some modStarStrike.instantiate, cardUpgradeSpec := some upgrade }
      else vanillaEffectEnv.behaviorReg cs mid
    cardFactory := fun entry owner id =>
      if entry == modStarStrike.id then some (modStarStrike.instantiate owner id)
      else vanillaEffectEnv.cardFactory entry owner id
    upgradeSpec := fun entry =>
      if entry == modStarStrike.id then some upgrade else vanillaEffectEnv.upgradeSpec entry
    cardEffect := fun card =>
      if card.modelId == modStarStrikeCardId then modStarStrike.onPlay.map (· (card.upgradeLevel > 0))
      else vanillaEffectEnv.cardEffect card }

/-- Two local facts: affordability at preflight and count/ID preservation by a pure move.
    This is not a theorem about all effects that can run while playing a card. -/
theorem modStarStrike_pile_and_resource_safe (cs : CombatState) (reg : BehaviorRegistry)
    (pid : PlayerId) (cid : CardInstanceId) (player : Player) (pcs : PlayerCombatState)
    (hFind : cs.findPlayer pid = some player) (hPcs : player.combatState = some pcs)
    (hCan : (canPlay cs reg pid (modStarStrike.instantiate pid cid) .none []).1 = true)
    (hFound : (moveCard pcs.piles cid .discard .bottom).2.isSome = true)
    (hInv : CombatPileInvariant pcs.piles) :
    let card := modStarStrike.instantiate pid cid
    let (energy, stars, _) := pcs.checkResourcesFor (effectiveEnergyCost cs reg card [])
      (effectiveStarCost cs reg pcs card []) (shouldPayExcessEnergyCostWithStars cs reg player [])
    let moved := (moveCard pcs.piles cid .discard .bottom).1
    (energy ≤ pcs.energy ∧ stars ≤ pcs.stars) ∧
      moved.totalCount = pcs.piles.totalCount ∧ CombatPileInvariant moved := by
  have paid := canPlay_implies_sufficient_resources cs reg pid (modStarStrike.instantiate pid cid)
    .none [] player pcs hFind hPcs hCan
  have fixed : (modStarStrike.instantiate pid cid).energyCost.costsX = false := rfl
  simp only [fixed, Bool.false_eq_true, ↓reduceIte] at paid
  exact ⟨paid, moveCard_totalCount pcs.piles cid .discard .bottom id rfl hFound,
    moveCard_preserves_invariant pcs.piles cid .discard .bottom id (fun _ => rfl) rfl hInv⟩

-- 4. Pool order is insertion order; subscriber order is sorted by mod ID.

/-- Freezing rejects late additions. The order theorem concerns different subscriber IDs. -/
theorem modComposition_safe (poolReg : ModPoolRegistry) (hookReg : ModHookRegistry)
    (key : String) (base : List ModelId) (modA modB : ModId) (modelsA modelsB : List ModelId)
    (lateModel : ModelId) (hNe : modA ≠ modB) :
    let (frozen, _) := poolReg.concatModelsFromMods key base
    frozen.isPoolFrozen key = true ∧
    (∃ err, frozen.addModelToPool key lateModel = .error err) ∧
    (hookReg.subscribeCombatHooks modA modelsA).subscribeCombatHooks modB modelsB =
    (hookReg.subscribeCombatHooks modB modelsB).subscribeCombatHooks modA modelsA := by
  have hf := modHelper_pool_freeze_monotonic poolReg key base lateModel
  exact ⟨hf.1, hf.2, modHelper_combat_sort_order_independent hookReg modA modB modelsA modelsB hNe⟩

-- Synthetic combat, no game install or external trace required.
private def scenario (hp : Nat) (card : CardInstance) (stars : Nat) : CombatState :=
  let hero := ModelId.mkCharacter "REGENT"
  { players := [{ playerId := 1, creatureId := 100, characterId := hero
                  relics := [{ modelId := modAegisWardRelicId }]
                  combatState := some { energy := 1, stars, piles := { hand := [card] } } }]
    allies := [{ id := 100, modelId := hero, side := .player, playerId := some 1
                 currentHp := hp, maxHp := 80
                 powers := [{ instanceId := 10, modelId := modBloodthirstPowerId, ownerId := 100, amount := 1 }] }]
    enemies := [{ id := 200, modelId := ModelId.mkMonster "TARGET", side := .enemy
                  currentHp := 50, maxHp := 50 }] }

private def strike := modStarStrike.instantiate 1 99

private def preview (hp : Nat) (props : ValueProp) : Nat :=
  let cs := scenario hp strike 2
  (modifyDamage cs (modEffectEnv.behaviorReg cs) (cs.findCreature 200)
    (cs.findCreature 100) (Dec.ofNat 10) props none).1.toNat

#guard preview 40 DamageProps.card == 15
#guard preview 41 DamageProps.card == 10
#guard preview 40 DamageProps.nonCardUnpowered == 10

private def wardCheck : Bool :=
  let cs := scenario 80 strike 2
  let (after, receipts) := damageSingleTarget cs (modEffectEnv.behaviorReg cs) 100
    (Dec.ofNat 25) DamageProps.monsterMove (some 200) none
  (after.findCreature 100).map (·.currentHp) == some 75 &&
    receipts.head?.map (·.unblockedDamage) == some 5

#guard wardCheck

private def strikeCheck (card : CardInstance) (remainingHp : Nat) : Bool :=
  let r := execPlayCardHeadless modEffectEnv (scenario 40 card 2) 1 card.instanceId (some 200)
  r.accepted && r.error.isNone && r.pending.isNone &&
    (r.combat.findCreature 200).map (·.currentHp) == some remainingHp &&
    ((r.combat.findPlayer 1).bind (·.combatState)).any fun pcs =>
      pcs.energy == 0 && pcs.stars == 0 && pcs.piles.hand.isEmpty &&
        pcs.piles.discard.map (·.instanceId) == [card.instanceId]

#guard strikeCheck strike 29
#guard match upgradeCardWith modEffectEnv.upgradeSpec strike with
  | .ok upgraded => strikeCheck upgraded 23
  | .error _ => false

-- An unaffordable play is declined. A missing program is an error. Neither pays.
private def rejectionCheck : Bool :=
  let poor := scenario 40 strike 1
  let enough := scenario 40 strike 2
  let declined := execPlayCardHeadless modEffectEnv poor 1 99 (some 200)
  let unknown := execPlayCardHeadless vanillaEffectEnv enough 1 99 (some 200)
  !declined.accepted && declined.error.isNone && declined.combat == poor &&
    !unknown.accepted && unknown.error.isSome && unknown.combat == enough

#guard rejectionCheck

private def registrationCheck : Except String Bool := do
  let key := "CARD_POOL_REGENT"
  let base := ModelId.mkCard "STRIKE_REGENT"
  let reg ← ModPoolRegistry.empty.addModelToPool key modStarStrikeCardId
  let (frozen, cards) := reg.concatModelsFromMods key [base]
  let .error _ := frozen.addModelToPool key base | return false
  let other ← frozen.addModelToPool "OTHER_POOL" base
  let hooks := (ModHookRegistry.empty.subscribeCombatHooks "zeta" [modBloodthirstPowerId])
    |>.subscribeCombatHooks "alpha" [modAegisWardRelicId]
    |>.subscribeCombatHooks "alpha" [modStarStrikeCardId]
  return cards == [base, modStarStrikeCardId] && other.isPoolFrozen key &&
    hooks.flattenCombat == [("alpha", modAegisWardRelicId), ("zeta", modBloodthirstPowerId)]

#guard match registrationCheck with
  | .ok passed => passed
  | .error _ => false

end Sts2Model.Examples
