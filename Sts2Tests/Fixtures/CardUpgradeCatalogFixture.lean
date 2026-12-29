import Sts2Model.Content.Registry

namespace Sts2Tests.Fixtures.CardUpgradeCatalogFixture

open Sts2Model.Model Sts2Model.Content

private def showInstruction : UpgradeInstruction → String
  | .energy n => s!"energy:{n}"
  | .stars n => s!"stars:{n}"
  | .damage n => s!"damage:{n}"
  | .damageByLevel n => s!"damageByLevel:{n}"
  | .block n => s!"block:{n}"
  | .addKeyword kw => s!"add:{reprStr kw |>.splitOn "." |>.getLast!}"
  | .removeKeyword kw => s!"remove:{reprStr kw |>.splitOn "." |>.getLast!}"

def project (entry : String) : String :=
  match lookupCardUpgrade entry with
  | none => "missing"
  | some spec =>
    let ops := match spec.upgradeOps with
      | none => "unsupported"
      | some instructions => String.intercalate "," (instructions.map showInstruction)
    s!"{spec.maxUpgradeLevel}|{ops}"

def evalLine (line : String) : Except String String := do
  let ["CARD_UPGRADE_SPEC", entry] := line.trimAscii.toString.splitOn "\t"
    | throw "invalid upgrade vector"
  return project entry

end Sts2Tests.Fixtures.CardUpgradeCatalogFixture
