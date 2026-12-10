/-
  Kernel-verified Character catalog & pool invariants (all 6 playable characters).
-/
import Sts2Model.Core.SortedList
import Sts2Model.Content.Characters.Ironclad
import Sts2Model.Content.Characters.Silent
import Sts2Model.Content.Characters.Defect
import Sts2Model.Content.Characters.Necrobinder
import Sts2Model.Content.Characters.Regent
import Sts2Model.Content.Characters.Fool

namespace Sts2Model.Content

open Sts2Model.Core

def allCharacterPoolData : List CharacterPoolData :=
  [ ironcladPoolData
  , silentPoolData
  , defectPoolData
  , necrobinderPoolData
  , regentPoolData
  , foolPoolData ]

def lookupCharacterPoolData (entry : String) : Option CharacterPoolData :=
  allCharacterPoolData.find? (·.characterId.entry == entry)

theorem allCharacterPoolData_length : allCharacterPoolData.length = 6 := by decide

theorem allCharacterPoolData_nodup : (allCharacterPoolData.map (·.characterId.entry)).Nodup := by decide

theorem ironcladRewardCardRows_length : ironcladRewardCardRows.length = 90 := by decide
theorem silentRewardCardRows_length : silentRewardCardRows.length = 91 := by decide
theorem defectRewardCardRows_length : defectRewardCardRows.length = 91 := by decide
theorem necrobinderRewardCardRows_length : necrobinderRewardCardRows.length = 91 := by decide
theorem regentRewardCardRows_length : regentRewardCardRows.length = 91 := by decide
theorem foolRewardCardRows_length : foolRewardCardRows.length = 90 := by decide

theorem ironcladRewardCardRows_nodup : (ironcladRewardCardRows.map (·.1)).Nodup :=
  nodup_of_sortStr _ (by decide)
theorem silentRewardCardRows_nodup : (silentRewardCardRows.map (·.1)).Nodup :=
  nodup_of_sortStr _ (by decide)
theorem defectRewardCardRows_nodup : (defectRewardCardRows.map (·.1)).Nodup :=
  nodup_of_sortStr _ (by decide)
theorem necrobinderRewardCardRows_nodup : (necrobinderRewardCardRows.map (·.1)).Nodup :=
  nodup_of_sortStr _ (by decide)
theorem regentRewardCardRows_nodup : (regentRewardCardRows.map (·.1)).Nodup :=
  nodup_of_sortStr _ (by decide)
theorem foolRewardCardRows_nodup : (foolRewardCardRows.map (·.1)).Nodup :=
  nodup_of_sortStr _ (by decide)

theorem allCharacterRelicPools_valid :
    allCharacterPoolData.all (fun d => d.relicPoolRows.length == 8) = true := by decide

theorem allCharacterClassPotions_valid :
    allCharacterPoolData.all (fun d => d.classPotionRows.length == 3) = true := by decide

end Sts2Model.Content
