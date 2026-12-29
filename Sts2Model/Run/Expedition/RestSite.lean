import Sts2Model.Run.Expedition.Pickups

namespace Sts2Model.Run

open Sts2Model.Multiplayer
open Sts2Model.Core Sts2Model.Model Sts2Model.Hook Sts2Model.Combat Sts2Model.Command

namespace Expedition

/-- Mend and Heal use the target's modifiers; only Heal offers extra rewards. -/
def healAtRest (s : Expedition) (env : EffectEnv) (p : Player) (mimicked : Bool := false) :
    Except String Expedition := do
  let full := s.nav.rules.nightTerrors
  let healed := if full && s.currentHp > 0 then s.maxHp
    else restSiteHealWithRelics env.runRelic p s.currentHp s.maxHp
  let bonus := if !p.isActiveForHooks then 0 else p.relics.foldl (fun n r =>
    if r.isMelted then n else n + (env.runRelic r.modelId).afterRestHealMaxHp) 0
  let next := { s with currentHp := healed + bonus, maxHp := s.maxHp + bonus }
  if !full || mimicked then return next
  return next.commitDeck (← loseRunMaxHp (some env.behaviorReg) next.nav.runState (next.deckState p)
    (min 5 (next.maxHp - 1)))

/-- Check before any RNG draw, selection or hook. Heal and Smith are always
    present; the other buttons are contributed by the current deck and relics. -/
private def restOwner (env : EffectEnv) (s : Expedition) (option : RestSiteOptionKind) : Except String Player := do
  let p ← s.standardRoomPlayer env .restSite
  if s.usedRestSite then throw "rest site already used"
  if option == .smith && s.nav.rules.midas then throw "smith option unavailable"
  if s.usedRestOptions.contains option then throw "rest site option already used"
  unless option == .heal || option == .smith || (availableRestSiteOptions env.runRelic p).contains option do
    throw s!"rest site option is not available: {repr option}"
  return p

protected def spendRest (s : Expedition) (env : EffectEnv) (p : Player) (option : RestSiteOptionKind) : Expedition :=
  { s with usedRestSite := shouldDisableRemainingRestSiteOptions env.runRelic p
           usedRestOptions := s.usedRestOptions ++ [option] }

protected def restHeal (env : EffectEnv) (s : Expedition) : Except String Expedition := do
  let p ← restOwner env s .heal
  Expedition.offerRunRewards env ((← s.healAtRest env p).spendRest env p .heal) (restSiteHealRewards env.runRelic p)

/-- SmithRestSiteOption.cs:35–51: a canceled, enabled choice spends no option. -/
protected def restSmith (env : EffectEnv) (s : Expedition) (card : Option CardInstanceId) : Except String Expedition := do
  let p ← restOwner env s .smith
  let some cid := card | do
    unless p.deck.any (canOfferCardUpgradeWith env.upgradeSpec) do throw "smith option unavailable"
    return s
  let upgraded ← smithRestSiteCard env.upgradeSpec p cid
  return { s.spendRest env upgraded .smith with nav.runState.players := [upgraded] }

protected def restRelic (env : EffectEnv) (s : Expedition) (option : RestSiteOptionKind)
    (apply : RunRelicRegistry → Player → Except String Player) : Except String Expedition := do
  let p ← apply env.runRelic (← restOwner env s option)
  return { s.spendRest env p option with nav.runState.players := [p] }

protected def restDig (env : EffectEnv) (s : Expedition) (selected : Option (List CardInstanceId)) :
    Except String Expedition := do
  let p ← restOwner env s .dig
  let (mid, drawn) ← Expedition.drawRelic s p.playerId
  Expedition.applyRelicPickupWithCustomRewards env (drawn.spendRest env p .dig) p.playerId mid selected

protected def restCook (env : EffectEnv) (s : Expedition) (cids : List CardInstanceId) : Except String Expedition := do
  let p ← restOwner env s .cook
  unless cids.length == 2 && cids.eraseDups.length == 2 do
    throw "cook requires two distinct cards"
  let removableIds := p.deck.filterMap fun c => if c.isRemovable then some c.instanceId else none
  unless cids.all removableIds.contains do throw "invalid card for rest site cook"
  let deck := p.deck.filter (fun c => !cids.contains c.instanceId)
  let newMax := min Creature.statCap (s.maxHp + 5)
  let newHp := if s.currentHp == 0 then 0 else min newMax (s.currentHp + (newMax - s.maxHp))
  let owner := { p with deck }
  return { s.spendRest env owner .cook with
    currentHp := newHp, maxHp := newMax, nav.runState.players := [owner] }

protected def restClone (env : EffectEnv) (s : Expedition) : Except String Expedition := do
  let p ← restOwner env s .clone
  let targets := p.deck.filter fun c => c.enchantment.any (·.modelId == DeckEnchantment.clone.modelId)
  let cloned ← Expedition.addBundleCards env s targets
  return cloned.spendRest env (← cloned.singlePlayer) .clone

protected def restEvolve (env : EffectEnv) (s : Expedition) : Except String Expedition := do
  let p ← restOwner env s .evolve
  let (nav', hp', maxHp', nextId', nextMid) ← replaceEvolveRelicWithState env.runRelic env.upgradeSpec
    s.nav s.currentHp s.maxHp s.nextInstanceId p.playerId (Expedition.pickupCardFactory env)
    (env.transformationPool false (!s.companions.isEmpty))
  let personalAfter := if (env.runRelic nextMid).stackable then s.personalRelicBag
    else s.personalRelicBag.map (·.removeRelic nextMid)
  let next := { s with nav := nav', currentHp := hp', maxHp := maxHp', nextInstanceId := nextId'
                       personalRelicBag := personalAfter }
  return next.spendRest env (← next.singlePlayer) .evolve

protected def restHatch (env : EffectEnv) (s : Expedition) : Except String Expedition := do
  let p ← restOwner env s .hatch
  let some hatchMid := p.deck.findSome? (·.restSiteHatchRelic)
    | throw "rest site hatch option is not available"
  let hatched ← Expedition.applyRelicPickupWithCustomRewards env s p.playerId hatchMid none
  return hatched.spendRest env (← hatched.singlePlayer) .hatch

end Expedition
end Sts2Model.Run
