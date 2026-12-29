import Sts2Model.Run.Acquisition

namespace Sts2Model.Content

open Sts2Model.Core Sts2Model.Model Sts2Model.Run Sts2Model.Hook

/-- BlitzActMap.cs:10–50,91–111. Unlike a standard map, this never shortens
    the path in multiplayer. Both bosses are outside the six interior rows. -/
def blitzActMap (doubleBoss : Bool) : ActMap :=
  let route := [MapPointType.monster, .monster, .shop, .elite, .treasure, .restSite]
  if doubleBoss then
    let m := linearActMap (route ++ [.boss])
    let first := route.length + 1
    { m with mapLength := first, bossPoint := ⟨3,first⟩, secondBossPoint := some m.bossPoint }
  else linearActMap route

/-- BigGameHunter.cs:19. All possible grid counts times 2.5 are exact in
    binary32. A half rounds up only when the truncated result is odd. -/
def bigGameHunterElites (n : Nat) : Nat :=
  5 * n / 2 + if n % 4 == 3 then 1 else 0

/-- MapPointTypeCounts.cs:41–49 counts only mutable rests and unknowns on
    the completed map. BigGameHunter counts *all* elites and leaves shops at 3. -/
def bigGameHunterCounts (m : ActMap) : MapTypeOverride :=
  let counts := m.points.foldl (fun (q : MapQuotas) p =>
    match p.pointType with
    | .elite => { q with elites := q.elites + 1 }
    | .restSite => if StandardMap.modifiable m p then { q with rests := q.rests + 1 } else q
    | .unknown => if StandardMap.modifiable m p then { q with unknowns := q.unknowns + 1 } else q
    | _ => q) ⟨0,3,0,0⟩
  ⟨{ counts with elites := bigGameHunterElites counts.elites }, [.elite]⟩

/-- RunManager.cs:883–900, Hook.cs:1736–1755. A modifier rebuilds only the
    map surviving deck/relic replacement, from its original local seed. Return
    both local streams; Blitz leaves the act stream untouched. The tutorial
    changes the starting point only after the late hooks and quest markers. -/
def modeActMap (state : RunState) (doubleBoss : Bool) (spec : StandardMapSpec)
    (bigGameHunter startedWithNeow : Bool) (navigation : ActMap → RunNavigationState)
    (reg : RunRelicRegistry) : Except String (RunNavigationState × Rng × Option Rng) := do
  state.config.validate
  let seed := state.rngSet.seed
  let index := state.currentActIndex
  let moreElites := state.config.has .swarmingElites
  let standard := fun counts => do
    let raw ← StandardMap.generateRaw seed index spec (state.players.length > 1) moreElites doubleBoss counts
    StandardMap.finish raw false
  let (base, rng) ← if state.isBlitz then
      pure (blitzActMap doubleBoss, StandardMap.actMapRng seed index)
    else standard none
  let nav := navigation base
  let replacements := nav.mapReplacements reg
  let (nav, rng) ← if bigGameHunter && !state.isBlitz && !replacements.1 && replacements.2.isNone then do
      let (m, next) ← standard (some (bigGameHunterCounts base))
      pure ({ nav with actMap := m }, next)
    else pure (nav, rng)
  let (nav, questRng) ← nav.applyGeneratedMapHooks reg spec moreElites replacements
    (if bigGameHunter then some bigGameHunterCounts else none)
  if !state.isBlitz && !startedWithNeow && index == 0 then
    let points := nav.actMap.points.map fun p =>
      if p.coord == nav.actMap.startPoint then { p with pointType := .monster } else p
    return ({ nav with actMap.points := points }, rng, questRng)
  return (nav, rng, questRng)

end Sts2Model.Content
