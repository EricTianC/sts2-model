import Sts2Model.Command.OrbCmd
import Sts2Model.Mechanics.Necrobinder

namespace Sts2Model.Command

open Sts2Model.Core Sts2Model.Model Sts2Model.Hook Sts2Model.Mechanics

private def modifyCardInPiles (cs : CombatState) (pid : PlayerId) (cid : CardInstanceId)
    (update : CardInstance → CardInstance) : CombatState :=
  cs.updatePlayer pid fun p =>
    { p with combatState := p.combatState.map fun pcs =>
        match pcs.piles.findPileOf cid with
        | none => pcs
        | some pile =>
            let cards := pcs.piles.getPile pile
            { pcs with piles := pcs.piles.setPile pile (cards.modify (cards.findIdx (·.instanceId == cid)) update) } }

/-- `NextInt(4)` is the high two bits of the next Xoshiro word: the
    53-bit fraction in `MegaRandom.NextDouble` is scaled by four then truncated. -/
private def rollEnergyCost (rng : Rng) : Int × Rng :=
  let (sample, next) := rng.nextULong
  ((sample >>> 62).toNat, next)

/-- Snecko Oil rolls only for non-X cards with a nonnegative unmodified cost,
    after its draw has resolved. Use the recipient's live hand in pile order. -/
def randomizeHandEnergyCosts (cs : CombatState) (pid : PlayerId) : CombatState := Id.run do
  let some rng := cs.combatEnergyCostsRng | return cs
  let some pcs := (cs.findPlayer pid).bind (·.combatState) | return cs
  let (last, rev) := pcs.piles.hand.foldl (fun (stream, cards) c =>
    if c.energyCost.costsX || c.energyCost.baseCost < 0 then (stream, c :: cards)
    else
      let (cost, next) := rollEnergyCost stream
      (next, { c with energyCost := c.energyCost.setThisTurnOrUntilPlayed cost } :: cards)) (rng, [])
  if last.counter == rng.counter then return cs
  return { cs.updatePlayer pid (fun p => { p with combatState := some { pcs with piles.hand := rev.reverse } }) with
    combatEnergyCostsRng := some last }

/-- `PoisonPower.Trigger` fixes its iteration budget at entry, but each hit reads the
    current stack. Decrement uses the normal power command, with no applier. -/
private def triggerPoison (cs : CombatState) (reg : BehaviorRegistry) (ownerId : CreatureId)
    (iid : PowerInstanceId) (subs : List (ModId × ModelId)) : CombatState := Id.run do
  let some owner := cs.findCreature ownerId | return cs
  let some initial := owner.powers.find? (·.instanceId == iid) | return cs
  let accelerant := ModelId.mkPower "ACCELERANT_POWER"
  let count := (cs.getOpponentsOf owner.side).foldl (fun n c =>
    if c.isAlive then n + c.getPowerAmount accelerant else n) 1
  let rec tick (remaining : Nat) (state : CombatState) : CombatState :=
    match remaining with
    | 0 => state
    | n + 1 => Id.run do
        let some current := state.findCreature ownerId | return state
        if current.isDead then return state
        let some poison := current.powers.find? (·.instanceId == iid) | return state
        let damaged := (damageSingleTarget state reg ownerId (Dec.ofInt poison.amount) DamageProps.nonCardHpLoss
          none none .all subs).1
        if !(damaged.findCreature ownerId).any Creature.isAlive then return damaged
        return tick n (modifyPowerAmount damaged reg ownerId iid (Dec.ofInt (-1)) none subs).1
  return tick (min initial.amount.toNat count.toNat) cs

/-- Gameplay reactions after power detachment, which may themselves execute creature commands. -/
private def settlePowerRemoval (cs : CombatState) (reg : BehaviorRegistry)
    (power : PowerInstance) (subs : List (ModId × ModelId)) : CombatState := Id.run do
  if power.modelId != ModelId.mkPower "SANDPIT_POWER" then return cs
  let some owner := cs.findCreature power.ownerId | return cs
  let some target := power.targetId.bind cs.findCreature | return cs
  if owner.isDead || target.isDead then return cs
  let pets := cs.allies.filter (fun pet => target.playerId.isSome && pet.petOwnerId == target.playerId &&
    pet.modelId == ostyMonsterModelId)
  let victims := target :: pets
  return victims.foldl (fun s c => (kill s reg c.id true subs).1) cs

/-- Adjust a live power instance, then execute its removal reaction if the amount expired. -/
def modifyPowerCommand (cs : CombatState) (reg : BehaviorRegistry) (owner : CreatureId)
    (instanceId : PowerInstanceId) (delta : Dec) (applier : Option CreatureId := none)
    (subs : List (ModId × ModelId) := []) : CombatState :=
  let (next, amount) := modifyPowerAmount cs reg owner instanceId delta applier subs
  if amount > 0 || next.isEnding ||
      (next.findCreature owner).any (fun c => c.powers.any (·.instanceId == instanceId)) then next
  else ((cs.findCreature owner).bind (fun c => c.powers.find? (·.instanceId == instanceId))).elim next fun power =>
    settlePowerRemoval next reg power subs

