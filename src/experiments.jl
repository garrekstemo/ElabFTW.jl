# Public experiment API — thin wrappers over generic entity helpers.
# All signatures and docstrings preserved from the original monolithic file.

"""
    create_experiment(; title, body, content_type, category, metadata) -> Int

Create a new experiment in eLabFTW. Returns the experiment ID.

# Arguments
- `title::String` — Experiment title
- `body::String` — Experiment body. Sent with `content_type` (default Markdown).
- `content_type::Int` — Body type: `2` = Markdown (default), `1` = HTML
- `category::Union{Int, Nothing}` — Experiment category ID
- `metadata::Union{AbstractDict, AbstractString, Nothing}` — Extra metadata (Dict is JSON-encoded; a String is sent as-is)

# Example
```julia
id = create_experiment(title="FTIR measurement", body="CN stretch region")
id = create_experiment(title="Run 3", body="<h1>Results</h1>", content_type=1)  # HTML
```
"""
function create_experiment(;
    title::String,
    body::String = "",
    content_type::Union{Int, Nothing} = isempty(body) ? nothing : 2,
    category::Union{Int, Nothing} = nothing,
    metadata::Union{AbstractDict, AbstractString, Nothing} = nothing
)
    return _create_entity("experiments"; title=title, body=body,
                          content_type=content_type, category=category, metadata=metadata)
end

"""
    create_from_template(template_id; title, body, content_type, tags) -> Int

Create a new experiment from an eLabFTW experiment template. Returns the experiment ID.

Optionally override the title and body from the template, and add tags.

# Arguments
- `template_id::Int` — Template ID in eLabFTW
- `title::String` — Override template title (optional)
- `body::String` — Override template body (optional)
- `content_type::Int` — Type of `body`: `2` = Markdown (default), `1` = HTML
- `tags::Vector{String}` — Tags to add to the new experiment

# Example
```julia
id = create_from_template(42; title="FTIR: NH4SCN run 3", tags=["ftir", "nh4scn"])
```
"""
function create_from_template(template_id::Int;
    title::Union{String, Nothing} = nothing,
    body::Union{String, Nothing} = nothing,
    content_type::Union{Int, Nothing} = isnothing(body) ? nothing : 2,
    tags::Vector{String} = String[]
)
    id = _create_entity("experiments"; template=template_id)

    if !all(isnothing, (title, body, content_type))
        update_experiment(id; title=title, body=body, content_type=content_type)
    end

    for tag in tags
        tag_experiment(id, tag)
    end

    return id
end

"""
    update_experiment(id::Int; title, body, metadata, kwargs...)

Update an existing experiment. `title`, `body`, and `metadata` are the
common fields; any other writable field on the experiment schema can be
passed as an additional keyword and is forwarded verbatim — e.g.
`rating=4`, `status=7`, `date="2026-04-23"`, `custom_id="FTIR-042"`,
`canread_base=30`, `canwrite_base=20`, `hide_main_text=1`.

# Example
```julia
update_experiment(42; body="Updated analysis results")           # Markdown (default)
update_experiment(42; body="<p>Results</p>", content_type=1)     # HTML
update_experiment(42; rating=4, status=7)
update_experiment(42; custom_id="FTIR-042", canread_base=30)
```
"""
function update_experiment(id::Int;
    title::Union{String, Nothing} = nothing,
    body::Union{String, Nothing} = nothing,
    metadata::Union{AbstractDict, AbstractString, Nothing} = nothing,
    kwargs...
)
    return _update_entity("experiments", id;
        title=title, body=body, metadata=metadata, kwargs...)
end

"""
    upload_to_experiment(id::Int, filepath::String; comment, group_id=nothing) -> Int

Upload a file attachment to an experiment. Returns the upload ID.

# Arguments
- `id::Int` — Experiment ID
- `filepath::String` — Path to file to upload
- `comment::String` — Optional comment for the attachment
- `group_id::Int` — Attachment group of this experiment to upload into
  (eLabFTW 6.1.0). Omitted means the Default group.

To attach generated text (JSON, a MOL file, ...) without writing a file first,
use [`create_upload_from_string`](@ref).

# Example
```julia
upload_id = upload_to_experiment(42, "figures/fit.pdf"; comment="Peak fit figure")
```
"""
function upload_to_experiment(id::Int, filepath::String; comment::String="",
                              group_id::Union{Int, Nothing}=nothing)
    return _upload_to_entity("experiments", id, filepath; comment=comment, group_id=group_id)
end

