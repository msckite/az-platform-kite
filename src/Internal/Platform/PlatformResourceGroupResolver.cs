using System;
using System.Collections.Generic;
using System.Linq;
using System.Management.Automation;
using MSCKite.Azure.Platform.Internal.Azure;

namespace MSCKite.Azure.Platform.Internal.Platform
{
    // Resolves environment code references to resource groups against Azure; shared by every phase that assigns roles or provisions resources into a resource group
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

        // Throws InvalidOperationException when an environment or a role assignment names an environment code that has no entry in resource-groups.jsonc
        internal static void ValidateReferences(
            IEnumerable<PlatformResourceGroupConfig> resourceGroups,
            IEnumerable<PlatformEnvironmentConfig> environments,
            IEnumerable<PlatformSecurityGroupConfig> securityGroups)
        {
            var known = new HashSet<string>(resourceGroups.Select(resourceGroup => resourceGroup.EnvironmentCode), StringComparer.Ordinal);
            var problems = new List<string>();

            foreach (var environment in environments ?? Enumerable.Empty<PlatformEnvironmentConfig>())
            {
                if (!known.Contains(environment.EnvironmentCode))
                {
                    problems.Add($"Environment '{environment.EnvironmentCode}' has no resource group.");
                }

                foreach (var roleAssignment in environment.Pipelines.SelectMany(pipeline => pipeline.UserAssignedIdentity.RoleAssignments))
                {
                    if (!known.Contains(roleAssignment.EnvironmentCode))
                    {
                        problems.Add($"Environment '{environment.EnvironmentCode}' has a role assignment for environment '{roleAssignment.EnvironmentCode}', which has no resource group.");
                    }
                }
            }

            foreach (var securityGroup in securityGroups ?? Enumerable.Empty<PlatformSecurityGroupConfig>())
            {
                foreach (var roleAssignment in securityGroup.RoleAssignments.Where(roleAssignment => !known.Contains(roleAssignment.EnvironmentCode)))
                {
                    problems.Add($"Security group '{securityGroup.DisplayName}' has a role assignment for environment '{roleAssignment.EnvironmentCode}', which has no resource group.");
                }
            }

            if (problems.Count > 0)
            {
                throw new InvalidOperationException(string.Join(" ", problems.Distinct()) + " Add a resource group with that \"environmentCode\" to resource-groups.jsonc.");
            }
        }

        // Resolves a role assignment to its ARM scope: the resource group, or with "scope": "subscription" the subscription that resource group lives in
        // Returns false when the resource group was not resolved by Resolve() above, which already reported it
        internal static bool TryResolveRoleAssignmentScope(
            PlatformRoleAssignmentConfig roleAssignment,
            Dictionary<string, AzureResourceGroupInfo> resourceGroupsByEnvironmentCode,
            out string scope)
        {
            if (!resourceGroupsByEnvironmentCode.TryGetValue(roleAssignment.EnvironmentCode, out var resourceGroup))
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
            var resourceGroupsByEnvironmentCode = new Dictionary<string, AzureResourceGroupInfo>(StringComparer.Ordinal);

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
                    cmdlet.WriteError(new ErrorRecord(ex, errorId, ErrorCategory.InvalidData, config.EnvironmentCode));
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
                        new InvalidOperationException($"Resource group '{name}' (environment code '{config.EnvironmentCode}') does not exist. Run Set-PlatformResourceGroup first."),
                        errorId, ErrorCategory.ObjectNotFound, config.EnvironmentCode));
                    continue;
                }

                resourceGroup.SubscriptionId = subscriptionId;
                cmdlet.WriteVerbose($"Resolved resource group of environment '{config.EnvironmentCode}' to '{name}' (scope '{resourceGroup.ResourceId}').");
                resourceGroupsByEnvironmentCode[config.EnvironmentCode] = resourceGroup;
            }

            return resourceGroupsByEnvironmentCode;
        }
    }
}
