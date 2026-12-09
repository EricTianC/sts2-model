-- AUTO-GENERATED from the four Temporary*Power base classes.
namespace Sts2Model.Catalog

/-- Linked stat and sign read by the temporary power's lifecycle. -/
def temporaryPowerLink : String → Option (String × Int)
  | "ANTICIPATE_POWER" => some ("DEXTERITY_POWER", 1)
  | "CHO_BARBS_POWER" => some ("THORNS_POWER", 1)
  | "COORDINATE_POWER" => some ("STRENGTH_POWER", 1)
  | "CRUSH_UNDER_POWER" => some ("STRENGTH_POWER", -1)
  | "DARK_SHACKLES_POWER" => some ("STRENGTH_POWER", -1)
  | "DYING_STAR_POWER" => some ("STRENGTH_POWER", -1)
  | "ENFEEBLING_TOUCH_POWER" => some ("STRENGTH_POWER", -1)
  | "FADE_POWER" => some ("DEXTERITY_POWER", 1)
  | "FEEDING_FRENZY_POWER" => some ("STRENGTH_POWER", 1)
  | "FLEX_POTION_POWER" => some ("STRENGTH_POWER", 1)
  | "FOCUSED_STRIKE_POWER" => some ("FOCUS_POWER", 1)
  | "HELICAL_DART_POWER" => some ("DEXTERITY_POWER", 1)
  | "HOTFIX_POWER" => some ("FOCUS_POWER", 1)
  | "HYPERBEAM_FOCUS_DOWN_POWER" => some ("FOCUS_POWER", -1)
  | "MANGLE_POWER" => some ("STRENGTH_POWER", -1)
  | "MONARCHS_GAZE_STRENGTH_DOWN_POWER" => some ("STRENGTH_POWER", -1)
  | "PIERCING_WAIL_POWER" => some ("STRENGTH_POWER", -1)
  | "REPTILE_TRINKET_POWER" => some ("STRENGTH_POWER", 1)
  | "SETUP_STRIKE_POWER" => some ("STRENGTH_POWER", 1)
  | "SHACKLING_POTION_POWER" => some ("STRENGTH_POWER", -1)
  | "SPEED_POTION_POWER" => some ("DEXTERITY_POWER", 1)
  | "SYNCHRONIZE_POWER" => some ("FOCUS_POWER", 1)
  | _ => none

end Sts2Model.Catalog
