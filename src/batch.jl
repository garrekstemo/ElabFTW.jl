# Batch operations on experiments and items
#
# The public functions come in experiment/item pairs over the shared helpers
# below. All of them check the filter first: an unfiltered (or accidentally
# blank) call would otherwise match every entry.

_label(entity_type::String) = entity_type == "experiments" ? "experiment" : "item"

function _check_batch_filter(query, tags)
    isnothing(query) && isempty(tags) &&
        throw(ArgumentError("Must specify at least one of: query, tags"))
    isnothing(query) || !isempty(strip(query)) ||
        throw(ArgumentError("query is blank; the server would ignore it and match every entry"))
    any(t -> isempty(strip(t)), tags) &&
        throw(ArgumentError("tags contains a blank tag; the server would ignore it"))
    return nothing
end

const _SCOPE_NAMES = Dict(1 => "your own", 2 => "the team's", 3 => "all readable")

# Matching entries, or an empty vector after saying so.
function _batch_matches(entity_type::String, query, tags, scope::Int)
    _check_enabled()
    _check_batch_filter(query, tags)
    haskey(_SCOPE_NAMES, scope) ||
        throw(ArgumentError("scope must be 1 (your own entries), 2 (team) or 3 (everything)"))
    matches = _find_all_entities(entity_type; query=query, tags=tags, scope=scope)
    isempty(matches) &&
        println("No $(_label(entity_type))s match the criteria (searched $(_SCOPE_NAMES[scope]) entries)")
    return matches
end

# Apply `f` to each ID in order. If one fails, report how far it got before
# passing the error on, so the rest can be finished without repeating any.
function _batch_apply(f, entity_type::String, ids::Vector{Int})
    for (i, id) in enumerate(ids)
        try
            f(id)
        catch
            @error "Batch operation stopped" failed=id done=ids[1:i-1] not_attempted=ids[i+1:end]
            rethrow()
        end
    end
    println("Done")
    return ids
end

function _batch_delete(entity_type::String, query, tags, scope::Int, dry_run::Bool)
    matches = _batch_matches(entity_type, query, tags, scope)
    isempty(matches) && return Int[]
    ids = Int[m["id"] for m in matches]
    label = _label(entity_type)
    if dry_run
        println("Would delete $(length(ids)) $label(s):")
        for m in matches
            println("  $(m["id"]): $(_text(get(m, "title", "")))")
        end
        println("\nRe-run with dry_run=false to delete")
        return ids
    end
    println("Deleting $(length(ids)) $label(s)...")
    delete = entity_type == "experiments" ? delete_experiment : delete_item
    return _batch_apply(delete, entity_type, ids)
end

function _batch_tag(entity_type::String, new_tags::Vector{String}, query, tags, scope::Int)
    _check_enabled()
    _check_batch_filter(query, tags)
    any(t -> isempty(strip(t)), new_tags) && throw(ArgumentError("the tag to add is blank"))
    isempty(new_tags) && return Int[]
    matches = _batch_matches(entity_type, query, tags, scope)
    isempty(matches) && return Int[]
    ids = Int[m["id"] for m in matches]
    what = length(new_tags) == 1 ? "tag '$(new_tags[1])'" : "$(length(new_tags)) tag(s)"
    println("Adding $what to $(length(ids)) $(_label(entity_type))(s)...")
    return _batch_apply(id -> _tag_entity(entity_type, id, new_tags), entity_type, ids)
end

function _batch_update(entity_type::String, query, tags, scope::Int, new_body, append_body,
                       content_type::Int)
    _check_enabled()
    _check_batch_filter(query, tags)
    isnothing(new_body) == isnothing(append_body) &&
        throw(ArgumentError("Must specify exactly one of: new_body, append_body"))
    matches = _batch_matches(entity_type, query, tags, scope)
    isempty(matches) && return Int[]
    ids = Int[m["id"] for m in matches]
    println("Updating $(length(ids)) $(_label(entity_type))(s)...")
    return _batch_apply(entity_type, ids) do id
        if isnothing(append_body)
            _update_entity(entity_type, id; body=new_body, content_type=content_type)
        else
            full = _get_entity(entity_type, id)
            # `body` is nullable in the API: present-but-null reads as
            # `nothing`, which get's default does not protect against.
            current = something(get(full, "body", nothing), "")
            # Keep the entry's own body type. Most entries written in the web
            # editor are HTML; marking them as Markdown would garble them.
            _update_entity(entity_type, id; body=current * append_body,
                           content_type=get(full, "content_type", nothing))
        end
    end
end

"""
    delete_experiments(; query, tags, scope=1, dry_run=true) -> Vector{Int}

Delete multiple experiments matching a search query and/or tags.

**Safety:** By default, `dry_run=true` — prints what would be deleted without
actually deleting. Set `dry_run=false` to perform the deletion.

# Arguments
- `query::String` — Full-text search term
- `tags::Vector{String}` — Filter by tags (experiments must have ALL tags)
- `scope::Int` — Whose entries to search: `1` your own (default), `2` the
  team's, `3` everything you can read
- `dry_run::Bool` — If true (default), only print what would be deleted

# Examples
```julia
# Preview what would be deleted
delete_experiments(tags=["test"])

# Actually delete
delete_experiments(tags=["test"]; dry_run=false)

# Delete by search query
delete_experiments(query="QPS.jl test"; dry_run=false)
```

# Throws
- `ArgumentError` — neither `query` nor `tags` provided, or one of them is
  blank. Every batch helper here rejects unfiltered calls to prevent operator
  error.

If one entry fails, the error is passed on and the IDs already done and not yet
attempted are logged. This applies to every batch function.
"""
delete_experiments(;
    query::Union{String, Nothing} = nothing,
    tags::Vector{String} = String[],
    scope::Int = 1,
    dry_run::Bool = true
) = _batch_delete("experiments", query, tags, scope, dry_run)

