import Sts2Tests.VanillaTests
import Sts2Tests.WitnessTests
import Sts2Tests.Corpus

namespace Sts2Tests.CoreDomain

def unitTests : List (String × Bool) :=
  Sts2Tests.coreVanillaTests ++
    Sts2Tests.WitnessTests.combatRngSeedWitnesses ++
    Sts2Tests.WitnessTests.oddsAndBagWitnesses

def corpus : Sts2Tests.Corpus.CorpusSpec := Sts2Tests.Corpus.coreCorpus

end Sts2Tests.CoreDomain
