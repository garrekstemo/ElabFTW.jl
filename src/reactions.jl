# Reactions (eLabFTW 6.1.0): structured chemical reactions owned by an entry.
#
# A reaction lives under `/{entity_type}/{id}/reactions[/{subid}]`. Updates are
# optimistic-concurrency controlled: PATCH must carry the `version` the client
# last read, and a stale version is rejected with 400.

const REACTION_ROLES = ("reactant", "reagent", "catalyst", "solvent", "product")

const _REACTION_ENTITY_TYPES = (:experiments, :items, :experiments_templates, :items_types)

function _check_reaction_entity_type(fname::String, entity_type::Symbol)
    entity_type in _REACTION_ENTITY_TYPES ||
        throw(ArgumentError("$fname: entity_type must be one of " *
            join(map(repr, _REACTION_ENTITY_TYPES), ", ") * "; got $(repr(entity_type))"))
    return String(entity_type)
end

function _check_reaction_role(fname::String, role)
    r = String(role)
    r in REACTION_ROLES ||
        throw(ArgumentError("$fname: role must be one of $(join(REACTION_ROLES, ", ")); got \"$r\""))
    return r
end

# Quantity unit -> basis, as the server's ReactionParams::UNITS defines them.
const _REACTION_UNIT_BASIS = Dict(
    "g" => "mass", "mg" => "mass", "mL" => "volume", "uL" => "volume",
    "mol" => "amount", "mmol" => "amount", "eq" => "equivalents",
)

# The server assumes `mass` when a component has no `planned_basis` /
# `actual_basis` and rejects a unit of another basis ("The quantity unit does
# not match its basis."). Fill in the basis implied by the unit when it is
# missing, so `planned_unit="mL"` alone works.
# `c` has String keys; `_check_reaction_components` makes such a copy.
function _infer_reaction_basis!(c::Dict{String, Any})
    for phase in ("planned", "actual")
        ukey, bkey = "$(phase)_unit", "$(phase)_basis"
        unit = get(c, ukey, nothing)
        (isnothing(unit) || !isnothing(get(c, bkey, nothing))) && continue
        basis = get(_REACTION_UNIT_BASIS, String(unit), nothing)
        isnothing(basis) || (c[bkey] = basis)
    end
    return c
end

function _check_reaction_components(fname::String, components)
    components isa Union{AbstractVector, Tuple} ||
        throw(ArgumentError("$fname: components must be a list, got $(typeof(components))"))
    out = Any[]
    for c in components
        c isa Union{NamedTuple, AbstractDict} ||
            throw(ArgumentError("$fname: a component must be a Dict or NamedTuple, got $(typeof(c))"))
        role = c isa NamedTuple ? get(c, :role, nothing) : get(c, "role", get(c, :role, nothing))
        isnothing(role) || _check_reaction_role(fname, role)
        # A copy: a basis added to the caller's own component would be wrong as
        # soon as they change its unit and send it again.
        push!(out, _infer_reaction_basis!(Dict{String, Any}(String(k) => v for (k, v) in pairs(c))))
    end
    return out
end

# Random RFC 4122 version-4 UUID, without a UUIDs.jl dependency.
function _uuid4()
    u = rand(UInt128)
    u = (u & ~(UInt128(0xf000) << 64)) | (UInt128(0x4000) << 64)       # version 4
    u = (u & ~(UInt128(0xc) << 60)) | (UInt128(0x8) << 60)             # variant 10
    h = string(u; base=16, pad=32)
    return "$(h[1:8])-$(h[9:12])-$(h[13:16])-$(h[17:20])-$(h[21:32])"
end

_reactions_url(etype::String, id::Int) = "$(_elabftw_config.url)/api/v2/$etype/$id/reactions"

