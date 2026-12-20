using System;
using System.Collections.Generic;
using System.Linq;
using System.Management.Automation;
using MSCKite.Azure.Platform.Internal.Platform;
using MSCKite.Azure.Platform.Models;

namespace MSCKite.Azure.Platform.Internal.Azure
{
    internal static class AzureContextHelper
    {
        // Projects only the fields we need so we never have to walk nested PSObject graphs in C#
        private const string GetContextScript = @"
$azContext = Get-AzContext
if ($azContext -and $azContext.Account) {
    [PSCustomObject]@{
        Account        = $azContext.Account.Id
        Tenant         = $azContext.Tenant.Id
        SubscriptionId   = $azContext.Subscription.Id
        SubscriptionName = $azContext.Subscription.Name
        Environment  = $azContext.Environment.Name
    }
}
";

        // Runs Get-AzContext and maps the result into an AzureContext; never throws
        internal static AzureContext GetContext(PSCmdlet cmdlet, out string message)
        {
            message = null;
            var result = cmdlet.InvokeCommand.InvokeScript(GetContextScript).FirstOrDefault();

            if (result == null)
            {
                message = "Not signed in to Azure. Run Connect-AzAccount.";
                return new AzureContext { IsSignedIn = false };
            }

            return new AzureContext
            {
                Account = result.Properties["Account"]?.Value as string,
                Tenant = result.Properties["Tenant"]?.Value as string,
                SubscriptionId = result.Properties["SubscriptionId"]?.Value as string,
                SubscriptionName = result.Properties["SubscriptionName"]?.Value as string,
                Environment = result.Properties["Environment"]?.Value as string,
                IsSignedIn = true
            };
        }

        // Verifies that the active Az context is the tenant declared in global-config.jsonc and that the signed-in account can use every subscription the resource groups declare
        internal static bool TryGetConfiguredContext(
            PSCmdlet cmdlet,
            GlobalConfig globalConfig,
            IEnumerable<PlatformResourceGroupConfig> resourceGroups,
            out AzureContext azureContext,
            out string message)
        {
            azureContext = GetContext(cmdlet, out message);
            if (!azureContext.IsSignedIn)
            {
                return false;
            }

            if (!string.Equals(azureContext.Tenant, globalConfig.TenantId, StringComparison.OrdinalIgnoreCase))
            {
                message = $"The active Azure tenant '{azureContext.Tenant}' does not match global-config.jsonc tenantId '{globalConfig.TenantId}'.";
                return false;
            }

            List<string> subscriptionIds;
            try
            {
                subscriptionIds = PlatformResourceGroupResolver.CollectSubscriptionIds(globalConfig, resourceGroups);
            }
            catch (InvalidOperationException ex)
            {
                message = ex.Message;
                return false;
            }

            foreach (var subscriptionId in subscriptionIds)
            {
                if (!TryFindSubscription(cmdlet, subscriptionId, globalConfig.TenantId, out var error))
                {
                    message = $"The platform config uses subscription '{subscriptionId}', which the signed-in account cannot access in tenant '{globalConfig.TenantId}': {error}";
                    return false;
                }
            }

            return true;
        }

        private static bool TryFindSubscription(PSCmdlet cmdlet, string subscriptionId, string tenantId, out string error)
        {
            error = null;
            try
            {
                var found = cmdlet.InvokeCommand.InvokeScript(
                    "param($Id, $TenantId) Get-AzSubscription -SubscriptionId $Id -TenantId $TenantId -ErrorAction Stop",
                    subscriptionId, tenantId).FirstOrDefault();
                if (found == null)
                {
                    error = "not found.";
                    return false;
                }

                return true;
            }
            catch (Exception ex)
            {
                error = ex.Message;
                return false;
            }
        }

        // Makes subscriptionId the active Az subscription until the returned scope is disposed, which restores the previous one; does nothing when it is null, empty, or already active
        internal static IDisposable UseSubscription(PSCmdlet cmdlet, string subscriptionId)
        {
            if (string.IsNullOrEmpty(subscriptionId))
            {
                return SubscriptionScope.None;
            }

            var current = GetContext(cmdlet, out _);
            if (!current.IsSignedIn || string.Equals(current.SubscriptionId, subscriptionId, StringComparison.OrdinalIgnoreCase))
            {
                return SubscriptionScope.None;
            }

            cmdlet.WriteVerbose($"Switching the Azure context to subscription '{subscriptionId}'.");
            try
            {
                cmdlet.InvokeCommand.InvokeScript("param($Id) Set-AzContext -SubscriptionId $Id -ErrorAction Stop | Out-Null", subscriptionId);
            }
            catch (Exception ex)
            {
                throw new InvalidOperationException($"Could not switch the Azure context to subscription '{subscriptionId}': {ex.Message}", ex);
            }

            return new SubscriptionScope(cmdlet, current.SubscriptionId);
        }

        // Extracts the subscription id from an ARM scope such as /subscriptions/{id}/resourceGroups/{name}; null when the scope has none
        internal static string GetSubscriptionIdFromScope(string scope)
        {
            const string prefix = "/subscriptions/";
            if (scope == null || !scope.StartsWith(prefix, StringComparison.OrdinalIgnoreCase))
            {
                return null;
            }

            var rest = scope.Substring(prefix.Length);
            var end = rest.IndexOf('/');
            return end < 0 ? rest : rest.Substring(0, end);
        }

        private sealed class SubscriptionScope : IDisposable
        {
            internal static readonly SubscriptionScope None = new SubscriptionScope(null, null);

            private readonly PSCmdlet _cmdlet;
            private readonly string _previousSubscriptionId;

            internal SubscriptionScope(PSCmdlet cmdlet, string previousSubscriptionId)
            {
                _cmdlet = cmdlet;
                _previousSubscriptionId = previousSubscriptionId;
            }

            public void Dispose()
            {
                if (_cmdlet == null || string.IsNullOrEmpty(_previousSubscriptionId))
                {
                    return;
                }

                _cmdlet.WriteVerbose($"Restoring the Azure context to subscription '{_previousSubscriptionId}'.");
                _cmdlet.InvokeCommand.InvokeScript("param($Id) Set-AzContext -SubscriptionId $Id -ErrorAction Stop | Out-Null", _previousSubscriptionId);
            }
        }

        // Runs Disconnect-AzAccount for the given username to drop that specific cached Az context
        internal static void SignOut(PSCmdlet cmdlet, string username)
        {
            cmdlet.InvokeCommand.InvokeScript(
                "param($Username) Disconnect-AzAccount -Username $Username | Out-Null",
                username);
        }
    }
}
