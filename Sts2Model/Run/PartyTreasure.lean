import Sts2Model.Run.Party

namespace Sts2Model.Run.PartyRun

open Core Model Combat

/-- OneOffSynchronizer.cs:79–121. The hidden relics have already been
    reserved on entry. Apply chest effects once and expose the ballot. -/
def openTreasure (run : PartyRun) (env : EffectEnv) : Except String PartyRun := do
  unless run.nav.runState.currentRoom == .treasure && run.allAt .room &&
      !run.seats.any (·.progress.openedTreasureChest) do throw "not an unopened treasure room"
  let mut cur := run
  for slot in [:run.seats.length] do
    let s ← cur.atSeat slot
    -- ActMap deduplicates quest markers by model, not by owner. Each owner
    -- sees the original markers; merge removals only after their own pickup.
    let opened ← { s with nav.actMap := run.nav.actMap }.step env .openTreasureChest
    let quests := s.nav.actMap.quests.filter opened.nav.actMap.quests.contains
    cur ← cur.updateSeat slot { opened with nav.actMap.quests := quests }
  return cur

/-- RelicPickingResult.cs:39–98. Only survivors draw, in original seat order.
    At a fixed survivor count there are at most 2^256 generator states; a
    longer sequence of ties would repeat forever (the counter is not input). -/
private def fight (slots : List Nat) (stream : Rng) : Except String (Nat × Rng) := do
  let mut active := slots
  let mut rng := stream
  for _ in [:slots.length * 2^256] do
    if let [winner] := active then return (winner, rng)
    let mut moves := []
    for slot in active do
      let (move, next) := rng.nextInt 3
      moves := (slot, move) :: moves
      rng := next
    if let [a, b] := (moves.map Prod.snd).eraseDups then
      let losing := if (a + 1) % 3 == b then a else b
      active := moves.foldl (fun acc (slot, move) => if move == losing then acc else slot :: acc) []
  throw "nonterminating treasure relic fight"

/-- RelicGrabBag.cs:193–215. A previously removed relic is not reinserted. -/
private def moveToFallback (bag : RelicGrabBag) (id : ModelId) : RelicGrabBag :=
  let rest := bag.removeRelic id
  if rest.totalCount == bag.totalCount then bag
  else { rest with fallback := bag.fallback ++ [id] }

/-- TreasureRoomRelicSynchronizer.cs:204–329. The ballot determines the
    ordered awards *before* prompting any recipient for deck choices. -/
def treasureAwards (run : PartyRun) (votes : List (Option Nat)) :
    Except String (List (ModelId × Option Nat) × Rng) := do
  unless run.nav.runState.currentRoom == .treasure && run.allAt .room &&
      run.seats.all (·.progress.openedTreasureChest) && !run.treasureRelics.isEmpty do
    throw "no pending treasure ballot"
  unless votes.length == run.seats.length do throw "expected one treasure vote per seat"
  for choice in votes do
    if choice.any (· >= run.treasureRelics.length) then throw "treasure relic index out of range"
  if votes == [none] then return ([], run.nav.runState.rngSet.treasureRoomRelics)
  let ballot := votes.zipIdx
  let mut rng := run.nav.runState.rngSet.treasureRoomRelics
  let mut sole : List (ModelId × Option Nat) := []
  let mut fought : List (ModelId × Option Nat) := []
  let mut unclaimed := []
  for (id, index) in run.treasureRelics.zipIdx do
    let voters := ballot.filterMap fun (choice, slot) =>
      if choice == some index then some slot else none
    match voters with
    | [] => unclaimed := id :: unclaimed
    | [slot] => sole := (id, some slot) :: sole
    | _ =>
      let (winner, next) ← fight voters rng
      rng := next
      fought := (id, some winner) :: fought
  -- StableShuffle sorts by display index, already ascending after reverse.
  -- It always takes a child seed, even when all relics have winners.
  let (remaining, next) := Rng.unstableShuffle unclaimed.reverse rng
  let winners := sole.reverse ++ fought.reverse
  let losers := ballot.filterMap fun (choice, slot) =>
    if choice.isSome && !winners.any (·.2 == some slot) then some slot else none
  let prizes := remaining.zipIdx.map fun (id, i) => (id, losers[i]?)
  return (winners ++ prizes, next)

/-- One vote per seat: `none` skips, and card IDs belong to the relic
    actually received, including a consolation prize. -/
def resolveTreasure (run : PartyRun) (env : EffectEnv)
    (votes : List (Option Nat × Option (List CardInstanceId))) : Except String PartyRun := do
  let (awards, next) ← run.treasureAwards (votes.map Prod.fst)
  for (choice, cards) in votes do
    if choice.isNone && cards.isSome then throw "skipping treasure cannot select cards"
  let mut cur := { run with treasureRelics := [], nav.runState.rngSet.treasureRoomRelics := next }
  -- NTreasureRoomRelicCollection.cs:410,476–497 sorts by award type before
  -- obtaining each relic and moving it to every nonrecipient's fallback.
  for (id, recipient) in awards do
    if let some slot := recipient then
      let some (_, cards) := votes[slot]? | throw "missing treasure recipient"
      let s ← cur.atSeat slot
      cur ← cur.updateSeat slot (← s.step env (.obtainRelic id cards))
    for (seat, slot) in cur.seats.zipIdx do
      if recipient != some slot then
        let some bag := seat.progress.personalRelicBag | throw "missing personal relic bag"
        let updated := { seat with progress.personalRelicBag := some (moveToFallback bag id) }
        cur := { cur with seats := cur.seats.set slot updated }
  return cur

end Sts2Model.Run.PartyRun
