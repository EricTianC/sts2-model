/-
  Versioned, lossless, 64-bit-safe External Trace JSON Wire Protocol (`schemaVersion = 1`).
  Aligns headless snapshots & replay events with `NetFullCombatState.cs` and
  `CombatReplayEvent.cs` for C# (.NET 9) Mod -> Lean 4 interoperability.
-/
import Lean.Data.Json
import Std.Data.HashMap
import Sts2Model.Replay.Timeline
import Sts2Model.Catalog.Powers

namespace Sts2Model.Replay

open Lean
open Sts2Model.Core
open Sts2Model.Model
open Sts2Model.Multiplayer
open Sts2Model.Sim

def traceSchemaVersion : Nat := 1

-- ============================================================================
-- Forgiving JSON Helpers & 64-bit Decimal-String Serialization
-- ============================================================================

def getFieldReq [FromJson α] (j : Json) (k : String) : Except String α := do
  let v ← j.getObjVal? k
  fromJson? v

def getFieldOpt [FromJson α] (j : Json) (k : String) : Except String (Option α) :=
  match j.getObjVal? k with
  | .error _ => .ok none
  | .ok .null => .ok none
  | .ok v => (fromJson? v).map some

def getFieldD [FromJson α] (j : Json) (k : String) (defaultVal : α) : Except String α :=
  match j.getObjVal? k with
  | .error _ => .ok defaultVal
  | .ok .null => .ok defaultVal
  | .ok v => fromJson? v

@[inline] def uInt64ToStr (u : UInt64) : String :=
  toString u.toNat

def parseUInt64Str (s : String) : Except String UInt64 :=
  match s.toNat? with
  | some n => .ok (UInt64.ofNat n)
  | none   => .error s!"Invalid UInt64 decimal string: {s}"

-- ============================================================================
-- Lossless Bidirectional Enum Codecs
-- ============================================================================

def encodeCombatSide : CombatSide → String
  | .none   => "none"
  | .player => "player"
  | .enemy  => "enemy"

def decodeCombatSide : String → Except String CombatSide
  | "none"   => .ok .none
  | "player" => .ok .player
  | "enemy"  => .ok .enemy
  | s        => .error s!"Unknown CombatSide: {s}"

def encodeCardType : CardType → String
  | .none   => "none"
  | .attack => "attack"
  | .skill  => "skill"
  | .power  => "power"
  | .status => "status"
  | .curse  => "curse"
  | .quest  => "quest"

def decodeCardType : String → Except String CardType
  | "none"   => .ok .none
  | "attack" => .ok .attack
  | "skill"  => .ok .skill
  | "power"  => .ok .power
  | "status" => .ok .status
  | "curse"  => .ok .curse
  | "quest"  => .ok .quest
  | s        => .error s!"Unknown CardType: {s}"

def encodeCardRarity : CardRarity → String
  | .none     => "none"
  | .basic    => "basic"
  | .common   => "common"
  | .uncommon => "uncommon"
  | .rare     => "rare"
  | .ancient  => "ancient"
  | .event    => "event"
  | .token    => "token"
  | .status   => "status"
  | .curse    => "curse"
  | .quest    => "quest"

def decodeCardRarity : String → Except String CardRarity
  | "none"     => .ok .none
  | "basic"    => .ok .basic
  | "common"   => .ok .common
  | "uncommon" => .ok .uncommon
  | "rare"     => .ok .rare
  | "ancient"  => .ok .ancient
  | "event"    => .ok .event
  | "token"    => .ok .token
  | "status"   => .ok .status
  | "curse"    => .ok .curse
  | "quest"    => .ok .quest
  | s          => .error s!"Unknown CardRarity: {s}"

def encodeTargetType : TargetType → String
  | .none               => "none"
  | .self               => "self"
  | .anyEnemy           => "anyEnemy"
  | .allEnemies         => "allEnemies"
  | .randomEnemy        => "randomEnemy"
  | .anyPlayer          => "anyPlayer"
  | .anyAlly            => "anyAlly"
  | .allAllies          => "allAllies"
  | .targetedNoCreature => "targetedNoCreature"
  | .osty               => "osty"

def decodeTargetType : String → Except String TargetType
  | "none"               => .ok .none
  | "self"               => .ok .self
  | "anyEnemy"           => .ok .anyEnemy
  | "allEnemies"         => .ok .allEnemies
  | "randomEnemy"        => .ok .randomEnemy
  | "anyPlayer"          => .ok .anyPlayer
  | "anyAlly"            => .ok .anyAlly
  | "allAllies"          => .ok .allAllies
  | "targetedNoCreature" => .ok .targetedNoCreature
  | "osty"               => .ok .osty
  | s                    => .error s!"Unknown TargetType: {s}"

def encodePowerType : PowerType → String
  | .none   => "none"
  | .buff   => "buff"
  | .debuff => "debuff"

def decodePowerType : String → Except String PowerType
  | "none"   => .ok .none
  | "buff"   => .ok .buff
  | "debuff" => .ok .debuff
  | s        => .error s!"Unknown PowerType: {s}"

def encodePowerStackType : PowerStackType → String
  | .none    => "none"
  | .counter => "counter"
  | .single  => "single"

def decodePowerStackType : String → Except String PowerStackType
  | "none"    => .ok .none
  | "counter" => .ok .counter
  | "single"  => .ok .single
  | s         => .error s!"Unknown PowerStackType: {s}"

def encodeRelicRarity : RelicRarity → String
  | .none     => "none"
  | .starter  => "starter"
  | .common   => "common"
  | .uncommon => "uncommon"
  | .rare     => "rare"
  | .shop     => "shop"
  | .event    => "event"
  | .ancient  => "ancient"

def decodeRelicRarity : String → Except String RelicRarity
  | "none"     => .ok .none
  | "starter"  => .ok .starter
  | "common"   => .ok .common
  | "uncommon" => .ok .uncommon
  | "rare"     => .ok .rare
  | "shop"     => .ok .shop
  | "event"    => .ok .event
  | "ancient"  => .ok .ancient
  | s          => .error s!"Unknown RelicRarity: {s}"

def encodeRoomType : RoomType → String
  | .unassigned => "unassigned"
  | .monster    => "monster"
  | .elite      => "elite"
  | .boss       => "boss"
  | .treasure   => "treasure"
  | .shop       => "shop"
  | .event      => "event"
  | .restSite   => "restSite"
  | .map        => "map"

def decodeRoomType : String → Except String RoomType
  | "unassigned" => .ok .unassigned
  | "monster"    => .ok .monster
  | "elite"      => .ok .elite
  | "boss"       => .ok .boss
  | "treasure"   => .ok .treasure
  | "shop"       => .ok .shop
  | "event"      => .ok .event
  | "restSite"   => .ok .restSite
  | "map"        => .ok .map
  | s            => .error s!"Unknown RoomType: {s}"

def encodeMapPointType : MapPointType → String
  | .unassigned => "unassigned"
  | .unknown    => "unknown"
  | .shop       => "shop"
  | .treasure   => "treasure"
  | .restSite   => "restSite"
  | .monster    => "monster"
  | .elite      => "elite"
  | .boss       => "boss"
  | .ancient    => "ancient"

def decodeMapPointType : String → Except String MapPointType
  | "unassigned" => .ok .unassigned
  | "unknown"    => .ok .unknown
  | "shop"       => .ok .shop
  | "treasure"   => .ok .treasure
  | "restSite"   => .ok .restSite
  | "monster"    => .ok .monster
  | "elite"      => .ok .elite
  | "boss"       => .ok .boss
  | "ancient"    => .ok .ancient
  | s            => .error s!"Unknown MapPointType: {s}"

def encodeCombatReplayEventType : CombatReplayEventType → String
  | .none         => "none"
  | .gameAction   => "gameAction"
  | .hookAction   => "hookAction"
  | .resumeAction => "resumeAction"
  | .playerChoice => "playerChoice"

def decodeCombatReplayEventType : String → Except String CombatReplayEventType
  | "none"         => .ok .none
  | "gameAction"   => .ok .gameAction
  | "hookAction"   => .ok .hookAction
  | "resumeAction" => .ok .resumeAction
  | "playerChoice" => .ok .playerChoice
  | s              => .error s!"Unknown CombatReplayEventType: {s}"

