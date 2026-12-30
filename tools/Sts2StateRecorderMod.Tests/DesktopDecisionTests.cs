using System.Text.Json.Nodes;
using Sts2StateRecorder;

namespace Sts2StateRecorderMod.Tests;

internal static partial class Program
{
    // Reflection fixtures: native member shapes and supplied query outcomes, not a second combat engine.
    private sealed record PlayCardAction(ulong OwnerId, uint? Id);
    private sealed record ModelId(string Entry);
    private sealed record Target(uint CombatId, bool IsHittable, bool Allowed);
    private sealed class CombatModel(string entry, string targetType, bool playable, params uint[] valid)
    {
        public ModelId Id { get; } = new(entry);
        public string TargetType { get; } = targetType;
        public object? _keywords { get; init; } = new();
        public object _energyCost { get; } = new();
        public bool CanPlay() => playable;
        public bool IsValidTarget(object? target) => target == null ? valid.Length == 0 :
            target is Target t ? valid.Contains(t.CombatId) : valid.Contains(0u);
        public bool IsQueued { get; init; }
        public string Usage { get; init; } = "CombatOnly";
        public bool PassesCustomUsabilityCheck { get; init; } = true;
    }

    private static class Gates
    {
        public static bool ShouldAllowTargeting(object combat, Target target, out object? preventer)
        {
            preventer = null;
            return target.Allowed;
        }
        public static bool CanEnableUseButton(string usage, bool inCombat, bool custom) =>
            (usage, inCombat, custom) == ("CombatOnly", true, true);
    }

    private sealed class CombatManager
    {
        public bool IsInProgress => true;
        public bool IsEnding => false;
        public bool PlayerActionsDisabled => false;
        public bool IsPlayerReadyToEndTurn(object player) => false;
    }

