using System;
using System.Collections.Generic;
using System.Linq;
using System.Management.Automation;
using MSCKite.Azure.Platform.Internal.Azure;

namespace MSCKite.Azure.Platform.Internal.Platform
{
    // Resolves resourceGroupType references against Azure; shared by every phase that assigns roles or provisions resources into a resource group
    internal static class PlatformResourceGroupResolver
    {
        // Value of a roleAssignment's "scope" property that widens the role from its resource group to that resource group's subscription
        internal const string SubscriptionScope = "subscription";

        // Every distinct subscription the resource groups declare, placeholders resolved
        // Throws InvalidOperationException when a value holds an unresolved placeholder
        internal static List<string> CollectSubscriptionIds(GlobalConfig globalConfig, IEnumerable<PlatformResourceGroupConfig> resourceGroups)
        {
            var placeholders = globalConfig.ToPlaceholderMap();
            return resourceGroups
                .Select(resourceGroup => PlatformConfigLoader.ResolvePlaceholders(resourceGroup.SubscriptionId, placeholders))
                .Distinct(StringComparer.OrdinalIgnoreCase)
                .ToList();
        }

        // Resolves a role assignment to its ARM scope: the resource group, or with "scope": "subscription" the subscription that resource group lives in
        // Returns false when the resource group was not resolved by Resolve() above, which already reported it
        internal static bool TryResolveRoleAssignmentScope(
            PlatformRoleAssignmentConfig roleAssignment,
            Dictionary<string, AzureResourceGroupInfo> resourceGroupsByType,
            out string scope)
        {
            if (!resourceGroupsByType.TryGetValue(roleAssignment.ResourceGroupType, out var resourceGroup))
            {
                scope = null;
                return false;
            }

            scope = string.Equals(roleAssignment.Scope, SubscriptionScope, StringComparison.Ordinal)
                ? $"/subscriptions/{resourceGroup.SubscriptionId}"
                : resourceGroup.ResourceId;
            return true;
        }

        // Verifies every referenced resource group already exists (phase 1 must have run), reporting a clear per-item error rather than failing the whole command
        internal static Dictionary<string, AzureResourceGroupInfo> Resolve(
            PSCmdlet cmdlet,
            GlobalConfig globalConfig,
            List<PlatformResourceGroupConfig> configs,
            string errorId)
        {
            var placeholders = globalConfig.ToPlaceholderMap();
            var resourceGroupsByType = new Dictionary<string, AzureResourceGroupInfo>(StringComparer.Ordinal);

            foreach (var config in configs)
            {
                string name;
                string subscriptionId;
                try
                {
                    name = PlatformConfigLoader.ResolvePlaceholders(config.Name, placeholders);
                    subscriptionId = PlatformConfigLoader.ResolvePlaceholders(config.SubscriptionId, placeholders);
                }
                catch (InvalidOperationException ex)
                {
                    cmdlet.WriteError(new ErrorRecord(ex, errorId, ErrorCategory.InvalidData, config.Type));
                    continue;
                }

                AzureResourceGroupInfo resourceGroup;
                using (AzureContextHelper.UseSubscription(cmdlet, subscriptionId))
                {
                    resourceGroup = AzureResourceGroupHelper.Get(cmdlet, name);
                }

                if (resourceGroup == null)
                {
                    cmdlet.WriteError(new ErrorRecord(
                        new InvalidOperationException($"Resource group '{name}' (type '{config.Type}') does not exist. Run Set-PlatformResourceGroup first."),
                        errorId, ErrorCategory.ObjectNotFound, config.Type));
                    continue;
                }

                resourceGroup.SubscriptionId = subscriptionId;
                cmdlet.WriteVerbose($"Resolved resource group type '{config.Type}' to '{name}' (scope '{resourceGroup.ResourceId}').");
                resourceGroupsByType[config.Type] = resourceGroup;
            }

            return resourceGroupsByType;
        }
    }
}
