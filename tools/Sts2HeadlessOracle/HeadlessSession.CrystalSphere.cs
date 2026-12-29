using System.Text.Json.Nodes;
using MegaCrit.Sts2.Core.Entities.Cards;
using MegaCrit.Sts2.Core.Entities.Potions;
using MegaCrit.Sts2.Core.Events.Custom.CrystalSphereEvent;
using Tool = MegaCrit.Sts2.Core.Events.Custom.CrystalSphereEvent.CrystalSphereMinigame.CrystalSphereToolType;
using static Sts2StateRecorder.ReflectionAccessor;

namespace Sts2HeadlessOracle;

internal sealed partial class HeadlessSession
{
    private CrystalSphereScreen? _crystalSphere;

    // PlayMinigame ignores ShowScreen's return value. Keep its original await
    // and the enclosing EventSynchronizer task parked until the last click.
    internal static bool ShowCrystalSphere(CrystalSphereMinigame grid)
    {
        if (_active is not { _continuous: true, _runState.Players.Count: 1 } session || grid.Owner != session._player)
            throw new NotSupportedException("Crystal Sphere requires a continuous solo run.");
        session._crystalSphere = new CrystalSphereScreen(grid);
        grid.Finished += () => session._crystalSphere = null;
        return false;
    }

    private void CancelCrystalSphere()
    {
        _crystalSphere?.Cancel();
        _crystalSphere = null;
    }

    private sealed class CrystalSphereScreen(CrystalSphereMinigame game)
    {
        private Task? _click;
        private readonly string[] _kinds = [.. game.Items.Select(item => ItemKind(item.ToSerializable()))];
        private readonly List<CrystalSphereItem> _revealed = (List<CrystalSphereItem>)GetMember(game, "_revealed")!;

        // A reveal may itself await a command. Don't accept another click or
        // expose the overlay while the one-off rewards have control.
        internal bool Waiting => game.DivinationCount > 0 && _click is not { IsCompleted: false };
        internal void Cancel() => game.ForceMinigameEnd();

        internal void AddActions(JsonArray actions)
        {
            actions.Add(new JsonObject { ["kind"] = "sphere_tool", ["tool"] = "small" });
            actions.Add(new JsonObject { ["kind"] = "sphere_tool", ["tool"] = "big" });
            // NCrystalSphereCell.cs:101–102,131–132: no mouse or focus after
            // clearing, even though calling CellClicked directly spends a use.
            foreach (CrystalSphereCell cell in game.cells)
                if (cell.IsHidden)
                    actions.Add(new JsonObject { ["kind"] = "sphere_click", ["x"] = cell.X, ["y"] = cell.Y });
        }

        internal Task Step(string kind, JsonObject req)
        {
            if (kind == "sphere_tool")
            {
                game.SetTool(req["tool"]?.GetValue<string>() switch
                {
                    "small" => Tool.Small,
                    "big" => Tool.Big,
                    _ => throw new ArgumentException("sphere_tool requires 'small' or 'big'.")
                });
                return Task.CompletedTask;
            }
            int x = req["x"]?.GetValue<int>() ?? throw new ArgumentException("sphere_click requires 'x'.");
            int y = req["y"]?.GetValue<int>() ?? throw new ArgumentException("sphere_click requires 'y'.");
            return _click = game.CellClicked(game.cells[x, y]);
        }

        // Full layout is audit evidence only. Legal actions use fog, not items.
        internal JsonObject View()
        {
            var cleared = new JsonArray();
            foreach (CrystalSphereCell cell in game.cells)
                if (!cell.IsHidden) cleared.Add(new JsonArray(cell.X, cell.Y));
            var items = new JsonArray();
            foreach (CrystalSphereItem item in game.Items)
                items.Add(new JsonObject
                {
                    ["kind"] = _kinds[items.Count], ["x"] = item.Position.X, ["y"] = item.Position.Y,
                    ["revealed"] = _revealed.Contains(item)
                });
            return new JsonObject
            {
                ["width"] = game.GridSize.X, ["height"] = game.GridSize.Y, ["remaining"] = game.DivinationCount,
                ["tool"] = game.CrystalSphereTool switch
                {
                    Tool.Small => "small", Tool.Big => "big",
                    _ => throw new InvalidOperationException($"Unknown Crystal Sphere tool {game.CrystalSphereTool}.")
                },
                ["cleared"] = cleared, ["items"] = items, ["placed_all"] = game.PlacedAllItems
            };
        }

        private static string ItemKind(SerializableCrystalSphereItem item) => item.type switch
        {
            CrystalSphereItemType.Relic => "relic",
            CrystalSphereItemType.Curse => "curse",
            CrystalSphereItemType.Gold => item.isBigGold ? "gold_big" : "gold_small",
            CrystalSphereItemType.Potion when item.potionRarity == PotionRarity.Common => "potion_common",
            CrystalSphereItemType.Potion when item.potionRarity == PotionRarity.Uncommon => "potion_uncommon",
            CrystalSphereItemType.Potion when item.potionRarity == PotionRarity.Rare => "potion_rare",
            CrystalSphereItemType.CardReward when item.cardRarity == CardRarity.Common => "card_common",
            CrystalSphereItemType.CardReward when item.cardRarity == CardRarity.Uncommon => "card_uncommon",
            CrystalSphereItemType.CardReward when item.cardRarity == CardRarity.Rare => "card_rare",
            _ => throw new InvalidOperationException($"Unexpected Crystal Sphere item {item.type} or rarity.")
        };
    }
}
