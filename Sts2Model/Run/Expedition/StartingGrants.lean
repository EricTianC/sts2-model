import Sts2Model.Run.Expedition.Pickups

namespace Sts2Model.Run.Expedition

open Core Model Combat Hook

/-- Neow.cs:295–346 exposes just one modifier at a time, even if several
    independent gifts are pending. A deck replacement retires its blocked
    relic only after the last card has actually entered the deck. -/
private def nextGrant (s : Expedition) (remaining : List (String × StartingGrant)) (replacement : Bool) :
    Expedition := Id.run do
  let next := { s with phase := .ancient (if remaining.isEmpty then .settled else .grants remaining) }
  if replacement then
    if let some id := s.nav.rules.removeAfterReplacement then
      return { next with nav.grabBag := s.nav.grabBag.removeRelic id, nav.rules.removeAfterReplacement := none
                         personalRelicBag := s.personalRelicBag.map (·.removeRelic id) }
  return next

private def grantTier (card : CardInstance) : Nat :=
  match card.rarity with
  | .common => 0 | .uncommon => 1 | _ => 2

private def grantGrid (s : Expedition) (env : EffectEnv) (grant : StartingGrant) (rounds : Nat)
    (rest : List (String × StartingGrant)) : Except String Expedition := do
  let p ← s.singlePlayer
  let some spec := s.nativeCharacterPools | throw "missing starting card pool"
  let streams := s.nav.rngsFor p.playerId
  let some rng := streams.rewards | throw "missing player Rewards RNG"
  let (size, count, kind, force) ← match grant with
    | .draft => pure (3, 1, CardRarityOddsType.regularEncounter, false)
    | .sealedDeck => pure (30, 10, .regularEncounter, true)
    | .blitz => pure (10, 3, .blitzNeow, false)
    | .randomCards .. => throw "starting grant has no selector"
  -- Only CardReward and SealedDeck set IsCardReward; BlitzNeow does not.
  let cards := spec.combatRewardPools.cards
  let pool := if grant == .blitz then cards else spec.cardRewardPools [p.characterId] cards
  let (rolled, odds, next) ← rollStandardCombatCardsCount env.upgradeSpec pool 0 kind
    s.nav.rarityOdds rng size (!force) false
  let cards ← rolled.mapM fun c => Expedition.materializeOfferedCard env p.playerId "starting" c.candidate
  let options := if grant == .blitz then cards.mergeSort (fun a b => grantTier a ≤ grantTier b) else cards
  let nav := s.nav.setPlayerRngs p.playerId { streams with rewards := some next }
  return { s with nav := { nav with rarityOdds := odds }, phase := .ancient (.grid grant options count rounds rest) }

def beginGrant (s : Expedition) (env : EffectEnv) (grant : StartingGrant) (rest : List (String × StartingGrant)) :
    Except String Expedition := do
  match grant with
  | .draft => grantGrid s env grant 9 rest
  | .sealedDeck | .blitz => grantGrid s env grant 0 rest
  | .randomCards draws copies colorless replaces =>
    let p ← s.singlePlayer
    let some pools := s.standardRewardPools | throw "missing starting card pool"
    -- CardFactory.cs:215–225: Uniform keeps native order but skips Basic and Ancient.
    -- These direct grants lack IsCardReward, so CharacterCards adds no foreign pool.
    let cards := if colorless then pools.colorlessCards else pools.cards
    let pool := cards.filter fun c => c.rarity != .basic && c.rarity != .ancient
    let streams := s.nav.rngsFor p.playerId
    let some initial := streams.rewards | throw "missing player Rewards RNG"
    let mut rng := initial
    let mut deck := s.deckState p
    for _ in [:draws] do
      -- Independent singletons, not a distinct N-card offer. No upgrade roll.
      let (some pick, next) := rng.nextItem pool | throw "empty starting card pool"
      rng := next
      let card ← Expedition.materializeOfferedCard env p.playerId "starting" pick
      for _ in [:copies] do deck ← deck.add env.runRelic env.upgradeSpec card
    let nav := s.nav.setPlayerRngs p.playerId { streams with rewards := some rng }
    let granted := { s with nav }
    return nextGrant (granted.commitDeck deck) rest replaces

def finishGrantGrid (s : Expedition) (env : EffectEnv) (grant : StartingGrant) (cards : List CardInstance)
    (count rounds : Nat) (rest : List (String × StartingGrant)) (indices : List Nat) : Except String Expedition := do
  unless indices.length == count && indices.eraseDups.length == count do throw "invalid starting selection"
  let selected ← indices.mapM fun i => cards[i]?.elim (.error "starting card index out of range") .ok
  let taken ← if grant == .sealedDeck then Expedition.addPickupCards env s selected
    else Expedition.addBundleCards env s selected
  if rounds > 0 then grantGrid taken env grant (rounds - 1) rest
  else return nextGrant taken rest (grant != .blitz)

end Sts2Model.Run.Expedition
