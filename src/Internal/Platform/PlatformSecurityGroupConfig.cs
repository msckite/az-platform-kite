using System.Collections.Generic;

namespace MSCKite.Azure.Platform.Internal.Platform
{
    // Raw (unresolved) representation of one entry in security-groups.jsonc's "securityGroups" array
    internal class PlatformSecurityGroupConfig
    {
        internal string DisplayName { get; set; }

        internal string MailNickname { get; set; }

        internal string Description { get; set; }

        internal List<PlatformRoleAssignmentConfig> RoleAssignments { get; } = new List<PlatformRoleAssignmentConfig>();
    }

    // Raw (unresolved) representation of one entry in a "roleAssignments" array
    internal class PlatformRoleAssignmentConfig
    {
        internal string Role { get; set; }

        // Environment code of the resource group the role applies to; the loader fills in the environment's own code when an identity role assignment omits it
        internal string EnvironmentCode { get; set; }

        // "subscription" widens the role from the resource group to the subscription that resource group lives in; null or empty keeps it on the resource group
        internal string Scope { get; set; }
    }
}
