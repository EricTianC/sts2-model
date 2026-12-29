import Sts2Model.Content.Registry

namespace Sts2Tests.EventFixture

open Sts2Model.Core Sts2Model.Model Sts2Model.Run Sts2Model.Content

def step (s : Expedition) (a : ExpeditionAction) := s.step vanillaEffectEnv a

def sampleBag : RelicGrabBag :=
  { common := ["ANCHOR", "BAG_OF_MARBLES", "LANTERN"].map ModelId.mkRelic
  , uncommon := ["GREMLIN_HORN", "MERCURY_HOURGLASS"].map ModelId.mkRelic
  , rare := ["WHITE_BEAST_STATUE", "CAPTAINS_WHEEL"].map ModelId.mkRelic }

def hero : Player :=
  { playerId := 1, creatureId := 101, characterId := silentCharacterId, potions := [none, none, none] }

def relicsFor (entries : List String) : Except String (List RelicInstance) :=
  entries.mapM fun id => do
    let mid := ModelId.mkRelic id
    let behavior := vanillaRunRelicRegistry mid
    let some rarity := behavior.rarity | throw s!"missing fixture relic: {id}"
    return { modelId := mid, rarity, counter := behavior.initialCounter }

/-- Keep the event seed independent of the four player streams. Each suite
    supplies its own act/floor, inventory and reward pool variant. -/
def atUnknown (ids : List String) (owner : Player) (state : RunState) (hp maxHp : Nat)
    (bag : RelicGrabBag := sampleBag) (map : ActMap := linearActMap [.unknown, .monster])
    (colorless := true) : Except String Expedition := do
  let deck ← ids.zipIdx.mapM fun (id, i) =>
    (instantiateCard id owner.playerId (i + 1)).elim (.error s!"missing {id}") .ok
  let p := { owner with deck }
  let streams : PlayerRunRngs :=
    { rewards := some (Rng.ofSeed 67), transformations := some (Rng.ofSeed 813)
      nonCombatGeneration := some (Rng.ofSeed 3), shops := some (Rng.ofSeed 9) }
  let pools ← silentRewardPools {}
  let pools := if colorless then { pools with colorlessCards := (colorlessShopCards {}).map (·.candidate) } else pools
  let runState := { state with players := [p], rngSet := RunRngSet.fromNativeSeed state.runSeed }
  return { currentHp := hp, maxHp, actCount := 3
           standardRewardPools := if state.ascensionLevel == 0 then some pools else none
           personalRelicBag := some bag
           nav := { actMap := map, currentCoord := map.startPoint, visited := [map.startPoint]
                    grabBag := bag, playerRngs := [(p.playerId, streams)], runState } }

def player (s : Expedition) : Except String Player := do
  let [p] := s.nav.runState.players | throw "missing player"
  return p

def enterEvent (s : Expedition) (eventId : String) : Except String Expedition := do
  let r ← step s (.enterPoint ⟨3, 1⟩ .event)
  step r (.enterEvent eventId)

end Sts2Tests.EventFixture