"""
    reaction_component(; role, name, kwargs...) -> Dict{String, Any}

Build one entry of a reaction's `components` list. `role` must be one of
[`REACTION_ROLES`](@ref) (`"reactant"`, `"reagent"`, `"catalyst"`,
`"solvent"`, `"product"`; a `Symbol` is accepted too). Every other field of
the eLabFTW `reaction_component` schema is accepted as a keyword argument and
forwarded verbatim. Commonly used:

- Identity — `smiles`, `inchi_key`, `molecular_formula`, `molfile`,
  `compound_id::Int` (link to the Compounds database), `item_id::Int`
  (link to a bottle, batch or sample resource)
- Physical data — `molecular_weight` (g/mol), `purity_percent`,
  `density_g_ml`, `concentration_mol_l`, `material_form` (`"neat"` or
  `"solution"`), `coefficient` (stoichiometric coefficient)
- Planned quantity — `planned_value` with `planned_unit` (`"g"`, `"mg"`,
  `"mL"`, `"uL"`, `"mol"`, `"mmol"`, `"eq"`) and `planned_basis`
  (`"mass"`, `"volume"`, `"amount"`, `"equivalents"`)
- Actual quantity — `actual_value` with `actual_unit` (no `"eq"`) and
  `actual_basis` (no `"equivalents"`)
- The basis can be left out: it is filled in from the unit (`"mL"` gives
  `"volume"`, `"mmol"` gives `"amount"`, ...). The server would otherwise
  assume `"mass"` and reject any non-mass unit.
- `component_key` — a UUID, stable within the reaction. When omitted, this
  helper generates a random one, so you can refer to the component (for
  example as `reference_component_key`) before the reaction exists. Pass
  `component_key=nothing` to leave it to the server. When you send an
  edited components list back, keep each component's existing key.

Decimal fields may be given as numbers; the server returns them as strings.
This helper only checks `role`; the server validates everything else.

# Example
```julia
zn = reaction_component(role="reactant", name="Zinc nitrate hexahydrate",
                        molecular_formula="Zn(NO3)2·6H2O", molecular_weight=297.49,
                        planned_value=0.595, planned_unit="g", planned_basis="mass")
zn["component_key"]   # e.g. "3f1c9a52-6d0e-4b8a-9c41-0f2e7d5b8a16"
```

# Throws
- `ArgumentError` — `role` is not in [`REACTION_ROLES`](@ref).
"""
function reaction_component(; role::Union{AbstractString, Symbol},
    name::AbstractString, kwargs...)
    c = Dict{String, Any}(
        "role" => _check_reaction_role("reaction_component", role),
        "name" => String(name),
    )
    for (k, v) in kwargs
        c[String(k)] = v
    end
    _infer_reaction_basis!(c)
    haskey(c, "component_key") || (c["component_key"] = _uuid4())
    isnothing(c["component_key"]) && delete!(c, "component_key")
    return c
end

"""
    REACTION_ROLES

The component roles accepted by eLabFTW reactions:
`("reactant", "reagent", "catalyst", "solvent", "product")`.

# Example
```julia
"solvent" in REACTION_ROLES   # true
```
"""
REACTION_ROLES

"""
    list_reactions(entity_type::Symbol, id::Int; history_of=nothing) -> Vector{Dict}

List the current (non-deleted) reactions of an entry. `entity_type` is
`:experiments`, `:items`, `:experiments_templates`, or `:items_types`.

Pass `history_of=reaction_id` to get the immutable revision snapshots of that
reaction instead, including snapshots of a deleted reaction. Snapshots have
no `preview_png`.

# Example
```julia
for r in list_reactions(:experiments, 42)
    println(r["id"], "  ", r["title"], "  v", r["version"])
end

history = list_reactions(:experiments, 42; history_of=7)
```
"""
function list_reactions(entity_type::Symbol, id::Int;
    history_of::Union{Int, Nothing}=nothing,
)
    _check_enabled()
    etype = _check_reaction_entity_type("list_reactions", entity_type)
    url = _reactions_url(etype, id)
    isnothing(history_of) || (url *= "?history_of=$history_of")
    response = _elabftw_request(url)
    return _json(response)
end