"""
    tag_experiment(id::Int, tag::String)

Add a tag to an experiment.

# Example
```julia
tag_experiment(42, "ftir")
tag_experiment(42, "nh4scn")
```
"""
tag_experiment(id::Int, tag::String) = _tag_entity("experiments", id, tag)

"""
    tag_experiment(id::Int, tags::Vector{String})

Add multiple tags to an experiment.

# Example
```julia
tag_experiment(42, ["ftir", "nh4scn", "peak_fit"])
```
"""
tag_experiment(id::Int, tags::Vector{String}) = _tag_entity("experiments", id, tags)

"""
    list_experiment_tags(id::Int) -> Vector{Dict}

List all tags on an experiment. Returns an array of tag objects with
`"tag_id"` and `"tag"` keys.

# Example
```julia
tags = list_experiment_tags(42)
for t in tags
    @info t["tag_id"] tag=t["tag"]
end
```
"""
list_experiment_tags(id::Int) = _list_entity_tags("experiments", id)

"""
    untag_experiment(id::Int, tag_id::Int)

Remove a single tag from an experiment (does not delete the team-level tag).

Use [`list_experiment_tags`](@ref) to find the tag ID (the `"tag_id"` field).

# Example
```julia
tags = list_experiment_tags(42)
untag_experiment(42, tags[1]["tag_id"])
```
"""
untag_experiment(id::Int, tag_id::Int) = _untag_entity("experiments", id, tag_id)

"""
    clear_experiment_tags(id::Int)

Remove all tags from an experiment.

# Example
```julia
clear_experiment_tags(42)
```
"""
clear_experiment_tags(id::Int) = _clear_entity_tags("experiments", id)

"""
    get_experiment(id::Int) -> Dict

Retrieve an experiment by ID.

# Example
```julia
exp = get_experiment(42)
exp["title"]
exp["body"]
```
"""
get_experiment(id::Int) = _get_entity("experiments", id)

"""
    delete_experiment(id::Int)

Delete an experiment from eLabFTW.

# Example
```julia
delete_experiment(7377)
```
"""
function delete_experiment(id::Int)
    _delete_entity("experiments", id)
    @info "Deleted experiment" id
    return nothing
end

"""
    duplicate_experiment(id::Int; copy_files=false, link_to_original=true) -> Int

Duplicate an experiment. Returns the new experiment ID.

- `copy_files::Bool` — also copy the original's attached uploads (default `false`).
- `link_to_original::Bool` — auto-create a link from the new experiment back to
  the original (default `true`).

# Example
```julia
new_id = duplicate_experiment(42)
with_attachments = duplicate_experiment(42; copy_files=true, link_to_original=false)
```
"""
duplicate_experiment(id::Int; copy_files::Bool=false, link_to_original::Bool=true) =
    _duplicate_entity("experiments", id;
        copy_files=copy_files, link_to_original=link_to_original)

