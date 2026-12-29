import Sts2Model.Run.PartyTreasure
import Sts2Model.Run.RoomDecision.Selection

namespace Sts2Model.Run

open Core Model Combat Hook Command

/-- Identifiers and indices refer to the current native offer. A card claim
    addresses (reward, linked alternative, card). The card selector's Back
    (labelled Skip) is distinct from declining a reward permanently. -/
inductive RoomAction where
  | ancient (index : Nat) (relic : ModelId)
  | grant (entry : String)
  | buyBlitz (entryId : Nat) (kind : BlitzMerchantEntryType)
  | map (coord : MapCoord)
  | event (index : Nat) (id page optionId : String) (shared : Bool)
  | eventExit (id page : String)
  | relicCard (index : Option Nat)
  | bundle (index : Nat)
  | grid
  | buy (entryId : Nat) (item : Option ModelId) (cost : Nat)
  | rest (option : RestSiteOptionKind)
  | mend (target : Nat)
  | openChest
  | treasure (index : Option Nat)
  | tool (tool : CrystalSphereTool)
  | click (x y : Nat)
  | startCombat (encounter : String)
  | claim (reward offer : Nat) (card : Option Nat)
  | cardBack (reward offer : Nat)
  | sacrifice (reward offer : Nat)
  | reroll (reward : Nat)
  | skip (reward : Nat)
  | proceedRewards
  | discardPotion (slot : Nat)
  | leaveRoom
  | advanceAct
  | confirmVictory
  | terminal (outcome : ExpeditionOutcome)
  deriving Repr, DecidableEq

