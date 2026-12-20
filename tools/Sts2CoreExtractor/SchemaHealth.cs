using System;
using System.Collections.Generic;
using System.Reflection;
using System.Text.Json.Nodes;

namespace Sts2StateRecorder;

/// <summary>
/// Startup probe for the reflected game contracts the recorder reads, plus the
/// set of Harmony patch failures reported by RecorderMod.TryPatch.
/// </summary>
internal static class SchemaHealth
{
    private static readonly (string Type, string[] Members)[] Contracts =
    {
        ("MegaCrit.Sts2.Core.Runs.RunManager", new[] { "State", "History", "ActionQueueSet", "PlayerChoiceSynchronizer" }),
        ("MegaCrit.Sts2.Core.Combat.CombatManager", new[] { "_turnState", "IsInProgress", "IsStarting", "IsEnding" }),
        ("MegaCrit.Sts2.Core.Entities.FoolArrows.ArrowSlot", new[] { "Status", "IsAvailable" }),
        ("MegaCrit.Sts2.Core.GameActions.Multiplayer.NetCombatCardDb", new[] { "_cardToId", "_nextId" }),
        ("MegaCrit.Sts2.Core.GameActions.Multiplayer.ActionQueueSet", new[] { "_actionQueues" }),
        ("MegaCrit.Sts2.Core.GameActions.Multiplayer.PlayerChoiceSynchronizer", new[] { "_receivedChoices", "_choiceIds" })
    };

    private static readonly object FailedLock = new();
    private static readonly SortedSet<string> FailedHooks = new(StringComparer.Ordinal);

    internal static void RecordFailedHook(string hook)
    {
        lock (FailedLock)
        {
            FailedHooks.Add(hook);
        }
    }

    internal static JsonObject Probe(Assembly? game)
    {
        JsonArray missingTypes = new();
        JsonArray missingMembers = new();
        if (game != null)
        {
            const BindingFlags flags = BindingFlags.Instance | BindingFlags.Static |
                BindingFlags.Public | BindingFlags.NonPublic;
            foreach ((string typeName, string[] members) in Contracts)
            {
                Type? type = game.GetType(typeName, throwOnError: false);
                if (type == null)
                {
                    missingTypes.Add(typeName);
                    continue;
                }
                foreach (string member in members)
                {
                    if (type.GetMember(member, flags).Length == 0)
                        missingMembers.Add($"{typeName}.{member}");
                }
            }
        }
        else
        {
            foreach ((string typeName, _) in Contracts)
                missingTypes.Add(typeName);
        }

        JsonArray failed = new();
        lock (FailedLock)
        {
            foreach (string hook in FailedHooks)
                failed.Add(hook);
        }
        return new JsonObject
        {
            ["ok"] = missingTypes.Count == 0 && missingMembers.Count == 0 && failed.Count == 0,
            ["missing_types"] = missingTypes,
            ["missing_members"] = missingMembers,
            ["failed_hooks"] = failed
        };
    }
}
