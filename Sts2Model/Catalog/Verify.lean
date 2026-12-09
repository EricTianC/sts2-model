/-
  Pure kernel-checked count and ID uniqueness (`Nodup`) proofs for all extracted
  vanilla Relics (316) and Powers (304).
  Uses ZERO `sorry`, ZERO `axiom`, and ZERO `native_decide`.
-/
import Sts2Model.Catalog.Types
import Sts2Model.Catalog.Relics
import Sts2Model.Catalog.Powers

namespace Sts2Model.Catalog

private theorem relicsChunk0_len : relicsChunk0.length = 30 := rfl
private theorem relicsChunk0_sorted : isStrictlySorted (relicsChunk0.map (·.id)) = true := by decide
private theorem relicsChunk1_len : relicsChunk1.length = 30 := rfl
private theorem relicsChunk1_sorted : isStrictlySorted (relicsChunk1.map (·.id)) = true := by decide
private theorem relicsChunk2_len : relicsChunk2.length = 30 := rfl
private theorem relicsChunk2_sorted : isStrictlySorted (relicsChunk2.map (·.id)) = true := by decide
private theorem relicsChunk3_len : relicsChunk3.length = 30 := rfl
private theorem relicsChunk3_sorted : isStrictlySorted (relicsChunk3.map (·.id)) = true := by decide
private theorem relicsChunk4_len : relicsChunk4.length = 30 := rfl
private theorem relicsChunk4_sorted : isStrictlySorted (relicsChunk4.map (·.id)) = true := by decide
private theorem relicsChunk5_len : relicsChunk5.length = 30 := rfl
private theorem relicsChunk5_sorted : isStrictlySorted (relicsChunk5.map (·.id)) = true := by decide
private theorem relicsChunk6_len : relicsChunk6.length = 30 := rfl
private theorem relicsChunk6_sorted : isStrictlySorted (relicsChunk6.map (·.id)) = true := by decide
private theorem relicsChunk7_len : relicsChunk7.length = 30 := rfl
private theorem relicsChunk7_sorted : isStrictlySorted (relicsChunk7.map (·.id)) = true := by decide
private theorem relicsChunk8_len : relicsChunk8.length = 30 := rfl
private theorem relicsChunk8_sorted : isStrictlySorted (relicsChunk8.map (·.id)) = true := by decide
private theorem relicsChunk9_len : relicsChunk9.length = 30 := rfl
private theorem relicsChunk9_sorted : isStrictlySorted (relicsChunk9.map (·.id)) = true := by decide
private theorem relicsChunk10_len : relicsChunk10.length = 16 := rfl
private theorem relicsChunk10_sorted : isStrictlySorted (relicsChunk10.map (·.id)) = true := by decide

private theorem relicsSuffix10_sorted : isStrictlySorted (relicsChunk10.map (·.id)) = true := relicsChunk10_sorted
private theorem relicsSuffix9_sorted :
    isStrictlySorted ((relicsChunk9 ++ relicsChunk10).map (·.id)) = true := by
  apply strictlySorted_join _ _ _ relicsChunk9_sorted relicsSuffix10_sorted
  decide
private theorem relicsSuffix8_sorted :
    isStrictlySorted ((relicsChunk8 ++ relicsChunk9 ++ relicsChunk10).map (·.id)) = true := by
  apply strictlySorted_join _ _ _ relicsChunk8_sorted relicsSuffix9_sorted
  decide
private theorem relicsSuffix7_sorted :
    isStrictlySorted ((relicsChunk7 ++ relicsChunk8 ++ relicsChunk9 ++ relicsChunk10).map (·.id)) = true := by
  apply strictlySorted_join _ _ _ relicsChunk7_sorted relicsSuffix8_sorted
  decide
private theorem relicsSuffix6_sorted :
    isStrictlySorted ((relicsChunk6 ++ relicsChunk7 ++ relicsChunk8 ++ relicsChunk9 ++ relicsChunk10).map (·.id)) = true := by
  apply strictlySorted_join _ _ _ relicsChunk6_sorted relicsSuffix7_sorted
  decide
private theorem relicsSuffix5_sorted :
    isStrictlySorted ((relicsChunk5 ++ relicsChunk6 ++ relicsChunk7 ++ relicsChunk8 ++ relicsChunk9 ++ relicsChunk10).map (·.id)) = true := by
  apply strictlySorted_join _ _ _ relicsChunk5_sorted relicsSuffix6_sorted
  decide
private theorem relicsSuffix4_sorted :
    isStrictlySorted ((relicsChunk4 ++ relicsChunk5 ++ relicsChunk6 ++ relicsChunk7 ++ relicsChunk8 ++ relicsChunk9 ++ relicsChunk10).map (·.id)) = true := by
  apply strictlySorted_join _ _ _ relicsChunk4_sorted relicsSuffix5_sorted
  decide