    private static void DesktopDecisionTests()
    {
        object playerId = new { NetId = 1UL };
        object Solo(string type, params object[] players) => new { NetService = new { Type = type }, State = new { Players = players } };
        object Mod(string id) => new { state = "Loaded", manifest = new { id } };
        Check(DesktopDecisions.SoloPlayer(Solo("Singleplayer", playerId)) == playerId &&
            DesktopDecisions.SoloPlayer(Solo("Singleplayer", playerId, playerId)) == null &&
            DesktopDecisions.SoloPlayer(Solo("Replay", playerId)) == null &&
            DesktopDecisions.SoloPlayer(Solo("Host", playerId)) == null &&
            DesktopDecisions.RecorderOnly(new[] { Mod("Sts2StateRecorder") }) &&
            !DesktopDecisions.RecorderOnly(new[] { Mod("Sts2StateRecorder"), Mod("Other") }),
            "replay, host, extra seats and third-party gameplay predicates are not vanilla solo evidence");

        var strike = new CombatModel("STRIKE_IRONCLAD", "AnyEnemy", true, 2, 4, 6);
        var defend = new CombatModel("DEFEND_IRONCLAD", "Self", true);
        var blocked = new CombatModel("STRIKE_IRONCLAD", "AnyEnemy", false, 2);
        var hand = new[] { blocked, strike, defend };
        var ids = new Dictionary<object, uint> { [strike] = 17, [defend] = 3 };
        var state = new { Hand = new { Cards = hand }, TurnNumber = 3, Phase = "Play" };
        var combat = new { CurrentSide = "Player", Enemies = new[]
            { new Target(2, true, true), new Target(4, false, true), new Target(6, true, false) } };
        var player = new
        {
            Creature = new { CombatState = combat, IsAlive = true, CombatId = 0u }, PlayerCombatState = state,
            CanUseOrRemovePotions = true, PotionSlots = new CombatModel?[]
            {
                null, new("FIRE_POTION", "AnyEnemy", true, 2, 4, 6), new("STRENGTH_POTION", "AnyPlayer", true, 0),
                new("FAIRY_IN_A_BOTTLE", "Self", true) { Usage = "Automatic" },
                new("FIRE_POTION", "AnyEnemy", true, 2) { IsQueued = true }
            }
        };
        object Run(bool empty, bool locked = false) => new
        {
            IsPotionUseLocked = locked, ActionQueueSynchronizer = new { CombatState = "PlayPhase" },
            ActionQueueSet = new { IsEmpty = empty }, ActionExecutor = new { IsRunning = false, IsPaused = false }
        };
        var room = new { Mode = "ActiveCombat", Ui = new
        {
            Hand = new { CurrentMode = "Play", PeekButton = new { IsPeeking = false }, _isDisabled = false },
            EndTurnButton = new { IsEnabled = true }
        } };
        var sample = new DesktopCombat(Run(true), player, new CombatManager(), room, new { ScreenCount = 0 }, ids,
            typeof(Gates), typeof(Gates));
        var menu = sample.Menu();
        Check(JsonNode.DeepEquals(menu["actions"], JsonNode.Parse("""
            [ {"kind":"play_card","hand_index":1,"combat_card_index":17,"entry":"STRIKE_IRONCLAD","target_type":"AnyEnemy","valid_targets":[2]},
              {"kind":"play_card","hand_index":2,"combat_card_index":3,"entry":"DEFEND_IRONCLAD","target_type":"Self","valid_targets":[]},
              {"kind":"use_potion","slot":1,"entry":"FIRE_POTION","target_type":"AnyEnemy","valid_targets":[2]},
              {"kind":"discard_potion","slot":1,"entry":"FIRE_POTION"},
              {"kind":"use_potion","slot":2,"entry":"STRENGTH_POTION","target_type":"AnyPlayer","valid_targets":[0]},
              {"kind":"discard_potion","slot":2,"entry":"STRENGTH_POTION"},
              {"kind":"discard_potion","slot":3,"entry":"FAIRY_IN_A_BOTTLE"},
              {"kind":"end_turn","turn_number":3} ]
            """)) && menu["unknown"]!.AsArray().Count == 0,
            $"whole native menu preserves sparse slots, targets and unselected alternatives: {menu}");
        var input = new DesktopDecisions.Input("session", "PlayCardAction", 1, menu);
        Check(input.Bind(new PlayCardAction(2, 9)) == null && input.Bind(new PlayCardAction(1, null)) == null &&
            input.Bind(new { OwnerId = 1UL, Id = 9u }) == null && input.Bind(new PlayCardAction(1, 0))?["action_id"]!.GetValue<uint>() == 0,
            "bind only a matching enqueue; zero is a real action ID");
        var unknownCombat = JsonNode.Parse("""
            {"domain":"combat","actions":[],"unknown":["play_card","use_potion","discard_potion","end_turn"]}
            """);
        Check(JsonNode.DeepEquals((sample with { Run = Run(false) }).Menu(), unknownCombat) &&
            JsonNode.DeepEquals((sample with { Overlays = new { ScreenCount = 1 } }).Menu(), unknownCombat),
            "queue backlog or a pending overlay cannot stand for a quiescent menu");
        var incomplete = (sample with { Hook = null }).Menu();
        Check(JsonNode.DeepEquals(incomplete["unknown"], JsonNode.Parse("[\"play_card\",\"use_potion\"]")) &&
            incomplete["actions"]!.AsArray().All(a => a!["kind"]!.GetValue<string>() is "discard_potion" or "end_turn"),
            "an unreadable targeting predicate invalidates complete kinds, not just an enemy");
        Check((sample with { Run = Run(true, true) }).Menu()["actions"]!.AsArray().All(a =>
                a!["kind"]!.GetValue<string>() is "play_card" or "end_turn") &&
            (sample with { CardIds = null }).Menu()["unknown"]!.ToJsonString() == "[\"play_card\"]",
            "no invented potion slots when locked or invented combat indices when unavailable");
        hand[0] = new CombatModel("BASH", "AnyEnemy", true, 2) { _keywords = null };
        Check(sample.Menu()["unknown"]!.ToJsonString() == "[\"play_card\"]" && hand[0]._keywords == null,
            "a cold keyword cache is not initialized by the observer");

        var pileCards = new List<object>();
        var pile = new { Type = "Hand", IsCombatPile = true, Cards = pileCards };
        object Card(string entry, int level, object? pile) => new { Id = new ModelId(entry), CurrentUpgradeLevel = level, Pile = pile };
        object first = Card("STRIKE_SILENT", 0, pile), last = Card("STRIKE_SILENT", 1, pile), hidden = Card("DEFEND_SILENT", 0, pile);
        pileCards.AddRange([first, hidden, last]);
        ids = new() { [first] = 5, [last] = 0 };
        object owner = new { PlayerCombatState = new { Hand = pile } };
        object Holder(object card, bool visible) => new { Visible = visible, CardNode = new { Model = card } };
        object Prefs(int min, int max, bool cancelable = false) => new
            { MinSelect = min, MaxSelect = max, Cancelable = cancelable, RequireManualConfirmation = min != max };
        object Screen(bool peek = false) => new
        {
            _prefs = Prefs(0, 999999999), PeekButton = new { IsPeeking = peek }, CurrentMode = "SimpleSelect",
            _selectedCards = Array.Empty<object>(), Holders = new[] { Holder(last, true), Holder(hidden, false), Holder(first, true) }
        };
        JsonObject Choice(string source, object screen, object[]? original = null) =>
            DesktopChoice.Menu(source, "1", 0, screen, owner, original, ids);
        var choice = Choice("FromHand", Screen());
        Check(JsonNode.DeepEquals(choice["choice"], JsonNode.Parse("""
            {"source":"FromHand","choice_id":0,"options":[
              {"option_index":0,"entry":"STRIKE_SILENT","upgrade_level":0,"combat_card_index":5,"deck_index":null,"pile":"Hand"},
              {"option_index":1,"entry":"STRIKE_SILENT","upgrade_level":1,"combat_card_index":0,"deck_index":null,"pile":"Hand"}],
             "raw_min_select":0,"raw_max_select":999999999,"min_select":0,"max_select":2,"cancelable":false}
            """)), "visibility filters, different upgrades and broad hand-selection limits survive projection");
        ids.Remove(last);
        Check(Choice("FromHand", Screen(true))["choice"]!["options"] == null &&
            Choice("FromHand", Screen())["unknown"]!.ToJsonString() == "[\"options\",\"bounds\"]",
            "peeking and missing registration must not appear as complete hand menus");
        var run = new { CurrentActIndex = 2, TotalFloor = 38 };
        var enemy = new { CombatId = 2u, ModelId = "MONSTER.SHRINKER_BEETLE", CurrentHp = 17, MaxHp = 38,
            Block = 2, Powers = new[] { new { Id = new ModelId("STRENGTH_POWER"), Amount = -1 } } };
        var chooser = new
        {
            Creature = new { CurrentHp = 11, MaxHp = 70, CombatState = new { RoundNumber = 4,
                CurrentSide = "Player", Creatures = new[] { enemy } } },
            Gold = 43, PotionSlots = new CombatModel?[] { null, new("FIRE_POTION", "AnyEnemy", true) { IsQueued = true } },
            PlayerCombatState = new { Phase = "Play", TurnNumber = 4, Energy = 0, Stars = 2, Hand = pile }
        };
        ids[hidden] = 42;
        Check(DesktopResources.Read(run, chooser, new CombatManager(), ids) == null,
            "a missing hand ID invalidates the decision state even when the card is not a candidate");
        ids[last] = 0;
        var resources = DesktopResources.Read(run, chooser, new CombatManager(), ids)!;
        pileCards.RemoveAt(1);
        Check(resources["combat"]!["hand"]![1]!["combat_card_index"]!.GetValue<uint>() == 42 &&
            resources["combat"]!["hand"]![2]!["current_upgrade_level"]!.GetValue<int>() == 1 &&
            resources["combat"]!["energy"]!.GetValue<int>() == 0 &&
            resources["combat"]!["creatures"]![0]!["powers"]![0]!["amount"]!.GetValue<int>() == -1 &&
            JsonNode.DeepEquals(resources["potion_slots"], JsonNode.Parse("""[null,{"entry":"FIRE_POTION","is_queued":true}]""")),
            "pending selection freezes the full hand, sparse queued potions and negative power amounts before answering");
        var outside = DesktopResources.Read(run, chooser, new { IsInProgress = false, IsEnding = false }, null)!;
        Check(outside["combat"] == null && outside["total_floor"]!.GetValue<int>() == 38 &&
            outside["current_hp"]!.GetValue<int>() == 11 && outside["gold"]!.GetValue<int>() == 43,
            "a deck choice outside combat does not reuse the previous battle");
        object offer = Card("DISCOVERY", 1, null);
        var required = Choice("FromChooseACardScreen", new { _cards = new[] { offer }, _canSkip = false });
        var optional = Choice("FromChooseACardScreen", new { _cards = new[] { offer }, _canSkip = true });
        Check(required["choice"]!["min_select"]!.GetValue<int>() == 1 && optional["choice"]!["min_select"]!.GetValue<int>() == 0 &&
            optional["choice"]!["cancelable"]!.GetValue<bool>() && optional["choice"]!["options"]![0]!["combat_card_index"] == null &&
            Choice("FromChooseACardScreen", new { _cards = new[] { offer } })["unknown"]!.ToJsonString() == "[\"bounds\"]",
            "mandatory, skippable and missing canSkip differ even with no registered pile");
        object other = Card("ACROBATICS", 0, null);
        var grid = Choice("FromSimpleGridForRewards", new { _prefs = Prefs(1, 1), _cards = new[] { other, offer } },
            [new { Card = offer }, new { Card = other }]);
        Check(grid["choice"]!["options"]![0]!["entry"]!.GetValue<string>() == "DISCOVERY" &&
            Choice("FromSimpleGrid", new { _prefs = Prefs(1, 1), _cards = new[] { offer } })["choice"]!["options"] == null,
            "simple-grid answer indices follow the command rather than the locale-sorted copy");
        var deck = new { Type = "Deck", Cards = new List<object>() };
        object removal = Card("STRIKE_SILENT", 0, deck);
        deck.Cards.AddRange([Card("STRIKE_SILENT", 0, deck), removal]);
        var deckChoice = Choice("FromDeckGeneric", new { _prefs = Prefs(1, 1, true), _cards = new[] { removal } });
        Check(deckChoice["choice"]!["options"]![0]!["deck_index"]!.GetValue<int>() == 1 &&
            deckChoice["choice"]!["cancelable"]!.GetValue<bool>() && deckChoice["choice"]!["min_select"]!.GetValue<int>() == 1,
            "deck cancellation is separate from the required nonempty selection and deck index is not display index");
        var viewport = Choice("FromCombatPile", new { _prefs = Prefs(1, 1), _grid = new
            { SortedCards = new[] { first }, _cardRows = Array.Empty<object>() } });
        Check(viewport["choice"]!["options"]![0]!["combat_card_index"]!.GetValue<uint>() == 5 &&
            viewport["choice"]!["max_select"] == null && viewport["unknown"]!.ToJsonString() == "[\"bounds\"]",
            "a virtualized or unready pile grid does not prove effective confirmation bounds");
    }
}
