import Sts2Tests.VanillaTests
import Sts2Tests.Corpus

namespace Sts2Tests.CombatDomain

def unitTests : List (String × Bool) :=
  Sts2Tests.combatVanillaTests

def corpus : Sts2Tests.Corpus.CorpusSpec := Sts2Tests.Corpus.combatCorpus

end Sts2Tests.CombatDomain
