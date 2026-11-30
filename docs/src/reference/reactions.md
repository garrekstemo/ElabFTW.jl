# Reactions

Structured chemical reactions (eLabFTW 6.1.0 and later), owned by an
experiment, item, experiment template, or resource template. Each reaction has
conditions, a list of components with roles and quantities, and an optional
preview image. The server calculates amounts, equivalents, and yields.

Updates use optimistic locking: every PATCH carries the `version` you last
read, and a stale version fails with a 400 [`ClientError`](@ref). See
[Reactions and Stoichiometry](../howto/reactions.md) for a worked example.

```@docs
REACTION_ROLES
reaction_component
list_reactions
get_reaction
create_reaction
update_reaction
delete_reaction
calculate_reaction
download_reaction_preview
```