"""
    list_experiments(; limit, offset, order, sort,
                     cat, owner, state, status, scope,
                     related, related_origin, full,
                     compound, extra_fields, reaction_q, reaction_structure,
                     reaction_structure_type, reaction_exact, reaction_role,
                     reaction_compound, reaction_item, reaction_key) -> Vector{Dict}

List experiments from eLabFTW with pagination, sorting, and filtering.

# Arguments
- `limit::Int` — Maximum number of results (default: 20)
- `offset::Int` — Skip first N results (default: 0)
- `order::Symbol` — Sort field: `:date`, `:title`, `:id`, `:rating`, `:lastchange`, ... (default: `:date`)
- `sort::Symbol` — Sort direction: `:desc`, `:asc` (default: `:desc`)
- `cat` — Category ID, or `Vector{Int}` for multiple
- `owner` — User ID, or `Vector{Int}` for multiple
- `state::Int` — 1 Normal, 2 Archived, 3 Deleted (default shows Normal only)
- `status::Int` — Status ID
- `scope::Int` — 1 self, 2 team, 3 everything. Omitted, the server uses the
  preference of the API key's user, so set it when the result must not depend
  on that setting
- `related::Int` + `related_origin::Symbol` — restrict to items linked to this entity
  (`related_origin` is `:experiments` or `:items`)
- `full::Int` — `1` returns all columns of each entry; `0` or omitted returns default columns

eLabFTW 6.1.0 adds (each is sent only when set):

- `compound::Int` — only entries linked to this compound
- `extra_fields::Vector{String}` — names of custom fields (keys of
  `metadata.extra_fields`) to return. Each entry that has one of them gets an
  `extra_fields_values` object keyed by name, holding `value`, `values`,
  `unit`, and `type`. Does not filter the results. At most 20 names, sent as
  repeated `extra_fields[]=`.
- `reaction_q::String` — text in a reaction's title, conditions, atmosphere, or
  a component's name or formula
- `reaction_structure::String` — a SMILES (substructure match) or an InChIKey
  (same connectivity) that a reaction component must match
- `reaction_structure_type` — `:smarts` to read `reaction_structure` as a SMARTS pattern
- `reaction_exact::Bool` — with `reaction_structure`, require the full InChIKey
  or fingerprint (sent as `reaction_exact=1`; default `false` sends nothing)
- `reaction_role` — restrict the structure, compound and item filters to one
  role: `:reactant`, `:reagent`, `:catalyst`, `:solvent`, or `:product`
- `reaction_compound::Int` — a reaction component linked to this compound
- `reaction_item::Int` — a reaction component linked to this resource
- `reaction_key::String` — same transformation: a reaction's 64-hex `reaction_key`

# Examples
```julia
# Most recent 10 experiments
list_experiments(limit=10)

# Paginate. Order by ID: many entries share a date, and ties can move between pages
page1 = list_experiments(limit=20, offset=0, order=:id)
page2 = list_experiments(limit=20, offset=20, order=:id)

# Archived experiments
list_experiments(state=2)

# Experiments linked to item 42
list_experiments(related=42, related_origin=:items)

# All columns
list_experiments(full=1)

# Show two custom fields alongside each entry
for e in list_experiments(extra_fields=["Concentration", "Solvent"])
    v = get(e, "extra_fields_values", Dict())
    println(e["title"], ": ", get(get(v, "Solvent", Dict()), "value", "-"))
end

# Experiments where a palladium catalyst appears in a reaction
list_experiments(reaction_structure="[Pd]", reaction_role=:catalyst)
```

# Throws
- `ArgumentError` — more than 20 `extra_fields`, an unknown `reaction_role` or
  `reaction_structure_type`, or a malformed `reaction_key`.
"""
function list_experiments(;
    limit::Int = 20,
    offset::Int = 0,
    order::Symbol = :date,
    sort::Symbol = :desc,
    cat::Union{Int, Vector{Int}, Nothing} = nothing,
    owner::Union{Int, Vector{Int}, Nothing} = nothing,
    state::Union{Int, Nothing} = nothing,
    status::Union{Int, Nothing} = nothing,
    scope::Union{Int, Nothing} = nothing,
    related::Union{Int, Nothing} = nothing,
    related_origin::Union{Symbol, Nothing} = nothing,
    full::Union{Int, Nothing} = nothing,
    compound::Union{Int, Nothing} = nothing,
    extra_fields::AbstractVector{<:AbstractString} = String[],
    reaction_q::Union{AbstractString, Nothing} = nothing,
    reaction_structure::Union{AbstractString, Nothing} = nothing,
    reaction_structure_type::Union{Symbol, String, Nothing} = nothing,
    reaction_exact::Bool = false,
    reaction_role::Union{Symbol, String, Nothing} = nothing,
    reaction_compound::Union{Int, Nothing} = nothing,
    reaction_item::Union{Int, Nothing} = nothing,
    reaction_key::Union{AbstractString, Nothing} = nothing,
)
    return _list_entities("experiments";
        limit=limit, offset=offset, order=order, sort=sort,
        cat=cat, owner=owner, state=state, status=status, scope=scope,
        related=related, related_origin=related_origin, full=full,
        compound=compound, extra_fields=extra_fields,
        reaction_q=reaction_q, reaction_structure=reaction_structure,
        reaction_structure_type=reaction_structure_type, reaction_exact=reaction_exact,
        reaction_role=reaction_role, reaction_compound=reaction_compound,
        reaction_item=reaction_item, reaction_key=reaction_key)
end

