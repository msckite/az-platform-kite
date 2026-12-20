<!-- omit from toc -->
# 0008: Every resource group names its own subscription

- Status: Accepted
- Date: 2026-12-20

## Context

`global-config.jsonc` held one `subscriptionId`, and every phase required the active Az context to
match it. An enterprise that gives each environment its own Azure subscription could not use Kite:
resource groups, identities and role assignments were all created in that one subscription, and
`"scope": "subscription"` could only mean that subscription.

The subscription could be declared per environment (`environments.jsonc`) or per resource group
(`resource-groups.jsonc`). Phase 1 creates resource groups before any environment is read, and a
security group role assignment has no environment at all, so only the resource group is known to
every phase.

A global default next to a per-resource-group override would keep two ways to say the same thing,
and a role assignment would silently mean the global subscription in one place and another one
elsewhere.

## Decision

- `subscriptionId` leaves `global-config.jsonc`. Every resource group in `resource-groups.jsonc` has
  a required `subscriptionId`, a GUID or a `${placeholder}`. A repository that uses one subscription
  puts the same value on every resource group.
- Everything that refers to a resource group by `resourceGroupType` follows its subscription: the
  environment's identities and federated credentials, role assignments on the resource group, and
  `${subscriptionId}` in the GitHub environment secrets and variables of that environment.
- A role assignment always names a `resourceGroupType`. `"scope": "subscription"` widens it to the
  subscription that resource group lives in, so a subscription-wide role never repeats a GUID.
- A command checks the tenant of the active Az context, and that the signed-in account can see every
  subscription the resource groups declare, before it changes anything. The active subscription
  where the run starts does not matter.
- While working in a subscription a command switches the Az context with `Set-AzContext` and
  restores the previous subscription afterwards, instead of requiring one run per subscription.
- Other placeholders, such as `${tenantId}`, stay global. `${subscriptionId}` is only defined where
  an environment's resource group gives it a value, which is in environment identities and GitHub
  environments.

## Consequences

- One run, and one signed-in identity, must reach every subscription. The bootstrap identity that
  runs the platform pipeline needs its roles in each of them, which one `"scope": "subscription"`
  role assignment per subscription provides.
- This is a breaking change to the configuration contract. The templates and schemas move to a new
  major version, and `docs/consumers/upgrade-path/v5.1.x-to-v6.0.0.md` is the migration guide.
- Result objects of the resource group phase report the `SubscriptionId` of each resource group.
