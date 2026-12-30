import Sts2Model.Run.Expedition.State

namespace Sts2Model.Run

open Core Model Combat Hook Command

/-- An ordered selector, not the powerset of a deck. The answer is always in
    click order. Candidates are permanent instance IDs, except for generated
    grids whose templates can share an ID, so those use original slot numbers.
    An empty answer can also be a cancellation outside the stated bounds. -/
structure RoomSelection where
  candidates : List Nat
  minCount : Nat
  maxCount : Nat
  canCancel : Bool := false
  isGrid : Bool := false
  /-- A suspended event may already have changed the deck. This persistent
      snapshot is for displaying choices only; the reply commits the action. -/
  eventDeck : Option (List CardInstance) := none
  deriving Repr, DecidableEq

namespace RoomSelection

/-- Resolve a filtered candidate in the full deck at the point of selection.
    A missing instance in that deck never falls back to a pre-event card. -/
def deckCard? (d : RoomSelection) (committed : List CardInstance) (id : CardInstanceId) :
    Option (CardInstance × Nat) :=
  let deck := d.eventDeck.getD committed
  let i := deck.findIdx (·.instanceId == id)
  deck[i]?.map (·, i)

def accepts (d : RoomSelection) (ids : List Nat) : Bool :=
  (d.canCancel && ids.isEmpty || (d.minCount ≤ ids.length && ids.length ≤ d.maxCount)) &&
  ids.eraseDups.length == ids.length && ids.all d.candidates.contains

/-- `ICardSelector.GetSelectedCards` uses positions within the filtered list;
    a recording of `FromMutableDeckCards` instead uses the whole deck. -/
def decode (d : RoomSelection) (indices : List Nat) : Except String (List Nat) := do
  let ids ← indices.mapM fun i => d.candidates[i]?.elim (.error "room selection index out of range") .ok
  unless d.accepts ids do throw "invalid room selection"
  return ids

/-- CardSelectCmd.cs:365–380,414–434,505–523,573–611. Auto-picks do not
    request input. Preserve the preferences' bounds even on a short deck. -/
def prompt (ids : List Nat) (low high : Nat) : Option RoomSelection :=
  if ids.length ≤ low then none else some { candidates := ids, minCount := low, maxCount := high }

def matching (p : Player) (filter : CardInstance → Bool) : List CardInstanceId :=
  p.deck.filterMap fun c => if filter c then some c.instanceId else none

/-- FromDeckForRemoval orders curses before the rest of the deck, stably.
    FromDeckGeneric, transformation, upgrades and enchantment use deck order. -/
def removable (p : Player) (filter : CardInstance → Bool := fun _ => true) : List CardInstanceId :=
  let (curses, rest) := p.deck.foldr (fun c (front, back) =>
    if !c.isRemovable || !filter c then (front, back)
    else if c.cardType == .curse then (c.instanceId :: front, back)
    else (front, c.instanceId :: back)) ([], [])
  curses ++ rest

def transformable (p : Player) : List CardInstanceId :=
  matching p fun c => c.cardType != .quest && c.isRemovable

/-- FromDeckForEnchantment sorts the supplied subset *back* into deck order
    (CardSelectCmd.cs:509–524), even when its source was shuffled. -/
def pickup (env : EffectEnv) (s : Expedition) (p : Player) (mid : ModelId) :
    Except String (Option RoomSelection) := do
  match (env.runRelic mid).pickup with
  | .enchantDeck kind _ (.range lo hi) | .enchantDeck kind _ (.shuffledRange lo hi) =>
    return prompt (matching p (kind.canEnchant ·)) lo hi
  | .upgradeDeckCards n => return prompt (matching p (canOfferCardUpgradeWith env.upgradeSpec)) n n
  | .removeDeckCards n _ | .grantDeckCards _ _ (.removeFirst n) => return prompt (removable p) n n
  | .duplicateDeckCard => return prompt (matching p (·.cardType != .quest)) 1 1
  | .transformDeck (.chosen n _) => return prompt (transformable p) n n
  | .transformDeck (.chosenToCard _ n) => return prompt (transformable p) 0 n
  | .storeDeckCards n =>
    if s.currentHp == 0 then return none
    let candidates ← p.deck.filterM fun c => do
      if !c.isRemovable then return false
      let some spec := env.upgradeSpec c.modelId.entry | throw s!"unknown deck card: {c.modelId.entry}"
      return c.upgradeLevel < spec.maxUpgradeLevel
    return prompt (removable { p with deck := candidates }) n n
  | _ => return none

end RoomSelection
end Sts2Model.Run