"""
    tag_experiments(tag::String; query, tags, scope=1) -> Vector{Int}

Add a tag to multiple experiments matching a search query and/or existing tags.

# Arguments
- `tag::String` — Tag to add to matching experiments
- `query::String` — Full-text search term
- `tags::Vector{String}` — Filter by existing tags
- `scope::Int` — `1` your own entries (default), `2` the team's, `3` everything

# Example
```julia
# Add "archived" tag to all your experiments tagged "2024"
tag_experiments("archived"; tags=["2024"])

# Add tag to the whole team's experiments matching a query
tag_experiments("reviewed"; query="NH4SCN", scope=2)
```
"""
tag_experiments(tag::String;
    query::Union{String, Nothing} = nothing,
    tags::Vector{String} = String[],
    scope::Int = 1,
) = _batch_tag("experiments", [tag], query, tags, scope)

"""
    tag_experiments(new_tags::Vector{String}; query, tags, scope=1) -> Vector{Int}

Add multiple tags to every experiment matching the search filter.

!!! note
    The positional `new_tags` is the tags to add; the `tags` kwarg (default
    `String[]`) is the filter — entities must have all of these to qualify.

# Example
```julia
# Add two tags to every experiment tagged "draft"
tag_experiments(["reviewed", "2026-q2"]; tags=["draft"])
```
"""
tag_experiments(new_tags::Vector{String};
    query::Union{String, Nothing} = nothing,
    tags::Vector{String} = String[],
    scope::Int = 1,
) = _batch_tag("experiments", new_tags, query, tags, scope)

"""
    update_experiments(; query, tags, scope=1, new_body, append_body, content_type=2) -> Vector{Int}

Update multiple experiments matching a search query and/or tags.

# Arguments
- `query::String` — Full-text search term
- `tags::Vector{String}` — Filter by tags
- `scope::Int` — `1` your own entries (default), `2` the team's, `3` everything
- `new_body::String` — Replace body with this content
- `append_body::String` — Append this content to existing body. The entry keeps
  its body type, so write HTML for entries made in the web editor.
- `content_type::Int` — Type of `new_body`: `2` = Markdown (default), `1` = HTML

Exactly one of `new_body` and `append_body` must be given.

# Example
```julia
# Append a note to all experiments tagged "draft"
update_experiments(tags=["draft"]; append_body="\\n\\n---\\nReviewed 2025-02-05")
```
"""
update_experiments(;
    query::Union{String, Nothing} = nothing,
    tags::Vector{String} = String[],
    scope::Int = 1,
    new_body::Union{String, Nothing} = nothing,
    append_body::Union{String, Nothing} = nothing,
    content_type::Int = 2,
) = _batch_update("experiments", query, tags, scope, new_body, append_body, content_type)

"""
    delete_items(; query, tags, scope=1, dry_run=true) -> Vector{Int}

Delete multiple items matching a search query and/or tags.

**Safety:** By default, `dry_run=true` — prints what would be deleted without
actually deleting. Set `dry_run=false` to perform the deletion.

See [`delete_experiments`](@ref) for the arguments.
"""
delete_items(;
    query::Union{String, Nothing} = nothing,
    tags::Vector{String} = String[],
    scope::Int = 1,
    dry_run::Bool = true
) = _batch_delete("items", query, tags, scope, dry_run)

"""
    tag_items(tag::String; query, tags, scope=1) -> Vector{Int}

Add a tag to multiple items matching a search query and/or existing tags. See
[`tag_experiments`](@ref) for the arguments.
"""
tag_items(tag::String;
    query::Union{String, Nothing} = nothing,
    tags::Vector{String} = String[],
    scope::Int = 1,
) = _batch_tag("items", [tag], query, tags, scope)

"""
    tag_items(new_tags::Vector{String}; query, tags, scope=1) -> Vector{Int}

Add multiple tags to every item matching the search filter. See
[`tag_experiments`](@ref) for the positional-vs-kwarg distinction.
"""
tag_items(new_tags::Vector{String};
    query::Union{String, Nothing} = nothing,
    tags::Vector{String} = String[],
    scope::Int = 1,
) = _batch_tag("items", new_tags, query, tags, scope)

"""
    update_items(; query, tags, scope=1, new_body, append_body, content_type=2) -> Vector{Int}

Update multiple items matching a search query and/or tags. See
[`update_experiments`](@ref) for the arguments.
"""
update_items(;
    query::Union{String, Nothing} = nothing,
    tags::Vector{String} = String[],
    scope::Int = 1,
    new_body::Union{String, Nothing} = nothing,
    append_body::Union{String, Nothing} = nothing,
    content_type::Int = 2,
) = _batch_update("items", query, tags, scope, new_body, append_body, content_type)
