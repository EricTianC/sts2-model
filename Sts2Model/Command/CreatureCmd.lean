/-
  Creature damage, block, heal, max-HP, and kill commands.
  Reference:
  - `reference/sts2/MegaCrit.Sts2.Core.Commands/CreatureCmd.cs`
  - `reference/sts2/MegaCrit.Sts2.Core.Entities.Creatures/Creature.cs`
-/
import Sts2Model.Core.Dec
import Sts2Model.Core.Enums
import Sts2Model.Core.Rng
import Sts2Model.Model.State
import Sts2Model.Hook.Pipeline
import Sts2Model.Command.PowerCmd
import Sts2Model.Command.ArrowCmd
import Sts2Model.Command.CardPile

namespace Sts2Model.Command

open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Hook

def drawCardBasicOne (cs : CombatState) (reg : BehaviorRegistry) (pid : PlayerId)
    (subs : List (ModId × ModelId)) : CombatState × Bool :=
  if !cs.isInProgress || cs.isEnding || isCombatEnding cs reg subs then (cs, false)
  else match (cs.findPlayer pid).bind (·.combatState) with
    | none => (cs, false)
    | some pcs =>
        if pcs.piles.hand.length ≥ PlayerPiles.maxCardsInHand then (cs, false)
        else
          let afterShuffle :=
            if pcs.piles.draw.isEmpty && !pcs.piles.discard.isEmpty then
              recycleCombatPiles cs pid pcs.piles
            else cs
          match (afterShuffle.findPlayer pid).bind (·.combatState) with
          | none => (afterShuffle, false)
          | some pcs2 =>
              match pcs2.piles.draw with
              | [] => (afterShuffle, false)
              | top :: rest =>
                  let moved := afterShuffle.updatePlayer pid fun p =>
                    { p with combatState := p.combatState.map fun st =>
                        addToCombatPile afterShuffle p { st with piles.draw := rest } .hand (.bottom top) }
                  (moved.recordHistory (.cardDrawn moved.turnStamp pid top.instanceId false top.cardType), true)

def drawCardsBasicLoop (reg : BehaviorRegistry) (pid : PlayerId)
    (subs : List (ModId × ModelId)) : Nat → CombatState → CombatState
  | 0, state => state
  | n + 1, state =>
      let (next, drew) := drawCardBasicOne state reg pid subs
      if drew then drawCardsBasicLoop reg pid subs n next else next

/-- Basic fallback draw helper when a full card-pile draw callback is not supplied. -/
def drawCardsBasic (cs : CombatState) (reg : BehaviorRegistry) (pid : PlayerId)
    (count : Nat) (subs : List (ModId × ModelId) := []) : CombatState :=
  if count == 0 || !cs.isInProgress || cs.isEnding || isCombatEnding cs reg subs then cs
  else match cs.findPlayer pid with
    | none => cs
    | some player =>
        if !(shouldDraw cs reg player false subs).1 then cs
        else drawCardsBasicLoop reg pid subs count cs

@[inline] def resolveDraw (onDraw : Option (CombatState → PlayerId → Nat → CombatState))
    (cs : CombatState) (reg : BehaviorRegistry) (pid : PlayerId) (count : Nat)
    (subs : List (ModId × ModelId)) : CombatState :=
  (onDraw.getD (fun s p n => drawCardsBasic s reg p n subs)) cs pid count

def addGeneratedCardBasicOne (cs : CombatState) (reg : BehaviorRegistry) (pid : PlayerId)
    (entry : String) (pile : PileType) (pos : CardPilePosition)
    (subs : List (ModId × ModelId)) : CombatState :=
  if !cs.isInProgress || cs.isEnding || isCombatEnding cs reg subs || !pile.isCombatPile then cs
  else match cs.findPlayer pid with
    | none => cs
    | some player =>
        if !(cs.findCreature player.creatureId).any Creature.isAlive then cs
        else match player.combatState, (reg (ModelId.mkCard entry)).instantiateCard.map (· pid cs.nextInstanceId) with
          | some pcs, some card =>
              let allocated := cs.allocInstanceId.2
              let recorded := allocated.recordHistory (.cardGenerated allocated.roundNumber allocated.currentSide card.modelId none)
              let dest := combatPileDestination pcs pile
              let (rngState, addition) := resolvePileAddition recorded pcs dest card pos
              enterCombatPile rngState pid dest addition
          | _, _ => cs

def addGeneratedCardsBasicLoop (reg : BehaviorRegistry) (pid : PlayerId)
    (entry : String) (pile : PileType) (pos : CardPilePosition)
    (subs : List (ModId × ModelId)) : Nat → CombatState → CombatState
  | 0, state => state
  | n + 1, state =>
      addGeneratedCardsBasicLoop reg pid entry pile pos subs n
        (addGeneratedCardBasicOne state reg pid entry pile pos subs)

def addGeneratedCardsBasic (cs : CombatState) (reg : BehaviorRegistry) (pid : PlayerId)
    (entry : String) (pile : PileType) (pos : CardPilePosition) (count : Nat)
    (subs : List (ModId × ModelId) := []) : CombatState :=
  addGeneratedCardsBasicLoop reg pid entry pile pos subs count cs

@[inline] def resolveGenerate
    (onGenerate : Option (CombatState → PlayerId → String → PileType → CardPilePosition → Nat → CombatState))
    (cs : CombatState) (reg : BehaviorRegistry) (pid : PlayerId) (entry : String)
    (pile : PileType) (pos : CardPilePosition) (count : Nat)
    (subs : List (ModId × ModelId)) : CombatState :=
  (onGenerate.getD (fun s p e pi po n => addGeneratedCardsBasic s reg p e pi po n subs)) cs pid entry pile pos count

/-- `CreatureCmd.GetDamageResults`: redirection and the pet's loss both use modified damage. -/
def damagePreBlockStage (cs : CombatState) (reg : BehaviorRegistry)
    (originalTarget : Creature) (originalTargetId : CreatureId)
    (modifiedAmt : Dec) (props : ValueProp) (dealer : Option Creature)
    (cardSource : Option CardInstance) (modSubscribers : List (ModId × ModelId)) :
    CombatState × Dec × List DamageResult :=
  match (modifyPreBlockDamageTarget cs reg originalTarget modifiedAmt props dealer modSubscribers).bind cs.findCreature with
  | none => (cs, modifiedAmt, [])
  | some preTarget =>
      let (wAmt, _) :=
        modifyHpLost cs reg originalTarget modifiedAmt props dealer cardSource HpLossHookPhase.wuppyOnly modSubscribers
      let (preTarget', resW) := preTarget.loseHpInternal wAmt props
      let resW' := { resW with
        intendedHpLoss := modifiedAmt.truncate
        originalTargetId := originalTargetId }
      (cs.updateCreature preTarget.id (fun _ => preTarget'), Dec.ofNat resW.overkillDamage, [resW'])

/-- `CreatureCmd.cs:598–602`: apply the integer absorption to the original target and,
    only for a direct pet hit, to its separate block holder as well. -/
def damageBlockStage (cs : CombatState) (target : Creature) (holder receiver : CreatureId)
    (blocked : Nat) : CombatState :=
  if blocked == 0 then cs
  else
    let debit := fun (c : Creature) => { c with block := c.block - blocked }
    let charged := if holder != target.id && receiver == target.id then cs.updateCreature holder debit else cs
    if target.block == 0 then charged else charged.updateCreature target.id debit

/-- Notify the actual modifiers in current run-listener order before deducting HP.
    Ordinary and Late phases share one callback per listener. -/
def dispatchAfterModifyingHpLost (cs : CombatState) (reg : BehaviorRegistry)
    (modifiers : List ListenerRef) (subs : List (ModId × ModelId)) : CombatState :=
  if modifiers.isEmpty then cs
  else
    let refs := snapshotRunListeners { players := cs.players } (some cs) [] subs
    refs.foldl (fun s ref =>
      if modifiers.contains ref && (containsRunDeckListener s ref || containsListener s ref) then
        match (reg ref.modelId).afterModifyingHpLostAfterOsty (resolveListenerCtx s ref) with
        | none => s
        | some (cid, iid) => (modifyPowerAmount s reg cid iid (Dec.ofInt (-1)) none subs).1
      else s) cs