private theorem relicsSuffix3_sorted :
    isStrictlySorted ((relicsChunk3 ++ relicsChunk4 ++ relicsChunk5 ++ relicsChunk6 ++ relicsChunk7 ++ relicsChunk8 ++ relicsChunk9 ++ relicsChunk10).map (·.id)) = true := by
  apply strictlySorted_join _ _ _ relicsChunk3_sorted relicsSuffix4_sorted
  decide
private theorem relicsSuffix2_sorted :
    isStrictlySorted ((relicsChunk2 ++ relicsChunk3 ++ relicsChunk4 ++ relicsChunk5 ++ relicsChunk6 ++ relicsChunk7 ++ relicsChunk8 ++ relicsChunk9 ++ relicsChunk10).map (·.id)) = true := by
  apply strictlySorted_join _ _ _ relicsChunk2_sorted relicsSuffix3_sorted
  decide
private theorem relicsSuffix1_sorted :
    isStrictlySorted ((relicsChunk1 ++ relicsChunk2 ++ relicsChunk3 ++ relicsChunk4 ++ relicsChunk5 ++ relicsChunk6 ++ relicsChunk7 ++ relicsChunk8 ++ relicsChunk9 ++ relicsChunk10).map (·.id)) = true := by
  apply strictlySorted_join _ _ _ relicsChunk1_sorted relicsSuffix2_sorted
  decide
private theorem relicsSuffix0_sorted :
    isStrictlySorted ((relicsChunk0 ++ relicsChunk1 ++ relicsChunk2 ++ relicsChunk3 ++ relicsChunk4 ++ relicsChunk5 ++ relicsChunk6 ++ relicsChunk7 ++ relicsChunk8 ++ relicsChunk9 ++ relicsChunk10).map (·.id)) = true := by
  apply strictlySorted_join _ _ _ relicsChunk0_sorted relicsSuffix1_sorted
  decide

theorem allRelics_count : allRelics.length = 316 := by
  rw [allRelics]
  simp only [List.length_append, relicsChunk0_len, relicsChunk1_len, relicsChunk2_len, relicsChunk3_len, relicsChunk4_len, relicsChunk5_len, relicsChunk6_len, relicsChunk7_len, relicsChunk8_len, relicsChunk9_len, relicsChunk10_len]

theorem allRelics_nodup : (allRelics.map (·.id)).Nodup := by
  apply isStrictlySorted_implies_nodup
  simpa [allRelics] using relicsSuffix0_sorted

def lookupRelic (id : String) : Option RelicCatalogEntry :=
  allRelics.find? (·.id == id)

private theorem powersChunk0_len : powersChunk0.length = 30 := rfl
private theorem powersChunk0_sorted : isStrictlySorted (powersChunk0.map (·.id)) = true := by decide
private theorem powersChunk1_len : powersChunk1.length = 30 := rfl
private theorem powersChunk1_sorted : isStrictlySorted (powersChunk1.map (·.id)) = true := by decide
private theorem powersChunk2_len : powersChunk2.length = 30 := rfl
private theorem powersChunk2_sorted : isStrictlySorted (powersChunk2.map (·.id)) = true := by decide
private theorem powersChunk3_len : powersChunk3.length = 30 := rfl
private theorem powersChunk3_sorted : isStrictlySorted (powersChunk3.map (·.id)) = true := by decide
private theorem powersChunk4_len : powersChunk4.length = 30 := rfl
private theorem powersChunk4_sorted : isStrictlySorted (powersChunk4.map (·.id)) = true := by decide
private theorem powersChunk5_len : powersChunk5.length = 30 := rfl
private theorem powersChunk5_sorted : isStrictlySorted (powersChunk5.map (·.id)) = true := by decide
private theorem powersChunk6_len : powersChunk6.length = 30 := rfl
private theorem powersChunk6_sorted : isStrictlySorted (powersChunk6.map (·.id)) = true := by decide
private theorem powersChunk7_len : powersChunk7.length = 30 := rfl
private theorem powersChunk7_sorted : isStrictlySorted (powersChunk7.map (·.id)) = true := by decide
private theorem powersChunk8_len : powersChunk8.length = 30 := rfl
private theorem powersChunk8_sorted : isStrictlySorted (powersChunk8.map (·.id)) = true := by decide
private theorem powersChunk9_len : powersChunk9.length = 30 := rfl
private theorem powersChunk9_sorted : isStrictlySorted (powersChunk9.map (·.id)) = true := by decide
private theorem powersChunk10_len : powersChunk10.length = 4 := rfl
private theorem powersChunk10_sorted : isStrictlySorted (powersChunk10.map (·.id)) = true := by decide

