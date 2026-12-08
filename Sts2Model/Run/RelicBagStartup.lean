import Std.Data.HashSet.Basic
import Sts2Model.Run.Odds

namespace Sts2Model.Run

open Sts2Model.Core

namespace RelicGrabBag

def isPersonalRarity : RelicRarity → Bool
  | .common | .uncommon | .rare | .shop => true
  | _ => false

/-- `RelicGrabBag.Populate` shuffles only stored buckets, in first-insertion order.
    Each stored bucket seeds a child RNG even if it contains just one relic. -/
def shuffleStartupDeques : List RelicRarity → RelicGrabBag → Rng → RelicGrabBag × Rng
  | [], bag, rng => (bag, rng)
  | rarity :: rest, bag, rng =>
    let (deck, after) := Rng.unstableShuffle (bag.getDeque rarity) rng
    shuffleStartupDeques rest (bag.setDeque rarity deck) after

theorem shuffleStartupDeques_count (order : List RelicRarity) (bag : RelicGrabBag) (rng : Rng) :
    (shuffleStartupDeques order bag rng).2.counter = rng.counter + order.length := by
  induction order generalizing bag rng with
  | nil => simp [shuffleStartupDeques]
  | cons rarity rest ih =>
    rw [shuffleStartupDeques, ih]
    change (rng.counter + 1) + rest.length = rng.counter + (rarity :: rest).length
    simp only [List.length_cons]
    omega

/-- Generate a non-refreshing startup bag from an ordered, unlocked native pool.
    The shared bag may include Event and Ancient; the personal caller removes them first. -/
def fromOrderedStartupPool (rows : List (RelicRarity × ModelId)) (rng : Rng) :
    Except String (RelicGrabBag × Rng) := do
  let mut order := []
  let mut reverseBag : RelicGrabBag := {}
  let mut seen : Std.HashSet ModelId := ∅
  for (rarity, id) in rows do
    unless (isPersonalRarity rarity || rarity == .event || rarity == .ancient) &&
        id.category == ModelCategory.relic.slug && !seen.contains id do
      throw s!"invalid relic startup pool entry: {id.entry}"
    seen := seen.insert id
    let bucket := reverseBag.getDeque rarity
    if bucket.isEmpty then order := rarity :: order
    reverseBag := reverseBag.setDeque rarity (id :: bucket)
  let nativeOrder := order.foldl (fun bag r => bag.setDeque r (reverseBag.getDeque r).reverse) reverseBag
  return shuffleStartupDeques order.reverse nativeOrder rng

end RelicGrabBag
end Sts2Model.Run
