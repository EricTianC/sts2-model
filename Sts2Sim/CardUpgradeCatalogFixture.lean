import Sts2Model.Catalog.CardUpgrades

open Sts2Model.Catalog

private def showInstruction : UpgradeInstruction → String
  | .energy n => s!"energy:{n}"
  | .stars n => s!"stars:{n}"
  | .damage n => s!"damage:{n}"
  | .block n => s!"block:{n}"
  | .addKeyword kw => s!"add:{reprStr kw |>.splitOn "." |>.getLast!}"
  | .removeKeyword kw => s!"remove:{reprStr kw |>.splitOn "." |>.getLast!}"

private def project (entry : String) : String :=
  match cardUpgradeSpec entry with
  | none => "missing"
  | some (maxLevel, none) => s!"{maxLevel}|unsupported"
  | some (maxLevel, some ops) => s!"{maxLevel}|{String.intercalate "," (ops.map showInstruction)}"

def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected upgrade vector path")
  for line in ← IO.FS.lines path do
    if line.isEmpty then continue
    let ["CARD_UPGRADE_SPEC", entry] := line.trimAscii.toString.splitOn "\t"
      | throw (IO.userError "invalid upgrade vector")
    IO.println (project entry)
