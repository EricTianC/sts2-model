import Sts2Model.Run.Rooms
import Sts2Model.Run.CrystalSphere
import Sts2Model.Combat.Driver
import Sts2Model.Run.BlitzMerchant

namespace Sts2Model.Run

open Sts2Model.Multiplayer
open Sts2Model.Core Sts2Model.Model Sts2Model.Hook Sts2Model.Combat Sts2Model.Command

inductive ExpeditionOutcome where
  | victory | defeat | abandoned
  deriving Repr, DecidableEq, Inhabited

inductive AncientRoomPhase where
  | choosing (ancientId : String) (offers : List ModelId) (supportedPickups : List ModelId)
      (payload : Option ModelId)
  | grants (pending : List (String × StartingGrant))
  | grid (grant : StartingGrant) (cards : List CardInstance) (count rounds : Nat) (pending : List (String × StartingGrant))
  | settled
  deriving Repr, DecidableEq

inductive EventRoomPhase where
  | active (eventId : String) (page : String) (rng : Rng) (vars : InternalData := InternalData.empty)
  | resumingCombat (eventId page : String) (rng : Rng) (escaped : Bool)
  | settled (eventId : String)
  deriving Repr, DecidableEq

inductive ExpeditionPhase where
  | map | room | ancient (visit : AncientRoomPhase) | event (visit : EventRoomPhase)
  | crystalSphere (game : CrystalSphereState) (eventId : String)
  | combat | rewards | nextAct | finalEvent
  | merchantRelicSelection (slot : Nat)
  | merchantRemoval
  | relicCardChoice (cards : List CardInstance) (extraCard : Option String) (resume : ExpeditionPhase)
  | relicBundleChoice (bundles : List (List CardInstance)) (resume : ExpeditionPhase)
  | relicCardGrid (cards : List CardInstance) (resume : ExpeditionPhase)
  | eventCardGrid (cards : List CardInstance) (pickCount : Nat) (resume : ExpeditionPhase)
  | terminal (outcome : ExpeditionOutcome)
  deriving Repr, DecidableEq, Inhabited

inductive ExpeditionOffer where
  | gold (amount : Nat)
  /-- Native draws carry identities and upgrades even when a selected card cannot be simulated. -/
  | rolledCards (options : List RolledRewardCard)
  | cards (options : List CardInstance) (noHookUpgrades : Bool := false) (noModifyHooks : Bool := false)
  /-- A populated native potion reward; rolling drop odds or the potion is not part of claiming it. -/
  | potion (modelId : ModelId)
  /-- A resolved relic reward (e.g., from an Elite combat or relic source). -/
  | relic (modelId : ModelId)
  | waxRelic (modelId : ModelId)
  /-- A card removal reward (e.g., `ForbiddenGrimoirePower`). -/
  | cardRemoval
  deriving Repr, DecidableEq, Inhabited

/-- CardReward.RerollOptions: the source cannot be inferred from the room,
    nor the original option count from a list with bonus cards. -/
inductive CardRewardRoll where
  | encounter (kind : CardRarityOddsType) (fromCombat : Bool)
  | other
  | defaultOdds (colorless : Bool)
  | uniform (rarity : CardRarity)
  | fixedClass (character : ModelId) (rarity : CardRarity)
  | filtered (rarity : CardRarity) (kind : CardType) (upgradeAll : Bool)
  | eventUniform (rarity : CardRarity)
  deriving Repr, DecidableEq

inductive ExpeditionRewardState where
  | pending | skipped | claimed (offer : Nat) (card : Option Nat)
  deriving Repr, DecidableEq, Inhabited

/-- An independent offer or an explicitly linked set; offering three cards is one card reward. -/
inductive ExpeditionReward where
  | independent (offer : ExpeditionOffer) (status : ExpeditionRewardState := .pending)
  | linked (offers : List ExpeditionOffer) (status : ExpeditionRewardState := .pending)
  | rerollable (offer : ExpeditionOffer) (source : CardRewardRoll) (count : Nat)
  deriving Repr, DecidableEq, Inhabited

namespace ExpeditionReward

def status : ExpeditionReward → ExpeditionRewardState
  | .independent _ s | .linked _ s => s
  | .rerollable .. => .pending

