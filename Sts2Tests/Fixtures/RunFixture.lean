import Sts2Model.Content.Encounters.PartyCombat

namespace Sts2Tests.RunFixture

open Sts2Model.Core Sts2Model.Model Sts2Model.Run Sts2Model.Content Sts2Model.Combat

def env := vanillaEffectEnv
def seed := "FJCF0ZF4J1M1"
def team := ["SILENT", "FOOL", "IRONCLAD", "DEFECT"]

def start (text : String) (n : Nat) (profile : RunConfig) : Except String PartyRun := do
  (← prepareSeededRun text profile (team.take n)).begin

def begin (n : Nat) (profile : RunConfig) : Except String PartyRun := do
  let mut run ← start seed n profile
  for slot in [:n] do
    run ← run.choose env slot (.chooseAncientRelic (if n == 1 then 1 else 0))
    run ← run.choose env slot .leaveRoom
  return run

def vote (r : PartyRun) (c : MapCoord) := travelParty r (List.replicate r.seats.length c)

def room (n : Nat) (mode : RunConfig) : Except String PartyRun := do
  let r ← begin n mode
  let c :: _ ← r.nav.travelable env.runRelic | throw "missing first room"
  vote r c

def first (n : Nat) (mode : RunConfig) : Except String PartyBattle := do
  startPartyCombat (← room n mode)

end Sts2Tests.RunFixture