"""
    search_experiments(; query, tags, limit, offset, order, sort,
                       cat, owner, state, status, scope, extended,
                       related, related_origin, full,
                       compound, extra_fields, reaction_q, reaction_structure,
                       reaction_structure_type, reaction_exact, reaction_role,
                       reaction_compound, reaction_item, reaction_key) -> Vector{Dict}

Search experiments in eLabFTW by text query, tags, and other filters.

All `list_experiments` filter kwargs apply (including the 6.1.0 `compound`,
`extra_fields`, and `reaction_*` keywords), plus:

- `query::String` — Full-text search (title, body, elabid). Maps to `q=`.
- `tags::Vector{String}` — Entries must have ALL listed tags.
- `extended::String` — Advanced DSL (e.g. `"rating:2 and date>2026-01-01"`).

# Examples
```julia
search_experiments(query="CN stretch")
search_experiments(tags=["ftir", "nh4scn"])
search_experiments(state=2, cat=[7, 12])
search_experiments(extended="rating:>3")
search_experiments(query="Suzuki", reaction_structure="c1ccccc1", reaction_role=:reactant)
```
"""
function search_experiments(;
    query::Union{String, Nothing} = nothing,
    tags::Vector{String} = String[],
    limit::Int = 20,
    offset::Int = 0,
    order::Symbol = :date,
    sort::Symbol = :desc,
    cat::Union{Int, Vector{Int}, Nothing} = nothing,
    owner::Union{Int, Vector{Int}, Nothing} = nothing,
    state::Union{Int, Nothing} = nothing,
    status::Union{Int, Nothing} = nothing,
    scope::Union{Int, Nothing} = nothing,
    extended::Union{String, Nothing} = nothing,
    related::Union{Int, Nothing} = nothing,
    related_origin::Union{Symbol, Nothing} = nothing,
    full::Union{Int, Nothing} = nothing,
    compound::Union{Int, Nothing} = nothing,
    extra_fields::AbstractVector{<:AbstractString} = String[],
    reaction_q::Union{AbstractString, Nothing} = nothing,
    reaction_structure::Union{AbstractString, Nothing} = nothing,
    reaction_structure_type::Union{Symbol, String, Nothing} = nothing,
    reaction_exact::Bool = false,
    reaction_role::Union{Symbol, String, Nothing} = nothing,
    reaction_compound::Union{Int, Nothing} = nothing,
    reaction_item::Union{Int, Nothing} = nothing,
    reaction_key::Union{AbstractString, Nothing} = nothing,
)
    return _list_entities("experiments";
        query=query, tags=tags, limit=limit, offset=offset, order=order, sort=sort,
        cat=cat, owner=owner, state=state, status=status, scope=scope,
        extended=extended, related=related, related_origin=related_origin, full=full,
        compound=compound, extra_fields=extra_fields,
        reaction_q=reaction_q, reaction_structure=reaction_structure,
        reaction_structure_type=reaction_structure_type, reaction_exact=reaction_exact,
        reaction_role=reaction_role, reaction_compound=reaction_compound,
        reaction_item=reaction_item, reaction_key=reaction_key)
end

# Experiment sub-resources: uploads, steps

"""
    list_experiment_uploads(id::Int; state=nothing) -> Vector{Dict}

List file uploads on an experiment.

`state` filters by upload state: `1` Normal (default when omitted),
`2` Archived, `3` Deleted. Pass a `Vector{Int}` for multiple states
(sent as a comma-separated list).

# Example
```julia
list_experiment_uploads(42)                 # just active uploads
list_experiment_uploads(42; state=2)        # only archived
list_experiment_uploads(42; state=[1, 2])   # active and archived
```
"""
list_experiment_uploads(id::Int; state::Union{Int, Vector{Int}, Nothing}=nothing) =
    _list_entity_uploads("experiments", id; state=state)

"""
    update_experiment_upload(id::Int, upload_id::Int; real_name=nothing, comment=nothing, state=nothing) -> Dict

Modify upload attributes without re-uploading the file. Returns the updated
upload record.

- `real_name::String` — new filename
- `comment::String` — replace the upload's comment
- `state::Int` — `1` Normal, `2` Archived, `3` Deleted

At least one of the three must be provided.

# Example
```julia
update_experiment_upload(42, 7; real_name="peak-fit.pdf")   # rename
update_experiment_upload(42, 7; state=2)                     # archive
```

# Throws
- `ArgumentError` — no fields provided, or `state` outside `{1, 2, 3}`.
"""
update_experiment_upload(id::Int, upload_id::Int;
    real_name::Union{String, Nothing}=nothing,
    comment::Union{String, Nothing}=nothing,
    state::Union{Int, Nothing}=nothing,
) = _update_entity_upload("experiments", id, upload_id;
        real_name=real_name, comment=comment, state=state)

"""
    replace_experiment_upload(id::Int, upload_id::Int, filepath::String; comment="") -> Int

Replace an existing experiment upload with a new file. The previous file is
archived (state=2), not deleted. Returns the new upload's ID.

# Example
```julia
new_id = replace_experiment_upload(42, 7, "figures/fit_v2.pdf"; comment="Updated fit")
```
"""
replace_experiment_upload(id::Int, upload_id::Int, filepath::String; comment::String="") =
    _replace_entity_upload("experiments", id, upload_id, filepath; comment=comment)

"""
    delete_experiment_upload(id::Int, upload_id::Int)

Delete a file upload from an experiment.
"""
delete_experiment_upload(id::Int, upload_id::Int) = _delete_entity_upload("experiments", id, upload_id)