def setStatus (r : ExpeditionReward) (s : ExpeditionRewardState) : ExpeditionReward :=
  match r with
  | .independent offer _ | .rerollable offer .. => .independent offer s
  | .linked offers _ => .linked offers s

def select (r : ExpeditionReward) (idx : Nat) : Except String ExpeditionOffer := do
  unless r.status == .pending do throw "reward already resolved"
  match r with
  | .independent offer _ | .rerollable offer .. =>
      if idx == 0 then pure offer else throw "independent reward has no such alternative"
  | .linked offers _ =>
      let linked : LinkedRewardSet ExpeditionOffer := { rewards := offers }
      let some offer := (linked.selectIndex idx).2 | throw "linked reward index out of range"
      pure offer
end ExpeditionReward

/-- Escape rule for encounters where the carrier receives a power per stolen amount.
    Escape clears powers, so inspect the recorded transfer, not the detached creature. -/
structure EscapeGoldRule where
  carrier : ModelId
  transferPower : ModelId
  deriving Repr, DecidableEq

def EscapeGoldRule.share (rule : EscapeGoldRule) (cs : CombatState) : Except String MonsterGoldShare := do
  let some escaped := cs.escapedCreatures.find? (·.modelId == rule.carrier) | return .full
  let transferred := cs.history.any fun
    | .powerReceived _ power target _ amount =>
        power == rule.transferPower && target == escaped.id && amount > Dec.zero
    | _ => false
  if transferred then return .none
  unless cs.historyComplete do throw "missing escape reward history"
  return .half

/-- Resolved enemies and offers. Only `defaultBossRewards` represents native boss drops;
    `rewards` holds other resolved rewards, including explicit extras on a last-act boss. -/
structure ExpeditionEncounter where
  id : ModelId
  enemies : List Creature
  slots : List String := []
  escapeGoldRule : Option EscapeGoldRule := none
  rewards : List ExpeditionReward := []
  extraRewards : List ExpeditionReward := []
  extraRewardSpecs : List RunRewardSpec := []
  shouldGiveRewards : Bool := true
  fixedGoldReward : Option Nat := none
  resumeParent : Bool := false
  defaultBossRewards : List ExpeditionReward := []
  deriving Repr, DecidableEq

inductive ExpeditionCombatInput where
  | playCard (card : CardInstanceId) (target : Option CreatureId := none)
  | usePotion (slot : Nat) (target : Option CreatureId := none)
  | discardPotion (slot : Nat)
  | answerCardChoice (player : PlayerId) (choice : Nat) (result : ChoiceResult)
  | endTurn
  | undoEndTurn
  | endTurnWithChoices (choices : ChoiceStream)
  deriving Repr, DecidableEq, Inhabited

/-- Run hosts consume both sides of the flush boundary in a single command. -/
def ExpeditionCombatInput.apply (input : ExpeditionCombatInput) (d : Driver) (env : EffectEnv)
    (pid : PlayerId) : Except String Driver := do
  let next ← match input with
    | .answerCardChoice chooser id result => do
      unless chooser == pid do throw "wrong chooser"
      d.answer env pid id result
    | .playCard card tid => d.step env pid (.playCard card tid)
    | .usePotion i tid => d.step env pid (.usePotion i tid)
    | .discardPotion i => d.step env pid (.discardPotion i)
    | .endTurn | .endTurnWithChoices _ =>
      d.step env pid (.endPlayerTurn true)
    | .undoEndTurn => d.step env pid .undoEndPlayerTurn
  let xs := match input with | .endTurnWithChoices choices => choices | _ => []
  next.runToInput env xs

