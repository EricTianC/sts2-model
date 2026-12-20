namespace Sts2Model.Content

/-- `EncounterModel.Slots` is empty unless overridden, and includes unoccupied
    positions. It is independent of the order in which `GenerateMonsters` allocates IDs. -/
def vanillaEncounterSlots (entry : String) (dread : Bool := false) : List String :=
  match entry with
  | "AXEBOTS_NORMAL" => ["front"]
  | "DECIMILLIPEDE_ELITE" => ["segment1", "segment2", "segment3"]
  | "DENSE_VEGETATION_EVENT_ENCOUNTER" => ["wriggler1", "wriggler2", "wriggler3", "wriggler4"]
  | "EXOSKELETONS_NORMAL" | "PHANTASMAL_GARDENERS_ELITE" => ["first", "second", "third", "fourth"]
  | "EXOSKELETONS_WEAK" => ["first", "second", "third"]
  | "FABRICATOR_NORMAL" => ["bot1", "bot2", "fabricator", "bot3", "bot4"]
  | "FAKE_MERCHANT_EVENT_ENCOUNTER" => ["merchant"]
  | "FOGMOG_NORMAL" => ["illusion", "fogmog"]
  | "KAISER_CRAB_BOSS" => ["crusher", "rocket"]
  | "LIVING_FOG_NORMAL" => ["bomb1", "bomb2", "bomb3", "bomb4", "bomb5", "livingFog"]
  | "MYTES_NORMAL" => ["first", "second"]
  | "NIBBITS_NORMAL" => ["front", "back"]
  | "OVICOPTER_NORMAL" => ["egg1", "egg2", "egg3", "egg4", "egg5", "ovicopter"]
  | "PHROG_PARASITE_ELITE" => ["phrog", "wriggler1", "wriggler2", "wriggler3", "wriggler4"]
  | "QUEEN_BOSS" => ["amalgam", "queen"]
  | "THE_KIN_BOSS" => if dread then ["slot1", "slot2", "slot3", "leaderSlot"] else ["slot1", "slot2", "leaderSlot"]
  | "THE_OBSCURA_NORMAL" => ["illusion", "obscura"]
  | "TWO_TAILED_RATS_NORMAL" => ["first", "second", "third", "fourth", "fifth"]
  | _ => []

end Sts2Model.Content