"""
    add_step(id, body; group_id=nothing) -> Int

Add an analysis step to an experiment. Returns the step ID.

Steps track the procedure used in an analysis (e.g., "Load raw data",
"Fit single exponential with IRF"). Use `finish_step` to mark completed.
Pass `group_id` (eLabFTW 6.1.0) to create the step in a step group of this
experiment; omitted means the Default group.

# Example
```julia
id = create_experiment(title="TA kinetics analysis")
s1 = add_step(id, "Load and inspect raw data")
s2 = add_step(id, "Fit single exponential with IRF")
finish_step(id, s1)
```
"""
add_step(id::Int, body::String; group_id::Union{Int, Nothing}=nothing) =
    _add_entity_step("experiments", id, body; group_id=group_id)

"""
    list_steps(id) -> Vector{Dict}

List all steps for an experiment.

# Example
```julia
steps = list_steps(42)
for step in steps
    status = step["finished"] == 1 ? "done" : "todo"
    println("[", status, "] ", step["body"])
end
```
"""
list_steps(id::Int) = _list_entity_steps("experiments", id)

"""
    finish_step(id, step_id; finished=nothing)

Toggle a step's finished state: an unfinished step is marked finished
(clearing any deadline), and calling it again on a finished step reopens it.

Pass `finished=true` or `finished=false` to ask for a state instead. The step is
read first and only changed if needed, so a script can be run again safely.

# Example
```julia
finish_step(42, 1)                  # toggles
finish_step(42, 1; finished=true)   # finished afterwards, however often it runs
```
"""
finish_step(id::Int, step_id::Int; finished::Union{Bool, Nothing}=nothing) =
    _finish_entity_step("experiments", id, step_id; finished=finished)

"""
    delete_step(id::Int, step_id::Int)

Delete an analysis step from an experiment.
"""
delete_step(id::Int, step_id::Int) = _delete_entity_step("experiments", id, step_id)

"""
    update_step(id::Int, step_id::Int; body=nothing, deadline=nothing, is_immutable=nothing, group_id=nothing)

Update a step's body, deadline, immutability, or group. At least one field
must be provided. `deadline` is a datetime string (`"YYYY-MM-DD HH:MM:SS"`);
`is_immutable` is `0` or `1`.

`group_id` (eLabFTW 6.1.0) moves the step to the end of that step group of
the experiment; pass `:default` to move it back to the Default group (sent as
JSON `null`). Immutable steps cannot be moved.

# Example
```julia
update_step(42, 7; body="Baseline correct using the Rubberband algorithm")
update_step(42, 7; deadline="2026-05-01 12:00:00")
update_step(42, 7; group_id=3)          # move into step group 3
update_step(42, 7; group_id=:default)   # back to the Default group
```

# Throws
- `ArgumentError` — no fields provided, `is_immutable` outside `{0, 1}`, or
  a `group_id` Symbol other than `:default`.
"""
update_step(id::Int, step_id::Int;
    body::Union{String, Nothing}=nothing,
    deadline::Union{AbstractString, DateTime, Nothing}=nothing,
    is_immutable::Union{Int, Nothing}=nothing,
    group_id::Union{Int, Symbol, Nothing}=nothing,
) = _update_entity_step("experiments", id, step_id;
    body=body, deadline=deadline, is_immutable=is_immutable, group_id=group_id)

"""
    notif_step(id::Int, step_id::Int)

Toggle the deadline notification flag on a step. The step must have a
`deadline` already set (use [`update_step`](@ref)) — the server returns
HTTP 500 otherwise. Calling this twice cycles the flag off/on.

# Throws
- `ServerError` — the step has no `deadline`. Set one first with
  [`update_step`](@ref).
"""
notif_step(id::Int, step_id::Int) = _notif_entity_step("experiments", id, step_id)

"""
    link_experiments(id1, id2)

Create a link between two experiments. The link appears on experiment `id1`
pointing to experiment `id2`.

# Example
```julia
link_experiments(42, 37)  # Link experiment 42 → 37
```
"""
function link_experiments(id1::Int, id2::Int)
    _link_entity("experiments", id1, "experiments", id2)
    @info "Linked experiments" from=id1 to=id2
    return nothing
end

"""
    list_experiment_links(id::Int) -> Vector{Dict}

List all experiment-to-experiment links on an experiment.
"""
list_experiment_links(id::Int) = _list_entity_links("experiments", id, "experiments")

"""
    unlink_experiments(id1::Int, id2::Int)

Remove a link between two experiments.
"""
function unlink_experiments(id1::Int, id2::Int)
    _unlink_entity("experiments", id1, "experiments", id2)
    return nothing
end
