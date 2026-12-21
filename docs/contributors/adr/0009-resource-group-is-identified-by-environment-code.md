<!-- omit from toc -->
# 0009: A resource group is identified by its environment code

- Status: Accepted
- Date: 2026-12-21

## Context

Every environment in `environments.jsonc` named its resource group with `resourceGroupType`, and in
all templates that value equals the environment's `environmentCode`. Every role assignment of an
identity repeated it again, usually with the same value. The same short code was written two or three
times for one fact.

Role assignments of security groups have no environment, so they still need a way to name a resource
group.

## Decision

- A resource group in `resource-groups.jsonc` has an `environmentCode`, unique in the file. Every
  environment has exactly one resource group, `platform` included.
- An environment has no property for its resource group. Its `environmentCode` selects it.
- A role assignment of an identity applies to the resource group of its own environment. It sets
  `environmentCode` only to target the resource group of another environment, or the subscription
  of that resource group with `"scope": "subscription"`.
- A role assignment of a security group always sets `environmentCode`.
- The cmdlets that read several configuration files fail before they change anything when an
  environment or a role assignment names an `environmentCode` that has no resource group.
- The result of `Set-PlatformResourceGroup` reports `EnvironmentCode`.

## Consequences

- Each code is written once per environment, and a role assignment on the environment's own
  resource group needs no key.
- An environment cannot have more than one resource group. Supporting that needs a new key, for
  example a resource group name, and a new record.
- This is a breaking change to the configuration contract. The templates and schemas move to a new
  major version, and `docs/consumers/upgrade-path/v7.0.x-to-v8.0.0.md` is the migration guide.