private theorem powersSuffix10_sorted : isStrictlySorted (powersChunk10.map (·.id)) = true := powersChunk10_sorted
private theorem powersSuffix9_sorted :
    isStrictlySorted ((powersChunk9 ++ powersChunk10).map (·.id)) = true := by
  apply strictlySorted_join _ _ _ powersChunk9_sorted powersSuffix10_sorted
  decide
private theorem powersSuffix8_sorted :
    isStrictlySorted ((powersChunk8 ++ powersChunk9 ++ powersChunk10).map (·.id)) = true := by
  apply strictlySorted_join _ _ _ powersChunk8_sorted powersSuffix9_sorted
  decide
private theorem powersSuffix7_sorted :
    isStrictlySorted ((powersChunk7 ++ powersChunk8 ++ powersChunk9 ++ powersChunk10).map (·.id)) = true := by
  apply strictlySorted_join _ _ _ powersChunk7_sorted powersSuffix8_sorted
  decide
private theorem powersSuffix6_sorted :
    isStrictlySorted ((powersChunk6 ++ powersChunk7 ++ powersChunk8 ++ powersChunk9 ++ powersChunk10).map (·.id)) = true := by
  apply strictlySorted_join _ _ _ powersChunk6_sorted powersSuffix7_sorted
  decide
private theorem powersSuffix5_sorted :
    isStrictlySorted ((powersChunk5 ++ powersChunk6 ++ powersChunk7 ++ powersChunk8 ++ powersChunk9 ++ powersChunk10).map (·.id)) = true := by
  apply strictlySorted_join _ _ _ powersChunk5_sorted powersSuffix6_sorted
  decide
private theorem powersSuffix4_sorted :
    isStrictlySorted ((powersChunk4 ++ powersChunk5 ++ powersChunk6 ++ powersChunk7 ++ powersChunk8 ++ powersChunk9 ++ powersChunk10).map (·.id)) = true := by
  apply strictlySorted_join _ _ _ powersChunk4_sorted powersSuffix5_sorted
  decide
private theorem powersSuffix3_sorted :
    isStrictlySorted ((powersChunk3 ++ powersChunk4 ++ powersChunk5 ++ powersChunk6 ++ powersChunk7 ++ powersChunk8 ++ powersChunk9 ++ powersChunk10).map (·.id)) = true := by
  apply strictlySorted_join _ _ _ powersChunk3_sorted powersSuffix4_sorted
  decide
private theorem powersSuffix2_sorted :
    isStrictlySorted ((powersChunk2 ++ powersChunk3 ++ powersChunk4 ++ powersChunk5 ++ powersChunk6 ++ powersChunk7 ++ powersChunk8 ++ powersChunk9 ++ powersChunk10).map (·.id)) = true := by
  apply strictlySorted_join _ _ _ powersChunk2_sorted powersSuffix3_sorted
  decide
private theorem powersSuffix1_sorted :
    isStrictlySorted ((powersChunk1 ++ powersChunk2 ++ powersChunk3 ++ powersChunk4 ++ powersChunk5 ++ powersChunk6 ++ powersChunk7 ++ powersChunk8 ++ powersChunk9 ++ powersChunk10).map (·.id)) = true := by
  apply strictlySorted_join _ _ _ powersChunk1_sorted powersSuffix2_sorted
  decide
private theorem powersSuffix0_sorted :
    isStrictlySorted ((powersChunk0 ++ powersChunk1 ++ powersChunk2 ++ powersChunk3 ++ powersChunk4 ++ powersChunk5 ++ powersChunk6 ++ powersChunk7 ++ powersChunk8 ++ powersChunk9 ++ powersChunk10).map (·.id)) = true := by
  apply strictlySorted_join _ _ _ powersChunk0_sorted powersSuffix1_sorted
  decide

theorem allPowers_count : allPowers.length = 304 := by
  rw [allPowers]
  simp only [List.length_append, powersChunk0_len, powersChunk1_len, powersChunk2_len, powersChunk3_len, powersChunk4_len, powersChunk5_len, powersChunk6_len, powersChunk7_len, powersChunk8_len, powersChunk9_len, powersChunk10_len]

theorem allPowers_nodup : (allPowers.map (·.id)).Nodup := by
  apply isStrictlySorted_implies_nodup
  simpa [allPowers] using powersSuffix0_sorted

def lookupPower (id : String) : Option PowerCatalogEntry :=
  allPowers.find? (·.id == id)

end Sts2Model.Catalog