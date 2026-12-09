/-
  Static Catalog Entry Structures & Sorted-Chunk Kernel Verification Helpers.
  Enables pure kernel verification (no `native_decide`, no `sorry`) of all
  vanilla Card (717), Relic (316), and Power (304) definitions extracted from `reference/sts2/`.
-/
import Sts2Model.Core.Enums
import Sts2Model.Core.SortedList

namespace Sts2Model.Catalog

open Sts2Model.Core

export Sts2Model.Core (isStrictlySorted isStrictlySorted_cons_lt isStrictlySorted_implies_nodup
  isStrictlySorted_append strictlySorted_join sortedDisjoint sortedDisjoint_correct
  allPoolsSortedDisjoint nodup_flatten_of_sortedDisjoint)

/-- Static canonical metadata for a vanilla Relic parsed from `MegaCrit.Sts2.Core.Models.Relics/*.cs`. -/
structure RelicCatalogEntry where
  id        : String
  className : String
  rarity    : RelicRarity
  deriving Repr, DecidableEq, Inhabited

/-- Static canonical metadata for a vanilla Power parsed from `MegaCrit.Sts2.Core.Models.Powers/*.cs`. -/
structure PowerCatalogEntry where
  id            : String
  className     : String
  powerType     : PowerType
  stackType     : PowerStackType
  instanceType  : PowerInstanceType
  allowNegative : Bool
  deriving Repr, DecidableEq, Inhabited

end Sts2Model.Catalog
