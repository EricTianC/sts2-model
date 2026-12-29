import Sts2Model.Content.Encounters.PartyCombat
import Sts2Model.Run.Decision

namespace Sts2Model.Content

open Run

/-- The same campaign rules feed live play, replays and search. The core
    domain has no dependency on the vanilla pool or particular encounters. -/
def vanillaDecisionRules : DecisionRules where
  env := vanillaEffectEnv
  setup := setupPartyCombat
  rooms := { travel := travelParty, advance := advanceParty, confirm := fun r => r.confirmVictory vanillaEffectEnv }

end Sts2Model.Content