/-- Stage 3 of `damageSingleTargetCore`: Unblocked target HP loss (with Osty redirect). -/
def damageUnblockedStage (cs2 : CombatState) (reg : BehaviorRegistry)
    (ubTargetId : CreatureId) (target : Creature) (holder : CreatureId)
    (unblockedAmt0 dmgRemaining blockedDec : Dec) (blkBroken : Bool)
    (props : ValueProp) (dealer : Option Creature) (cardSource : Option CardInstance)
    (modSubscribers : List (ModId × ModelId)) :
    CombatState × DamageResult × Nat × Bool :=
  let originalTargetId := target.id
  let charged := damageBlockStage cs2 target holder ubTargetId blockedDec.toNat
  let fullyBlocked := fun (lost : Dec) =>
    !props.unblockable && (blockedDec > Dec.zero || target.block > 0) && lost.truncate == 0
  match cs2.findCreature ubTargetId with
  | none =>
      let zeroRes : DamageResult :=
        { receiverId := ubTargetId
        , originalTargetId := originalTargetId
        , props := props
        , intendedHpLoss := dmgRemaining.truncate }
      (charged, zeroRes, 0, fullyBlocked dmgRemaining)
  | some ubTarget =>
      let (ubAmt, mods) :=
        modifyHpLost cs2 reg ubTarget unblockedAmt0 props dealer cardSource HpLossHookPhase.afterOstyOnly modSubscribers
      let reacted := dispatchAfterModifyingHpLost charged reg mods modSubscribers
      let live := if mods.isEmpty then ubTarget else (reacted.findCreature ubTargetId).getD ubTarget
      let (ubTarget', resU) := live.loseHpInternal ubAmt props
      let fullyBlocked := fullyBlocked ubAmt
      let resU' :=
        if ubTargetId == originalTargetId then
          { resU with
            intendedHpLoss := dmgRemaining.truncate
            originalTargetId := originalTargetId
            blockedDamage := blockedDec.toNat
            wasBlockBroken := blkBroken
            wasFullyBlocked := fullyBlocked }
        else
          { resU with
            intendedHpLoss := dmgRemaining.truncate
            originalTargetId := originalTargetId }
      -- The HP preview can still hold the pre-debit block value.
      (reacted.updateCreature ubTargetId (fun c => { c with currentHp := ubTarget'.currentHp }),
        resU', resU.overkillDamage, fullyBlocked)

/-- Stage 4 of `damageSingleTargetCore`: Overkill spill-over onto original target (`CreatureCmd.cs:183`). -/
def damageOverkillStage (cs3 : CombatState) (reg : BehaviorRegistry)
    (ubTargetId originalTargetId : CreatureId) (overkill : Nat) (blockedDec : Dec)
    (blkBroken fullyBlocked : Bool) (props : ValueProp) (dealer : Option Creature)
    (cardSource : Option CardInstance) (modSubscribers : List (ModId × ModelId)) :
    CombatState × List DamageResult :=
  if ubTargetId == originalTargetId then (cs3, [])
  else
    match cs3.findCreature originalTargetId with
    | none => (cs3, [])
    | some origNow =>
        let (origAmt, mods) :=
          modifyHpLost cs3 reg origNow (Dec.ofNat overkill) props dealer cardSource HpLossHookPhase.afterOstyOnly modSubscribers
        let reacted := dispatchAfterModifyingHpLost cs3 reg mods modSubscribers
        if Dec.zero < origAmt then
          let live := if mods.isEmpty then origNow else (reacted.findCreature originalTargetId).getD origNow
          let (orig', resO) := live.loseHpInternal origAmt props
          let resO' := { resO with
            intendedHpLoss := overkill
            originalTargetId := originalTargetId
            blockedDamage := blockedDec.toNat
            wasBlockBroken := blkBroken
            wasFullyBlocked := fullyBlocked }
          (reacted.updateCreature originalTargetId (fun _ => orig'), [resO'])
        else
          let resZero : DamageResult :=
            { receiverId := originalTargetId
            , originalTargetId := originalTargetId
            , props := props
            , intendedHpLoss := overkill
            , blockedDamage := blockedDec.toNat
            , wasBlockBroken := blkBroken
            , wasFullyBlocked := fullyBlocked }
          (reacted, [resZero])

/-- `CreatureCmd.cs:541–558`, `DamageResults.cs:24–39`. A direct pet hit gives the
    owner a separate block notification, even if nothing was absorbed. -/
def directDamageResults (original : DamageResult) (holder : CreatureId) (pre : List DamageResult) :
    List DamageResult :=
  if holder == original.receiverId then original :: pre
  else
    let shared : DamageResult :=
      { receiverId := holder, originalTargetId := holder, props := original.props
      , intendedHpLoss := original.overkillDamage, blockedDamage := original.blockedDamage
      , wasBlockBroken := original.wasBlockBroken, wasFullyBlocked := original.wasFullyBlocked }
    original :: shared :: pre

/-- `CreatureCmd.cs:291–294`: a dead dealer returns receipts, but no hit took place. -/
def emptyDamageResult (tid : CreatureId) (props : ValueProp) : DamageResult :=
  { receiverId := tid, originalTargetId := tid, props }

/-- Inputs as seen by `ModifyDamage`, before `BeforeDamageReceived` can change either creature. -/
structure DamageBasis where
  target : Creature
  dealerId : Option CreatureId
  dealer : Option Creature
  source : Option CardInstance
  props : ValueProp
  base : Dec
  modified : Dec

/-- Only a real hit (including zero damage) has a basis. Receipts alone cannot tell. -/
structure DamageHit where
  combat : CombatState
  results : List DamageResult
  basis : Option DamageBasis

-- `CreatureCmd.Damage` checks dealer life before starting, then takes the modified
-- amount before invoking BeforeDamageReceived. A reaction cannot cancel that hit.
@[inline] def resolveDamageHitM {m : Type → Type} [Monad m] (cs : CombatState) (reg : BehaviorRegistry)
    (originalTargetId : CreatureId) (amount : Dec) (props : ValueProp)
    (dealerId : Option CreatureId) (cardSource : Option CardInstance)
    (hookType : ModifyDamageHookType) (modSubscribers : List (ModId × ModelId))
    (beforeReceived : Creature → Dec → Option Creature → m (Option CombatState))
    (dealerAlreadyChecked : Bool := false) (cardPlay : Option CardPlay := none) :
    m DamageHit := do
  let dealer := dealerId.bind cs.findCreature
  if !dealerAlreadyChecked && dealer.any Creature.isDead then
    return ⟨cs, [emptyDamageResult originalTargetId props], none⟩
  else match cs.findCreature originalTargetId with
    | none => return ⟨cs, [], none⟩
    | some originalTarget =>
        if originalTarget.isDead then return ⟨cs, [], none⟩
        else
          let (modifiedAmt, _) :=
            modifyDamage cs reg (some originalTarget) dealer amount props cardSource hookType modSubscribers cardPlay
          let basis : DamageBasis := ⟨originalTarget, dealerId, dealer, cardSource, props, amount, modifiedAmt⟩
          let reacted ← beforeReceived originalTarget modifiedAmt dealer
          let started := reacted.getD cs
          let target := reacted.elim originalTarget (fun s => (s.findCreature originalTargetId).getD originalTarget)
          let dealer := reacted.elim dealer fun s => dealer.map (fun d => (s.findCreature d.id).getD d)
          let blockHolderId := (target.petOwnerId.bind started.findPlayer).map (·.creatureId) |>.getD originalTargetId
          let (cs1, dmgAfterPre, preResults) :=
            damagePreBlockStage started reg target originalTargetId modifiedAmt props dealer cardSource modSubscribers
          -- GetDamageResults previews the holder's block, but tests breakage on the target.
          let blockedDec := (cs1.findCreature blockHolderId).elim Dec.zero fun holder =>
            (holder.damageBlockInternal dmgAfterPre props).2
          let blkBroken := blockedDec > Dec.zero && target.block ≤ blockedDec.toNat
          let dmgRemaining := Dec.maxZero (Dec.sub dmgAfterPre blockedDec)
          let (unblockedAmt0, _) :=
            modifyHpLost cs1 reg target dmgRemaining props dealer cardSource HpLossHookPhase.beforeOstyOnly modSubscribers
          let ubTargetId :=
            modifyUnblockedDamageTarget cs1 reg originalTargetId unblockedAmt0 props dealer modSubscribers
          let (cs3, ubRes, overkill, fullyBlocked) :=
            damageUnblockedStage cs1 reg ubTargetId target blockHolderId unblockedAmt0 dmgRemaining blockedDec
              blkBroken props dealer cardSource modSubscribers
          let (cs4, extraResults) :=
            damageOverkillStage cs3 reg ubTargetId originalTargetId overkill blockedDec blkBroken fullyBlocked props dealer cardSource modSubscribers
          -- DamageResults.cs:24–39: compute redirects first, but publish the original
          -- receiver first, including a zero spill. Kill consumes this same order.
          let allRes := if ubTargetId == originalTargetId then directDamageResults ubRes blockHolderId preResults
            else extraResults ++ preResults ++ [ubRes]
          let turn := cs4.turnStamp
          let cs5 := if cs4.isInProgress && !cs4.isEnding then
            allRes.foldl (fun (acc : CombatState) r => acc.recordHistory (.damageDealt turn dealerId r)) cs4
          else cs4
          return ⟨cs5, allRes, some basis⟩

@[inline] def resolveDamageHit (cs : CombatState) (reg : BehaviorRegistry)
    (originalTargetId : CreatureId) (amount : Dec) (props : ValueProp)
    (dealerId : Option CreatureId) (cardSource : Option CardInstance)
    (hookType : ModifyDamageHookType) (modSubscribers : List (ModId × ModelId))
    (beforeReceived : Creature → Dec → Option Creature → Option CombatState)
    (dealerAlreadyChecked : Bool := false) (cardPlay : Option CardPlay := none) : DamageHit :=
  resolveDamageHitM (m := Id) cs reg originalTargetId amount props dealerId cardSource hookType
    modSubscribers beforeReceived dealerAlreadyChecked cardPlay

/-- CreatureCmd.cs:945–950: IsEnding (not IsOverOrEnding) gates the heal,
    not the preceding SetMaxHp. Players may still heal during victory. -/
def canHeal (cs : CombatState) (reg : BehaviorRegistry) (c : Creature)
    (subs : List (ModId × ModelId)) : Bool :=
  c.isPlayer || !isCombatEnding cs reg subs

/-- `CreatureCmd.GainMaxHp`: heal by the actual integer increase, not by the requested value. -/
def gainMaxHp (cs : CombatState) (reg : BehaviorRegistry) (targetId : CreatureId) (amount : Dec)
    (subs : List (ModId × ModelId) := []) : CombatState :=
  if amount < Dec.zero then cs
  else cs.updateCreature targetId fun c =>
    let maximum := min (c.maxHp + amount.toNat) Creature.statCap
    let healed := if canHeal cs reg c subs then maximum - c.maxHp else 0
    { c with maxHp := maximum, currentHp := min maximum (c.currentHp + healed) }

/-- A living pet grows; a dead pet revives in place with the summon amount as its maximum. -/
def growOrRevivePet (cs : CombatState) (reg : BehaviorRegistry) (pet : Creature) (amount : Dec)
    (subs : List (ModId × ModelId) := []) : CombatState :=
  if amount <= Dec.zero then cs
  else if pet.isAlive then gainMaxHp cs reg pet.id amount subs
  else
    let hp := min amount.toNat Creature.statCap
    cs.updateCreature pet.id fun c =>
      if canHeal cs reg c subs then { c with maxHp := hp, currentHp := hp, isHittableFlag := true }
      else { c with maxHp := hp }

/-- Creature.cs:689–691 checks the instance's own veto first. Hook.cs:2626–2639
    consults every combat listener while attached, none after detachment. -/
def shouldRemovePowerOnDeath (reg : BehaviorRegistry) (listeners : List ListenerCtx)
    (p : PowerInstance) : Bool :=
  (reg p.modelId).shouldPowerBeRemovedOnDeath (ListenerCtx.ofPower p.ownerId p) p &&
    listeners.all fun ctx => (reg ctx.ref.modelId).shouldOtherPowerBeRemovedOnDeath ctx p

/-- `CreatureCmd.cs:755–769`: the acting creature and its powers stay visible until
    its outermost action finishes. Removal callbacks still receive the original owner. -/
def finalizeCreatureDeath (cs : CombatState) (reg : BehaviorRegistry) (c : Creature)
    (remove : Bool) (subs : List (ModId × ModelId)) : CombatState :=
  if c.isDead && cs.actingCreatures.contains c.id then cs
  else
    let roster := if remove && c.side == .enemy then cs.detachEnemy c else cs
    let listeners := if c.powers.isEmpty || (remove && c.side == .enemy) then [] else
      (snapshotCombatListeners roster subs).map (resolveListenerCtx roster)
    let cleared := removePowersWithHooks roster reg c (shouldRemovePowerOnDeath reg listeners)
    if c.isPet && c.isDead then
      cleared.updateCreature c.id fun pet => { pet with isHittableFlag := false }
    else cleared

/-- CreatureCmd.cs:780–791 and AttackCommand.cs:551–564. An attacking player
    keeps their listeners through the outermost attack's cleanup. -/
def deactivatePlayerHooks (cs : CombatState) (cid : CreatureId) (pid : PlayerId) : CombatState :=
  if cs.actingCreatures.contains cid then cs
  else cs.updatePlayer pid fun p => { p with isActiveForHooks := false }

/-- `AttackCommand.cs:551–564`, `MonsterModel.cs:459–469`: recheck the removal
    veto after the last nested command, not on every hit or at the end of the turn. -/
def endCreatureAction (cs : CombatState) (reg : BehaviorRegistry)
    (subs : List (ModId × ModelId) := []) : CombatState :=
  match cs.actingCreatures with
  | [] => cs
  | actor :: outer =>
      let next := { cs with actingCreatures := outer }
      if outer.contains actor then next
      else match next.findCreature actor with
        | some c => if c.isDead then
            let cleaned := finalizeCreatureDeath next reg c (shouldCreatureBeRemovedFromCombatAfterDeath next reg c subs) subs
            c.playerId.elim cleaned (deactivatePlayerHooks cleaned actor)
          else next
        | none => next

/-- Core block gain (records `BlockGained` history without dispatching `AfterBlockGained`). -/
def gainBlockNoReactions (cs : CombatState) (reg : BehaviorRegistry)
    (targetId : CreatureId) (amount : Dec) (props : ValueProp)
    (cardSource : Option CardInstance := none)
    (modSubscribers : List (ModId × ModelId) := []) (cardPlay : Option CardPlay := none) :
    CombatState × Dec :=
  if !cs.isInProgress || cs.isEnding || isCombatEnding cs reg modSubscribers then (cs, Dec.zero)
  else
    match cs.findCreature targetId with
    | none => (cs, Dec.zero)
    | some c =>
        if c.isDead then (cs, Dec.zero)
        else
          let (next, modified) := modifyBlockForPlay cs reg c amount props cardSource modSubscribers cardPlay
          let c' := c.gainBlockInternal modified
          let updated := next.updateCreature targetId (fun live => { live with block := c'.block })
          let recorded :=
            if Dec.zero < modified && updated.isInProgress && !updated.isEnding then
              updated.recordHistory (.blockGained updated.turnStamp targetId modified props
                (cardPlay.map (·.playerId)) (cardPlay.bind (·.playId)))
            else updated
          (recorded, modified)

/-- `PlayerCmd.GainEnergy`: unlike turn refill, effect gains go through `ModifyEnergyGain`. -/
def gainPlayerEnergy (cs : CombatState) (reg : BehaviorRegistry) (pid : PlayerId) (amount : Dec)
    (modSubscribers : List (ModId × ModelId) := []) : CombatState :=
  if amount ≤ Dec.zero || cs.isEnding || isCombatEnding cs reg modSubscribers then cs
  else match cs.findPlayer pid with
    | none => cs
    | some player =>
        let finalAmount := (modifyEnergyGain cs reg player amount modSubscribers).toNat
        if finalAmount == 0 then cs
        else cs.updatePlayer pid fun p => { p with combatState := p.combatState.map (·.gainEnergy finalAmount) }

/-- Install the one-shot `STUNNED` move without adding an entry to the normal AI roll log.
    A pending stun cannot be replaced before it performs. -/
def stunMonster (cs : CombatState) (targetId : CreatureId) (followUp : String)
    (stunMoveId : Option String := none) : CombatState :=
  cs.updateCreature targetId fun c =>
    if !c.isAlive || c.isStunned then c
    else { c with monster := c.monster.map fun m =>
      { m with nextMoveId := "STUNNED", stunFollowUp := some followUp, stunMoveId := stunMoveId, intendsToAttack := false } }

/-- `LoseMaxHp` (CreatureCmd.cs:955–971): excess current HP is lost before changing
    the cap. The extra loss has no dealer, no card source and bypasses block. -/
def loseMaxHpAfterHit (cs : CombatState) (reg : BehaviorRegistry) (tid : CreatureId) (amount : Nat)
    (subs : List (ModId × ModelId)) (afterHpLost : CombatState → CreatureId → Nat → CombatState) :
    CombatState :=
  match cs.findCreature tid with
  | none => cs
  | some target =>
      let cap := target.maxHp - amount
      let lost := target.currentHp + amount - target.maxHp
      let next := if lost == 0 then cs else
        let hit := resolveDamageHit cs reg tid (Dec.ofNat lost) DamageProps.nonCardHpLoss
          none none .all subs (fun _ _ _ => none)
        hit.results.foldl (fun s r => afterHpLost s r.receiverId r.unblockedDamage) hit.combat
      next.updateCreature tid (·.setMaxHpInternal (Dec.ofNat (max 1 cap)))

/-- Unlike `AfterDamageReceived`, this hook sees a lethal or fully blocked result. -/
def dispatchDamageGiven (cs : CombatState) (reg : BehaviorRegistry) (result : DamageResult)
    (dealer : Option CreatureId) (source : Option CardInstance)
    (subs : List (ModId × ModelId)) (afterHpLost : CombatState → CreatureId → Nat → CombatState) :
    CombatState :=
  runSnapshotHooks (snapshotCombatListeners cs subs) cs fun s ref =>
    match (reg ref.modelId).afterDamageGiven (resolveListenerCtx s ref) s result dealer source with
    | none => s
    | some (.applyPower target power amount) => (applyPower s reg power target amount none subs).1
    | some (.loseMaxHp amount) =>
        loseMaxHpAfterHit s reg result.receiverId amount subs afterHpLost
    | some (.summonExistingPet pet amount) =>
        (s.findCreature pet).elim s fun creature => growOrRevivePet s reg creature amount subs
    | some (.applyDebuff mid amount applier) =>
        let template : PowerInstance :=
          { instanceId := 0, modelId := mid, ownerId := result.receiverId, powerType := .debuff }
        (applyPower s reg template result.receiverId amount (some applier) subs).1
    | some (.updatePowerData oid instId patches) =>
        s.patchPowerData oid instId patches
    | some (.stunCreature tid followUp) =>
        let fallback := ((s.findCreature tid).bind (·.monster)).elim "" fun m =>
          m.stateLog.getLast?.getD m.currentMoveId
        stunMonster s tid (followUp.getD fallback)

/-- A normal dislodge notifies listeners before returning the slot.
    `applier` is absent for a rejected power application. -/
def releaseArrow (cs : CombatState) (reg : BehaviorRegistry) (shooter : Player)
    (applier : Option CreatureId) (slot : Nat) (source : Option CardInstance)
    (subs : List (ModId × ModelId) := []) : CombatState := Id.run do
  let some arrow := (cs.findPlayer shooter.playerId).bind (·.combatState) |>.bind (fun pcs => pcs.arrows[slot]?)
    | return cs
  if arrow.status != .away then return cs
  let reacted := if !cs.isInProgress || cs.isEnding ||
      isCombatEnding cs reg subs then cs else
    runSnapshotHooks (snapshotCombatListeners cs subs) cs fun s ref =>
      let ctx := resolveListenerCtx s ref
      match (reg ref.modelId).afterArrowDislodged ctx shooter applier source with
      | none => s
      | some (.gainBlock owner amount) => (gainBlockNoReactions s reg owner amount BlockProps.nonCardUnpowered none subs).1
      | some (.gainEnergy player amount) => gainPlayerEnergy s reg player amount subs
  return settleArrowSlot reacted shooter.playerId slot

def dislodgeImpaledArrow (cs : CombatState) (reg : BehaviorRegistry) (target : CreatureId)
    (power : PowerInstance) (source : Option CardInstance := none)
    (subs : List (ModId × ModelId) := []) : CombatState := Id.run do
  let some shooter := power.applierId.bind cs.findCreature |>.bind (·.playerId) |>.bind cs.findPlayer
    | return cs
  let some (slot :: rest) := (ImpaledArrows.fromData power.internalData).map (·.slots) | return cs
  let removed := updateImpaledArrows cs target power.instanceId fun imp => { imp with slots := rest }
  let released := releaseArrow removed reg shooter power.applierId slot source subs
  return removeEmptyImpaled released target power.instanceId

/-- The active dislodge loop: only the chosen target's queue for `applier`
    is consumed. `none` means there was no arrow, so the caller skips the follow-up. -/
def dislodgePlayerArrows (cs : CombatState) (reg : BehaviorRegistry) (target applier : CreatureId)
    (source : Option CardInstance) (subs : List (ModId × ModelId) := []) : Option CombatState :=
  match (impaledBy cs target applier).bind (fun p => ImpaledArrows.fromData p.internalData) with
  | none => none
  | some initial =>
      if initial.slots.isEmpty then none else
        some (initial.slots.foldl (fun state _ =>
          match impaledBy state target applier with
          | none => state
          | some power => dislodgeImpaledArrow state reg target power source subs) cs)

def stepImpaledHit (cs : CombatState) (reg : BehaviorRegistry) (target : CreatureId)
    (id : PowerInstanceId) (source : Option CardInstance) (subs : List (ModId × ModelId)) : CombatState := Id.run do
  let some power := (cs.findCreature target).bind (fun c => c.powers.find? (·.instanceId == id)) | return cs
  let some impaled := ImpaledArrows.fromData power.internalData | return cs
  let hitCounter := impaled.counterAfterHit
  let reset := updateImpaledArrows cs target id fun arrows => { arrows with hitCounter }
  if impaled.hitCounter ≤ 1 then return dislodgeImpaledArrow reset reg target power source subs
  else return reset

/-- `ImpaledPower.DislodgeAllArrows`: pop each arrow before running its callbacks.
    The caller owns removal of the now-empty power. -/
def releaseImpaledArrows (cs : CombatState) (reg : BehaviorRegistry) (target : CreatureId)
    (power : PowerInstance) (source : Option CardInstance) (subs : List (ModId × ModelId)) : CombatState :=
  match power.applierId.bind cs.findCreature |>.bind (·.playerId) |>.bind cs.findPlayer with
  | none => cs
  | some shooter =>
      let slots := (ImpaledArrows.fromData power.internalData).elim [] (·.slots)
      slots.foldl (fun state slot =>
        let popped := updateImpaledArrows state target power.instanceId
          fun imp => { imp with slots := imp.slots.drop 1 }
        releaseArrow popped reg shooter power.applierId slot source subs) cs

def releaseArrowsOnDeath (cs : CombatState) (reg : BehaviorRegistry) (target : CreatureId)
    (source : Option CardInstance) (subs : List (ModId × ModelId)) : CombatState := Id.run do
  let some creature := cs.findCreature target | return cs
  if creature.isAlive then return cs
  return creature.powers.foldl (fun s p =>
    if p.modelId != impaledPowerModelId then s else
    let released := if (p.applierId.bind s.findCreature).any Creature.isAlive then
      releaseImpaledArrows s reg target p source subs
    else s
    removePower released target p.instanceId) cs

def enterMonsterReviveState (cs : CombatState) (oid : CreatureId) (pid : PowerInstanceId)
    (revKey : String) (followUp : Option String) : CombatState :=
  let patched := cs.patchPowerData oid pid [(revKey, some (.bool true))]
  patched.updateCreature oid fun c =>
    { c with monster := c.monster.map fun m =>
        let defaultFollowUp :=
          if !m.nextMoveId.isEmpty && m.nextMoveId != "REVIVE_MOVE" && m.nextMoveId != "STUNNED" then
            m.nextMoveId
          else m.stateLog.getLast?.getD m.currentMoveId
        { m with
          nextMoveId := "REVIVE_MOVE"
          stunFollowUp := some (followUp.getD defaultFollowUp)
          stunMoveId := none
          intendsToAttack := false } }

def setMonsterMoveImmediate (cs : CombatState) (oid : CreatureId) (moveId : String)
    (followUp : Option String := none) : CombatState :=
  cs.updateCreature oid fun c =>
    { c with monster := c.monster.map fun m =>
        { m with
          currentMoveId := moveId
          nextMoveId := moveId
          stunFollowUp := followUp
          stunMoveId := none
          intendsToAttack := false } }

/-- Creature.SetUniqueMonsterHpValue filters against the current side before scaling.
    A singleton pool still consumes a Niche draw. -/
def rollSpawnHp (cs : CombatState) (spec : SpawnMonsterSpec) (r : Rng) :
    Except String (Nat × Rng) := do
  let (lo, hi) := if cs.config.has .toughEnemies then (spec.minHpAsc, spec.maxHpAsc)
    else (spec.minHpBase, spec.maxHpBase)
  let pool := List.range' lo (hi + 1 - lo)
  let unused := pool.filter fun hp => !cs.enemies.any (·.maxHp == hp)
  let (some hp, next) := r.nextItem (if unused.isEmpty then pool else unused)
    | throw "invalid HP range for monster spawn"
  let scaled := if cs.players.length > 1 then
      ((Dec.ofNat hp).mul (CombatState.enemyScale cs.players.length cs.actIndex cs.roomType)).toNat else hp
  return (scaled, next)

/-- `CombatState.CreateCreature` reserves an ID and rolls HP before the monster
    becomes visible. A second creation can therefore precede either addition. -/
def createEnemy (cs : CombatState) (spec : SpawnMonsterSpec) :
    Except String (CombatState × Creature) := do
  let some rng := cs.nicheRng | throw "missing Niche stream for monster spawn"
  let (hp, next) ← rollSpawnHp cs spec rng
  let cid := cs.nextFreeCreatureId
  let enemy : Creature :=
    { id := cid, modelId := spec.modelId, side := .enemy, currentHp := hp, maxHp := hp
      monster := some
        { modelId := spec.modelId, currentMoveId := spec.initialMoveId, slotName := spec.slotName
          spawnedThisTurn := cs.currentSide == .enemy
          shouldDisappearFromDoom := spec.shouldDisappearFromDoom } }
  return ({ cs with nicheRng := some next, nextCreatureId := some (cid + 1) }, enemy)

/-- `CombatManager.AddCreature:1162–1175`: publish in slot order before room
    effects or listeners run. A creature with no assigned slot simply appends. -/
def addEnemy (cs : CombatState) (enemy : Creature) : CombatState :=
  let enemies := cs.enemies ++ [enemy]
  { cs with enemies := if enemy.monster.any (fun m => !m.slotName.isEmpty) then
      CombatState.orderEnemies cs.encounterSlots enemies else enemies }

/-- Dispatch `Hook.AfterCurrentHpChanged` to live run/combat listeners. -/
def dispatchCurrentHpChanged (cs : CombatState) (reg : BehaviorRegistry) (target : CreatureId)
    (delta : Dec) (subs : List (ModId × ModelId) := []) : CombatState :=
  if Dec.eqVal delta Dec.zero then cs
  else match cs.findCreature target with
    | none => cs
    | some creature =>
        let refs := snapshotRunListeners { players := cs.players } (some cs) [] subs
        refs.foldl (fun s ref =>
          if containsRunDeckListener s ref || containsListener s ref then
            let effects := (reg ref.modelId).afterCurrentHpChanged (resolveListenerCtx s ref) s creature delta
            effects.foldl (fun st eff =>
              match eff with
              | .applyPowerById tid pId amt pType allowNeg applier stackType =>
                  let tmpl : PowerInstance :=
                    { instanceId := 0, modelId := pId, ownerId := tid, powerType := pType
                    , stackType, allowNegative := allowNeg }
                  (applyPower st reg tmpl tid (Dec.ofInt amt) applier subs).1
              | .updateRelicData pid mid patches =>
                  st.patchRelicData pid mid patches
              | .setRelicCounter pid mid value =>
                  st.setRelicCounter pid mid value) s
          else s) cs

/-- Positive assignment from CreatureCmd.SetCurrentHp:907–923. This emits an HP
    change, without a hit, damage or block absorption. -/
def setHpToOne (cs : CombatState) (reg : BehaviorRegistry) (target : CreatureId)
    (subs : List (ModId × ModelId) := []) : CombatState :=
  match cs.findCreature target with
  | none => cs
  | some c =>
    let updated := cs.updateCreature target fun old => { old with currentHp := 1 }
    dispatchCurrentHpChanged updated reg target (Dec.ofInt (1 - (c.currentHp : Int))) subs

def dispatchCreatureAddedToCombat (cs : CombatState) (reg : BehaviorRegistry) (creatureId : CreatureId)
    (subs : List (ModId × ModelId) := []) : CombatState :=
  if !cs.isInProgress || cs.isEnding then cs
  else
    runSnapshotHooks (snapshotCombatListeners cs subs) cs fun s ref =>
      match s.findCreature creatureId with
      | none => s
      | some creature =>
          let effects := (reg ref.modelId).afterCreatureAddedToCombat (resolveListenerCtx s ref) s creature
          effects.foldl (fun st eff =>
            match eff with
            | .setHpToOne tid => setHpToOne st reg tid subs
            | .applyPower tid power amount applier =>
                (applyPower st reg power tid amount applier subs).1) s

/-- Death effects carry failures to the enclosing command boundary. -/
def spawnRolled (cs : CombatState) (reg : BehaviorRegistry) (spec : SpawnMonsterSpec)
    (power : Option (PowerInstance × Nat)) (subs : List (ModId × ModelId)) : CombatState :=
  match createEnemy cs spec with
  | .error msg => { cs with deathEffectError := some msg }
  | .ok (reserved, enemy) =>
      let added := dispatchCreatureAddedToCombat (addEnemy reserved enemy) reg enemy.id subs
      match power with
      | none => added
      | some (template, n) =>
          (applyPower added reg template enemy.id (Dec.ofNat n) none subs).1

/-- `SurprisePower.cs:24–35`: reserve both in creation order, add the second
    before the first. No callback for the second can observe the first. -/
def spawnPair (cs : CombatState) (reg : BehaviorRegistry) (first second : SpawnMonsterSpec)
    (powers : List (PowerInstance × Nat)) (applier : CreatureId)
    (subs : List (ModId × ModelId)) : CombatState :=
  match createEnemy cs first with
  | .error msg => { cs with deathEffectError := some msg }
  | .ok (reserved, a) =>
      match createEnemy reserved second with
      | .error msg => { cs with deathEffectError := some msg }
      | .ok (both, b) =>
          let entered := dispatchCreatureAddedToCombat (addEnemy both b) reg b.id subs
          let armed := powers.foldl (fun state (power, amount) =>
            (applyPower state reg power a.id (Dec.ofNat amount) (some applier) subs).1)
            (addEnemy entered a)
          dispatchCreatureAddedToCombat armed reg a.id subs

/-- Native `AfterDeath` for confirmed deaths, before clearing the dead creature's powers.
    Shrink follows the original applier through stacks and is not removed on a player's death. -/
def dispatchConfirmedDeath {m : Type → Type} [Monad m] (cs : CombatState) (reg : BehaviorRegistry) (target : CreatureId)
    (source : Option CardInstance) (subs : List (ModId × ModelId) := [])
    (onDraw : Option (CombatState → PlayerId → Nat → m CombatState) := none)
    (onDamageTargets : Option (CombatState → List CreatureId → Dec → ValueProp → Option CreatureId → m CombatState) := none) : m CombatState :=
  let released := releaseArrowsOnDeath cs reg target source subs
  let afterShrink := if !(released.findCreature target).any (fun dead => dead.isDead && !dead.isPlayer) then released
    else runSnapshotHooks (snapshotCombatListeners released subs) released fun state ref =>
      match ref with
      | .power owner iid mid =>
          if mid == ModelId.mkPower "SHRINK_POWER" &&
              ((state.findCreature owner).bind (fun c => c.powers.find? (·.instanceId == iid))).any
                (·.applierId == some target) then
            removePower state owner iid
          else state
      | _ => state
  match afterShrink.findCreature target with
  | none => pure afterShrink
  | some dead =>
      if !dead.isDead then pure afterShrink
      else
        let fatalEligible := shouldOwnerDeathTriggerFatal afterShrink reg dead
        (snapshotCombatListeners afterShrink subs).foldlM (fun state ref =>
         if containsListener state ref then
          let ctx := resolveListenerCtx state ref
          let beh := reg ref.modelId
          let effects := beh.afterDeath ctx state dead false fatalEligible ++
            beh.afterDeathWithSource ctx state dead source false fatalEligible
          effects.foldlM (fun s eff =>
            match eff with
            | .modifyCardEnergyCost pid cid modifier => pure <|
                s.updatePlayer pid fun p =>
                  { p with combatState := p.combatState.map fun pcs =>
                      { pcs with piles := pcs.piles.mapCards fun c =>
                          if c.instanceId == cid then { c with energyCost := c.energyCost.addModifier modifier } else c } }
            | .increaseCardDataNatAndRemovePower pid cid deckVer key delta powerOwner powerId => pure <|
                let bump (c : CardInstance) : CardInstance :=
                  { c with internalData := c.internalData.set key (.nat (c.internalData.getNatD key 0 + delta)) }
                let updated := s.updatePlayer pid fun p =>
                  { p with
                    combatState := p.combatState.map fun pcs =>
                      { pcs with piles := pcs.piles.mapCards fun c =>
                          if c.instanceId == cid then bump c else c }
                    deck := match deckVer with
                      | none => p.deck
                      | some did => p.deck.map fun c => if c.instanceId == did then bump c else c }
                removePower updated powerOwner powerId
            | .gainEnergy pid amount => pure <|
                gainPlayerEnergy s reg pid (Dec.ofNat amount) subs
            | .drawCards pid count =>
                match onDraw with
                | some f => f s pid count
                | none => pure (drawCardsBasic s reg pid count subs)
            | .enterReviveState oid pid revKey followUp => pure <|
                enterMonsterReviveState s oid pid revKey followUp
            | .setMaxAndCurrentHp tid amount => pure <|
                s.updateCreature tid (·.setMaxAndCurrentHpInternal (Dec.ofNat amount))
            | .spawnRolled spec power => pure <| spawnRolled s reg spec power subs
            | .spawnPair first second powers applier => pure <| spawnPair s reg first second powers applier subs
            | .stunMonster tid followUp => pure <|
                let fallback := ((s.findCreature tid).bind (·.monster)).elim "" fun m =>
                  m.stateLog.getLast?.getD m.currentMoveId
                stunMonster s tid (followUp.getD fallback)
            | .applyPower tid power amount applier => pure <|
                (applyPower s reg power tid amount applier subs).1
            | .gainBlock tid amt props => pure <|
                (gainBlockNoReactions s reg tid amt props none subs).1
            | .removePower oid instId => pure <|
                removePowerWithHooks s reg oid instId
            | .updatePowerData oid instId patches => pure <|
                s.patchPowerData oid instId patches
            | .setMonsterMove oid moveId followUp => pure <|
                setMonsterMoveImmediate s oid moveId followUp
            | .damageLivingPlayers amt props =>
                let targets := (s.allies.filter fun c => c.isAlive && c.isPlayer).map (·.id)
                match onDamageTargets with
                | some f => f s targets amt props none
                | none => pure s) state
         else pure state) afterShrink

/-- `CreatureCmd.Escape`: dislodge before removal, even for a dead applier.
    Escape clears powers without death reactions and detaches the still-living creature. -/
def escapeCreature (cs : CombatState) (reg : BehaviorRegistry) (target : CreatureId)
    (subs : List (ModId × ModelId) := []) : CombatState := Id.run do
  let some creature := cs.findCreature target | return cs
  if creature.isDead then return cs
  let released := creature.powers.foldl (fun s p =>
    if p.modelId == impaledPowerModelId then
      releaseImpaledArrows s reg target p none subs
    else s) cs
  let current := (released.findCreature target).getD creature
  let escaped := { current with
    powers := [], isHittableFlag := false
    monster := current.monster.map fun m =>
      { m with currentMoveId := "", nextMoveId := "", stunFollowUp := none, stunMoveId := none, stateLog := [] } }
  return { released with
    allies := released.allies.filter (·.id != target)
    enemies := released.enemies.filter (·.id != target)
    escapedCreatures := released.escapedCreatures ++ [escaped] }

/-- Creature.cs:494–502: a revived player listens to their own HP change. -/
def activateRevivedPlayer (cs : CombatState) (target : Creature) : CombatState :=
  match target.playerId with
  | some pid =>
      if target.isDead && (cs.findCreature target.id).any Creature.isAlive then
        cs.updatePlayer pid fun p => { p with isActiveForHooks := true }
      else cs
  | none => cs

/-- Heal `targetId` and emit `Hook.AfterCurrentHpChanged` when `amount > 0`. -/
def healWithHooks (cs : CombatState) (reg : BehaviorRegistry) (targetId : CreatureId)
    (amount : Dec) (subs : List (ModId × ModelId) := []) : CombatState :=
  match cs.findCreature targetId with
  | none => cs
  | some target =>
      if !canHeal cs reg target subs then cs
      else
        let healed := activateRevivedPlayer (cs.updateCreature targetId (·.healInternal amount)) target
        if Dec.zero < amount then dispatchCurrentHpChanged healed reg targetId amount subs else healed

def shouldStripPowerForPlow (powerId : PowerInstanceId) (p : PowerInstance) : Bool :=
  p.instanceId == powerId || p.modelId == ModelId.mkPower "STRENGTH_POWER" ||
    (Sts2Model.Catalog.temporaryPowerLink p.modelId.entry).any (·.1 == "STRENGTH_POWER")

def stunAndStripStrength (cs : CombatState) (targetId : CreatureId) (powerId : PowerInstanceId)
    (followUp : Option String) : CombatState :=
  let stripped := match cs.findCreature targetId with
    | none => cs
    | some live => removePowers cs live (shouldStripPowerForPlow powerId)
  let fallback := ((stripped.findCreature targetId).bind (·.monster)).elim "" (·.currentMoveId)
  stunMonster stripped targetId (followUp.getD fallback)

/-- Dispatch `AfterDamageReceived` to the actual receiver, after all results of this
    damage command have been computed. A lethal result only dispatches if the
    receiver is no longer dead. -/
def dispatchDamageReceivedM {m : Type → Type} [Monad m] (cs : CombatState) (reg : BehaviorRegistry)
    (result : DamageResult) (dealerId : Option CreatureId) (source : Option CardInstance)
    (modSubscribers : List (ModId × ModelId))
    (onDraw : CombatState → PlayerId → Nat → m CombatState)
    (onHit : CombatState → Option CreatureId → CreatureId → Dec → ValueProp → m CombatState)
    (onDamageEnemies : CombatState → CreatureId → Dec → ValueProp → m CombatState := fun s _ _ _ => pure s)
    (onGenerate : Option (CombatState → PlayerId → String → PileType → CardPilePosition → Nat → CombatState) := none)
    (onKill : Option (CombatState → CreatureId → m CombatState) := none) :
    m CombatState :=
  if result.wasTargetKilled && (cs.findCreature result.receiverId).any Creature.isDead then pure cs
  else
    (snapshotCombatListeners cs modSubscribers).foldlM (fun acc ref =>
      if containsListener acc ref then
        let ctx := resolveListenerCtx acc ref
        let target := result.receiverId
        let effects := (reg ref.modelId).afterDamageReceived ctx acc result dealerId source
        effects.foldlM (fun s effect =>
          match effect with
          | .drawCards pid count => onDraw s pid count
          | .dealDamage dealer tid amount props => onHit s dealer tid amount props
          | .applyBuff power amount => pure <|
              let template : PowerInstance :=
                { instanceId := 0, ownerId := target, modelId := power, powerType := .buff, stackType := .counter }
              (applyPower s reg template target amount (some target) modSubscribers).1
          | .removePower instId => pure <| removePower s target instId
          | .decrementPower instId => pure <|
              (modifyPowerAmount s reg target instId (Dec.ofInt (-1)) none modSubscribers).1
          | .impaledHit id => pure <| stepImpaledHit s reg target id source modSubscribers
          | .setRelicCounter owner relic value => pure <| s.setRelicCounter owner relic value
          | .healReceiver amount => pure <| healWithHooks s reg target (Dec.ofNat amount) modSubscribers
          | .damageEnemies dealer amount props => onDamageEnemies s dealer amount props
          | .updateRelicData owner relic patches => pure <| s.patchRelicData owner relic patches
          | .stunAndStripStrength powerId followUp => pure <| stunAndStripStrength s target powerId followUp
          | .updatePowerData oid instId patches => pure <| s.patchPowerData oid instId patches
          | .stunWithMove stunMoveId followUp => pure <|
              let fallback := ((s.findCreature target).bind (·.monster)).elim "" fun m =>
                m.stateLog.getLast?.getD m.currentMoveId
              stunMonster s target (followUp.getD fallback) stunMoveId
          | .addGeneratedCards pid entry pile pos count => pure <|
              resolveGenerate onGenerate s reg pid entry pile pos count modSubscribers
          | .removeAndKill oid pid =>
              let s1 := removePowerWithHooks s reg oid pid
              match onKill with
              | some f => f s1 oid
              | none => pure s1
          | .applyPowerById tid pid amt pType allowNeg applier => pure <|
              let tmpl : PowerInstance :=
                { instanceId := 0, modelId := pid, ownerId := tid, powerType := pType
                , stackType := .counter, allowNegative := allowNeg }
              (applyPower s reg tmpl tid (Dec.ofInt amt) applier modSubscribers).1) acc
      else pure acc) cs

def dispatchDamageReceived (cs : CombatState) (reg : BehaviorRegistry)
    (result : DamageResult) (dealerId : Option CreatureId) (source : Option CardInstance)
    (modSubscribers : List (ModId × ModelId))
    (onDamageEnemies : CombatState → CreatureId → Dec → ValueProp → CombatState := fun s _ _ _ => s)
    (onDraw : Option (CombatState → PlayerId → Nat → CombatState) := none)
    (onGenerate : Option (CombatState → PlayerId → String → PileType → CardPilePosition → Nat → CombatState) := none)
    (onDamageTargets : Option (CombatState → List CreatureId → Dec → ValueProp → Option CreatureId → CombatState) := none)
    (onKill : Option (CombatState → CreatureId → CombatState) := none) :
    CombatState :=
  Id.run (dispatchDamageReceivedM (m := Id) cs reg result dealerId source modSubscribers
    (fun s pid count => resolveDraw onDraw s reg pid count modSubscribers)
    (fun s dealer tid amount props => match onDamageTargets with
      | some f => f s [tid] amount props dealer
      | none => s) onDamageEnemies onGenerate onKill)

/-- This native hook is still dispatched for the hit that ends combat. -/
def dispatchBlockBroken (cs : CombatState) (reg : BehaviorRegistry) (targetId : CreatureId)
    (breaker : Option CreatureId) (subs : List (ModId × ModelId)) : CombatState :=
  match cs.findCreature targetId with
  | none => cs
  | some target =>
      let dealer := breaker.bind cs.findCreature
      runSnapshotHooks (snapshotCombatListeners cs subs) cs fun s ref =>
        match (reg ref.modelId).afterBlockBroken (resolveListenerCtx s ref)
            ((s.findCreature targetId).getD target) dealer with
        | none => s
        | some (.applyDebuff model amount applier) =>
            let template : PowerInstance :=
              { instanceId := 0, modelId := model, ownerId := targetId, powerType := .debuff }
            (applyPower s reg template targetId amount (some applier) subs).1
        | some (.stunAndRemovePower followUp power) =>
            removePower (stunMonster s targetId followUp) targetId power

/-- `CreatureCmd.cs:737–771`. Snapshot the removal decision before AfterDeath,
    but read the primary/secondary role afterwards, before stripping powers. -/
def resolveConfirmedDeath {m : Type → Type} [Monad m] (cs : CombatState) (reg : BehaviorRegistry) (target : CreatureId)
    (source : Option CardInstance) (subs : List (ModId × ModelId))
    (onDraw : Option (CombatState → PlayerId → Nat → m CombatState) := none)
    (onDamageTargets : Option (CombatState → List CreatureId → Dec → ValueProp → Option CreatureId → m CombatState) := none) : m (CombatState × Bool) :=
  match cs.findCreature target with
  | none => pure (cs, false)
  | some dead =>
      if dead.isAlive then pure (cs, false) else do
      let remove := dead.side == .enemy && shouldCreatureBeRemovedFromCombatAfterDeath cs reg dead subs
      let reacted ← dispatchConfirmedDeath cs reg target source subs onDraw onDamageTargets
      return match reacted.findCreature target with
      | none => (reacted, false)
      | some current => (finalizeCreatureDeath reacted reg current remove subs, current.isPrimaryEnemy)

def applyPreventDeathEffect (cs : CombatState) (reg : BehaviorRegistry) (targetId : CreatureId)
    (eff : PreventDeathEffect) (subs : List (ModId × ModelId) := []) : CombatState :=
  match eff with
  | .consumePotionAndHealMaxHpPercent pid slotIdx potionId percent minHeal =>
      let consumed := cs.updatePlayer pid fun p =>
        { p with potions := p.potions.zipIdx.map fun (opt, idx) => if idx == slotIdx then none else opt }
      let scale := Dec.ofScaled percent.mantissa (percent.scale + 2)
      let healAmt := Dec.max minHeal (Dec.mul (Dec.ofNat ((consumed.findCreature targetId).elim 0 (·.maxHp))) scale)
      let healed := healWithHooks consumed reg targetId healAmt subs
      if !(healed.findCreature targetId).any Creature.isAlive then healed
      else
        let potion : PotionInstance := { modelId := potionId }
        let refs := snapshotRunListeners { players := healed.players } (some healed) [] subs
        refs.foldl (fun state ref =>
          if containsRunDeckListener state ref || containsListener state ref then
            let effects := (reg ref.modelId).afterPotionUsed (resolveListenerCtx state ref)
              state pid potion (some targetId)
            effects.foldl (fun s subEff =>
              match subEff with
              | .applyPowerById tid pId amt pType allowNeg applier skipNew stackType =>
                  let tmpl : PowerInstance :=
                    { instanceId := 0, modelId := pId, ownerId := tid, powerType := pType, stackType, allowNegative := allowNeg }
                  let (next, applied) := applyPower s reg tmpl tid (Dec.ofInt amt) applier subs
                  if skipNew && !(s.findCreature tid).any (·.hasPower pId) then
                    applied.elim next fun power =>
                      next.updateCreature tid fun c =>
                        { c with powers := c.powers.map fun p =>
                            if p.instanceId == power.instanceId then { p with skipNextDurationTick := true } else p }
                  else next
              | .heal cid amount => healWithHooks s reg cid amount subs
              | _ => s) state
          else state) healed
  | .markRelicUsedAndHealMaxHpPercent pid relic usedKey percent minHeal =>
      let marked := cs.patchRelicData pid relic [(usedKey, some (.bool true))]
      let scale := Dec.ofScaled percent.mantissa (percent.scale + 2)
      let healAmt := Dec.max minHeal (Dec.mul (Dec.ofNat ((marked.findCreature targetId).elim 0 (·.maxHp))) scale)
      healWithHooks marked reg targetId healAmt subs

/-- CreatureCmd.cs:735–737, Hook.cs:501–507: loot is registered before ShouldDie,
    including when a preventer subsequently saves the target. Escape bypasses this. -/
def dispatchBeforeDeath (cs : CombatState) (reg : BehaviorRegistry) (target : Creature)
    (subs : List (ModId × ModelId)) : CombatState :=
  let refs := snapshotRunListeners { players := cs.players } (some cs) [] subs
  refs.foldl (fun s ref =>
    match (reg ref.modelId).beforeDeath (resolveListenerCtx s ref) s target with
    | none => s
    | some (.returnGold pid n) => s.recordRoomDrop pid (.gold n true)
    | some (.returnCard card) => s.recordRoomDrop card.ownerId (.returnedCard card)) cs

def tryPreventDeath (fuel : Nat) (cs : CombatState) (reg : BehaviorRegistry) (targetId : CreatureId)
    (force : Bool) (subs : List (ModId × ModelId) := []) : CombatState × Bool :=
  match fuel with
  | 0 => (cs, true)
  | k + 1 =>
      match cs.findCreature targetId with
      | none => (cs, false)
      | some c =>
          let cs := dispatchBeforeDeath cs reg c subs
          if force || c.maxHp == 0 then (cs, true)
          else
            let (allowDie, preventer?) := shouldDie cs reg c subs
            if allowDie then (cs, true)
            else match preventer? with
              | none => (cs, false)
              | some ref =>
                  if !containsListener cs ref then (cs, false)
                  else match (reg ref.modelId).afterPreventingDeath (resolveListenerCtx cs ref) cs c with
                    | none => (cs, false)
                    | some eff =>
                        let cs' := applyPreventDeathEffect cs reg targetId eff subs
                        if (cs'.findCreature targetId).any Creature.isAlive then (cs', false)
                        else tryPreventDeath k cs' reg targetId force subs

/-- `KillWithoutCheckingWinCondition` kills surviving secondary enemies when
    their last primary dies. This is a death, not another damage receipt. -/
def killRemainingSecondaries {m : Type → Type} [Monad m] (cs : CombatState) (reg : BehaviorRegistry)
    (source : Option CardInstance) (subs : List (ModId × ModelId))
    (afterHpLost : CombatState → CreatureId → Nat → CombatState)
    (onDraw : Option (CombatState → PlayerId → Nat → m CombatState) := none)
    (onDamageTargets : Option (CombatState → List CreatureId → Dec → ValueProp → Option CreatureId → m CombatState) := none) : m CombatState :=
  if cs.enemies.any (fun c => c.isAlive && c.isPrimaryEnemy) then pure cs
  else
    let survivors := cs.enemies.filter (·.isAlive)
    survivors.foldlM (fun s candidate =>
      match s.findCreature candidate.id with
      | some live =>
          if !live.isAlive then pure s
          else
            let noHp := s.updateCreature live.id fun c => { c with currentHp := 0 }
            let (checked, allow) := tryPreventDeath 10 (afterHpLost noHp live.id live.currentHp) reg live.id false subs
            if !allow then pure checked else
              Prod.fst <$> resolveConfirmedDeath checked reg live.id source subs onDraw onDamageTargets
      | none => pure s) cs

/-- CombatManager.cs:1307–1344. The last death takes the loss path instead. -/
def continuesAfterPlayerDeath (cs : CombatState) : Bool :=
  cs.isInProgress && cs.players.any fun p => (cs.findCreature p.creatureId).any Creature.isAlive

/-- Remove all five combat piles, not the deck or the network card assignments.
    Never discard or exhaust the removed cards. -/
def removeDeadPlayerCards (cs : CombatState) (pid : PlayerId) : CombatState :=
  if cs.cardOrPotionOwners.contains pid then cs
  else cs.updatePlayer pid fun p =>
    { p with combatState := p.combatState.map fun pcs => { pcs with piles := {} } }

/-- Only card removal waits for the outermost effect. Resource loss happens
    now, so the rest of OnPlay can still gain energy (e.g. Bloodletting). -/
def handlePlayerDeath (cs : CombatState) (reg : BehaviorRegistry) (pid : PlayerId)
    (subs : List (ModId × ModelId)) : CombatState :=
  if !continuesAfterPlayerDeath cs then cs
  else
    let cleared := removeDeadPlayerCards cs pid
    -- PlayerCmd.cs:69–83,119–133 and PlayerCombatState.cs:106–120.
    if cleared.isEnding || isCombatEnding cleared reg subs then cleared
    else
      let reset := cleared.updatePlayer pid fun p =>
        { p with combatState := p.combatState.map fun pcs => { pcs with energy := 0, stars := 0 } }
      match (cleared.findPlayer pid).bind (·.combatState) with
      | some pcs => if pcs.stars == 0 then reset
        else reset.recordHistory (.starsModified cleared.turnStamp pid (-(pcs.stars : Int)))
      | none => reset

/-- CombatManager.cs:429–442: close just this owner's frame. Cleanup rechecks
    life and combat status, not whether this was the last task on the queue. -/
def endCardOrPotionEffect (cs : CombatState) (pid : PlayerId) : CombatState :=
  let next := { cs with cardOrPotionOwners := cs.cardOrPotionOwners.erase pid }
  if cs.playerIsDead pid && continuesAfterPlayerDeath cs then removeDeadPlayerCards next pid
  else next

/-- `CreatureCmd.KillWithoutCheckingWinCondition` (`CreatureCmd.cs:780-787`):
    when a player dies, clear their orb queue (including capacity; OrbQueue.Clear) and kill their living Osty. -/
def cleanupDeadPlayer {m : Type → Type} [Monad m] (cs : CombatState) (reg : BehaviorRegistry) (deadId : CreatureId)
    (force : Bool) (source : Option CardInstance) (subs : List (ModId × ModelId))
    (afterHpLost : CombatState → CreatureId → Nat → CombatState)
    (onDraw : Option (CombatState → PlayerId → Nat → m CombatState) := none)
    (onDamageTargets : Option (CombatState → List CreatureId → Dec → ValueProp → Option CreatureId → m CombatState) := none) : m CombatState :=
  match cs.findCreature deadId with
  | none => pure cs
  | some dead =>
      if !dead.isDead || !dead.isPlayer then pure cs
      else match dead.playerId with
        | none => pure cs
        | some pid =>
            let clearedOrbs := cs.updatePlayer pid fun p =>
              { p with combatState := p.combatState.map fun pcs =>
                  { pcs with orbQueue := pcs.orbQueue.clear } }
            -- A living Osty is killed recursively *before* deactivation. An Osty
            -- already killed by this hit has a later entry in the death batch.
            let finish := fun s => handlePlayerDeath (deactivatePlayerHooks s deadId pid) reg pid subs
            match clearedOrbs.allies.find? fun c =>
                c.modelId == ModelId.mkMonster "OSTY" && c.petOwnerId == some pid && c.isAlive with
            | none => pure (finish clearedOrbs)
            | some osty =>
                let noHp := clearedOrbs.updateCreature osty.id fun c => { c with currentHp := 0 }
                let (checked, allow) := tryPreventDeath 10 (afterHpLost noHp osty.id osty.currentHp) reg osty.id force subs
                if !allow then pure (finish checked) else
                  (fun result => finish result.1) <$> resolveConfirmedDeath checked reg osty.id source subs onDraw onDamageTargets

/-- CreatureCmd.cs:657–677. Publish the loss after the death batch, including
    prevention and cleanup. Only CheckWinCondition consumes it and closes combat. -/
def checkAllPlayersDead (cs : CombatState) : CombatState :=
  if cs.isInProgress && cs.pendingLoss.isNone && cs.players.all (fun p =>
      !(cs.findCreature p.creatureId).any Creature.isAlive) then
    { cs with pendingLoss := some ⟨0⟩ }
  else cs

/-- CreatureCmd.cs:672–706. End turns only after the whole batch, including
    any death prevention for teammates that were also reduced to zero. -/
def finishPlayerDeathBatch (cs : CombatState) (killed : CreatureId → Bool) : CombatState :=
  let checked := checkAllPlayersDead cs
  if !checked.isInProgress || checked.pendingLoss.isSome || checked.currentSide != .player then checked
  else
    { checked with turnReady := checked.players.foldl (fun votes p =>
        if killed p.creatureId && (checked.findCreature p.creatureId).any Creature.isDead then
          PlayerTurnReadyState.markReady votes p.playerId false
        else votes) checked.turnReady }

/-- Resolve post-hit hooks in source order before cleaning up dead pets. -/
def settleDamageResultsM {m : Type → Type} [Monad m] (hit : CombatState × List DamageResult) (reg : BehaviorRegistry)
    (dealerId : Option CreatureId) (source : Option CardInstance)
    (modSubscribers : List (ModId × ModelId))
    (afterHpLost : CombatState → CreatureId → Nat → CombatState)
    (receive : CombatState → DamageResult → m CombatState)
    (onDraw : Option (CombatState → PlayerId → Nat → m CombatState) := none)
    (onDamageTargets : Option (CombatState → List CreatureId → Dec → ValueProp → Option CreatureId → m CombatState) := none)
    : m (CombatState × List DamageResult) := do
  let givenAndReceived ← hit.2.foldlM (fun s r =>
    let s := if r.wasBlockBroken then dispatchBlockBroken s reg r.receiverId dealerId modSubscribers else s
    let reacted := afterHpLost s r.receiverId r.unblockedDamage
    let next := dispatchDamageGiven reacted reg r dealerId source modSubscribers afterHpLost
    receive next r) hit.1
  let afterDeath ← hit.2.foldlM (fun state result =>
    if result.wasTargetKilled then
      let (checked, allowDie) := tryPreventDeath 10 state reg result.receiverId false modSubscribers
      if !allowDie then pure checked
      else do
        let (finalized, primaryDied) ←
          resolveConfirmedDeath checked reg result.receiverId source modSubscribers onDraw onDamageTargets
        if primaryDied then
          killRemainingSecondaries finalized reg source modSubscribers afterHpLost onDraw onDamageTargets
        else
          cleanupDeadPlayer finalized reg result.receiverId false source modSubscribers afterHpLost onDraw onDamageTargets
    else pure state) givenAndReceived
  let killedPlayer := hit.2.any fun r =>
    r.wasTargetKilled && (hit.1.findCreature r.receiverId).any Creature.isPlayer
  return (if killedPlayer then finishPlayerDeathBatch afterDeath (fun cid =>
    hit.2.any fun r => r.wasTargetKilled && r.receiverId == cid) else afterDeath, hit.2)

def settleDamageResults (hit : CombatState × List DamageResult) (reg : BehaviorRegistry)
    (dealerId : Option CreatureId) (source : Option CardInstance)
    (modSubscribers : List (ModId × ModelId))
    (afterHpLost : CombatState → CreatureId → Nat → CombatState)
    (onDamageEnemies : CombatState → CreatureId → Dec → ValueProp → CombatState := fun s _ _ _ => s)
    (onDraw : Option (CombatState → PlayerId → Nat → CombatState) := none)
    (onGenerate : Option (CombatState → PlayerId → String → PileType → CardPilePosition → Nat → CombatState) := none)
    (onDamageTargets : Option (CombatState → List CreatureId → Dec → ValueProp → Option CreatureId → CombatState) := none)
    (onKill : Option (CombatState → CreatureId → CombatState) := none) :
    CombatState × List DamageResult :=
  Id.run (settleDamageResultsM (m := Id) hit reg dealerId source modSubscribers afterHpLost
    (fun s r => dispatchDamageReceived s reg r dealerId source modSubscribers onDamageEnemies
      onDraw onGenerate onDamageTargets onKill) onDraw onDamageTargets)

/-- Unpowered reaction damage to a list of targets (respecting `props` for block/unblockable). -/
def resolveReactionHits (cs : CombatState) (reg : BehaviorRegistry) (targets : List CreatureId)
    (amount : Dec) (props : ValueProp) (dealer : Option CreatureId)
    (subs : List (ModId × ModelId)) : CombatState × List DamageResult :=
  let batch := targets.foldl (fun (s, rs) tid =>
    let hit := resolveDamageHit s reg tid amount props dealer none .all subs (fun _ _ _ => none) true
    (hit.combat, hit.results.reverseAux rs)) (cs, [])
  (batch.1, batch.2.reverse)

def dealReactionDamageToTargets (cs : CombatState) (reg : BehaviorRegistry) (targets : List CreatureId)
    (amount : Dec) (props : ValueProp) (dealer : Option CreatureId)
    (subs : List (ModId × ModelId)) : CombatState :=
  if dealer.any (fun d => (cs.findCreature d).any Creature.isDead) then cs
  else
    (settleDamageResults (resolveReactionHits cs reg targets amount props dealer subs)
      reg dealer none subs (fun s _ _ => s)).1

/-- Unpowered AoE reaction damage to enemies (respecting `props` for block/unblockable). -/
def dealReactionDamageToEnemies (cs : CombatState) (reg : BehaviorRegistry) (dealer : CreatureId)
    (amount : Dec) (props : ValueProp) (subs : List (ModId × ModelId)) : CombatState :=
  dealReactionDamageToTargets cs reg (cs.hittableEnemies.map (·.id)) amount props (some dealer) subs

/-- The modeled HP-loss reaction damages enemies without power or block. It cannot trigger
    Thorns or redirect damage to Osty, so it needs no nested HP-loss damage dispatch. -/
def dealHpLossReactionDamage (cs : CombatState) (reg : BehaviorRegistry) (dealer : CreatureId)
    (amount : Dec) (subs : List (ModId × ModelId)) : CombatState :=
  dealReactionDamageToEnemies cs reg dealer amount DamageProps.nonCardHpLoss subs

def dispatchHpLost (cs : CombatState) (reg : BehaviorRegistry) (target : CreatureId) (lost : Nat)
    (subs : List (ModId × ModelId)) : CombatState :=
  if lost == 0 then cs else
    let afterDmg := match cs.findCreature target with
      | none => cs
      | some creature =>
          let refs := snapshotRunListeners { players := cs.players } (some cs) [] subs
          refs.foldl (fun s ref =>
            if containsRunDeckListener s ref || containsListener s ref then
              match (reg ref.modelId).afterHpLostDamageEnemies (resolveListenerCtx s ref) s creature lost with
              | none => s
              | some (dealer, amount) => dealHpLossReactionDamage s reg dealer amount subs
            else s) cs
    dispatchCurrentHpChanged afterDmg reg target (Dec.ofInt (-(lost : Int))) subs

def confirmDeathCleanup {m : Type → Type} [Monad m] (cs : CombatState) (reg : BehaviorRegistry) (targetId : CreatureId)
    (force : Bool) (modSubscribers : List (ModId × ModelId))
    (onDraw : Option (CombatState → PlayerId → Nat → m CombatState) := none)
    (onDamageTargets : Option (CombatState → List CreatureId → Dec → ValueProp → Option CreatureId → m CombatState) := none) : m (CombatState × Bool) := do
  let (finalized, wasPrimary) ← resolveConfirmedDeath cs reg targetId none modSubscribers onDraw onDamageTargets
  let closed ← if wasPrimary then
      killRemainingSecondaries finalized reg none modSubscribers
        (fun s receiver lost => dispatchHpLost s reg receiver lost modSubscribers) onDraw onDamageTargets
    else
      cleanupDeadPlayer finalized reg targetId force none modSubscribers
        (fun s receiver lost => dispatchHpLost s reg receiver lost modSubscribers) onDraw onDamageTargets
  return (if (cs.findCreature targetId).any Creature.isPlayer then
    finishPlayerDeathBatch closed (· == targetId) else closed, true)

/-- Ref: `CreatureCmd.Kill`. Respects `Hook.ShouldDie` unless `force = true`. -/
def killM {m : Type → Type} [Monad m] (cs : CombatState) (reg : BehaviorRegistry) (targetId : CreatureId)
    (force : Bool := false) (modSubscribers : List (ModId × ModelId) := [])
    (onDraw : Option (CombatState → PlayerId → Nat → m CombatState) := none)
    (onDamageTargets : Option (CombatState → List CreatureId → Dec → ValueProp → Option CreatureId → m CombatState) := none) : m (CombatState × Bool) :=
  match cs.findCreature targetId with
  | none => pure (cs, false)
  | some c =>
      let noHp := cs.updateCreature targetId fun cr => { cr with currentHp := 0 }
      let lost := dispatchHpLost noHp reg targetId c.currentHp modSubscribers
      let (checked, allow) := tryPreventDeath 10 lost reg targetId force modSubscribers
      if !allow then pure (checked, false)
      else confirmDeathCleanup checked reg targetId force modSubscribers onDraw onDamageTargets

def kill (cs : CombatState) (reg : BehaviorRegistry) (targetId : CreatureId)
    (force : Bool := false) (modSubscribers : List (ModId × ModelId) := [])
    (onDraw : Option (CombatState → PlayerId → Nat → CombatState) := none) :
    CombatState × Bool :=
  Id.run (killM (m := Id) cs reg targetId force modSubscribers onDraw
    (some fun s tids amt props dealer => dealReactionDamageToTargets s reg tids amt props dealer modSubscribers))

def finishDamage (hit : CombatState × List DamageResult) (reg : BehaviorRegistry)
    (dealerId : Option CreatureId) (source : Option CardInstance)
    (modSubscribers : List (ModId × ModelId))
    (onDraw : Option (CombatState → PlayerId → Nat → CombatState) := none)
    (onGenerate : Option (CombatState → PlayerId → String → PileType → CardPilePosition → Nat → CombatState) := none) :
    CombatState × List DamageResult :=
  settleDamageResults hit reg dealerId source modSubscribers
    (fun s receiver lost => dispatchHpLost s reg receiver lost modSubscribers)
    (fun s dealer amt props => dealReactionDamageToEnemies s reg dealer amt props modSubscribers)
    onDraw onGenerate
    (some fun s tids amt props dealer => dealReactionDamageToTargets s reg tids amt props dealer modSubscribers)
    (some fun s tid => (kill s reg tid false modSubscribers onDraw).1)

/-- A skipped hit must not dispatch `AfterDamageGiven` or `AfterDamageReceived`. -/
@[inline] def DamageHit.finish (hit : DamageHit) (reg : BehaviorRegistry)
    (subs : List (ModId × ModelId))
    (onDraw : Option (CombatState → PlayerId → Nat → CombatState) := none)
    (onGenerate : Option (CombatState → PlayerId → String → PileType → CardPilePosition → Nat → CombatState) := none) :
    CombatState × List DamageResult :=
  match hit.basis with
  | none => (hit.combat, hit.results)
  | some b => finishDamage (hit.combat, hit.results) reg b.dealerId b.source subs onDraw onGenerate

/-- Resolve single-target damage without re-dispatching `BeforeDamageReceived`. -/
def damageSingleTargetCore (cs : CombatState) (reg : BehaviorRegistry)
    (originalTargetId : CreatureId) (amount : Dec) (props : ValueProp)
    (dealerId : Option CreatureId) (cardSource : Option CardInstance)
    (hookType : ModifyDamageHookType := ModifyDamageHookType.all)
    (modSubscribers : List (ModId × ModelId) := []) (cardPlay : Option CardPlay := none)
    (onDraw : Option (CombatState → PlayerId → Nat → CombatState) := none)
    (onGenerate : Option (CombatState → PlayerId → String → PileType → CardPilePosition → Nat → CombatState) := none) :
    CombatState × List DamageResult :=
  let hit := resolveDamageHit cs reg originalTargetId amount props dealerId cardSource hookType modSubscribers
    (fun _ _ _ => none) false cardPlay
  hit.finish reg modSubscribers onDraw onGenerate

/-- Resolve one hit up through recording results, without the batch's after callbacks. -/
def damageHitWithBeforeReceived (cs : CombatState) (reg : BehaviorRegistry)
    (originalTargetId : CreatureId) (amount : Dec) (props : ValueProp)
    (dealerId : Option CreatureId) (cardSource : Option CardInstance)
    (hookType : ModifyDamageHookType := ModifyDamageHookType.all)
    (modSubscribers : List (ModId × ModelId) := []) (dealerAlreadyChecked : Bool := false)
    (cardPlay : Option CardPlay := none)
    (onDraw : Option (CombatState → PlayerId → Nat → CombatState) := none)
    (onGenerate : Option (CombatState → PlayerId → String → PileType → CardPilePosition → Nat → CombatState) := none) :
    DamageHit :=
  resolveDamageHit cs reg originalTargetId amount props dealerId cardSource hookType modSubscribers
    (dealerAlreadyChecked := dealerAlreadyChecked) (cardPlay := cardPlay) fun target modifiedAmt dealer =>
    let effects := collectBeforeDamageReceivedEffects cs reg target modifiedAmt props dealer modSubscribers
    if effects.isEmpty then none
    else some (effects.foldl (fun acc eff =>
      match eff with
      | .dealDamage rDealer rTarget rAmt rProps =>
          (damageSingleTargetCore acc reg rTarget rAmt rProps rDealer none .all modSubscribers none onDraw onGenerate).1
      | _ => acc) cs)

/-- Single-target damage with before and after callbacks. -/
def damageSingleTarget (cs : CombatState) (reg : BehaviorRegistry)
    (originalTargetId : CreatureId) (amount : Dec) (props : ValueProp)
    (dealerId : Option CreatureId) (cardSource : Option CardInstance)
    (hookType : ModifyDamageHookType := ModifyDamageHookType.all)
    (modSubscribers : List (ModId × ModelId) := []) (cardPlay : Option CardPlay := none)
    (onDraw : Option (CombatState → PlayerId → Nat → CombatState) := none)
    (onGenerate : Option (CombatState → PlayerId → String → PileType → CardPilePosition → Nat → CombatState) := none) :
    CombatState × List DamageResult :=
  let hit := damageHitWithBeforeReceived cs reg originalTargetId amount props
    dealerId cardSource hookType modSubscribers false cardPlay onDraw onGenerate
  hit.finish reg modSubscribers onDraw onGenerate

/-- Damage multiple targets sequentially. Ref: `CreatureCmd.Damage`. -/
def damage (cs : CombatState) (reg : BehaviorRegistry)
    (targetIds : List CreatureId) (amount : Dec) (props : ValueProp)
    (dealerId : Option CreatureId := none) (cardSource : Option CardInstance := none)
    (hookType : ModifyDamageHookType := ModifyDamageHookType.all)
    (modSubscribers : List (ModId × ModelId) := []) (cardPlay : Option CardPlay := none)
    (onDraw : Option (CombatState → PlayerId → Nat → CombatState) := none)
    (onGenerate : Option (CombatState → PlayerId → String → PileType → CardPilePosition → Nat → CombatState) := none) :
    CombatState × List DamageResult :=
  if (dealerId.bind cs.findCreature).any Creature.isDead then
    (cs, targetIds.map (emptyDamageResult · props))
  else
    let (state, revResults) := targetIds.foldl (fun (accState, accRes) tid =>
      let hit := damageHitWithBeforeReceived accState reg tid amount props dealerId cardSource hookType modSubscribers true cardPlay onDraw onGenerate
      (hit.combat, hit.results.reverseAux accRes)) (cs, [])
    finishDamage (state, revResults.reverse) reg dealerId cardSource modSubscribers onDraw onGenerate

/-- Ref: `CreatureCmd.LoseBlock`. -/
def loseBlock (cs : CombatState) (reg : BehaviorRegistry) (targetId : CreatureId) (amount : Dec)
    (remover : Option CreatureId := none) (subs : List (ModId × ModelId) := []) : CombatState :=
  if !cs.isInProgress || cs.isEnding || amount ≤ Dec.zero || isCombatEnding cs reg subs then cs
  else match cs.findCreature targetId with
    | none => cs
    | some target =>
        if target.isDead || target.block == 0 then cs
        else
          let next := target.loseBlockInternal amount
          let s := cs.updateCreature targetId (fun _ => next)
          if next.block == 0 then dispatchBlockBroken s reg targetId remover subs else s

/-- Ref: `CreatureCmd.SetMaxHp`. -/
def setMaxHp (cs : CombatState) (targetId : CreatureId) (amount : Dec) : CombatState :=
  cs.updateCreature targetId (fun c => c.setMaxHpInternal amount)

/-- Ref: `CreatureCmd.SetMaxAndCurrentHp` (`CreatureCmd.cs:1000-1004`). -/
def setMaxAndCurrentHp (cs : CombatState) (targetId : CreatureId) (amount : Dec) : CombatState :=
  cs.updateCreature targetId (fun c => c.setMaxAndCurrentHpInternal amount)

/-- Bounded recursive block gain dispatching `Hook.AfterBlockGained` (`BeaconOfHopePower`, `JuggernautPower`). -/
def gainBlockFuel : Nat → CombatState → BehaviorRegistry → CreatureId → Dec → ValueProp →
    Option CardInstance → List (ModId × ModelId) → Option CardPlay → CombatState × Dec
  | 0, cs, reg, tid, amt, props, cardSource, subs, cardPlay =>
      gainBlockNoReactions cs reg tid amt props cardSource subs cardPlay
  | fuel + 1, cs, reg, tid, amt, props, cardSource, subs, cardPlay =>
      let (afterGain, modified) := gainBlockNoReactions cs reg tid amt props cardSource subs cardPlay
      match afterGain.findCreature tid with
      | none => (afterGain, modified)
      | some _receiver =>
          if !afterGain.isInProgress || afterGain.isEnding || isCombatEnding afterGain reg subs then
            (afterGain, modified)
          else
            let reacted := runSnapshotHooks (snapshotCombatListeners afterGain subs) afterGain fun s ref =>
              match s.findCreature tid with
              | none => s
              | some liveReceiver =>
                  let effects := (reg ref.modelId).afterBlockGained
                    (resolveListenerCtx s ref) s liveReceiver modified props cardSource
                  effects.foldl (fun acc eff =>
                    match eff with
                    | .damageRandomEnemy dealer dmg dProps =>
                        let targets := acc.hittableEnemies
                        if targets.isEmpty then acc
                        else
                          let (idx, rng) := acc.rng.nextInt targets.length
                          match targets[idx]? with
                          | none => { acc with rng }
                          | some enemy =>
                              (damageSingleTarget { acc with rng } reg enemy.id dmg dProps (some dealer) none .all subs).1
                    | .giveTeammatesBlock oid pid flagKey giveAmt =>
                        match acc.findCreature oid with
                        | none => acc
                        | some owner =>
                            let mates := (acc.getTeammatesOf owner.side).filter fun c =>
                              c.isAlive && c.isPlayer && c.id != oid
                            let flagged := acc.patchPowerData oid pid [(flagKey, some (.bool true))]
                            let given := mates.foldl (fun st mate =>
                              (gainBlockFuel fuel st reg mate.id giveAmt BlockProps.nonCardUnpowered none subs none).1) flagged
                            given.patchPowerData oid pid [(flagKey, none)]) s
            (reacted, modified)

/-- Ref: `CreatureCmd.GainBlock` (including `BlockGained` history and `Hook.AfterBlockGained`). -/
def gainBlock (cs : CombatState) (reg : BehaviorRegistry)
    (targetId : CreatureId) (amount : Dec) (props : ValueProp)
    (cardSource : Option CardInstance := none)
    (modSubscribers : List (ModId × ModelId) := []) (cardPlay : Option CardPlay := none) :
    CombatState × Dec :=
  gainBlockFuel 8 cs reg targetId amount props cardSource modSubscribers cardPlay

/-- Drain queued `PowerAmountReaction` entries emitted by `PowerCmd` (`Shroud`, `SleightOfFlesh`, `Vicious`). -/
def drainPowerReactionsFuel (reg : BehaviorRegistry) (subs : List (ModId × ModelId))
    (onDraw : Option (CombatState → PlayerId → Nat → CombatState)) : Nat → CombatState → CombatState
  | 0, cs => { cs with pendingPowerReactions := [] }
  | fuel + 1, cs =>
      if cs.pendingPowerReactions.isEmpty then cs
      else
        let batch := cs.pendingPowerReactions
        let cleared := { cs with pendingPowerReactions := [] }
        let after := batch.foldl (fun s r =>
          if !s.isInProgress || s.isEnding || isCombatEnding s reg subs then s
          else match r with
            | .gainBlock tid amt props => (gainBlock s reg tid amt props none subs none).1
            | .dealDamage dealer tid amt props =>
                (damageSingleTarget s reg tid amt props dealer none .all subs none onDraw).1
            | .drawCards pid count => resolveDraw onDraw s reg pid count subs) cleared
        if after.pendingPowerReactions.isEmpty then after
        else drainPowerReactionsFuel reg subs onDraw fuel after

/-- Drain any pending `AfterPowerAmountChanged` reactions (`Shroud`, `SleightOfFlesh`, `Vicious`). -/
def drainPowerReactions (cs : CombatState) (reg : BehaviorRegistry)
    (subs : List (ModId × ModelId) := [])
    (onDraw : Option (CombatState → PlayerId → Nat → CombatState) := none) : CombatState :=
  if cs.pendingPowerReactions.isEmpty then cs
  else drainPowerReactionsFuel reg subs onDraw 16 cs

end Sts2Model.Command