/-- `PowerCmd.Remove<T>` uses the first matching instance; explicit removals match by its ID. -/
def removePowerCommand (cs : CombatState) (reg : BehaviorRegistry) (owner : CreatureId)
    (select : PowerInstance → Bool) (subs : List (ModId × ModelId) := []) : CombatState :=
  let power := (cs.findCreature owner).bind fun c => c.powers.find? select
  power.elim cs fun p => settlePowerRemoval (removePower cs owner p.instanceId) reg p subs

/-- Execute emitted hook commands in order. A card callback can attribute damage to its source. -/
def executeHookEffects (cs : CombatState) (reg : BehaviorRegistry) (effects : List HookEffect)
    (modSubscribers : List (ModId × ModelId) := []) (source : Option CardInstance := none) : CombatState :=
  effects.foldl (fun acc eff =>
    match eff with
    | .tickDownDuration oid instId => tickDownDuration acc oid instId
    | .clearSkipDurationTick oid instId => clearSkipDurationTick acc oid instId
    | .decrementPower oid instId =>
        if (acc.findCreature oid).any Creature.isAlive then decrementPowerById acc oid instId else acc
    | .triggerPoison oid instId => triggerPoison acc reg oid instId modSubscribers
    | .modifyPowerAmount oid instId delta => modifyPowerCommand acc reg oid instId (Dec.ofInt delta) none modSubscribers
    | .removePower oid instId => removePowerCommand acc reg oid (·.instanceId == instId) modSubscribers
    | .setStretchPlay owner id play => setStretchPlay acc owner id play
    | .clearAttackBinding owner id =>
        acc.updateCreature owner fun c =>
          { c with powers := c.powers.map fun p =>
              if p.instanceId == id then { p with boundAttackSource := none } else p }
    | .setSkittishTriggered owner id triggered =>
        acc.updateCreature owner fun c =>
          { c with powers := c.powers.map fun p =>
              if p.instanceId == id then { p with skittishTriggered := triggered } else p }
    | .setLullabyTriggered owner id triggered =>
        acc.updateCreature owner fun c =>
          { c with powers := c.powers.map fun p =>
              if p.instanceId == id then { p with lullabyTriggered := triggered } else p }
    | .setDrawsUntilTrigger owner id remaining =>
        acc.updateCreature owner fun c =>
          { c with powers := c.powers.map fun p =>
              if p.instanceId == id then { p with drawsUntilTrigger := remaining } else p }
    | .setPlaysUntilTrigger owner id remaining =>
        acc.updateCreature owner fun c =>
          { c with powers := c.powers.map fun p =>
              if p.instanceId == id then { p with playsUntilTrigger := some remaining } else p }
    | .applyPowerById tid pid amt pType allowNeg applier skipNew stackType =>
        let tmpl : PowerInstance :=
          { instanceId := 0, modelId := pid, ownerId := tid, powerType := pType, stackType, allowNegative := allowNeg }
        let (next, applied) := applyPower acc reg tmpl tid (Dec.ofInt amt) applier modSubscribers
        if skipNew && !(acc.findCreature tid).any (·.hasPower pid) then
          applied.elim next fun power =>
            next.updateCreature tid fun c =>
              { c with powers := c.powers.map fun p =>
                  if p.instanceId == power.instanceId then { p with skipNextDurationTick := true } else p }
        else next
    | .dealDamage dealerId targetId amt props =>
        (damageSingleTarget acc reg targetId amt props dealerId source .all modSubscribers).1
    | .damageEnemies dealer amount props =>
        (damage acc reg (acc.hittableEnemies.map (·.id)) amount props (some dealer) source .all modSubscribers).1
    | .damageRandomEnemy dealer amount props =>
        let targets := acc.hittableEnemies
        if targets.isEmpty then acc
        else
          let (index, rng) := acc.rng.nextInt targets.length
          match targets[index]? with
          | none => acc
          | some enemy =>
              (damageSingleTarget { acc with rng } reg enemy.id amount props dealer none .all modSubscribers).1
    | .gainBlock targetId amt props =>
        (gainBlock acc reg targetId amt props source modSubscribers).1
    | .doomKillSide side => triggerSideDoomKill acc reg side modSubscribers
    | .channelOrb pid kind count =>
        count.fold (fun _ _ state => channelOrb state reg pid kind modSubscribers) acc
    | .activateFirstOrbPassives pid count => activateFirstOrbPassives reg pid modSubscribers count acc
    | .activateCountedOrbQueue pid => activateCountedOrbQueue acc reg pid modSubscribers
    | .addOrbSlots pid count =>
        if !acc.isInProgress || isCombatEnding acc reg modSubscribers then acc
        else addOrbSlots acc pid count
    | .gainEnergy pid amount => gainPlayerEnergy acc reg pid (Dec.ofNat amount) modSubscribers
    | .gainStars pid amount => (gainPlayerStars acc reg pid amount modSubscribers).1
    | .summonOsty pid amount =>
        (summonOsty acc reg pid amount modSubscribers).1
    | .setRelicCounter pid mid value => acc.setRelicCounter pid mid value
    | .setRelicAttackCount pid mid value bound =>
        acc.updatePlayer pid fun p =>
          { p with relics := p.relics.map fun r =>
              if !r.isMelted && r.modelId == mid then
                { r with counter := value, attackToDoubleCardId := bound } else r }
    | .setJossPaperEtherealCount pid count =>
        acc.updatePlayer pid fun p =>
          { p with relics := p.relics.map fun r =>
              if !r.isMelted && r.modelId == ModelId.mkRelic "JOSS_PAPER" then
                { r with jossPaperEtherealCount := count } else r }
    | .setPocketwatchCounts pid thisTurn lastTurn =>
        acc.updatePlayer pid fun p =>
          { p with relics := p.relics.map fun r =>
              if !r.isMelted && r.modelId == ModelId.mkRelic "POCKETWATCH" then
                { r with counter := thisTurn, pocketwatchPlayedLastTurn := lastTurn } else r }
    | .heal cid amount => heal acc cid amount
    | .addCombatCardDamage pid cid delta =>
        modifyCardInPiles acc pid cid (·.addCombatBaseDamage delta)
    | .modifyCardEnergyCost pid cid modifier =>
        modifyCardInPiles acc pid cid fun c => { c with energyCost := c.energyCost.addModifier modifier }
    | .randomizeDrawnCardCost pid cid =>
        match acc.combatEnergyCostsRng with
        | none => acc
        | some rng =>
            let (cost, next) := rollEnergyCost rng
            modifyCardInPiles { acc with combatEnergyCostsRng := some next } pid cid fun c =>
              { c with energyCost := c.energyCost.setThisCombat cost }
    | .addCardKeyword pid cid keyword =>
        modifyCardInPiles acc pid cid (·.addKeyword keyword)
    | .disableCardEnchantment pid cid =>
        modifyCardInPiles acc pid cid fun c =>
          { c with enchantment := c.enchantment.map fun e => { e with disabled := true } }
    | .advanceMomentum pid cid amount =>
        modifyCardInPiles acc pid cid fun c =>
          { c with enchantment := c.enchantment.map fun e => { e with momentumDamage := e.momentumDamage + amount } }
    | .advanceGoopy pid cid deckVersion =>
        let grow (c : CardInstance) :=
          { c with enchantment := c.enchantment.map fun e => { e with amount := e.amount + 1 } }
        let played := modifyCardInPiles acc pid cid grow
        match deckVersion with
        | none => played
        | some id =>
            match played.players.find? (fun p => p.deck.any (·.instanceId == id)) with
            | none => played
            | some owner =>
                played.updatePlayer owner.playerId fun p =>
                  { p with deck := p.deck.modify (p.deck.findIdx (·.instanceId == id)) grow }
    | .markArrowForDestruction pid slot =>
        Sts2Model.Mechanics.updateArrowSlot acc pid slot fun arrow => { arrow with destroyAfterImpaled := true }
    | .resetYah owner id =>
        acc.updateCreature owner fun c =>
          { c with powers := c.powers.map fun p => if p.instanceId == id then { p with yahTriggered := false } else p }
    | .moveDiscardCardToHand pid cid =>
        if !acc.isInProgress || acc.isEnding || isCombatEnding acc reg modSubscribers then acc
        else acc.updatePlayer pid fun p =>
          if !(acc.findCreature p.creatureId).any Creature.isAlive then p
          else { p with combatState := p.combatState.map fun pcs => Id.run do
            let some index := pcs.piles.discard.findIdx? (·.instanceId == cid) | return pcs
            let some card := pcs.piles.discard[index]? | return pcs
            let discard := pcs.piles.discard.eraseIdx index
            if pcs.piles.hand.length ≥ PlayerPiles.maxCardsInHand then
              return { pcs with piles.discard := discard ++ [card] }
            else
              return { pcs with piles := { pcs.piles with discard, hand := pcs.piles.hand ++ [card] } } }
    | .loseEnergy pid amount =>
        losePlayerEnergy acc reg pid amount modSubscribers) cs

end Sts2Model.Command