-- ============================================================================
-- Wire Data Transfer Objects (camelCase JSON matching C# System.Text.Json)
-- ============================================================================

structure WireModelId where
  category : String
  entry    : String
  deriving Repr, DecidableEq, Inhabited

instance : ToJson WireModelId where
  toJson m := Json.mkObj [("category", toJson m.category), ("entry", toJson m.entry)]

instance : FromJson WireModelId where
  fromJson? j := do
    let cat ← getFieldReq j "category"
    let ent ← getFieldReq j "entry"
    .ok { category := cat, entry := ent }

private instance : ToJson ImpaledArrows where
  toJson a := Json.mkObj [("slots", toJson a.slots), ("hitCounter", toJson a.hitCounter)]

private instance : FromJson ImpaledArrows where
  fromJson? j := do
    let slots ← getFieldReq j "slots"
    let hitCounter ← getFieldReq j "hitCounter"
    return ⟨slots, hitCounter⟩

structure WirePower where
  instanceId    : Nat := 0
  modelEntry    : String
  applierId     : Option Nat := none
  targetId      : Option Nat := none
  powerType     : String := "buff"
  stackType     : String := "counter"
  allowNegative : Bool := false
  amount        : Int := 0
  impaled       : Option ImpaledArrows := none
  yahTriggered  : Bool := false
  skittishTriggered : Bool := false
  lullabyTriggered : Bool := false
  darkEmbraceEtherealCount : Nat := 0
  drawsUntilTrigger : Option Nat := none
  playsUntilTrigger : Option Nat := none
  deriving Repr, DecidableEq, Inhabited

instance : ToJson WirePower where
  toJson p := Json.mkObj (
    [ ("instanceId", toJson p.instanceId)
    , ("modelEntry", toJson p.modelEntry)
    , ("powerType", toJson p.powerType)
    , ("stackType", toJson p.stackType)
    , ("allowNegative", toJson p.allowNegative)
    , ("amount", toJson p.amount) ] ++
    (p.applierId.elim [] fun applier => [("applierId", toJson applier)]) ++
    (p.targetId.elim [] fun target => [("targetId", toJson target)]) ++
    (p.impaled.elim [] fun arrows => [("impaled", toJson arrows)]) ++
    (if p.yahTriggered then [("yahTriggered", toJson true)] else []) ++
    (if p.skittishTriggered then [("skittishTriggered", toJson true)] else []) ++
    (if p.lullabyTriggered then [("lullabyTriggered", toJson true)] else []) ++
    (if p.darkEmbraceEtherealCount != 0 then [("darkEmbraceEtherealCount", toJson p.darkEmbraceEtherealCount)] else []) ++
    (p.drawsUntilTrigger.elim [] fun left => [("drawsUntilTrigger", toJson left)]) ++
    (p.playsUntilTrigger.elim [] fun left => [("playsUntilTrigger", toJson left)]))

instance : FromJson WirePower where
  fromJson? j := do
    let iid ← getFieldD j "instanceId" 0
    let ent ← getFieldReq j "modelEntry"
    let applier ← getFieldOpt j "applierId"
    let target ← getFieldOpt j "targetId"
    let pt ← getFieldD j "powerType" "buff"
    let st ← getFieldD j "stackType" "counter"
    let an ← getFieldD j "allowNegative" false
    let amt ← getFieldD j "amount" 0
    let impaled ← match getFieldOpt j "impaled" with
      | .ok state => pure state
      | .error err => if ent == "IMPALED_POWER" then throw s!"invalid Impaled state for power {iid}" else throw err
    let yah ← getFieldD j "yahTriggered" false
    let skittishTriggered ← getFieldD j "skittishTriggered" false
    let lullabyTriggered ← getFieldD j "lullabyTriggered" false
    let darkEmbraceEtherealCount ← getFieldD j "darkEmbraceEtherealCount" 0
    let drawsUntilTrigger ← getFieldOpt j "drawsUntilTrigger"
    let playsUntilTrigger ← getFieldOpt j "playsUntilTrigger"
    .ok { instanceId := iid, modelEntry := ent, applierId := applier, targetId := target, powerType := pt, stackType := st,
          allowNegative := an, amount := amt, impaled, yahTriggered := yah, skittishTriggered, lullabyTriggered,
          darkEmbraceEtherealCount, drawsUntilTrigger, playsUntilTrigger }

private def cardKeywordNames : List (String × CardKeyword) :=
  [ ("none", .none), ("exhaust", .exhaust), ("ethereal", .ethereal), ("innate", .innate)
  , ("unplayable", .unplayable), ("retain", .retain), ("sly", .sly), ("eternal", .eternal) ]

private def cardTagNames : List (String × CardTag) :=
  [ ("none", .none), ("strike", .strike), ("defend", .defend), ("minion", .minion)
  , ("ostyAttack", .ostyAttack), ("shiv", .shiv), ("wah", .wah), ("cho", .cho), ("ki", .ki), ("shoot", .shoot) ]

private def decodeCardNames (names : List (String × α))
    (kind : String) (values : List String) : Except String (List α) :=
  values.mapM fun name =>
    match names.lookup name with
    | some value => .ok value
    | none => .error s!"unknown card {kind}: {name}"

structure WireLocalCost where
  amount : Int
  «type» : String := "none"
  endOfTurn : Bool := false
  whenPlayed : Bool := false
  reduceOnly : Bool := false
  deriving Repr, DecidableEq, Inhabited, ToJson

instance : FromJson WireLocalCost where
  fromJson? j := do
    let amount ← getFieldReq j "amount"
    let kind ← getFieldD j "type" "none"
    let endOfTurn ← getFieldD j "endOfTurn" false
    let whenPlayed ← getFieldD j "whenPlayed" false
    let reduceOnly ← getFieldD j "reduceOnly" false
    pure ⟨amount, kind, endOfTurn, whenPlayed, reduceOnly⟩

structure WireStarCost where
  cost : Nat
  endOfTurn : Bool := false
  whenPlayed : Bool := false
  deriving Repr, DecidableEq, Inhabited, ToJson

instance : FromJson WireStarCost where
  fromJson? j := do
    let cost ← getFieldReq j "cost"
    let endOfTurn ← getFieldD j "endOfTurn" false
    let whenPlayed ← getFieldD j "whenPlayed" false
    pure ⟨cost, endOfTurn, whenPlayed⟩

/-- Behavior-bearing enchantment state supported by the v1 snapshot. -/
structure WireEnchantment where
  modelEntry : String
  amount : Int := 0
  momentumDamage : Int := 0
  disabled : Bool := false
  deriving Repr, DecidableEq, Inhabited

instance : ToJson WireEnchantment where
  toJson e := Json.mkObj ([("modelEntry", toJson e.modelEntry)] ++
    (if e.amount != 0 then [("amount", toJson e.amount)] else []) ++
    (if e.momentumDamage != 0 then [("momentumDamage", toJson e.momentumDamage)] else []) ++
    (if e.disabled then [("disabled", toJson true)] else []))

instance : FromJson WireEnchantment where
  fromJson? j := do
    let modelEntry ← getFieldReq j "modelEntry"
    let amount ← getFieldD j "amount" 0
    let momentumDamage ← getFieldD j "momentumDamage" 0
    let disabled ← getFieldD j "disabled" false
    return { modelEntry, amount, momentumDamage, disabled }

private def isReplayEnchantment (entry : String) : Bool :=
  entry == "GLAM" || entry == "SPIRAL"

private def isModeledWireEnchantment (entry : String) : Bool :=
  isReplayEnchantment entry ||
    entry == "SLUMBERING_ESSENCE" || entry == "ADROIT" || entry == "SHARP" || entry == "NIMBLE" || entry == "INSTINCT"
    || entry == "CORRUPTED" || entry == "MOMENTUM" || entry == "VIGOROUS"
    || entry == "SWIFT" || entry == "SOWN" || entry == "GOOPY"

structure WireCard where
  instanceId   : Nat
  modelEntry   : String
  ownerId      : Nat := 1
  deckVersionId : Option Nat := none
  deckVersionKnown : Bool := false
  cardType     : String := "attack"
  rarity       : String := "common"
  targetType   : String := "anyEnemy"
  baseCost     : Int := 1
  costsX       : Bool := false
  canonicalCost : Option Int := none
  energyCostModifiers : List WireLocalCost := []
  temporaryStarCosts : List WireStarCost := []
  starCost     : Int := 0
  starCostX    : Bool := false
  upgradeLevel : Nat := 0
  baseReplayCount : Int := 0
  extraReplayThisTurn : Int := 0
  enchantment : Option WireEnchantment := none
  baseDamage   : Int := 0
  baseBlock    : Int := 0
  florescenceExhausted : Option Nat := none
  gainsBlock   : Bool := false
  singleTurnSly : Bool := false
  keywords     : List String := []
  tags         : List String := []
  deriving Repr, DecidableEq, Inhabited

instance : ToJson WireCard where
  toJson c := Json.mkObj (
    [ ("instanceId", toJson c.instanceId)
    , ("modelEntry", toJson c.modelEntry)
    , ("ownerId", toJson c.ownerId)
    , ("cardType", toJson c.cardType)
    , ("rarity", toJson c.rarity)
    , ("targetType", toJson c.targetType)
    , ("baseCost", toJson c.baseCost)
    , ("costsX", toJson c.costsX)
    , ("starCost", toJson c.starCost)
    , ("upgradeLevel", toJson c.upgradeLevel)
    , ("baseDamage", toJson c.baseDamage)
    , ("baseBlock", toJson c.baseBlock)
    , ("gainsBlock", toJson c.gainsBlock) ] ++
    (c.florescenceExhausted.toList.map fun count => ("florescenceExhausted", toJson count)) ++
    (if c.deckVersionKnown || c.deckVersionId.isSome then [("deckVersionId", toJson c.deckVersionId)] else []) ++
    (c.canonicalCost.toList.map fun cost => ("canonicalCost", toJson cost)) ++
    (if c.energyCostModifiers.isEmpty then [] else [("energyCostModifiers", toJson c.energyCostModifiers)]) ++
    (if c.temporaryStarCosts.isEmpty then [] else [("temporaryStarCosts", toJson c.temporaryStarCosts)]) ++
    (if c.starCostX then [("starCostX", toJson true)] else []) ++
    (if c.singleTurnSly then [("singleTurnSly", toJson true)] else []) ++
    (if c.baseReplayCount != 0 then [("baseReplayCount", toJson c.baseReplayCount)] else []) ++
    (if c.extraReplayThisTurn != 0 then [("extraReplayThisTurn", toJson c.extraReplayThisTurn)] else []) ++
    (c.enchantment.toList.map fun e =>
      (if isReplayEnchantment e.modelEntry then "replayEnchantment" else "enchantment", toJson e)) ++
    (if c.keywords.isEmpty then [] else [("keywords", toJson c.keywords)]) ++
    (if c.tags.isEmpty then [] else [("tags", toJson c.tags)]))

instance : FromJson WireCard where
  fromJson? j := do
    let iid ← getFieldReq j "instanceId"
    let ent ← getFieldReq j "modelEntry"
    let oid ← getFieldD j "ownerId" 1
    let deckVersionId ← getFieldOpt j "deckVersionId"
    let deckVersionKnown := (j.getObjVal? "deckVersionId").isOk
    let ct ← getFieldD j "cardType" "attack"
    let rar ← getFieldD j "rarity" "common"
    let tt ← getFieldD j "targetType" "anyEnemy"
    let bc ← getFieldD j "baseCost" 1
    let cx ← getFieldD j "costsX" false
    let canonical ← getFieldOpt j "canonicalCost"
    let energyModifiers ← getFieldD j "energyCostModifiers" []
    let starModifiers ← getFieldD j "temporaryStarCosts" []
    let sc ← getFieldD j "starCost" 0
    let sx ← getFieldD j "starCostX" false
    let upg ← getFieldD j "upgradeLevel" 0
    let bd ← getFieldD j "baseDamage" 0
    let bb ← getFieldD j "baseBlock" 0
    let florescenceExhausted ← getFieldOpt j "florescenceExhausted"
    let gb ← getFieldD j "gainsBlock" false
    let singleTurnSly ← getFieldD j "singleTurnSly" false
    let baseReplayCount ← getFieldD j "baseReplayCount" 0
    let extraReplayThisTurn ← getFieldD j "extraReplayThisTurn" 0
    let general : Option WireEnchantment ← getFieldOpt j "enchantment"
    let legacy : Option WireEnchantment ← getFieldOpt j "replayEnchantment"
    if general.isSome && legacy.isSome then throw "card has both enchantment and replayEnchantment"
    if let some e := legacy then
      unless isReplayEnchantment e.modelEntry do throw s!"unsupported replay enchantment: {e.modelEntry}"
    let enchantment := general.orElse (fun _ => legacy)
    let kw ← getFieldD j "keywords" []
    let tags ← getFieldD j "tags" []
    .ok { instanceId := iid, modelEntry := ent, ownerId := oid, cardType := ct
        , deckVersionId, deckVersionKnown
        , rarity := rar, targetType := tt, baseCost := bc, costsX := cx
        , canonicalCost := canonical, energyCostModifiers := energyModifiers, temporaryStarCosts := starModifiers
        , starCost := sc, starCostX := sx, upgradeLevel := upg, baseDamage := bd, baseBlock := bb, gainsBlock := gb
        , baseReplayCount, extraReplayThisTurn, enchantment
        , florescenceExhausted, singleTurnSly, keywords := kw, tags }

structure WireRelic where
  modelEntry : String
  rarity     : String := "common"
  isMelted   : Bool := false
  counter    : Int := -1
  jossPaperEtherealCount : Nat := 0
  pocketwatchPlayedLastTurn : Nat := 0
  attackToDoubleCardId : Option Nat := none
  treasureRoomsEntered : Nat := 0
  deriving Repr, DecidableEq, Inhabited

instance : ToJson WireRelic where
  toJson r := Json.mkObj (
    [("modelEntry", toJson r.modelEntry), ("rarity", toJson r.rarity)] ++
    (if r.isMelted then [("isMelted", toJson true)] else []) ++
    (if r.counter != -1 then [("counter", toJson r.counter)] else []) ++
    (if r.jossPaperEtherealCount != 0 then [("jossPaperEtherealCount", toJson r.jossPaperEtherealCount)] else []) ++
    (if r.pocketwatchPlayedLastTurn != 0 then [("pocketwatchPlayedLastTurn", toJson r.pocketwatchPlayedLastTurn)] else []) ++
    (if r.treasureRoomsEntered != 0 then [("treasureRoomsEntered", toJson r.treasureRoomsEntered)] else []) ++
    (r.attackToDoubleCardId.elim [] fun id => [("attackToDoubleCardId", toJson id)]))

instance : FromJson WireRelic where
  fromJson? j := do
    let ent ← getFieldReq j "modelEntry"
    let rar ← getFieldD j "rarity" "common"
    let melted ← getFieldD j "isMelted" false
    let counter ← getFieldD j "counter" (-1 : Int)
    let jossPaperEtherealCount ← getFieldD j "jossPaperEtherealCount" 0
    let pocketwatchPlayedLastTurn ← getFieldD j "pocketwatchPlayedLastTurn" 0
    let treasureRoomsEntered ← getFieldD j "treasureRoomsEntered" 0
    let attackToDoubleCardId ← getFieldOpt j "attackToDoubleCardId"
    .ok { modelEntry := ent, rarity := rar, isMelted := melted, counter, jossPaperEtherealCount, pocketwatchPlayedLastTurn,
          attackToDoubleCardId, treasureRoomsEntered }

structure WirePotion where
  modelEntry : Option String := none
  deriving Repr, DecidableEq, Inhabited

instance : ToJson WirePotion where
  toJson p := Json.mkObj [("modelEntry", toJson p.modelEntry)]

instance : FromJson WirePotion where
  fromJson? j := do
    let ent ← getFieldOpt j "modelEntry"
    .ok { modelEntry := ent }

structure WireCreature where
  id              : Nat
  modelEntry      : String
  modelCategory   : String := "MONSTER"
  side            : String := "enemy"
  playerId        : Option Nat := none
  petOwnerId      : Option Nat := none
  currentHp       : Nat
  maxHp           : Nat
  block           : Nat := 0
  powers          : List WirePower := []
  monsterMoveId   : Option String := none
  monsterStateLog : List String := []
  monsterNextMoveId : Option String := none
  monsterStunFollowUp : Option String := none
  monsterEscalation : Option Nat := none
  deriving Repr, DecidableEq, Inhabited

instance : ToJson WireCreature where
  toJson c := Json.mkObj <|
    [ ("id", toJson c.id)
    , ("modelEntry", toJson c.modelEntry)
    , ("modelCategory", toJson c.modelCategory)
    , ("side", toJson c.side)
    , ("playerId", toJson c.playerId)
    , ("currentHp", toJson c.currentHp)
    , ("maxHp", toJson c.maxHp)
    , ("block", toJson c.block)
    , ("powers", toJson c.powers)
    , ("monsterMoveId", toJson c.monsterMoveId)
    , ("monsterStateLog", toJson c.monsterStateLog)
    , ("petOwnerId", toJson c.petOwnerId) ]
    ++ (c.monsterNextMoveId.toList.map fun mv => ("monsterNextMoveId", toJson mv))
    ++ (c.monsterStunFollowUp.toList.map fun mv => ("monsterStunFollowUp", toJson mv))
    ++ (c.monsterEscalation.toList.map fun n => ("monsterEscalation", toJson n))

instance : FromJson WireCreature where
  fromJson? j := do
    let cid ← getFieldReq j "id"
    let ent ← getFieldReq j "modelEntry"
    let cat ← getFieldD j "modelCategory" "MONSTER"
    let sd ← getFieldD j "side" "enemy"
    let pid ← getFieldOpt j "playerId"
    let petOwner ← getFieldOpt j "petOwnerId"
    let hp ← getFieldReq j "currentHp"
    let mhp ← getFieldReq j "maxHp"
    let blk ← getFieldD j "block" 0
    let pows ← getFieldD j "powers" []
    let mm ← getFieldOpt j "monsterMoveId"
    let mlog ← getFieldD j "monsterStateLog" []
    let next ← getFieldOpt j "monsterNextMoveId"
    let recover ← getFieldOpt j "monsterStunFollowUp"
    let escalation ← getFieldOpt j "monsterEscalation"
    .ok { id := cid, modelEntry := ent, modelCategory := cat, side := sd, playerId := pid
        , currentHp := hp, maxHp := mhp, block := blk, powers := pows
        , petOwnerId := petOwner
        , monsterMoveId := mm, monsterStateLog := mlog
        , monsterNextMoveId := next, monsterStunFollowUp := recover, monsterEscalation := escalation }

structure WireArrowSlot where
  status : String
  destroyAfterImpaled : Bool
  deriving Repr, DecidableEq, Inhabited, ToJson, FromJson

structure WirePlayer where
  playerId       : Nat
  creatureId     : Nat
  characterEntry : String := "IRONCLAD"
  energy         : Nat := 3
  baseMaxEnergy  : Nat := 3
  stars          : Nat := 0
  turnNumber     : Nat := 1
  hand           : List WireCard := []
  draw           : List WireCard := []
  discard        : List WireCard := []
  exhaust        : List WireCard := []
  deck           : List WireCard := []
  relics         : List WireRelic := []
  potions        : List WirePotion := []
  arrows         : List WireArrowSlot := []
  deriving Repr, DecidableEq, Inhabited

instance : ToJson WirePlayer where
  toJson p := Json.mkObj (
    [ ("playerId", toJson p.playerId)
    , ("creatureId", toJson p.creatureId)
    , ("characterEntry", toJson p.characterEntry)
    , ("energy", toJson p.energy)
    , ("baseMaxEnergy", toJson p.baseMaxEnergy)
    , ("stars", toJson p.stars)
    , ("turnNumber", toJson p.turnNumber)
    , ("hand", toJson p.hand)
    , ("draw", toJson p.draw)
    , ("discard", toJson p.discard)
    , ("exhaust", toJson p.exhaust)
    , ("relics", toJson p.relics)
    , ("potions", toJson p.potions) ] ++
    (if p.deck.isEmpty then [] else [("deck", toJson p.deck)]) ++
    (if p.arrows.isEmpty then [] else [("arrows", toJson p.arrows)]))

instance : FromJson WirePlayer where
  fromJson? j := do
    let pid ← getFieldReq j "playerId"
    let cid ← getFieldReq j "creatureId"
    let ch ← getFieldD j "characterEntry" "IRONCLAD"
    let eng ← getFieldD j "energy" 3
    let bme ← getFieldD j "baseMaxEnergy" 3
    let strs ← getFieldD j "stars" 0
    let tn ← getFieldD j "turnNumber" 1
    let hd ← getFieldD j "hand" []
    let dr ← getFieldD j "draw" []
    let ds ← getFieldD j "discard" []
    let ex ← getFieldD j "exhaust" []
    let deck ← getFieldD j "deck" []
    let rel ← getFieldD j "relics" []
    let pot ← getFieldD j "potions" []
    let arrows ← getFieldD j "arrows" []
    .ok { playerId := pid, creatureId := cid, characterEntry := ch
        , energy := eng, baseMaxEnergy := bme, stars := strs, turnNumber := tn
        , hand := hd, draw := dr, discard := ds, exhaust := ex, deck, relics := rel, potions := pot, arrows }

structure WireRng where
  counter : Nat := 0
  s0      : String := ""
  s1      : String := ""
  s2      : String := ""
  s3      : String := ""
  seed    : Option String := none
  deriving Repr, DecidableEq, Inhabited

instance : ToJson WireRng where
  toJson r := Json.mkObj
    [ ("counter", toJson r.counter)
    , ("s0", toJson r.s0)
    , ("s1", toJson r.s1)
    , ("s2", toJson r.s2)
    , ("s3", toJson r.s3)
    , ("seed", toJson r.seed) ]

instance : FromJson WireRng where
  fromJson? j := do
    let cnt ← getFieldD j "counter" 0
    let s0 ← getFieldD j "s0" ""
    let s1 ← getFieldD j "s1" ""
    let s2 ← getFieldD j "s2" ""
    let s3 ← getFieldD j "s3" ""
    let sd ← getFieldOpt j "seed"
    .ok { counter := cnt, s0 := s0, s1 := s1, s2 := s2, s3 := s3, seed := sd }

structure WireCombatSnapshot where
  combatId       : Nat := 1
  roundNumber    : Nat := 1
  currentSide    : String := "player"
  isInProgress   : Bool := true
  isEnding       : Bool := false
  nextInstanceId : Nat := 1000
  ascensionLevel : Option Nat := none
  rng            : WireRng := {}
  combatEnergyCostsRng : Option WireRng := none
  combatCardSelectionRng : Option WireRng := none
  allies         : List WireCreature := []
  enemies        : List WireCreature := []
  escapedCreatures : List WireCreature := []
  players        : List WirePlayer := []
  /-- Opt-in assertion that the trace omits no combat history before its initial snapshot. -/
  historyStartsAtCombatStart : Bool := false
  deriving Repr, DecidableEq, Inhabited

instance : ToJson WireCombatSnapshot where
  toJson c := Json.mkObj (
    [ ("combatId", toJson c.combatId)
    , ("roundNumber", toJson c.roundNumber)
    , ("currentSide", toJson c.currentSide)
    , ("isInProgress", toJson c.isInProgress)
    , ("isEnding", toJson c.isEnding)
    , ("nextInstanceId", toJson c.nextInstanceId)
    , ("ascensionLevel", toJson c.ascensionLevel)
    , ("rng", toJson c.rng)
    , ("allies", toJson c.allies)
    , ("enemies", toJson c.enemies)
    , ("players", toJson c.players) ] ++
    (c.combatEnergyCostsRng.elim [] fun rng => [("combatEnergyCostsRng", toJson rng)]) ++
    (c.combatCardSelectionRng.elim [] fun rng => [("combatCardSelectionRng", toJson rng)]) ++
    (if c.escapedCreatures.isEmpty then [] else [("escapedCreatures", toJson c.escapedCreatures)]) ++
    (if c.historyStartsAtCombatStart then [("historyStartsAtCombatStart", toJson true)] else []))

instance : FromJson WireCombatSnapshot where
  fromJson? j := do
    let cid ← getFieldD j "combatId" 1
    let rn ← getFieldD j "roundNumber" 1
    let cs ← getFieldD j "currentSide" "player"
    let ip ← getFieldD j "isInProgress" true
    let ie ← getFieldD j "isEnding" false
    let nid ← getFieldD j "nextInstanceId" 1000
    let asc ← getFieldOpt j "ascensionLevel"
    let rng ← getFieldD j "rng" {}
    let combatEnergyCostsRng ← getFieldOpt j "combatEnergyCostsRng"
    let combatCardSelectionRng ← getFieldOpt j "combatCardSelectionRng"
    let al ← getFieldD j "allies" []
    let en ← getFieldD j "enemies" []
    let escaped ← getFieldD j "escapedCreatures" []
    let pl ← getFieldD j "players" []
    let historyStartsAtCombatStart ← getFieldD j "historyStartsAtCombatStart" false
    .ok { combatId := cid, roundNumber := rn, currentSide := cs, isInProgress := ip
        , isEnding := ie, nextInstanceId := nid, ascensionLevel := asc
        , rng := rng, combatEnergyCostsRng, allies := al, enemies := en, escapedCreatures := escaped, players := pl
        , combatCardSelectionRng
        , historyStartsAtCombatStart }

structure WireRunSnapshot where
  runSeed         : String := "0"
  currentActIndex : Nat := 0
  ascensionLevel  : Nat := 0
  gold            : Nat := 99
  totalFloors     : Nat := 0
  currentRoom     : String := "unassigned"
  deriving Repr, DecidableEq, Inhabited

instance : ToJson WireRunSnapshot where
  toJson r := Json.mkObj
    [ ("runSeed", toJson r.runSeed)
    , ("currentActIndex", toJson r.currentActIndex)
    , ("ascensionLevel", toJson r.ascensionLevel)
    , ("gold", toJson r.gold)
    , ("totalFloors", toJson r.totalFloors)
    , ("currentRoom", toJson r.currentRoom) ]

instance : FromJson WireRunSnapshot where
  fromJson? j := do
    let rs ← getFieldD j "runSeed" "0"
    let act ← getFieldD j "currentActIndex" 0
    let asc ← getFieldD j "ascensionLevel" 0
    let g ← getFieldD j "gold" 99
    let fl ← getFieldD j "totalFloors" 0
    let rm ← getFieldD j "currentRoom" "unassigned"
    .ok { runSeed := rs, currentActIndex := act, ascensionLevel := asc
        , gold := g, totalFloors := fl, currentRoom := rm }

structure WireInitialState where
  run            : WireRunSnapshot := {}
  combat         : Option WireCombatSnapshot := none
  playerIds      : List Nat := [1]
  nextActionId   : Nat := 0
  nextHookId     : Nat := 0
  nextChecksumId : Nat := 0
  isInCombat     : Bool := true
  canceledCount  : Nat := 0
  deriving Repr, DecidableEq, Inhabited

instance : ToJson WireInitialState where
  toJson s := Json.mkObj
    [ ("run", toJson s.run)
    , ("combat", toJson s.combat)
    , ("playerIds", toJson s.playerIds)
    , ("nextActionId", toJson s.nextActionId)
    , ("nextHookId", toJson s.nextHookId)
    , ("nextChecksumId", toJson s.nextChecksumId)
    , ("isInCombat", toJson s.isInCombat)
    , ("canceledCount", toJson s.canceledCount) ]

instance : FromJson WireInitialState where
  fromJson? j := do
    let run ← getFieldD j "run" {}
    let cmb ← getFieldOpt j "combat"
    let pids ← getFieldD j "playerIds" [1]
    let na ← getFieldD j "nextActionId" 0
    let nh ← getFieldD j "nextHookId" 0
    let nc ← getFieldD j "nextChecksumId" 0
    let ic ← getFieldD j "isInCombat" true
    let cc ← getFieldD j "canceledCount" 0
    .ok { run := run, combat := cmb, playerIds := pids, nextActionId := na
        , nextHookId := nh, nextChecksumId := nc, isInCombat := ic, canceledCount := cc }

structure WireChoiceResult where
  «type»     : String
  ids        : List Nat := []
  creatureId : Option Nat := none
  index      : Option Nat := none
  deriving Repr, DecidableEq, Inhabited

instance : ToJson WireChoiceResult where
  toJson c := Json.mkObj
    [ ("type", toJson c.«type»)
    , ("ids", toJson c.ids)
    , ("creatureId", toJson c.creatureId)
    , ("index", toJson c.index) ]

instance : FromJson WireChoiceResult where
  fromJson? j := do
    let t ← getFieldReq j "type"
    let ids ← getFieldD j "ids" []
    let cid ← getFieldOpt j "creatureId"
    let idx ← getFieldOpt j "index"
    .ok { «type» := t, ids := ids, creatureId := cid, index := idx }

structure WireActionPayload where
  «type»     : String
  cardId     : Option Nat := none
  targetId   : Option Nat := none
  slotIdx    : Option Nat := none
  canBackOut : Bool := true
  hookId     : Option Nat := none
  row        : Option Nat := none
  col        : Option Nat := none
  relicId    : Option WireModelId := none
  deriving Repr, DecidableEq, Inhabited

instance : ToJson WireActionPayload where
  toJson p := Json.mkObj
    [ ("type", toJson p.«type»)
    , ("cardId", toJson p.cardId)
    , ("targetId", toJson p.targetId)
    , ("slotIdx", toJson p.slotIdx)
    , ("canBackOut", toJson p.canBackOut)
    , ("hookId", toJson p.hookId)
    , ("row", toJson p.row)
    , ("col", toJson p.col)
    , ("relicId", toJson p.relicId) ]

instance : FromJson WireActionPayload where
  fromJson? j := do
    let t ← getFieldReq j "type"
    let cid ← getFieldOpt j "cardId"
    let tid ← getFieldOpt j "targetId"
    let si ← getFieldOpt j "slotIdx"
    let cbo ← getFieldD j "canBackOut" true
    let hid ← getFieldOpt j "hookId"
    let r ← getFieldOpt j "row"
    let c ← getFieldOpt j "col"
    let rid ← getFieldOpt j "relicId"
    .ok { «type» := t, cardId := cid, targetId := tid, slotIdx := si
        , canBackOut := cbo, hookId := hid, row := r, col := c, relicId := rid }

structure WireCombatReplayEvent where
  eventType    : String
  playerId     : Option Nat := none
  payload      : Option WireActionPayload := none
  hookId       : Option Nat := none
  actionId     : Option Nat := none
  choiceId     : Option Nat := none
  choiceResult : Option WireChoiceResult := none
  deriving Repr, DecidableEq, Inhabited

instance : ToJson WireCombatReplayEvent where
  toJson e := Json.mkObj
    [ ("eventType", toJson e.eventType)
    , ("playerId", toJson e.playerId)
    , ("payload", toJson e.payload)
    , ("hookId", toJson e.hookId)
    , ("actionId", toJson e.actionId)
    , ("choiceId", toJson e.choiceId)
    , ("choiceResult", toJson e.choiceResult) ]

instance : FromJson WireCombatReplayEvent where
  fromJson? j := do
    let et ← getFieldReq j "eventType"
    let pid ← getFieldOpt j "playerId"
    let pl ← getFieldOpt j "payload"
    let hid ← getFieldOpt j "hookId"
    let aid ← getFieldOpt j "actionId"
    let cid ← getFieldOpt j "choiceId"
    let cr ← getFieldOpt j "choiceResult"
    .ok { eventType := et, playerId := pid, payload := pl, hookId := hid
        , actionId := aid, choiceId := cid, choiceResult := cr }

structure WireOutOfCombatSyncEvent where
  «type»    : String
  row       : Nat := 0
  col       : Nat := 0
  pointType : Option String := none
  roomType  : Option String := none
  optionKey : Option String := none
  goldDelta : Int := 0
  hpDelta   : Int := 0
  cardModel : Option WireModelId := none
  goldCost  : Nat := 0
  healAmt   : Nat := 0
  goldGain  : Nat := 0
  relicId   : Option WireModelId := none
  rarity    : String := "common"
  deriving Repr, DecidableEq, Inhabited

instance : ToJson WireOutOfCombatSyncEvent where
  toJson e := Json.mkObj
    [ ("type", toJson e.«type»)
    , ("row", toJson e.row)
    , ("col", toJson e.col)
    , ("pointType", toJson e.pointType)
    , ("roomType", toJson e.roomType)
    , ("optionKey", toJson e.optionKey)
    , ("goldDelta", toJson e.goldDelta)
    , ("hpDelta", toJson e.hpDelta)
    , ("cardModel", toJson e.cardModel)
    , ("goldCost", toJson e.goldCost)
    , ("healAmt", toJson e.healAmt)
    , ("goldGain", toJson e.goldGain)
    , ("relicId", toJson e.relicId)
    , ("rarity", toJson e.rarity) ]

instance : FromJson WireOutOfCombatSyncEvent where
  fromJson? j := do
    let t ← getFieldReq j "type"
    let r ← getFieldD j "row" 0
    let c ← getFieldD j "col" 0
    let pt ← getFieldOpt j "pointType"
    let rt ← getFieldOpt j "roomType"
    let ok ← getFieldOpt j "optionKey"
    let gd ← getFieldD j "goldDelta" 0
    let hd ← getFieldD j "hpDelta" 0
    let cm ← getFieldOpt j "cardModel"
    let gc ← getFieldD j "goldCost" 0
    let ha ← getFieldD j "healAmt" 0
    let gg ← getFieldD j "goldGain" 0
    let rid ← getFieldOpt j "relicId"
    let rar ← getFieldD j "rarity" "common"
    .ok { «type» := t, row := r, col := c, pointType := pt, roomType := rt
        , optionKey := ok, goldDelta := gd, hpDelta := hd, cardModel := cm
        , goldCost := gc, healAmt := ha, goldGain := gg, relicId := rid, rarity := rar }

structure WireIdDelta where
  id    : Nat
  delta : Int
  deriving Repr, DecidableEq, Inhabited

instance : ToJson WireIdDelta where
  toJson d := Json.mkObj [("id", toJson d.id), ("delta", toJson d.delta)]

instance : FromJson WireIdDelta where
  fromJson? j := do
    let i ← getFieldReq j "id"
    let d ← getFieldReq j "delta"
    .ok { id := i, delta := d }

structure WirePowerDelta where
  creatureId : Nat
  category   : String := "POWER"
  entry      : String
  delta      : Int
  deriving Repr, DecidableEq, Inhabited

instance : ToJson WirePowerDelta where
  toJson d := Json.mkObj
    [ ("creatureId", toJson d.creatureId)
    , ("category", toJson d.category)
    , ("entry", toJson d.entry)
    , ("delta", toJson d.delta) ]

instance : FromJson WirePowerDelta where
  fromJson? j := do
    let cid ← getFieldReq j "creatureId"
    let cat ← getFieldD j "category" "POWER"
    let ent ← getFieldReq j "entry"
    let dlt ← getFieldReq j "delta"
    .ok { creatureId := cid, category := cat, entry := ent, delta := dlt }

structure WireOpaqueDelta where
  label        : String := "opaque"
  hpDeltas     : List WireIdDelta := []
  blockDeltas  : List WireIdDelta := []
  powerDeltas  : List WirePowerDelta := []
  energyDeltas : List WireIdDelta := []
  starsDeltas  : List WireIdDelta := []
  deriving Repr, DecidableEq, Inhabited

instance : ToJson WireOpaqueDelta where
  toJson o := Json.mkObj
    [ ("label", toJson o.label)
    , ("hpDeltas", toJson o.hpDeltas)
    , ("blockDeltas", toJson o.blockDeltas)
    , ("powerDeltas", toJson o.powerDeltas)
    , ("energyDeltas", toJson o.energyDeltas)
    , ("starsDeltas", toJson o.starsDeltas) ]

instance : FromJson WireOpaqueDelta where
  fromJson? j := do
    let lbl ← getFieldD j "label" "opaque"
    let hp ← getFieldD j "hpDeltas" []
    let blk ← getFieldD j "blockDeltas" []
    let pow ← getFieldD j "powerDeltas" []
    let eng ← getFieldD j "energyDeltas" []
    let str ← getFieldD j "starsDeltas" []
    .ok { label := lbl, hpDeltas := hp, blockDeltas := blk, powerDeltas := pow
        , energyDeltas := eng, starsDeltas := str }

structure WireTimelineEvent where
  seqIdx                : Nat
  actIndex              : Nat := 0
  floor                 : Nat := 1
  roundNumber           : Nat := 1
  actorPlayerId         : Nat := 1
  kind                  : String
  combat                : Option WireCombatReplayEvent := none
  pauseActionId         : Option Nat := none
  cancelPlayCardActions : Bool := false
  runSync               : Option WireOutOfCombatSyncEvent := none
  opaqueDelta           : Option WireOpaqueDelta := none
  deriving Repr, DecidableEq, Inhabited

instance : ToJson WireTimelineEvent where
  toJson e := Json.mkObj
    [ ("seqIdx", toJson e.seqIdx)
    , ("actIndex", toJson e.actIndex)
    , ("floor", toJson e.floor)
    , ("roundNumber", toJson e.roundNumber)
    , ("actorPlayerId", toJson e.actorPlayerId)
    , ("kind", toJson e.kind)
    , ("combat", toJson e.combat)
    , ("pauseActionId", toJson e.pauseActionId)
    , ("cancelPlayCardActions", toJson e.cancelPlayCardActions)
    , ("runSync", toJson e.runSync)
    , ("opaque", toJson e.opaqueDelta) ]

instance : FromJson WireTimelineEvent where
  fromJson? j := do
    let si ← getFieldReq j "seqIdx"
    let act ← getFieldD j "actIndex" 0
    let fl ← getFieldD j "floor" 1
    let rn ← getFieldD j "roundNumber" 1
    let ap ← getFieldD j "actorPlayerId" 1
    let k ← getFieldReq j "kind"
    let cmb ← getFieldOpt j "combat"
    let pai ← getFieldOpt j "pauseActionId"
    let cpc ← getFieldD j "cancelPlayCardActions" false
    let rs ← getFieldOpt j "runSync"
    let opq ← getFieldOpt j "opaque"
    .ok { seqIdx := si, actIndex := act, floor := fl, roundNumber := rn
        , actorPlayerId := ap, kind := k, combat := cmb, pauseActionId := pai
        , cancelPlayCardActions := cpc, runSync := rs, opaqueDelta := opq }

structure WireChecksumEntry where
  eventIndex : Nat
  checksum   : String
  deriving Repr, DecidableEq, Inhabited

instance : ToJson WireChecksumEntry where
  toJson c := Json.mkObj [("eventIndex", toJson c.eventIndex), ("checksum", toJson c.checksum)]

instance : FromJson WireChecksumEntry where
  fromJson? j := do
    let idx ← getFieldReq j "eventIndex"
    let cs ← getFieldReq j "checksum"
    .ok { eventIndex := idx, checksum := cs }

structure WireTraceBundle where
  schemaVersion     : Nat := traceSchemaVersion
  viewerPlayerId    : Nat := 1
  keyframeStride    : Nat := 2
  initialState      : WireInitialState
  events            : List WireTimelineEvent := []
  expectedChecksums : List WireChecksumEntry := []
  deriving Repr, DecidableEq, Inhabited

instance : ToJson WireTraceBundle where
  toJson b := Json.mkObj
    [ ("schemaVersion", toJson b.schemaVersion)
    , ("viewerPlayerId", toJson b.viewerPlayerId)
    , ("keyframeStride", toJson b.keyframeStride)
    , ("initialState", toJson b.initialState)
    , ("events", toJson b.events)
    , ("expectedChecksums", toJson b.expectedChecksums) ]

instance : FromJson WireTraceBundle where
  fromJson? j := do
    let sv ← getFieldD j "schemaVersion" traceSchemaVersion
    let vp ← getFieldD j "viewerPlayerId" 1
    let ks ← getFieldD j "keyframeStride" 2
    let init ← getFieldReq j "initialState"
    let evs ← getFieldD j "events" []
    let cs ← getFieldD j "expectedChecksums" []
    .ok { schemaVersion := sv, viewerPlayerId := vp, keyframeStride := ks
        , initialState := init, events := evs, expectedChecksums := cs }

-- ============================================================================
-- Pure Algebraic Encoders & Decoders
-- ============================================================================

def encodeModelId (m : ModelId) : WireModelId :=
  { category := m.category, entry := m.entry }

def decodeModelId (w : WireModelId) : ModelId :=
  { category := w.category, entry := w.entry }

def encodeChoiceResult : ChoiceResult → WireChoiceResult
  | .cards ids   => { «type» := "cards", ids := ids }
  | .creature c  => { «type» := "creature", creatureId := some c }
  | .index idx   => { «type» := "index", index := some idx }
  | .skipped     => { «type» := "skipped" }

def decodeChoiceResult (w : WireChoiceResult) : Except String ChoiceResult :=
  match w.«type» with
  | "cards"    => .ok (.cards w.ids)
  | "creature" =>
      match w.creatureId with
      | some cid => .ok (.creature cid)
      | none     => .error "ChoiceResult 'creature' missing creatureId"
  | "index"    =>
      match w.index with
      | some idx => .ok (.index idx)
      | none     => .error "ChoiceResult 'index' missing index"
  | "skipped"  => .ok .skipped
  | t          => .error s!"Unknown ChoiceResult type: {t}"

def encodeActionPayload : ReplayActionPayload → WireActionPayload
  | .playCard cid tid          => { «type» := "playCard", cardId := some cid, targetId := tid }
  | .usePotion slot tid        => { «type» := "usePotion", slotIdx := some slot, targetId := tid }
  | .discardPotion slot        => { «type» := "discardPotion", slotIdx := some slot }
  | .endPlayerTurn cbo         => { «type» := "endPlayerTurn", canBackOut := cbo }
  | .undoEndPlayerTurn         => { «type» := "undoEndPlayerTurn" }
  | .readyToBeginEnemyTurn     => { «type» := "readyToBeginEnemyTurn" }
  | .hookAction hid            => { «type» := "hookAction", hookId := some hid }
  | .voteMapCoord r c          => { «type» := "voteMapCoord", row := some r, col := some c }
  | .moveMapCoord r c          => { «type» := "moveMapCoord", row := some r, col := some c }
  | .pickRelic mid             => { «type» := "pickRelic", relicId := some (encodeModelId mid) }
  | .voteNextAct               => { «type» := "voteNextAct" }

def decodeActionPayload (w : WireActionPayload) : Except String ReplayActionPayload :=
  match w.«type» with
  | "playCard" =>
      match w.cardId with
      | some cid => .ok (.playCard cid w.targetId)
      | none     => .error "ActionPayload 'playCard' missing cardId"
  | "usePotion" =>
      match w.slotIdx with
      | some slot => .ok (.usePotion slot w.targetId)
      | none      => .error "ActionPayload 'usePotion' missing slotIdx"
  | "discardPotion" =>
      match w.slotIdx with
      | some slot => .ok (.discardPotion slot)
      | none      => .error "ActionPayload 'discardPotion' missing slotIdx"
  | "endPlayerTurn"         => .ok (.endPlayerTurn w.canBackOut)
  | "undoEndPlayerTurn"     => .ok .undoEndPlayerTurn
  | "readyToBeginEnemyTurn" => .ok .readyToBeginEnemyTurn
  | "hookAction" =>
      match w.hookId with
      | some hid => .ok (.hookAction hid)
      | none     => .error "ActionPayload 'hookAction' missing hookId"
  | "voteMapCoord" =>
      match w.row, w.col with
      | some r, some c => .ok (.voteMapCoord r c)
      | _, _           => .error "ActionPayload 'voteMapCoord' missing row/col"
  | "moveMapCoord" =>
      match w.row, w.col with
      | some r, some c => .ok (.moveMapCoord r c)
      | _, _           => .error "ActionPayload 'moveMapCoord' missing row/col"
  | "pickRelic" =>
      match w.relicId with
      | some rid => .ok (.pickRelic (decodeModelId rid))
      | none     => .error "ActionPayload 'pickRelic' missing relicId"
  | "voteNextAct"           => .ok .voteNextAct
  | t                       => .error s!"Unknown ActionPayload type: {t}"

def encodeCombatReplayEvent (ce : CombatReplayEvent) : WireCombatReplayEvent :=
  { eventType := encodeCombatReplayEventType ce.eventType
  , playerId := ce.playerId
  , payload := ce.payload.map encodeActionPayload
  , hookId := ce.hookId
  , actionId := ce.actionId
  , choiceId := ce.choiceId
  , choiceResult := ce.choiceResult.map encodeChoiceResult }

def decodeCombatReplayEvent (w : WireCombatReplayEvent) : Except String CombatReplayEvent := do
  let et ← decodeCombatReplayEventType w.eventType
  let pl ← match w.payload with
    | none => .ok none
    | some wp => (decodeActionPayload wp).map some
  let cr ← match w.choiceResult with
    | none => .ok none
    | some wc => (decodeChoiceResult wc).map some
  .ok { eventType := et, playerId := w.playerId, payload := pl
      , hookId := w.hookId, actionId := w.actionId, choiceId := w.choiceId, choiceResult := cr }

def encodeOutOfCombatSync : OutOfCombatSyncEvent → WireOutOfCombatSyncEvent
  | .mapVote r c =>
      { «type» := "mapVote", row := r, col := c }
  | .mapMove r c pt rt =>
      { «type» := "mapMove", row := r, col := c
      , pointType := some (encodeMapPointType pt), roomType := some (encodeRoomType rt) }
  | .eventChoice key gd hd =>
      { «type» := "eventChoice", optionKey := some key, goldDelta := gd, hpDelta := hd }
  | .merchantBuy cardOpt cost =>
      { «type» := "merchantBuy", cardModel := cardOpt.map encodeModelId, goldCost := cost }
  | .restSiteHeal amt =>
      { «type» := "restSiteHeal", healAmt := amt }
  | .rewardPick cardOpt gain =>
      { «type» := "rewardPick", cardModel := cardOpt.map encodeModelId, goldGain := gain }
  | .treasureRelicPick rid rar =>
      { «type» := "treasureRelicPick", relicId := some (encodeModelId rid), rarity := encodeRelicRarity rar }
  | .actAdvance =>
      { «type» := "actAdvance" }

def decodeOutOfCombatSync (w : WireOutOfCombatSyncEvent) : Except String OutOfCombatSyncEvent :=
  match w.«type» with
  | "mapVote" => .ok (.mapVote w.row w.col)
  | "mapMove" => do
      let pt ← match w.pointType with
        | some s => decodeMapPointType s
        | none   => .error "OutOfCombatSync 'mapMove' missing pointType"
      let rt ← match w.roomType with
        | some s => decodeRoomType s
        | none   => .error "OutOfCombatSync 'mapMove' missing roomType"
      .ok (.mapMove w.row w.col pt rt)
  | "eventChoice" =>
      match w.optionKey with
      | some k => .ok (.eventChoice k w.goldDelta w.hpDelta)
      | none   => .error "OutOfCombatSync 'eventChoice' missing optionKey"
  | "merchantBuy" =>
      .ok (.merchantBuy (w.cardModel.map decodeModelId) w.goldCost)
  | "restSiteHeal" =>
      .ok (.restSiteHeal w.healAmt)
  | "rewardPick" =>
      .ok (.rewardPick (w.cardModel.map decodeModelId) w.goldGain)
  | "treasureRelicPick" => do
      let rid ← match w.relicId with
        | some wm => .ok (decodeModelId wm)
        | none    => .error "OutOfCombatSync 'treasureRelicPick' missing relicId"
      let rar ← decodeRelicRarity w.rarity
      .ok (.treasureRelicPick rid rar)
  | "actAdvance" => .ok .actAdvance
  | t            => .error s!"Unknown OutOfCombatSync type: {t}"

def encodeOpaqueDelta (d : OpaqueStateDelta) : WireOpaqueDelta :=
  { label := d.label
  , hpDeltas := d.hpDeltas.map fun p => { id := p.1, delta := p.2 }
  , blockDeltas := d.blockDeltas.map fun p => { id := p.1, delta := p.2 }
  , powerDeltas := d.powerDeltas.map fun p =>
      { creatureId := p.1, category := p.2.1.category, entry := p.2.1.entry, delta := p.2.2 }
  , energyDeltas := d.energyDeltas.map fun p => { id := p.1, delta := p.2 }
  , starsDeltas := d.starsDeltas.map fun p => { id := p.1, delta := p.2 } }

def decodeOpaqueDelta (w : WireOpaqueDelta) : Except String OpaqueStateDelta :=
  .ok { label := w.label
      , hpDeltas := w.hpDeltas.map fun d => (d.id, d.delta)
      , blockDeltas := w.blockDeltas.map fun d => (d.id, d.delta)
      , powerDeltas := w.powerDeltas.map fun d => (d.creatureId, { category := d.category, entry := d.entry }, d.delta)
      , energyDeltas := w.energyDeltas.map fun d => (d.id, d.delta)
      , starsDeltas := w.starsDeltas.map fun d => (d.id, d.delta) }

def encodeTimelineEvent (ev : TimelineEvent) : WireTimelineEvent :=
  let base : WireTimelineEvent :=
    { seqIdx := ev.seqIdx
    , actIndex := ev.actIndex
    , floor := ev.floor
    , roundNumber := ev.roundNumber
    , actorPlayerId := ev.actorPlayerId
    , kind := "" }
  match ev.kind with
  | .combat ce =>
      { base with kind := "combat", combat := some (encodeCombatReplayEvent ce) }
  | .pauseActionForChoice aid opts =>
      { base with kind := "pauseActionForChoice", pauseActionId := some aid
                , cancelPlayCardActions := opts.cancelPlayCardActions }
  | .endRoundAndRunEnemies =>
      { base with kind := "endRoundAndRunEnemies" }
  | .runSync rEv =>
      { base with kind := "runSync", runSync := some (encodeOutOfCombatSync rEv) }
  | .opaqueStep delta =>
      { base with kind := "opaqueStep", opaqueDelta := some (encodeOpaqueDelta delta) }

def decodeTimelineEvent (w : WireTimelineEvent) : Except String TimelineEvent := do
  let kind ← match w.kind with
    | "combat" =>
        match w.combat with
        | some ce => (decodeCombatReplayEvent ce).map TimelineEventKind.combat
        | none    => .error s!"Event #{w.seqIdx} kind 'combat' missing combat payload"
    | "pauseActionForChoice" =>
        match w.pauseActionId with
        | some aid => .ok (.pauseActionForChoice aid { cancelPlayCardActions := w.cancelPlayCardActions })
        | none     => .error s!"Event #{w.seqIdx} kind 'pauseActionForChoice' missing pauseActionId"
    | "endRoundAndRunEnemies" =>
        .ok .endRoundAndRunEnemies
    | "runSync" =>
        match w.runSync with
        | some rEv => (decodeOutOfCombatSync rEv).map TimelineEventKind.runSync
        | none     => .error s!"Event #{w.seqIdx} kind 'runSync' missing runSync payload"
    | "opaqueStep" =>
        match w.opaqueDelta with
        | some opq => (decodeOpaqueDelta opq).map TimelineEventKind.opaqueStep
        | none     => .error s!"Event #{w.seqIdx} kind 'opaqueStep' missing opaque payload"
    | k => .error s!"Unknown TimelineEvent kind at #{w.seqIdx}: {k}"
  .ok { seqIdx := w.seqIdx
      , actIndex := w.actIndex
      , floor := w.floor
      , roundNumber := w.roundNumber
      , actorPlayerId := w.actorPlayerId
      , kind := kind }

-- ============================================================================
-- State Snapshot Codecs (`TimelineState` / `TimelineArchive` <-> `WireTraceBundle`)
-- ============================================================================

def encodePower (p : PowerInstance) : WirePower :=
  { instanceId := p.instanceId
  , modelEntry := p.modelId.entry
  , applierId := p.applierId
  , targetId := p.targetId
  , powerType := encodePowerType p.powerType
  , stackType := encodePowerStackType p.stackType
  , allowNegative := p.allowNegative
  , amount := p.amount
  , impaled := p.impaled
  , yahTriggered := p.yahTriggered
  , skittishTriggered := p.skittishTriggered
  , lullabyTriggered := p.lullabyTriggered
  , darkEmbraceEtherealCount := p.darkEmbraceEtherealCount
  , drawsUntilTrigger := p.drawsUntilTrigger
  , playsUntilTrigger := p.playsUntilTrigger }

private def nonSingletonPowers : List Sts2Model.Catalog.PowerCatalogEntry :=
  Sts2Model.Catalog.allPowers.filter (·.instanceType != .none)

def decodePower (ownerId : CreatureId) (w : WirePower) : Except String PowerInstance := do
  let pt ← decodePowerType w.powerType
  let st ← decodePowerStackType w.stackType
  let impaled := w.modelEntry == "IMPALED_POWER"
  let sicEm := w.modelEntry == "SIC_EM_POWER"
  if sicEm && w.applierId.isNone then throw s!"missing applierId for Sic 'Em power {w.instanceId}"
  if w.modelEntry == "SHRINK_POWER" && (w.applierId.isNone || w.amount == 0 ||
      !w.allowNegative || pt != .debuff || st != (if w.amount < 0 then .single else .counter)) then
    throw s!"invalid Shrink state for power {w.instanceId}"
  if impaled && (w.applierId.isNone || w.amount != 1 ||
      !w.impaled.any (fun a => !a.slots.isEmpty && a.hitCounter ≥ 1 && a.hitCounter ≤ 3)) then
    throw s!"invalid Impaled state for power {w.instanceId}"
  if w.modelEntry == "SANDPIT_POWER" && w.targetId.isNone then
    throw s!"missing targetId for Sandpit power {w.instanceId}"
  if w.modelEntry == "WITHERING_PRESENCE_POWER" &&
      (w.targetId.isNone || !w.playsUntilTrigger.any (fun n => n > 0 && n ≤ 6)) then
    throw s!"missing target or invalid play counter for Withering Presence power {w.instanceId}"
  .ok { instanceId := w.instanceId
      , modelId := ModelId.mkPower w.modelEntry
      , ownerId := ownerId
      , applierId := w.applierId
      , targetId := w.targetId
      , instanceType := (nonSingletonPowers.find? (·.id == w.modelEntry)).elim .none (·.instanceType)
      , powerType := pt
      , stackType := st
      , allowNegative := w.allowNegative
      , amount := w.amount
      , ownerIsSecondaryEnemy := w.modelEntry == "MINION_POWER"
      , impaled := if impaled then w.impaled else none
      , yahTriggered := w.yahTriggered
      , skittishTriggered := w.skittishTriggered
      , lullabyTriggered := w.lullabyTriggered
      , darkEmbraceEtherealCount := if w.modelEntry == "DARK_EMBRACE_POWER" then w.darkEmbraceEtherealCount else 0
      , drawsUntilTrigger := if w.modelEntry == "AUTOMATION_POWER" || w.modelEntry == "CACOPHONY_POWER" then
          w.drawsUntilTrigger else none
      , playsUntilTrigger := if w.modelEntry == "PANACHE_POWER" || w.modelEntry == "WITHERING_PRESENCE_POWER"
          then w.playsUntilTrigger else none }

private def encodeLocalCost (m : LocalCostModifier) : WireLocalCost :=
  let kind := match m.costType with | .none => "none" | .absolute => "absolute" | .relative => "relative"
  ⟨m.amount, kind, m.expiration.endOfTurn, m.expiration.whenPlayed, m.isReduceOnly⟩

private def decodeLocalCost (w : WireLocalCost) : Except String LocalCostModifier := do
  let kind ← match w.type with
    | "none" => pure LocalCostType.none
    | "absolute" => pure .absolute
    | "relative" => pure .relative
    | tag => throw s!"Unknown local cost type: {tag}"
  pure ⟨w.amount, kind, ⟨w.endOfTurn, w.whenPlayed⟩, w.reduceOnly⟩

def encodeCard (c : CardInstance) : WireCard :=
  { instanceId := c.instanceId
  , modelEntry := c.modelId.entry
  , ownerId := c.ownerId
  , deckVersionId := c.deckVersionId
  , deckVersionKnown := c.enchantment.any (·.modelId == ModelId.mkEnchantment "GOOPY")
  , cardType := encodeCardType c.cardType
  , rarity := encodeCardRarity c.rarity
  , targetType := encodeTargetType c.targetType
  , baseCost := c.energyCost.baseCost
  , costsX := c.energyCost.costsX
  , canonicalCost := if c.energyCost.canonical == c.energyCost.baseCost then none else some c.energyCost.canonical
  , energyCostModifiers := c.energyCost.localModifiers.map encodeLocalCost
  , temporaryStarCosts := c.temporaryStarCosts.map (fun m => ⟨m.cost, m.clearsWhenTurnEnds, m.clearsWhenCardIsPlayed⟩)
  , starCost := c.baseStarCost
  , starCostX := c.hasStarCostX
  , upgradeLevel := c.upgradeLevel
  , baseReplayCount := c.baseReplayCount
  , extraReplayThisTurn := c.extraReplayThisTurn
  , enchantment := c.enchantment.bind fun e =>
      if e.modelId.category == ModelCategory.enchantment.slug && isModeledWireEnchantment e.modelId.entry then
        some { modelEntry := e.modelId.entry, amount := e.amount, momentumDamage := e.momentumDamage
               disabled := e.disabled }
      else none
  , baseDamage := c.baseDamage.truncate
  , baseBlock := c.baseBlock.truncate
  , florescenceExhausted := c.florescenceExhausted
  , gainsBlock := c.gainsBlock
  , singleTurnSly := c.singleTurnSly
  , keywords := c.keywords.filterMap fun kw => (cardKeywordNames.find? (·.2 == kw)).map (·.1)
  , tags := c.tags.filterMap fun tag => (cardTagNames.find? (·.2 == tag)).map (·.1) }

def decodeCard (w : WireCard) : Except String CardInstance := do
  let ct ← decodeCardType w.cardType
  let rar ← decodeCardRarity w.rarity
  let tt ← decodeTargetType w.targetType
  let kws ← decodeCardNames cardKeywordNames "keyword" w.keywords
  let tags ← decodeCardNames cardTagNames "tag" w.tags
  let modifiers ← w.energyCostModifiers.mapM decodeLocalCost
  if let some e := w.enchantment then
    unless isModeledWireEnchantment e.modelEntry do throw s!"unsupported enchantment: {e.modelEntry}"
    if e.modelEntry == "GOOPY" && !w.deckVersionKnown && w.deckVersionId.isNone then
      throw s!"missing deckVersionId for Goopy card {w.instanceId}"
  .ok { instanceId := w.instanceId
      , modelId := ModelId.mkCard w.modelEntry
      , ownerId := w.ownerId
      , deckVersionId := w.deckVersionId
      , cardType := ct
      , rarity := rar
      , targetType := tt
      , keywords := kws
      , singleTurnSly := w.singleTurnSly
      , tags := tags
      , energyCost := { CardEnergyCost.mkCanonical w.baseCost w.costsX with
          canonical := w.canonicalCost.getD (if w.costsX then 0 else w.baseCost)
          localModifiers := modifiers }
      , baseStarCost := w.starCost
      , temporaryStarCosts := w.temporaryStarCosts.map (fun m => ⟨m.cost, m.endOfTurn, m.whenPlayed⟩)
      , hasStarCostX := w.starCostX
      , upgradeLevel := w.upgradeLevel
      , baseReplayCount := w.baseReplayCount
      , extraReplayThisTurn := w.extraReplayThisTurn
      , enchantment := w.enchantment.map fun e =>
          { modelId := ModelId.mkEnchantment e.modelEntry, amount := e.amount, momentumDamage := e.momentumDamage
            disabled := e.disabled }
      , baseDamage := Dec.ofInt w.baseDamage
      , baseBlock := Dec.ofInt w.baseBlock
      , florescenceExhausted := w.florescenceExhausted
      , gainsBlock := w.gainsBlock }

def encodeRelic (r : RelicInstance) : WireRelic :=
  { modelEntry := r.modelId.entry, rarity := encodeRelicRarity r.rarity, isMelted := r.isMelted, counter := r.counter
    attackToDoubleCardId := r.attackToDoubleCardId
    treasureRoomsEntered := r.treasureRoomsEntered
    jossPaperEtherealCount := r.jossPaperEtherealCount, pocketwatchPlayedLastTurn := r.pocketwatchPlayedLastTurn }

def decodeRelic (w : WireRelic) : Except String RelicInstance := do
  let rar ← decodeRelicRarity w.rarity
  .ok { modelId := ModelId.mkRelic w.modelEntry, rarity := rar, isMelted := w.isMelted, counter := w.counter
        jossPaperEtherealCount := if w.modelEntry == "JOSS_PAPER" then w.jossPaperEtherealCount else 0
      , pocketwatchPlayedLastTurn := if w.modelEntry == "POCKETWATCH" then w.pocketwatchPlayedLastTurn else 0
      , treasureRoomsEntered := if w.modelEntry == "SILVER_CRUCIBLE" then w.treasureRoomsEntered else 0
      , attackToDoubleCardId := if w.modelEntry == "PEN_NIB" then w.attackToDoubleCardId else none }

def encodePotion : Option PotionInstance → WirePotion
  | none   => { modelEntry := none }
  | some p => { modelEntry := some p.modelId.entry }

def decodePotion (w : WirePotion) : Option PotionInstance :=
  w.modelEntry.map fun ent => { modelId := ModelId.mkPotion ent }

def encodeCreature (c : Creature) : WireCreature :=
  { id := c.id
  , modelEntry := c.modelId.entry
  , modelCategory := c.modelId.category
  , side := encodeCombatSide c.side
  , playerId := c.playerId
  , petOwnerId := c.petOwnerId
  , currentHp := c.currentHp
  , maxHp := c.maxHp
  , block := c.block
  , powers := c.powers.map encodePower
  , monsterMoveId := c.monster.map (·.currentMoveId)
  , monsterStateLog := (c.monster.map (·.stateLog)).getD []
  , monsterNextMoveId := (c.monster.map (·.nextMoveId)).filter (· != "")
  , monsterStunFollowUp := c.monster.bind (·.stunFollowUp)
  , monsterEscalation := c.monster.bind fun m =>
      if c.modelId == ModelId.mkMonster "AEONGLASS" || m.escalation != 0 then some m.escalation else none }

def decodeCreature (w : WireCreature) : Except String Creature := do
  let sd ← decodeCombatSide w.side
  let pows ← w.powers.mapM (decodePower w.id)
  let mid : ModelId := { category := w.modelCategory, entry := w.modelEntry }
  if (w.monsterNextMoveId == some "STUNNED") != w.monsterStunFollowUp.isSome ||
      (w.monsterMoveId == some "STUNNED" && w.monsterNextMoveId.isNone) ||
      (w.monsterMoveId.isNone && w.monsterNextMoveId.isSome) then
    throw "incomplete monster forced-move state"
  if mid == ModelId.mkMonster "AEONGLASS" && (w.monsterMoveId.isNone || w.monsterEscalation.isNone) then
    throw "missing Aeonglass move or escalation state"
  let monsterOpt : Option MonsterInfo :=
    w.monsterMoveId.map fun mv =>
      { modelId := mid, currentMoveId := mv, stateLog := w.monsterStateLog
        nextMoveId := w.monsterNextMoveId.getD "", stunFollowUp := w.monsterStunFollowUp
        escalation := w.monsterEscalation.getD 0 }
  .ok { id := w.id
      , modelId := mid
      , side := sd
      , playerId := w.playerId
      , petOwnerId := w.petOwnerId
      , currentHp := w.currentHp
      , maxHp := w.maxHp
      , block := w.block
      , powers := pows
      , isHittableFlag := w.petOwnerId.isNone || w.currentHp > 0
      , monster := monsterOpt }

private def encodeArrowSlot (slot : ArrowSlot) : WireArrowSlot :=
  let status := match slot.status with
    | .retrieved => "retrieved"
    | .away => "away"
    | .destroyed => "destroyed"
  { status, destroyAfterImpaled := slot.destroyAfterImpaled }

private def decodeArrowSlot (w : WireArrowSlot) : Except String ArrowSlot := do
  let status ← match w.status with
    | "retrieved" => .ok ArrowStatus.retrieved
    | "away" => .ok .away
    | "destroyed" => .ok .destroyed
    | _ => .error s!"unknown arrow status: {w.status}"
  return { status, destroyAfterImpaled := w.destroyAfterImpaled }

def encodePlayer (p : Player) : WirePlayer :=
  let (eng, bme, strs, tn, hd, dr, ds, ex) :=
    match p.combatState with
    | none => (0, 3, 0, 1, [], [], [], [])
    | some pcs =>
        ( pcs.energy, pcs.baseMaxEnergy, pcs.stars, pcs.turnNumber
        , pcs.piles.hand.map encodeCard
        , pcs.piles.draw.map encodeCard
        , pcs.piles.discard.map encodeCard
        , pcs.piles.exhaust.map encodeCard )
  { playerId := p.playerId
  , creatureId := p.creatureId
  , characterEntry := p.characterId.entry
  , energy := eng
  , baseMaxEnergy := bme
  , stars := strs
  , turnNumber := tn
  , hand := hd
  , draw := dr
  , discard := ds
  , exhaust := ex
  , deck := p.deck.map encodeCard
  , relics := p.relics.map encodeRelic
  , potions := p.potions.map encodePotion
  , arrows := p.combatState.elim [] (fun pcs => pcs.arrows.map encodeArrowSlot) }

def decodePlayer (w : WirePlayer) : Except String Player := do
  let hd ← w.hand.mapM decodeCard
  let dr ← w.draw.mapM decodeCard
  let ds ← w.discard.mapM decodeCard
  let ex ← w.exhaust.mapM decodeCard
  let deck ← w.deck.mapM decodeCard
  let arrows ← w.arrows.mapM decodeArrowSlot
  let rels ← w.relics.mapM decodeRelic
  let pots := w.potions.map decodePotion
  -- Legacy v1 starts with an empty queue; the native character still supplies its base capacity.
  let baseOrbSlots := if w.characterEntry == "DEFECT" then 3 else 0
  .ok { playerId := w.playerId
      , creatureId := w.creatureId
      , characterId := ModelId.mkCharacter w.characterEntry
      , deck
      , relics := rels
      , potions := pots
      , baseOrbSlots
      , combatState := some
          { turnNumber := w.turnNumber
          , energy := w.energy
          , baseMaxEnergy := w.baseMaxEnergy
          , stars := w.stars
          , arrows := arrows
          , orbQueue := { capacity := baseOrbSlots }
          , piles := { hand := hd, draw := dr, discard := ds, exhaust := ex } } }

def encodeRng (r : Rng) : WireRng :=
  { counter := r.counter
  , s0 := uInt64ToStr r.state.s0
  , s1 := uInt64ToStr r.state.s1
  , s2 := uInt64ToStr r.state.s2
  , s3 := uInt64ToStr r.state.s3 }

def decodeRng (w : WireRng) : Except String Rng :=
  if w.s0 == "" && w.s1 == "" && w.s2 == "" && w.s3 == "" then
    match w.seed with
    | some sdStr => do
        let sd ← parseUInt64Str sdStr
        .ok { (Rng.ofSeed sd) with counter := w.counter }
    | none => .error "WireRng missing s0..s3 and seed"
  else do
    let s0 ← parseUInt64Str w.s0
    let s1 ← parseUInt64Str w.s1
    let s2 ← parseUInt64Str w.s2
    let s3 ← parseUInt64Str w.s3
    .ok { counter := w.counter, state := { s0 := s0, s1 := s1, s2 := s2, s3 := s3 } }

def encodeCombatSnapshot (cs : CombatState) : WireCombatSnapshot :=
  { combatId := cs.combatId
  , roundNumber := cs.roundNumber
  , currentSide := encodeCombatSide cs.currentSide
  , isInProgress := cs.isInProgress
  , isEnding := cs.isEnding
  , nextInstanceId := cs.nextInstanceId
  , ascensionLevel := some cs.ascensionLevel
  , rng := encodeRng cs.rng
  , combatEnergyCostsRng := cs.combatEnergyCostsRng.map encodeRng
  , combatCardSelectionRng := cs.combatCardSelectionRng.map encodeRng
  , allies := cs.allies.map encodeCreature
  , enemies := cs.enemies.map encodeCreature
  , escapedCreatures := cs.escapedCreatures.map encodeCreature
  , players := cs.players.map encodePlayer }

/-- A combat card can link to a teammate's original deck card after being transferred. -/
def validateCombatDeckVersions (players : List Player) : Except String Unit := do
  let mut deck : Std.HashMap Nat CardInstance := {}
  for p in players do
    for c in p.deck do
      if c.ownerId != p.playerId || c.deckVersionId.isSome || deck.contains c.instanceId then
        throw s!"invalid deck card {c.instanceId}"
      deck := deck.insert c.instanceId c
  for p in players do
    if let some pcs := p.combatState then
      for c in pcs.piles.allCards do
        if let some id := c.deckVersionId then
          let invalid := s!"invalid deckVersionId for card {c.instanceId}"
          let some original := deck[id]? | throw invalid
          unless original.modelId == c.modelId do throw invalid
          let goopy := ModelId.mkEnchantment "GOOPY"
          if c.enchantment.any (·.modelId == goopy) && !original.enchantment.any (·.modelId == goopy) then
            throw invalid

def decodeCombatSnapshot (w : WireCombatSnapshot) (fallbackAsc : Nat := 0) : Except String CombatState := do
  let sd ← decodeCombatSide w.currentSide
  if w.historyStartsAtCombatStart && (w.roundNumber != 1 || sd != .player) then
    throw "combat history baseline is not at the start of combat"
  let rng ← decodeRng w.rng
  let al ← w.allies.mapM decodeCreature
  let en ← w.enemies.mapM decodeCreature
  for c in en do
    for p in c.powers do
      if p.modelId == ModelId.mkPower "SANDPIT_POWER" &&
          !p.targetId.any (fun id => al.any (fun target => target.id == id && target.isPlayer)) then
        throw s!"unknown Sandpit player target for power {p.instanceId}"
      if p.modelId == ModelId.mkPower "WITHERING_PRESENCE_POWER" &&
          !p.targetId.any (fun id => al.any (·.id == id)) then
        throw s!"unknown Withering Presence target for power {p.instanceId}"
  let pl ← w.players.mapM fun wire => do
    let p ← decodePlayer wire
    let needsCounter := fun (r : RelicInstance) =>
      !r.isMelted && r.counter < 0 &&
        (r.modelId == ModelId.mkRelic "DEMON_TONGUE" || r.modelId == ModelId.mkRelic "BEATING_REMNANT")
    if !p.relics.any needsCounter then return p
    let relics ← p.relics.mapM fun r =>
      if !needsCounter r then pure r
      else if w.historyStartsAtCombatStart then pure { r with counter := 0 }
      else throw s!"missing {r.modelId.entry} counter for player {p.playerId}"
    return { p with relics }
  validateCombatDeckVersions pl
  let combatEnergyCostsRng ← w.combatEnergyCostsRng.mapM decodeRng
  let combatCardSelectionRng ← w.combatCardSelectionRng.mapM decodeRng
  if combatEnergyCostsRng.isNone &&
      ((al ++ en).any (·.hasPower (ModelId.mkPower "CONFUSED_POWER")) ||
       pl.any (fun p => p.potions.any (·.any (fun pot => pot.modelId == ModelId.mkPotion "SNECKO_OIL")))) then
    throw "missing combat energy cost RNG"
  for c in al do
    match c.petOwnerId with
    | none =>
        if c.modelId == ModelId.mkMonster "OSTY" then throw s!"missing petOwnerId for Osty {c.id}"
    | some owner =>
        unless c.side == .player && c.playerId.isNone && pl.any (·.playerId == owner) do
          throw s!"invalid petOwnerId for creature {c.id}"
  for c in en do
    if c.petOwnerId.isSome then throw s!"invalid petOwnerId for creature {c.id}"
  let mut seen := (al ++ en).map Creature.id
  for c in w.escapedCreatures do
    if c.currentHp == 0 || !c.powers.isEmpty || seen.contains c.id then
      throw s!"invalid escaped creature {c.id}"
    seen := c.id :: seen
  let escaped ← w.escapedCreatures.mapM decodeCreature
  let mut bound : List (CreatureId × Nat) := []
  for target in al ++ en do
    let mut attachedBy : List CreatureId := []
    for p in target.powers do
      if let some impaled := p.impaled then
        let invalid := s!"invalid Impaled state for power {p.instanceId}"
        let some applier := p.applierId | throw invalid
        if attachedBy.contains applier then throw invalid
        attachedBy := applier :: attachedBy
        unless al.any (fun c => c.id == applier && c.playerId.isSome &&
            pl.any (fun p => c.playerId == some p.playerId && p.creatureId == applier)) do throw invalid
        let some pcs := (pl.find? (·.creatureId == applier)).bind (·.combatState) | throw invalid
        for slot in impaled.slots do
          if bound.contains (applier, slot) || !pcs.arrows[slot]?.any (·.status == .away) then throw invalid
          bound := (applier, slot) :: bound
  let pl := pl.map fun p =>
    let petIds := al.filterMap fun c => if c.petOwnerId == some p.playerId then some c.id else none
    { p with combatState := p.combatState.map fun pcs => { pcs with petIds } }
  .ok { combatId := w.combatId
      , roundNumber := w.roundNumber
      , currentSide := sd
      , isInProgress := w.isInProgress
      , isEnding := w.isEnding
      , nextInstanceId := w.nextInstanceId
      , ascensionLevel := w.ascensionLevel.getD fallbackAsc
      , historyComplete := w.historyStartsAtCombatStart
      , historyLoadedDuringTurns := if w.historyStartsAtCombatStart then [] else
          pl.filterMap (fun p => p.combatState.map fun pcs => (p.playerId, pcs.turnNumber))
      , rng := rng
      , combatEnergyCostsRng
      , combatCardSelectionRng
      , allies := al
      , enemies := en
      , escapedCreatures := escaped.map fun c => { c with isHittableFlag := false }
      , players := pl }

def encodeRunSnapshot (rs : RunState) : WireRunSnapshot :=
  { runSeed := uInt64ToStr rs.runSeed
  , currentActIndex := rs.currentActIndex
  , ascensionLevel := rs.ascensionLevel
  , gold := rs.gold
  , totalFloors := rs.totalFloors
  , currentRoom := encodeRoomType rs.currentRoom }

def decodeRunSnapshot (w : WireRunSnapshot) : Except String RunState := do
  let rs ← parseUInt64Str w.runSeed
  let rm ← decodeRoomType w.currentRoom
  .ok { runSeed := rs
      , currentActIndex := w.currentActIndex
      , ascensionLevel := w.ascensionLevel
      , gold := w.gold
      , totalFloors := w.totalFloors
      , currentRoom := rm
      , rngSet := RunRngSet.ofSeed rs }

def encodeTimelineState (st : TimelineState) : WireInitialState :=
  let pids :=
    if !st.queueSet.queues.isEmpty then st.queueSet.queues.map (·.ownerId)
    else match st.combat with
      | some cs => cs.players.map (·.playerId)
      | none    => [1]
  { run := encodeRunSnapshot st.runState
  , combat := st.combat.map encodeCombatSnapshot
  , playerIds := pids
  , nextActionId := st.queueSet.nextActionId
  , nextHookId := st.queueSet.nextHookId
  , nextChecksumId := st.counters.nextChecksumId
  , isInCombat := st.queueSet.isInCombat
  , canceledCount := st.queueSet.canceledCount }

def decodeTimelineState (w : WireInitialState) : Except String TimelineState := do
  let rs ← decodeRunSnapshot w.run
  let cmb ← match w.combat with
    | none => .ok none
    | some wc => (decodeCombatSnapshot wc rs.ascensionLevel).map some
  let baseQs := ActionQueueSet.init w.playerIds w.nextActionId w.nextHookId
  let qs0 := if w.isInCombat then baseQs.combatStarted else baseQs
  let qs := { qs0 with canceledCount := w.canceledCount }
  let ctrs : SyncCounters :=
    { nextActionId := w.nextActionId
    , nextHookId := w.nextHookId
    , nextChecksumId := w.nextChecksumId }
  .ok { runState := rs
      , combat := cmb
      , queueSet := qs
      , choiceSync := PlayerChoiceSynchronizer.init w.playerIds
      , counters := ctrs }

def encodeArchiveBundle (archive : TimelineArchive) (keyframeStride : Nat := 2) :
    WireTraceBundle :=
  let csums := archive.keyframes.map fun kf =>
    { eventIndex := kf.eventIndex, checksum := uInt64ToStr kf.checksum }
  { schemaVersion := traceSchemaVersion
  , viewerPlayerId := archive.viewerPlayerId
  , keyframeStride := max 1 keyframeStride
  , initialState := encodeTimelineState archive.initialState
  , events := archive.events.map encodeTimelineEvent
  , expectedChecksums := csums }

def decodeArchiveBundle (env : EffectEnv) (bundle : WireTraceBundle) :
    Except String TimelineArchive :=
  if bundle.schemaVersion != traceSchemaVersion then
    .error s!"Unsupported trace schemaVersion={bundle.schemaVersion} (expected {traceSchemaVersion})"
  else do
    let initSt ← decodeTimelineState bundle.initialState
    let evs ← bundle.events.mapM decodeTimelineEvent
    .ok (buildArchive env initSt evs bundle.keyframeStride bundle.viewerPlayerId)

def parseTraceJson (raw : String) : Except String WireTraceBundle := do
  let j ← Json.parse raw
  fromJson? j

def serializeTraceJson (bundle : WireTraceBundle) (pretty : Bool := false) : String :=
  let j := toJson bundle
  if pretty then j.pretty else j.compress

-- ============================================================================
-- Generic Keyframe Checksum Verification & Headless Step Inspector
-- ============================================================================

structure ChecksumMismatch where
  eventIndex : Nat
  expected   : String
  actual     : String
  deriving Repr, DecidableEq, Inhabited

structure ChecksumAuditReport where
  totalChecked : Nat
  mismatches   : List ChecksumMismatch
  allMatched   : Bool
  deriving Repr, DecidableEq, Inhabited

/-- Compare actual `seek` FNV-1a checksums of `archive` against expected external checksum entries. -/
def verifyTraceChecksums (env : EffectEnv) (archive : TimelineArchive)
    (expected : List WireChecksumEntry) : ChecksumAuditReport :=
  let mm := expected.filterMap fun ent =>
    let act := uInt64ToStr (computeStateChecksum (seek env archive ent.eventIndex))
    if act == ent.checksum then none
    else some { eventIndex := ent.eventIndex, expected := ent.checksum, actual := act }
  { totalChecked := expected.length
  , mismatches := mm
  , allMatched := mm.isEmpty }

/-- Render a generic UI-free inspection dump for `archive` at step `stepIdx` (viewer-aware). -/
def inspectArchiveStep (env : EffectEnv) (archive : TimelineArchive) (stepIdx : Nat) : String :=
  let st := seek env archive stepIdx
  let csum := computeStateChecksum st
  let hexCs := String.ofList (Nat.toDigits 16 csum.toNat)
  let runLine :=
    s!"RunState: Act={st.runState.currentActIndex}, Floor={st.runState.totalFloors}, Gold={st.runState.gold}, Seed={uInt64ToStr st.runState.runSeed}"
  let combatLines :=
    match st.combat with
    | none => ["Combat: <inactive>"]
    | some cs =>
        let fmtC (c : Creature) : String :=
          let pStr :=
            if c.powers.isEmpty then "none"
            else String.intercalate ", " (c.powers.map fun p => s!"{p.modelId.entry}={p.amount}")
          s!"  - Creature#{c.id} {c.modelId.entry} [{encodeCombatSide c.side}]: HP={c.currentHp}/{c.maxHp}, Blk={c.block}, Powers=[{pStr}]"
        let fmtP (p : Player) : String :=
          let (e, s, hn, dn, dsn, exn) := match p.combatState with
            | none => (0, 0, 0, 0, 0, 0)
            | some pcs =>
                (pcs.energy, pcs.stars, pcs.piles.hand.length, pcs.piles.draw.length,
                 pcs.piles.discard.length, pcs.piles.exhaust.length)
          s!"  - Player#{p.playerId} ({p.characterId.entry}): Energy={e}, Stars={s}, Hand={hn}, Draw={dn}, Discard={dsn}, Exhaust={exn}"
        [ s!"Combat#{cs.combatId}: Round={cs.roundNumber}, Side={encodeCombatSide cs.currentSide}, InProgress={cs.isInProgress}, Ending={cs.isEnding}"
        , "Allies:" ] ++ cs.allies.map fmtC ++
        ["Enemies:"] ++ cs.enemies.map fmtC ++
        ["Players:"] ++ cs.players.map fmtP
  let stepHist := st.combatHistory.filter fun te => te.stepIdx + 1 == stepIdx
  let histLine :=
    if stepHist.isEmpty then "StepCombatHistory: []"
    else "StepCombatHistory: [" ++ String.intercalate ", " (stepHist.map fun te => te.entry.kindName) ++ "]"
  let stepAttrs :=
    if stepIdx == 0 then []
    else st.attributions.filter fun a => a.stepIdx + 1 == stepIdx
  let attrLine :=
    if stepAttrs.isEmpty then "StepAttributions: 0"
    else
      let details := String.intercalate "; " (stepAttrs.map fun a =>
        s!"{a.cardModelId.map (·.entry) |>.getD "hit"}->#{a.targetId}: mod={a.modifiedDamage.toNat}, unblk={a.unblockedDamage}, blk={a.blockedDamage}")
      s!"StepAttributions ({stepAttrs.length}): {details}"
  String.intercalate "\n"
    ([ s!"=== Timeline Step #{stepIdx} (Viewer=P{archive.viewerPlayerId}) ==="
     , s!"Checksum: 0x{hexCs} ({uInt64ToStr csum})"
     , runLine ] ++ combatLines ++ [histLine, attrLine])

end Sts2Model.Replay