inductive ExpeditionAction where
  | enterPoint (coord : MapCoord) (resolvedRoom : RoomType)
  | chooseAncientRelic (slot : Nat) (selectedCardIds : Option (List CardInstanceId) := none)
  | chooseGrant
  | buyBlitz (slot : Nat) (kind : BlitzMerchantEntryType) (cards : Option (List Nat))
  | chooseRelicCard (slot : Option Nat)
  | chooseRelicBundle (slot : Nat)
  | chooseRelicCards (slots : List Nat)
  | enterSubroom (room : RoomType)
  /-- An already resolved room pickup; includes confirmed deck choices when required. -/
  | obtainRelic (modelId : ModelId) (selectedCardIds : Option (List CardInstanceId) := none)
  | leaveRoom
  | stockMerchant (cards : List MerchantCardOffer)
  | stockNativeMerchant (pools : StandardMerchantPools)
  | stockCharacterMerchant
  | buyMerchantCard (slot : Nat)
  | buyMerchantPotion (slot : Nat)
  | buyMerchantRelic (slot : Nat) (selected : Option (List CardInstanceId) := none)
  | removeMerchantCard (card : CardInstanceId)
  | restHeal
  | restSmith (card : CardInstanceId)
  /-- A canceled selection, distinct from confirming an invalid deck card. -/
  | cancelSmith
  | restLift
  | restDig (selectedCardIds : Option (List CardInstanceId) := none)
  | restCook (cardIds : List CardInstanceId)
  | restClone
  | restKindle
  | restEvolve
  | restRestore
  | restHatch
  | openTreasureChest
  | enterEvent (eventId : String)
  | chooseEventOption (slot : Nat) (selectedCardIds : Option (List CardInstanceId) := none)
  | crystalSphereSetTool (tool : CrystalSphereTool)
  | crystalSphereClick (x y : Nat)
  | startEncounter (encounter : ExpeditionEncounter)
  | restoreRewards (rewards : List ExpeditionReward) (resumeParent : Bool := false)
  | combatInput (input : ExpeditionCombatInput)
  | claimGold (reward : Nat) (offer : Nat := 0)
  | chooseCard (reward card : Nat) (offer : Nat := 0)
  | rerollCardReward (reward : Nat)
  | sacrificeCardReward (reward : Nat) (offer : Nat := 0) (selectedCardIds : Option (List CardInstanceId) := none)
  /-- Require a successful procurement (resolved-state API). -/
  | claimPotion (reward : Nat) (offer : Nat := 0)
  /-- Execute PotionReward.OnSelect, including non-consuming TooFull. -/
  | selectPotion (reward : Nat) (offer : Nat := 0)
  | claimRelic (reward : Nat) (offer : Nat := 0) (selectedCardIds : Option (List CardInstanceId) := none)
  | claimCardRemoval (reward : Nat) (card : CardInstanceId) (offer : Nat := 0)
  /-- Discard from a persistent slot outside combat (including while rewards are open). -/
  | discardPotion (slot : Nat)
  | skipReward (reward : Nat)
  | leaveRewards
  | enterNextAct (map : ActMap)
  /-- Enter the distinct Architect room after the final boss, as in `RunManager.EnterNextAct`. -/
  | enterFinalEvent
  /-- The Architect's only game-state-changing choice, `PROCEED`, after the resolved dialogue. -/
  | confirmVictory
  | abandon
  deriving Repr, DecidableEq

/-- Per-player room progress. In a party the map, queues, RNG set and card
    instance allocator are shared, while HP, choices, shop and rewards are local. -/
structure ExpeditionProgress where
  currentHp : Nat
  maxHp : Nat
  phase : ExpeditionPhase := .map
  tutorial : TutorialTable := {}
  escapeGoldRule : Option EscapeGoldRule := none
  parentRooms : List RoomType := []
  battle : Option Driver := none
  /-- Pending loss ends combat without Player.AfterCombatEnd clearing block. -/
  block : Nat := 0
  /-- TurnNumber remains observable on PlayerCombatState until the next combat. -/
  lastCombatTurn : Nat := 1
  encounter : Option ModelId := none
  rewards : List ExpeditionReward := []
  extraRewards : List ExpeditionReward := []
  /-- An event can supply its own shared RngOverride to a set of rerollable offers. -/
  eventRewardRng : Option Rng := none
  extraRewardSpecs : List RunRewardSpec := []
  shouldGiveRewards : Bool := true
  fixedGoldReward : Option Nat := none
  /-- Non-skippable parent rewards resume only when a nested pickup has finished. -/
  requiredRewardCurse : Option (List String) := none
  /-- CardReward.cs:203–256: a reroll remains inside the current card
      selector, unlike Skip (back) or a successful card choice. -/
  activeCardReward : Option Nat := none
  suspendedRewards : List (List ExpeditionReward × Option (List String)) := []
  /-- Native rewards use complete character pools, never caller-supplied rolls. -/
  standardRewardPools : Option StandardCombatRewardPools := none
  nativeCharacterPools : Option CharacterPoolSpec := none
  resumeParent : Bool := false
  resumeAncient : Bool := false
  resumeEvent : Option EventRoomPhase := none
  openedTreasureChest : Bool := false
  betweenBattles : PlayerChoiceSynchronizer := {}
  resumeMerchantSlot : Option Nat := none
  merchantStock : Option MerchantStock := none
  blitzShop : Option BlitzShop := none
  blitzHistory : List BlitzMerchantVisit := []
  /-- An already populated personal relic bag; `nav.grabBag` is the shared bag. -/
  personalRelicBag : Option RelicGrabBag := none
  shopRemovals : Nat := 0
  usedRestSite : Bool := false
  usedRestOptions : List RestSiteOptionKind := []
  deriving Repr, BEq