"""
    get_reaction(entity_type::Symbol, id::Int, reaction_id::Int) -> Dict

Retrieve one reaction of an entry, including its `version` (needed to
update it), `components` (each with calculated `planned` and `actual`
quantities), `reaction_smiles`, and `reaction_key`.

# Example
```julia
r = get_reaction(:experiments, 42, 7)
r["reaction_smiles"]
[c["name"] for c in r["components"] if c["role"] == "product"]
```
"""
function get_reaction(entity_type::Symbol, id::Int, reaction_id::Int)
    _check_enabled()
    etype = _check_reaction_entity_type("get_reaction", entity_type)
    url = "$(_reactions_url(etype, id))/$reaction_id"
    response = _elabftw_request(url)
    return _json(response)
end

"""
    create_reaction(entity_type::Symbol, id::Int; title, components=Dict[], kwargs...) -> Int

Create a reaction owned by an entry and return its ID. The entry must be
writable and unlocked. Creating a reaction never changes the shared
Compounds database or the inventory.

`components` is a vector of component dicts, usually built with
[`reaction_component`](@ref) (at most 128). Every other field of the eLabFTW
`reaction` schema is forwarded verbatim:

- Conditions — `temperature_c` (°C), `duration_s` (seconds),
  `pressure_pa` (Pa), `atmosphere`, `conditions_notes`
- Stoichiometry anchors — `reference_component_key` (the component that
  defines 1 equivalent), `yield_basis_component_key` (the product whose
  yield is reported)
- Drawing — `scheme` (Ketcher KET document), `rxn`, `preview_png`
  (base64 PNG without a data URL prefix)

# Example
```julia
rid = create_reaction(:experiments, 42; title="ZIF-8 synthesis",
    components=[
        reaction_component(role="reactant", name="Zn(NO3)2·6H2O", planned_value=0.595,
                           planned_unit="g", planned_basis="mass", molecular_weight=297.49),
        reaction_component(role="solvent", name="Methanol", planned_value=40,
                           planned_unit="mL", planned_basis="volume"),
    ],
    temperature_c=25, duration_s=86400, atmosphere="air")
```

# Throws
- `ArgumentError` — a component has a `role` outside [`REACTION_ROLES`](@ref).
"""
function create_reaction(entity_type::Symbol, id::Int;
    title::AbstractString, components::AbstractVector=Dict[], kwargs...,
)
    _check_enabled()
    etype = _check_reaction_entity_type("create_reaction", entity_type)
    payload = Dict{String, Any}(
        "title" => String(title),
        "components" => _check_reaction_components("create_reaction", components),
    )
    for (k, v) in kwargs
        payload[String(k)] = v
    end
    response = _elabftw_post(_reactions_url(etype, id), payload)
    return _parse_id_from_response(response)
end

"""
    update_reaction(entity_type::Symbol, id::Int, reaction_id::Int; version=nothing, kwargs...) -> Dict

Update a reaction and return the updated record. Keyword arguments are
the `reaction` fields to change (see [`create_reaction`](@ref)); omitted
fields keep their values. A supplied `components` vector **replaces** the
whole component list atomically — include every component you want to keep,
with its `component_key`.

eLabFTW uses optimistic locking: the request must carry the `version` you
last read. If `version` is omitted, the reaction is fetched first and its
current version is used (convenient, but it can overwrite a concurrent
edit). If the version is stale, the server rejects the update with 400
(`ClientError`). Each successful update bumps `version` and keeps a revision
snapshot (see `history_of` in [`list_reactions`](@ref)).

# Example
```julia
r = get_reaction(:experiments, 42, 7)
r = update_reaction(:experiments, 42, 7; version=r["version"],
                    conditions_notes="Stirred 24 h, white precipitate")

# Let the client fetch the version:
update_reaction(:experiments, 42, 7; temperature_c=120)
```

# Throws
- `ClientError` (400) — stale `version`.
- `ArgumentError` — a component has a `role` outside [`REACTION_ROLES`](@ref).
"""
function update_reaction(entity_type::Symbol, id::Int, reaction_id::Int;
    version::Union{Integer, Nothing}=nothing, kwargs...,
)
    _check_enabled()
    etype = _check_reaction_entity_type("update_reaction", entity_type)
    payload = Dict{String, Any}(String(k) => v for (k, v) in kwargs)
    haskey(payload, "components") &&
        (payload["components"] = _check_reaction_components("update_reaction", payload["components"]))
    if isnothing(version)
        current = get_reaction(entity_type, id, reaction_id)
        version = current isa AbstractDict ? get(current, "version", nothing) : nothing
        version isa Integer || throw(ParseError("update_reaction: the server sent no version"))
    end
    payload["version"] = Int(version)
    url = "$(_reactions_url(etype, id))/$reaction_id"
    response = _elabftw_patch(url, payload)
    return _json(response)
