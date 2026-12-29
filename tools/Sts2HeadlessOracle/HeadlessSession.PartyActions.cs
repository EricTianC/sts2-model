using System.Text.Json.Nodes;
using MegaCrit.Sts2.Core.Combat;
using MegaCrit.Sts2.Core.Commands;
using MegaCrit.Sts2.Core.Entities.Cards;
using MegaCrit.Sts2.Core.Events;
using MegaCrit.Sts2.Core.GameActions;
using MegaCrit.Sts2.Core.Map;
using MegaCrit.Sts2.Core.Models;
using MegaCrit.Sts2.Core.Models.Events;
using MegaCrit.Sts2.Core.Models.Modifiers;
using MegaCrit.Sts2.Core.Rewards;
using MegaCrit.Sts2.Core.Runs;
using static Sts2StateRecorder.ReflectionAccessor;

namespace Sts2HeadlessOracle;

internal sealed partial class HeadlessSession
{
    private JsonArray PartyLocalActions()
    {
        var manager = RunManager.Instance;
        var player = _player!;
        var combat = CombatManager.Instance;
        var actions = new JsonArray();
        int seat = _runState!.GetPlayerSlotIndex(player);
        if (_pendingChoice == null && (manager.IsGameOver || manager.HasRunEnded)) return actions;
        if (_pendingChoice == null && combat.IsInProgress)
        {
            if (combat.IsPlayerReadyToEndTurn(player))
            {
                if (!combat.AllPlayersReadyToEndTurn() && combat.CanUnEndTurn(player))
                    actions.Add(new JsonObject { ["kind"] = "undo_end_turn", ["seat"] = seat,
                        ["turn_number"] = player.PlayerCombatState!.TurnNumber });
                return actions;
            }
            if (player.Creature.IsDead || player.PlayerCombatState?.Phase != PlayerTurnPhase.Play ||
                manager.ActionQueueSet.ActionQueueIsPaused(player.NetId)) return actions;
        }

        // Use each engine's own local UI domain. In particular, neither a
        // remote hidden card nor a reward offer is reconstructed on the host.
        var vote = manager.MapSelectionSynchronizer.GetVote(player);
        JsonArray offered = LegalActions()["actions"]!.AsArray();
        for (int i = 0; i < offered.Count; i++)
        {
            var row = offered[i]!.AsObject();
            offered[i] = null;
            string kind = row["kind"]!.GetValue<string>();
            if (kind == "select_map_node" && vote is { } v && row["col"]!.GetValue<int>() == v.coord.col &&
                row["row"]!.GetValue<int>() == v.coord.row) continue;
            if (kind == "choose_event_option" && manager.EventSynchronizer.GetPlayerVote(player) == row["index"]!.GetValue<int>()) continue;
            if (kind == "advance_act" && ((List<bool>)GetMember(manager.ActChangeSynchronizer, "_readyPlayers")!)[seat]) continue;
            row["seat"] = seat;
            if (kind == "rest" && row["option"]!.GetValue<string>() == "MEND")
            {
                if (CanStartMend())
                    for (int target = 0; target < _runState.Players.Count; target++)
                    {
                        if (target == seat) continue;
                        var mend = row.DeepClone().AsObject();
                        mend["target_seat"] = target;
                        actions.Add(mend);
                    }
                continue;
            }
            if (kind == "answer_choice") row["choice_id"] = _pendingChoice!.ChoiceId;
            row.Remove("reward_instance_id");
            JsonArray? targets = row["valid_targets"]?.AsArray();
            row.Remove("valid_targets");
            if (targets is { Count: > 0 })
            {
                // The manual targeter is stricter than the backend's same-side
                // test. NTargetManager:524–533 and NControllerCardPlay:229–231
                // allow other living players only, never the owner or a pet.
                bool ally = row["target_type"]!.GetValue<string>() == nameof(TargetType.AnyAlly);
                for (int j = 0; j < targets.Count; j++)
                {
                    uint id = targets[j]!.GetValue<uint>();
                    if (ally && (combat.DebugOnlyGetState()!.GetCreature(id)?.Player is not { } teammate || teammate == player))
                        continue;
                    var aimed = j == targets.Count - 1 ? row : row.DeepClone().AsObject();
                    aimed["target_id"] = id;
                    actions.Add(aimed);
                }
            }
            else actions.Add(row);
        }
        return actions;
    }