/-- Execution context for one player's out-of-combat effects. -/
structure Expedition extends ExpeditionProgress where
  nav : RunNavigationState
  actCount : Nat
  nextInstanceId : Nat := 1000
  playerSlot : Nat := 0
  companions : List Player := []
  partyControlled : Bool := false
  eventEnemies : Option (List Creature) := none
  deriving Repr, BEq

namespace Expedition

def combat (s : Expedition) : Option CombatState := s.battle.map (·.combat)

def choiceSync (s : Expedition) : PlayerChoiceSynchronizer :=
  s.battle.elim s.betweenBattles (·.sync)

def pendingCard (s : Expedition) : Option PendingCardChoice :=
  s.battle.bind fun d => d.pending.head?.map Prod.snd

protected def isCombatRoom (room : RoomType) : Bool :=
  room == .monster || room == .elite || room == .boss

protected def singlePlayer (s : Expedition) : Except String Player :=
  match s.nav.runState.players with
  | [p] => pure p
  | _ => throw "expedition requires one persistent player"

protected def checkStandardRun (s : Expedition) (allowDreadRoom := false) : Except String Unit := do
  let rs := s.nav.runState
  rs.config.validate
  unless rs.modifiers == s.nav.rules.selections.map (·.id) && rs.runModels.isEmpty && rs.badges.isEmpty &&
      (rs.dominion.isNone || (allowDreadRoom && rs.isDread)) do
    throw "unsupported run modifier for this room action"

/-- Event callbacks read the owner first, then the rest of the party. -/
def eventContext (s : Expedition) : RunState :=
  { s.nav.runState with players := s.nav.runState.players ++ s.companions }

protected def setRoom (s : Expedition) (room : RoomType) : Expedition :=
  { s with nav.runState.currentRoom := room }

protected def nativeOddsMatch (s : Expedition) : Bool :=
  let cfg := s.nav.runState.config
  cfg.validate.isOk && s.nav.rarityOdds.isScarcity == cfg.has .scarcity

/-- The ordinary room actions below do not emulate unmodeled room modifiers or unknown relics. -/
protected def standardRoomPlayer (env : EffectEnv) (s : Expedition) (room : RoomType) : Except String Player := do
  unless s.nav.runState.currentRoom == room do throw "wrong expedition room"
  let p ← s.singlePlayer
  s.checkStandardRun true
  unless p.relics.all (fun r => r.isMelted || (env.runRelic r.modelId).modeledInStandardRoom) do
    throw "unsupported relic or modifier for this room action"
  return p

/-- A permanent acquisition updates all five fields together. An input deck may
    contain original instances with IDs beyond the current allocator. -/
def deckState (s : Expedition) (p : Player) : DeckAcquisition :=
  ⟨p, s.nav.runState.gold, s.currentHp, s.maxHp, freshDeckId p.deck s.nextInstanceId⟩

def commitDeck (s : Expedition) (result : DeckAcquisition) : Expedition :=
  { s with nav.runState.players := [result.owner], nav.runState.gold := result.gold
           currentHp := result.hp, maxHp := result.maxHp, nextInstanceId := result.nextId }

end Expedition
end Sts2Model.Run
