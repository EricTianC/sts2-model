import Init.Data.Array.Perm

namespace Sts2Model.Core

/- `ListExtensions.StableShuffle` calls .NET 9 `List<T>.Sort` before drawing.
   Compare-equal objects have distinct identities. The three-element network and
   the large-partition path can both reverse ties. Follow GenericArraySortHelper
   (System.Private.CoreLib, ArraySortHelper.cs:412–559) for non-null elements. -/
namespace NativeSort

variable {α : Type} {input : List α}

private abbrev Buffer (input : List α) := { a : Array α // a.toList.Perm input }

private def swap (b : Buffer input) (i j : Nat) : Buffer input :=
  letI : Inhabited (Buffer input) := ⟨b⟩
  if hi : i < b.val.size then
    if hj : j < b.val.size then
      ⟨b.val.swap i j hi hj, (Array.perm_iff_toList_perm.mp (Array.swap_perm hi hj)).trans b.property⟩
    else panic! "invalid sort index"
  else panic! "invalid sort index"

variable [Inhabited α] (lt : α → α → Bool)

private def order (b : Buffer input) (i j : Nat) : Buffer input :=
  if lt b.val[j]! b.val[i]! then swap b i j else b

private def median (b : Buffer input) (i j k : Nat) : Buffer input :=
  order lt (order lt (order lt b i j) i k) j k

private def small (b : Buffer input) (lo n : Nat) : Buffer input := Id.run do
  if n == 3 then return median lt b lo (lo+1) (lo+2)
  let mut b := b
  for i in [1:n] do
    for d in [:i] do
      let j := lo + i - d
      if !lt b.val[j]! b.val[j-1]! then break
      b := swap b (j-1) j
  return b

private def downHeap (b : Buffer input) (lo root n : Nat) : Buffer input := Id.run do
  let mut b := b
  let mut i := root
  for _ in [:n] do
    let left := 2*i + 1
    if left ≥ n then break
    let child := if left+1 < n && lt b.val[lo+left]! b.val[lo+left+1]! then left+1 else left
    if !lt b.val[lo+i]! b.val[lo+child]! then break
    b := swap b (lo+i) (lo+child)
    i := child
  return b

private def heap (b : Buffer input) (lo n : Nat) : Buffer input := Id.run do
  let mut b := b
  for d in [1:n/2+1] do
    b := downHeap lt b lo (n/2-d) n
  for d in [1:n] do
    b := downHeap lt (swap b lo (lo+n-d)) lo 0 (n-d)
  return b

private def partition (b : Buffer input) (lo n : Nat) : Buffer input × Nat := Id.run do
  let mid := lo + (n-1)/2
  let last := lo + n - 1
  let mut b := swap (median lt b lo mid last) mid (last-1)
  let pivot := b.val[last-1]!
  let mut i := lo
  let mut j := last-1
  -- Each pass advances both cursors at least once, including on ties.
  for _ in [:n] do
    for _ in [i:last-1] do
      i := i+1
      if !lt b.val[i]! pivot then break
    for _ in [lo:j] do
      j := j-1
      if !lt pivot b.val[j]! then break
    if i ≥ j then break
    b := swap b i j
  return (swap b i (last-1), i)

private def introSort (b : Buffer input) (lo n : Nat) (depth : Nat) : Buffer input :=
  if n ≤ 16 then small lt b lo n else
    match depth with
    | 0 => heap lt b lo n
    | depth+1 =>
      let (b, pivot) := partition lt b lo n
      let right := introSort b (pivot+1) (lo+n-pivot-1) depth
      introSort right lo (pivot-lo) depth

private def sorted (xs : List α) : Buffer xs :=
  let a := xs.toArray
  introSort lt ⟨a, by simp [a]⟩ 0 a.size (2 * (a.size.log2 + 1))

end NativeSort

/-- Native comparison sort for identity-bearing values, with a strict comparator. -/
def nativeSort {α : Type} [Inhabited α] (lt : α → α → Bool) (xs : List α) : List α :=
  (NativeSort.sorted lt xs).val.toList

theorem nativeSort_perm {α : Type} [Inhabited α] (lt : α → α → Bool) (xs : List α) :
    (nativeSort lt xs).Perm xs := (NativeSort.sorted lt xs).property

end Sts2Model.Core