    private void ValidatePartyAction(JsonObject req)
    {
        if (req["kind"]?.GetValue<string>() is not { } kind || req["seat"]?.GetValue<int>() is not int seat ||
            seat < 0 || seat > _partyHost!.Peers.Count)
            throw new ArgumentException("Expected a legal party action and zero-based seat.");
        string? key = kind switch
        {
            "play_card" => "combat_card_index",
            "choose_event_option" => "index",
            "rest" => "option",
            "select_map_node" => "row",
            "claim_reward" => "reward_index",
            "use_potion" or "discard_potion" => "slot",
            "buy" => "entry_id",
            _ => null
        };
        if (key != null && req[key] == null || kind == "select_map_node" && req["col"] == null ||
            kind == "take_treasure" && !req.ContainsKey("index") ||
            kind == "rest" && req["option"]!.GetValue<string>() == "MEND" && req["target_seat"] == null)
            throw new ArgumentException($"Missing {kind} action arguments.");
        foreach (var node in _partyActions!)
        {
            var row = node!.AsObject();
            if (row["seat"]!.GetValue<int>() != seat || row["kind"]!.GetValue<string>() != kind ||
                !JsonNode.DeepEquals(req["target_id"], row["target_id"]) || !JsonNode.DeepEquals(req["card_index"], row["card_index"])) continue;
            if (req.Any(p => p.Key is not ("cmd" or "id") && !(kind == "answer_choice" && p.Key == "option_indices") &&
                (!row.TryGetPropertyValue(p.Key, out var val) || !JsonNode.DeepEquals(val, p.Value)))) continue;
            if (kind == "answer_choice")
            {
                var choice = row["choice"]!;
                if (req["option_indices"] is not JsonArray indices) throw new ArgumentException("Supply option_indices.");
                int count = choice["options"]!.AsArray().Count;
                var unique = new HashSet<int>();
                if (indices.Count < choice["min_select"]!.GetValue<int>() && !(indices.Count == 0 && choice["cancelable"]?.GetValue<bool>() == true) ||
                    indices.Count > choice["max_select"]!.GetValue<int>() || indices.Any(i =>
                        i?.GetValue<int>() is not int index || index < 0 || index >= count || !unique.Add(index)))
                    throw new ArgumentException("Invalid party choice indices.");
            }
            return;
        }
        throw new ArgumentException("No current legal action matches the seat and arguments.");
    }

    private void ExecutePartyAction(JsonObject req)
    {
        var manager = RunManager.Instance;
        var player = _player!;
        if (_runState!.GetPlayerSlotIndex(player) != req["seat"]!.GetValue<int>())
            throw new InvalidOperationException("Wrong engine for this seat.");
        switch (req["kind"]!.GetValue<string>())
        {
            case "select_map_node":
                if (_runState.GameMode == GameMode.Blitz) manager.Proceed();
                else manager.MapSelectionSynchronizer.OnLocalPlayerVotedFor(new MapCoord
                    { col = req["col"]!.GetValue<int>(), row = req["row"]!.GetValue<int>() });
                break;
            case "choose_event_option":
                int index = req["index"]!.GetValue<int>();
                if (manager.EventSynchronizer.GetLocalEvent() is Neow neow &&
                    neow.CurrentOptions[index].TextKey == ModelDb.GetId<Draft>().Entry)
                    StartSynchronousSelection(() => ChoosePartyDraft(neow.CurrentOptions[index], index));
                else manager.EventSynchronizer.ChooseLocalOption(index);
                break;
            case "play_card":
                manager.ActionQueueSynchronizer.RequestEnqueue(PreparePlayCard(req));
                break;
            case "use_potion":
                var target = req["target_id"]?.GetValue<uint>();
                player.PotionSlots[req["slot"]!.GetValue<int>()]!.EnqueueManualUse(target == null ? null :
                    CombatManager.Instance.DebugOnlyGetState()!.GetCreature(target.Value));
                break;
            case "discard_potion":
                manager.ActionQueueSynchronizer.RequestEnqueue(new DiscardPotionGameAction(player,
                    req["slot"]!.GetValue<uint>(), CombatManager.Instance.IsInProgress));
                break;
            case "end_turn":
                manager.ActionQueueSynchronizer.RequestEnqueue(new EndPlayerTurnAction(player, player.PlayerCombatState!.TurnNumber));
                break;
            case "undo_end_turn":
                manager.ActionQueueSynchronizer.RequestEnqueue(new UndoEndPlayerTurnAction(player, player.PlayerCombatState!.TurnNumber));
                break;
            case "answer_choice":
                AnswerPartyChoice(req["option_indices"]!.AsArray());
                break;
            case "claim_reward":
                _suspendedOperations.Add(ClaimReward(req));
                _events.Clear();
                break;
            case "proceed_rewards":
                _suspendedOperations.Add(ProceedRewards());
                _events.Clear();
                break;
            case "open_chest" when _roomPanel is PartyTreasure chest:
                _suspendedOperations.Add(chest.Open());
                break;
            case "take_treasure" when _roomPanel is PartyTreasure:
                manager.TreasureRoomRelicSynchronizer.PickRelicLocally(req["index"]?.GetValue<int>());
                break;
            case "confirm_victory":
                _suspendedOperations.Add(ConfirmArchitect());
                break;
            case "advance_act":
                manager.ActChangeSynchronizer.SetLocalPlayerReady();
                break;
            case "rest" when _roomPanel is RestSitePanel camp && req["option"]!.GetValue<string>() == "MEND":
                StartMend(camp, req);
                break;
            case "rest" or "buy" or "leave_room":
                _suspendedOperations.Add(RunRoomAction(req["kind"]!.GetValue<string>(), req)
                    ?? throw new InvalidOperationException("Inactive party room."));
                break;
            default: throw new NotSupportedException("Unsupported party action.");
        }
    }

