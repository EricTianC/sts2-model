import Sts2Tests.VanillaTests
import Sts2Tests.ClassRelicTests
import Sts2Tests.SharedRelicWave1ATests
import Sts2Tests.OvergrowthWave2ATests
import Sts2Tests.OvergrowthWave2BTests
import Sts2Tests.Corpus

namespace Sts2Tests.CombatDomain

def unitTests : List (String × Bool) :=
  Sts2Tests.combatVanillaTests ++ Sts2Tests.ClassRelicTests.allClassRelicTests ++
    Sts2Tests.SharedRelicWave1ATests.allWave1ATests ++
    Sts2Tests.OvergrowthWave2ATests.allOvergrowthWave2ATests ++
    Sts2Tests.OvergrowthWave2BTests.allOvergrowthWave2BTests

def corpus : Sts2Tests.Corpus.CorpusSpec := Sts2Tests.Corpus.combatCorpus

end Sts2Tests.CombatDomain