end

"""
    delete_reaction(entity_type::Symbol, id::Int, reaction_id::Int)

Soft delete a reaction. It disappears from [`list_reactions`](@ref) and
[`get_reaction`](@ref), but its revision snapshots stay readable with
`list_reactions(entity_type, id; history_of=reaction_id)`.

# Example
```julia
delete_reaction(:experiments, 42, 7)
```
"""
function delete_reaction(entity_type::Symbol, id::Int, reaction_id::Int)
    _check_enabled()
    etype = _check_reaction_entity_type("delete_reaction", entity_type)
    _elabftw_delete("$(_reactions_url(etype, id))/$reaction_id")
    return nothing
end

"""
    calculate_reaction(entity_type::Symbol, id::Int; kwargs...) -> Dict

Ask the server to compute quantities for a reaction **without saving
anything** (`PATCH /{entity_type}/{id}/reactions` with
`action=calculate`). Keyword arguments are `reaction` fields, as for
[`create_reaction`](@ref) — typically `components`,
`reference_component_key`, and `yield_basis_component_key`. The returned
object has the components with their calculated `planned` and `actual`
quantities (`mass_g`, `volume_ml`, `amount_mol`, `equivalents`,
`theoretical_amount_mol`, `yield_percent`; unknown values are `nothing`).

Use it to check a stoichiometry table before creating or updating a
reaction.

# Example
```julia
calc = calculate_reaction(:experiments, 42;
    components=[zn, hmim, meoh],          # built with reaction_component
    reference_component_key=zn["component_key"])
for c in calc["components"]
    println(c["name"], ": ", c["planned"]["amount_mol"], " mol, ",
            c["planned"]["equivalents"], " eq")
end
```

# Throws
- `ArgumentError` — a component has a `role` outside [`REACTION_ROLES`](@ref).
"""
function calculate_reaction(entity_type::Symbol, id::Int; kwargs...)
    _check_enabled()
    etype = _check_reaction_entity_type("calculate_reaction", entity_type)
    payload = Dict{String, Any}(String(k) => v for (k, v) in kwargs)
    haskey(payload, "components") &&
        (payload["components"] = _check_reaction_components("calculate_reaction", payload["components"]))
    payload["action"] = "calculate"
    response = _elabftw_patch(_reactions_url(etype, id), payload)
    return _json(response)
end

"""
    download_reaction_preview(entity_type::Symbol, id::Int, reaction_id::Int, filepath::String) -> String

Download a reaction's preview image (PNG) to `filepath` and return the path.
Throws `NotFoundError` if the reaction has no preview.

# Example
```julia
download_reaction_preview(:experiments, 42, 7, "zif8_scheme.png")
```
"""
function download_reaction_preview(entity_type::Symbol, id::Int, reaction_id::Int,
    filepath::String,
)
    _check_enabled()
    etype = _check_reaction_entity_type("download_reaction_preview", entity_type)
    url = "$(_reactions_url(etype, id))/$reaction_id?format=binary"
    response = _elabftw_request(url; accept="image/png")
    _check_made_file(response, "png")
    _atomic_write(filepath, response.body)
    return filepath
end