/-- Stable `OptionId` values from Entities.RestSite/*RestSiteOption.cs. -/
def RoomAction.restOptionId : RestSiteOptionKind → String
  | .heal => "HEAL" | .smith => "SMITH" | .lift => "LIFT" | .dig => "DIG"
  | .cook => "COOK" | .clone => "CLONE" | .kindle => "KINDLE" | .evolve => "EVOLVE"
  | .restore => "RESTORE" | .hatch => "HATCH" | .mend => "MEND"

structure RoomDecision where
  action : RoomAction
  deck : Option RoomSelection := none
  deriving Repr, DecidableEq

/-- The core never imports seeded map generation or a concrete encounter. -/
structure RoomHooks where
  travel : PartyRun → List MapCoord → Except String PartyRun
  advance : PartyRun → Except String PartyRun
  confirm : PartyRun → Except String PartyRun

namespace RoomDecision

def accepts (d : RoomDecision) (selection : Option (List Nat)) : Bool :=
  match d.deck, selection with
  | none, none => true
  | some domain, some ids => domain.accepts ids
  | _, _ => false

private def plain (action : RoomAction) : RoomDecision := { action }

private def manual (action : RoomAction) (ids : List Nat) (count : Nat) (cancel : Bool) : RoomDecision :=
  { action, deck := some { candidates := ids, minCount := count, maxCount := count, canCancel := cancel } }

private def grid (size low high : Nat) : RoomDecision :=
  { action := .grid, deck := some { candidates := List.range size, minCount := low, maxCount := high, isGrid := true } }

/-- CardSelectCmd.cs:365–611. Preview the input to the existing effect, not
    its result. A relic roll uses the same bag and stream as EventEffects. -/
private def effectSelection (env : EffectEnv) (s : Expedition) (rng : Rng) (p : Player)
    (eff : EventEffect) : Except String (Option RoomSelection) := do
  let pick := RoomSelection.pickup env s p
  match eff with
  | .removeChosenCards n => return RoomSelection.prompt (RoomSelection.removable p) n n
  | .removeChosenCardsMatching tag basic n =>
    let ids := RoomSelection.removable p fun c => c.hasTag tag && (!basic || c.rarity == .basic)
    return RoomSelection.prompt ids n n
  | .upgradeChosenCards n =>
    return RoomSelection.prompt (RoomSelection.matching p (canOfferCardUpgradeWith env.upgradeSpec)) n n
  | .transformChosenCardsRandom n => return RoomSelection.prompt (RoomSelection.transformable p) n n
  | .transformChosenBasicTo _ =>
    return RoomSelection.prompt (RoomSelection.matching p fun c => c.rarity == .basic && c.isRemovable) 1 1
  | .enchantChosenCards kind _ n =>
    return RoomSelection.prompt (RoomSelection.matching p (kind.canEnchant · true)) n n
  | .enchantChosenCardsFiltered kind _ n filter =>
    let ids := RoomSelection.matching p fun c => kind.canEnchant c true && filter.all (· == c.cardType)
    return RoomSelection.prompt ids n n
  | .obtainRelic mid | .obtainRelicWithData mid _ => pick mid
  | .obtainRandomRelic entries =>
    let (some id, _) := rng.nextItem entries | throw "empty event relic pool"
    pick (ModelId.mkRelic id)
  | .pullAndObtainRelic => pick (s.pullRewardRelic s.nav.grabBag s.personalRelicBag rng).1
  | .pullAndObtainShopRelic rarity =>
    pick (s.pullRelicOfRarity s.nav.grabBag s.personalRelicBag rarity env.isRelicAllowedInShops).1
  | _ => return none

private def maySelect : EventEffect → Bool
  | .removeChosenCards .. | .removeChosenCardsMatching .. | .upgradeChosenCards ..
  | .transformChosenCardsRandom .. | .transformChosenBasicTo .. | .enchantChosenCards ..
  | .enchantChosenCardsFiltered .. | .obtainRelic .. | .obtainRelicWithData .. | .obtainRandomRelic ..
  | .pullAndObtainRelic | .pullAndObtainShopRelic .. => true
  | _ => false

/-- A page can add a curse *before* offering a transform, or deal lethal
    damage before an enchantment. Evaluate just the prefix leading to input
    using the event interpreter, without committing any speculative state. -/
def eventSelection (env : EffectEnv) (s : Expedition) (rng : Rng) (effects : List EventEffect) :
    Except String (Option RoomSelection) := do
  let mut remaining := effects.countP maySelect
  let mut cur := s
  let mut stream := rng
  for eff in effects do
    if remaining == 0 then break
    if maySelect eff then
      if let some prompt ← effectSelection env cur stream (← cur.singlePlayer) eff then return some prompt
      remaining := remaining - 1
      if remaining == 0 then break
    let (next, after, stop) ← Expedition.applyEventEffect env cur stream none eff
    if stop || next.phase == .terminal .defeat || next.phase == .terminal .abandoned then break
    cur := next
    stream := after
  return none

private def eventOptions (run : PartyRun) (env : EffectEnv) (s : Expedition) : Except String (List RoomDecision) := do
  let view ← s.eventPage env
  let mut actions := []
  for (opt, i) in view.options.zipIdx do
    if opt.isLocked then continue
    if view.spec.customExit == some opt.optionId then
      actions := plain (.eventExit view.id view.page) :: actions
    else
      let action := RoomAction.event i view.id view.page opt.optionId view.spec.isShared
      let deck ← if view.spec.isShared && run.seats.length > 1 then pure none
        else eventSelection env s view.rng opt.effects
      actions := ⟨action, deck⟩ :: actions
  return actions.reverse

/-- MerchantInventory.cs:72–87,139–146: prices are live, but IDs include
    sold-out slots. LordsParasol.cs:88–146 suspends on a single free service. -/
private def merchant (env : EffectEnv) (s : Expedition) : Except String (List RoomDecision) := do
  if s.nav.runState.isBlitz then
    let offers ← Expedition.blitzChoices env s
    return offers.map (fun (i, e, deck) => ⟨.buyBlitz i e.kind, deck⟩) ++ [plain .leaveRoom]
  let p ← s.standardRoomPlayer env .shop
  let some stock := s.merchantStock | throw "missing merchant stock"
  let some inv := stock.native | throw "missing native merchant stock"
  let price := effectiveMerchantPrice env.runRelic p
  let gold := s.nav.runState.gold
  let relicBase := inv.cards.length
  let potionBase := relicBase + inv.relics.length
  let purge := potionBase + inv.potions.length
  if let .merchantRelicSelection i := s.phase then
    let some (some q) := inv.relics[i]? | throw "missing automatic merchant relic"
    return [⟨.buy (relicBase + i) (some q.modelId) 0, ← RoomSelection.pickup env s p q.modelId⟩]
  if s.phase == .merchantRemoval then
    return [manual (.buy purge none 0) (RoomSelection.removable p) 1 false]
  let mut actions := []
  for (item, i) in inv.cards.zipIdx do
    let some q := item | continue
    let cost := price q.price
    if cost ≤ gold then actions := plain (.buy i (some q.candidate.modelId) cost) :: actions
  for (item, i) in inv.relics.zipIdx do
    let some q := item | continue
    let cost := price q.price
    if cost ≤ gold then
      let deck ← RoomSelection.pickup env s p q.modelId
      actions := ⟨.buy (relicBase + i) (some q.modelId) cost, deck⟩ :: actions
  -- MerchantPotionEntry.cs:75–89: unlike PotionReward, refusal is not a purchase.
  if !preventsPotionProcurement env.runRelic p && p.potions.contains none then
    for (item, i) in inv.potions.zipIdx do
      let some q := item | continue
      let cost := price q.price
      if cost ≤ gold then actions := plain (.buy (potionBase + i) (some q.modelId) cost) :: actions
  let cost := price (merchantRemovalPrice s.nav.runState.config s.shopRemovals)
  if !stock.removalUsed && cost ≤ gold then
    let ids := RoomSelection.removable p
    if !ids.isEmpty then actions := manual (.buy purge none cost) ids 1 true :: actions
  return (plain .leaveRoom :: actions).reverse

/-- RestSiteOption.cs:59–78; Smith and Cook require confirmation even at
    exactly the minimum (SmithRestSiteOption.cs:35, CookRestSiteOption.cs:45). -/
private def camp (run : PartyRun) (env : EffectEnv) (s : Expedition) : Except String (List RoomDecision) := do
  let p ← s.standardRoomPlayer env .restSite
  if s.usedRestSite then return [plain .leaveRoom]
  let mut actions := []
  let options := (availableRestSiteOptions env.runRelic p).insertIdx 2 .mend
  for option in options do
    if s.usedRestOptions.contains option then continue
    match option with
    | .smith =>
      if s.nav.rules.midas then continue
      let ids := RoomSelection.matching p (canOfferCardUpgradeWith env.upgradeSpec)
      if !ids.isEmpty then actions := manual (.rest .smith) ids 1 true :: actions
    | .cook => actions := manual (.rest .cook) (RoomSelection.removable p) 2 true :: actions
    | .dig =>
      let (mid, _) ← s.drawRelic p.playerId
      actions := ⟨.rest .dig, ← RoomSelection.pickup env s p mid⟩ :: actions
    | .mend =>
      for target in [:run.seats.length] do
        if target != s.playerSlot then actions := plain (.mend target) :: actions
    | _ => actions := plain (.rest option) :: actions
  -- NRestSiteRoom.cs:571–591,679–689: a successful selection unlocks
  -- Proceed even when more options remain. Cancel never unlocks it.
  if !s.usedRestOptions.isEmpty || actions.isEmpty then actions := plain .leaveRoom :: actions
  return actions.reverse

private def treasure (run : PartyRun) (env : EffectEnv) (s : Expedition) (p : Player) :
    Except String (List RoomDecision) := do
  if !s.openedTreasureChest then return [plain .openChest]
  if run.treasureRelics.isEmpty then return [plain .leaveRoom]
  let mut actions := []
  if shouldGenerateTreasure env.runRelic p then
    for (mid, i) in run.treasureRelics.zipIdx do
      let deck ← if run.seats.length == 1 then RoomSelection.pickup env s p mid else pure none
      actions := ⟨.treasure (some i), deck⟩ :: actions
  return (plain (.treasure none) :: actions).reverse

/-- CardRewardAlternative.cs:58–76 and CardReward.cs:203–256. Special cards
    bypass the chooser, and a Back (Skip) does not complete a card reward. -/
private def rewardOptions (env : EffectEnv) (s : Expedition) (p : Player) : Except String (List RoomDecision) := do
  let mut actions := []
  let mut pending := false
  for (r, i) in s.rewards.zipIdx do
    if r.status != .pending || s.activeCardReward.any (· != i) then continue
    pending := true
    let (offers, reroll) := match r with
      | .independent x _ => ([x], false)
      | .linked xs _ => (xs, false)
      | .rerollable x .. => ([x], Expedition.canReroll env p)
    for (offer, j) in offers.zipIdx do
      let count ← match offer with
        | .cards xs .. => pure xs.length
        | .rolledCards xs => pure xs.length
        | .potion _ | .gold _ => do
          actions := plain (.claim i j none) :: actions
          continue
        | .relic mid | .waxRelic mid => do
          actions := ⟨.claim i j none, ← RoomSelection.pickup env s p mid⟩ :: actions
          continue
        | .cardRemoval => do
          let ids := RoomSelection.removable p
          if !ids.isEmpty then actions := manual (.claim i j none) ids 1 true :: actions
          continue
      for k in [:count] do actions := plain (.claim i j (some k)) :: actions
      if Expedition.isSpecialCard offer then continue
      actions := plain (.cardBack i j) :: actions
      if reroll then actions := plain (.reroll i) :: actions
      if let some (_, _, triggers) := Expedition.sacrificeSource env p then
        if reroll then throw "more than two card reward alternatives"
        let deck ← if triggers then do
            let (mid, _) ← s.drawRelic p.playerId
            RoomSelection.pickup env s p mid
          else pure none
        actions := ⟨.sacrifice i j, deck⟩ :: actions
    if s.requiredRewardCurse.isNone && s.activeCardReward.isNone then actions := plain (.skip i) :: actions
  if s.activeCardReward.isNone && (!pending || s.requiredRewardCurse.isNone) then
    actions := plain .proceedRewards :: actions
  return actions.reverse

private def phaseOptions (run : PartyRun) (env : EffectEnv) (s : Expedition) (p : Player) :
    Except String (List RoomDecision) := do
  match s.phase with
  | .map =>
    -- MapSelectionSynchronizer.cs:100–120 accepts the local vote immediately.
    -- resolveMapVote, not projection, waits for a complete ballot.
    return (← run.nav.travelable env.runRelic).map fun c => plain (.map c)
  | .ancient (.grants ((id, _) :: _)) => return [plain (.grant id)]
  | .ancient (.grants []) => throw "no pending starting grant"
  | .ancient (.grid _ cards n ..) => return [grid cards.length n n]
  | .ancient (.choosing _ offers supported _) =>
    let mut actions := []
    for (mid, i) in offers.zipIdx do
      unless supported.contains mid do throw s!"unsupported ancient relic effect: {mid.entry}"
      actions := ⟨.ancient i mid, ← RoomSelection.pickup env s p mid⟩ :: actions
    return actions.reverse
  | .ancient .settled | .event (.settled _) => return [plain .leaveRoom]
  | .event (.active ..) => eventOptions run env s
  | .event (.resumingCombat ..) => throw "event combat has not been settled"
  | .crystalSphere game _ =>
    let clicks := (List.range game.width).flatMap fun x => (List.range game.height).map fun y => plain (.click x y)
    return plain (.tool .small) :: plain (.tool .big) :: clicks
  | .relicCardChoice cards .. =>
    return ((List.range cards.length).map fun i => plain (.relicCard (some i))) ++ [plain (.relicCard none)]
  | .relicBundleChoice bundles _ => return (List.range bundles.length).map fun i => plain (.bundle i)
  | .relicCardGrid cards _ => return [grid cards.length 0 cards.length]
  | .eventCardGrid cards n _ =>
    let count := min n cards.length
    return [grid cards.length count count]
  | .merchantRelicSelection _ | .merchantRemoval => merchant env s
  | .room =>
    match s.nav.runState.currentRoom with
    | .shop => merchant env s
    | .restSite => camp run env s
    | .treasure => treasure run env s p
    | .monster | .elite | .boss =>
      unless run.allAt .room do return []
      let some id := run.encounter | throw "no pending encounter"
      return [plain (.startCombat id)]
    | _ => return [plain .leaveRoom]
  | .combat => throw "combat belongs to the battle driver"
  | .rewards => rewardOptions env s p
  | .nextAct => return [plain .advanceAct]
  | .finalEvent => return if run.allAt .finalEvent then [plain .confirmVictory] else []
  | .terminal outcome => return [plain (.terminal outcome)]

private def canDiscard (s : Expedition) (env : EffectEnv) : Bool :=
  match s.phase with
  | .room => !Expedition.isCombatRoom s.nav.runState.currentRoom
  | .event (.active id ..) => !(env.eventSpec id).any (·.locksPotions)
  | .rewards => s.activeCardReward.isNone
  | .map | .ancient _ | .event _ | .nextAct | .finalEvent => true
  | _ => false

end RoomDecision

/-- Query one native seat. At a shared ballot no multiplayer deck is requested
    until the winner is known; see `ballotSelections`. Markers report ownership
    transfer to the combat driver or the end of this run, not performable moves. -/
def PartyRun.roomDecisions (run : PartyRun) (env : EffectEnv) (slot : Nat) : Except String (List RoomDecision) := do
  let s ← run.atSeat slot
  let p ← s.singlePlayer
  let options ← RoomDecision.phaseOptions run env s p
  if !RoomDecision.canDiscard s env then return options
  let potions := p.potions.zipIdx.filterMap fun (item, i) => item.map fun _ => RoomDecision.plain (.discardPotion i)
  return options ++ potions

end Sts2Model.Run
