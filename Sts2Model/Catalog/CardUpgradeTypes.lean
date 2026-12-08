import Sts2Model.Core.Dec
import Sts2Model.Core.Enums

namespace Sts2Model.Catalog

open Sts2Model.Core

/-- Source-derived writes to modeled card instance fields, in `OnUpgrade` order.
    Dynamic values not stored on the instance belong to the level-specific play rules. -/
inductive UpgradeInstruction where
  | energy (delta : Int)
  | stars (delta : Int)
  | damage (delta : Dec)
  | block (delta : Dec)
  | addKeyword (keyword : CardKeyword)
  | removeKeyword (keyword : CardKeyword)
  deriving Repr, DecidableEq

end Sts2Model.Catalog
