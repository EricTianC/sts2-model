import Sts2Model.Content.Characters.Silent
import Sts2Model.Replay.Timeline
import Sts2Model.Content.Registry

namespace Sts2Tests.Fixtures.NativeRewardsFixture

open Sts2Model.Core Sts2Model.Model Sts2Model.Run Sts2Model.Content

/-- Explicit ordered test stock; not a full unlocked character or shared pool. -/
def pool : StandardCombatRewardPools :=
  let card (id : String) (rarity : CardRarity) : RewardCardCandidate := ⟨ModelId.mkCard id, rarity, none⟩
  let potion (id : String) (rarity : PotionRewardRarity) : RewardPotionCandidate := ⟨ModelId.mkPotion id, rarity⟩
  { cards := [card "ACCELERANT" .uncommon, card "ADRENALINE" .rare, card "AFTERIMAGE" .rare,
      card "BACKFLIP" .common, card "BOUNCING_FLASK" .uncommon, card "BUBBLE_BUBBLE" .uncommon,
      card "CORROSIVE_WAVE" .rare, card "DAGGER_SPRAY" .common, card "DEADLY_POISON" .common,
      card "ENVENOM" .rare]
    potions := [potion "BEETLE_JUICE" .rare, potion "BLOCK_POTION" .common,
      potion "ENERGY_POTION" .common, potion "FRUIT_JUICE" .rare, potion "POISON_POTION" .common,
      potion "POWDERED_DEMISE" .uncommon, potion "VULNERABLE_POTION" .common] }

private def context : String → Except String (Nat × RoomType × Bool)
  | "m0" => pure (0, .monster, false)
  | "m1" => pure (1, .monster, false)
  | "m2" => pure (2, .monster, false)
  | "f0" => pure (0, .monster, true)
  | "f1" => pure (1, .monster, true)
  | "f2" => pure (2, .monster, true)
  | "b0" => pure (0, .boss, false)
  | "b1" => pure (1, .boss, false)
  | "z2" => pure (2, .boss, false)
  | t => throw s!"invalid native reward round: {t}"

private def project (result : RolledCombatRewards) : String :=
  let gold := result.gold.elim "-" toString
  let pot := result.potion.elim "-" (·.entry)
  let cards := result.cards.map fun c => c.modelId.entry ++ if c.upgraded then "+" else ""
  let list := if cards.isEmpty then "-" else String.intercalate "," cards
  s!"{gold}:{pot}:{list}:{result.potionOdds.currentValue.toBits}:{result.rarityOdds.currentValue.toBits}:{result.rewardsRng.counter}"

private def rollVector (pool : StandardCombatRewardPools) (seed : UInt64) (schedule : String) :
    Except String String := do
  let mut result : RolledCombatRewards :=
    { potionOdds := {}, rarityOdds := {}, rewardsRng := (PlayerRngSet.fromNativeSeed seed).rewards }
  let mut rounds := []
  for token in schedule.splitOn "," do
    let (act, room, forced) ← context token
    result ← rollStandardCombatRewards lookupCardUpgrade pool (.standard 0) act room result.potionOdds result.rarityOdds result.rewardsRng forced
    rounds := project result :: rounds
  return String.intercalate "|" rounds.reverse

def vector (seed : UInt64) (schedule : String) (thin : Bool) : Except String String := do
  let base := pool
  let pool := if thin then
    { base with cards := base.cards.filter (fun c => c.rarity != .rare || c.modelId.entry == "ADRENALINE") }
    else base
  rollVector pool seed schedule

private def unlocks (mask : Nat) : Except String SilentRewardUnlocks :=
  if mask ≥ 64 then .error "invalid Silent reward mask" else .ok
    { silent2 := mask.testBit 0, silent4 := mask.testBit 1, silent5 := mask.testBit 2, silent7 := mask.testBit 3
    , potion1 := mask.testBit 4, potion2 := mask.testBit 5 }

private def hashIds (id : α → ModelId) (items : List α) : UInt64 :=
  let add := fun h item => (id item).entry.foldl
    (fun acc c => Sts2Model.Replay.fnv1aByte acc (UInt8.ofNat c.toNat)) h
  let offset := Sts2Model.Replay.fnvOffsetBasis
  match items with
  | [] => offset
  | head :: rest => rest.foldl (fun h item => add (Sts2Model.Replay.fnv1aByte h 44) item) (add offset head)

def silentPoolVector (mask : Nat) : Except String String := do
  let pool ← silentRewardPools (← unlocks mask)
  return s!"{pool.cards.length}:{hashIds (·.modelId) pool.cards}|{pool.potions.length}:{hashIds (·.modelId) pool.potions}"

def silentVector (seed : UInt64) (mask : Nat) (schedule : String) : Except String String := do
  rollVector (← silentRewardPools (← unlocks mask)) seed schedule

private def flag (x : Bool) : String := if x then "1" else "0"

def upgrade (act : Nat) (bits : UInt32) : String :=
  let sample := Float32.ofBits bits
  s!"{flag (rollsCombatRewardUpgrade act .common sample)},{flag (rollsCombatRewardUpgrade act .rare sample)}"

def potionEdges (samples : String) : Except String String := do
  let rows ← (samples.splitOn ",").mapM fun raw => do
    let some bits := raw.toNat? | throw "invalid potion sample bits"
    let sample := Float32.ofBits bits.toUInt32
    let odds : PotionRewardOdds := {}
    let (m, afterM) := odds.rollFromSample .monster sample
    let (e, afterE) := odds.rollFromSample .elite sample
    let name := match PotionRewardRarity.fromSample sample with
      | .rare => "rare" | .uncommon => "uncommon" | .common => "common"
    return s!"{name}:{flag m},{afterM.currentValue.toBits}:{flag e},{afterE.currentValue.toBits}"
  return String.intercalate "|" rows

end Sts2Tests.Fixtures.NativeRewardsFixture
