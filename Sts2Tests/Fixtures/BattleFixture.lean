import Sts2Model.Model.State

namespace Sts2Tests.BattleFixture

open Sts2Model.Core Sts2Model.Model

/-- A resumable battle needs all named streams, including in tests that
    end combat before the monsters take a turn. -/
def mkState (seed : UInt64) (players : List Player) (allies enemies : List Creature) : CombatState :=
  { players, allies, enemies, nextInstanceId := 500, rng := Rng.ofSeed seed
    shuffleRng := some (Rng.ofSeed (seed + 1))
    combatEnergyCostsRng := some (Rng.ofSeed (seed + 2))
    combatCardSelectionRng := some (Rng.ofSeed (seed + 3))
    combatOrbsRng := some (Rng.ofSeed (seed + 4))
    combatCardGenerationRng := some (Rng.ofSeed (seed + 5))
    combatPotionGenerationRng := some (Rng.ofSeed (seed + 6))
    monsterAiRng := some (Rng.ofSeed (seed + 7))
    nicheRng := some (Rng.ofSeed (seed + 8)) }

end Sts2Tests.BattleFixture