    // EventSynchronizer:249–272 sends the chosen option *after* starting it.
    // Yield at the UI's BeforeChosen hook so the synchronous test selector
    // cannot hold that packet until all ten Draft picks have been made.
    private async Task ChoosePartyDraft(EventOption option, int index)
    {
        static async Task PresentDraft(EventOption _) => await Task.Yield();
        var manager = RunManager.Instance;
        var events = manager.EventSynchronizer;
        var stack = manager.CardSelectorStack;
        using var scope = stack.PushSelector(_player!, stack.LocalSelector!);
        option.BeforeChosen += PresentDraft;
        try { events.ChooseLocalOption(index); }
        finally { option.BeforeChosen -= PresentDraft; }
        // Await only this option, not remote drafts still waiting for input.
        var chosen = ((List<Task>)GetMember(events, "_pendingOptionTasks")!)[^1];
        HeadlessBootstrap.SyncCtx.Pump();
        await chosen;
    }

    // CardSelectCmd's local test selector replaces the UI, including its send.
    // Supply that send once, on the owning peer only. The native client must
    // regain control before its paused action can receive the host's resume.
    private void AnswerPartyChoice(JsonArray indices)
    {
        if (_pendingChoice is PendingBundleChoice bundle)
        {
            AnswerBundle(bundle, indices);
            return;
        }
        var pending = (PendingCardChoice)_pendingChoice!;
        if (pending.Source == nameof(CardReward))
        {
            // Draft uses CardReward.OnSelect, which sends the reserved index
            // itself. CardSelectCmd's test selector below does not.
            _pendingChoice = null;
            ResumeSynchronousSelection(indices.Single()!.GetValue<int>());
            return;
        }
        var positions = indices.Select(i => i!.GetValue<int>()).ToList();
        var selected = positions.Select(i => pending.Options[i]).ToList();
        if (pending.ChoiceId is { } id)
        {
            PlayerChoiceResult choice = pending.Source switch
            {
                nameof(CardSelectCmd.FromSimpleGrid) or nameof(CardSelectCmd.FromSimpleGridForRewards)
                    => PlayerChoiceResult.FromIndexes(positions),
                nameof(CardSelectCmd.FromChooseACardScreen) => PlayerChoiceResult.FromIndex(positions.Count == 0 ? -1 : positions.Single()),
                nameof(CardSelectCmd.FromDeckGeneric) or nameof(CardSelectCmd.FromDeckForUpgrade) or
                    nameof(CardSelectCmd.FromDeckForEnchantment) or nameof(CardSelectCmd.FromDeckForTransformation)
                    => PlayerChoiceResult.FromMutableDeckCards(selected),
                _ when pending.IsCombatPileChoice => PlayerChoiceResult.FromMutableCombatCards(selected),
                _ => throw new NotSupportedException($"Unsupported party choice {pending.Source}.")
            };
            RunManager.Instance.PlayerChoiceSynchronizer.SyncLocalChoice(_player!, id, choice);
        }
        _pendingChoice = _queuedChoices.TryDequeue(out var next) ? next : null;
        pending.Completion!.SetResult(selected);
    }
}
