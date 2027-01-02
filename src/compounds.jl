# Compound CRUD and linking

"""
    list_compounds(; limit=20, offset=0, q=nothing, order=nothing, sort=nothing) -> Vector{Dict}

List compounds in eLabFTW. `q` is a text search over the names,
identifiers (CAS, InChIKey, PubChem CID, ...), formula and GHS codes. The server
lists the last changed first; to read several pages, pass `order=:id, sort=:asc`,
because compounds changed in the same second have no fixed order.

# Example
```julia
compounds = list_compounds()
list_compounds(q="67-56-1")
```
"""
function list_compounds(; limit::Int=20, offset::Int=0,
                        q::Union{AbstractString, Nothing}=nothing,
                        order::Union{Symbol, Nothing}=nothing, sort::Union{Symbol, Nothing}=nothing)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/compounds?limit=$limit&offset=$offset"
    isnothing(q) || (url *= "&q=" * HTTP.escapeuri(String(q)))
    isnothing(order) || (url *= "&order=$order")
    isnothing(sort) || (url *= "&sort=$sort")
    response = _elabftw_request(url)
    return _json(response)
end

"""
    create_compound(; name, kwargs...) -> Int

Create a new compound. Returns the compound ID. `name` is required; every
other field from the eLabFTW compound schema is accepted as a keyword
argument and forwarded verbatim.

Commonly used:

- Identifiers — `cas_number`, `smiles`, `inchi`, `inchi_key`, `iupac_name`,
  `molecular_formula`, `pubchem_cid::Int`
- Hazard flags (`0` or `1`) — `is_corrosive`, `is_explosive`, `is_flammable`,
  `is_gas_under_pressure`, `is_hazardous2env`, `is_hazardous2health`,
  `is_oxidising`, `is_radioactive`, `is_serious_health_hazard`, `is_toxic`
- GHS (eLabFTW 6.1) — `ghs_signal_word` (`"Danger"` or `"Warning"`) and
  `ghs_statements`, a vector of statement codes (or one text) such as
  `["H225", "H319", "P210"]`; unknown codes are ignored by the server. To add
  or remove single codes later, see [`add_compound_ghs_statement`](@ref).
- Permissions (eLabFTW 6.1) — `canread_base` / `canwrite_base` (`10` owner only,
  `20` owner + admins, `30` team, `40` everyone with an account, `50` same,
  anonymous users never see compounds) and `canread` / `canwrite`, JSON
  strings such as `"{\"teams\": [4], \"users\": [42], \"teamgroups\": []}"`.
  Defaults at creation: read `30`, write `20`.

See [`update_compound`](@ref) for the full writable field set.

# Example
```julia
id = create_compound(name="NH4SCN", cas_number="1762-95-4")
id = create_compound(name="Benzene", cas_number="71-43-2",
                     is_flammable=1, is_toxic=1, is_hazardous2health=1,
                     ghs_signal_word="Danger", ghs_statements=["H225", "H350"])
```

To pull metadata straight from PubChem, use [`import_compound`](@ref).

!!! warning "The server overwrites an existing compound instead of failing"
    Compounds are shared across the whole instance. If an identifier the
    server treats as unique (`cas_number`, `inchi_key`, `pubchem_cid`, ...)
    matches an existing compound you can edit, eLabFTW 6.1 does not create a
    new one: it returns the existing ID and overwrites that compound. It sets
    the name and the other values you sent, resets `molecular_weight` to 0,
    and clears every `is_*` hazard flag you did not set, even ones the
    request never mentioned. Compounds have no revision history, so this
    can't be undone.

    So `create_compound` first searches for each identifier you pass, and
    throws an `ArgumentError` naming the existing compound if one matches.
    Use that compound's ID (e.g. with [`link_compound`](@ref)) or edit it
    with [`update_compound`](@ref). Pass `overwrite_existing=true` only if
    you really mean to overwrite it. A warning is still logged if the
    server reports a compound it had already (e.g. one your search could
    not see).

    The server also ignores `molecular_weight` on create, so set it
    afterwards with [`update_compound`](@ref).
"""
function create_compound(; name::AbstractString, overwrite_existing::Bool=false, kwargs...)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/compounds"
    payload = Dict{String, Any}("name" => String(name))
    for (k, v) in kwargs
        # With `action="duplicate"` the same request is a PubChem import, which
        # overwrites compounds without the check below.
        k === :action && throw(ArgumentError("create_compound: `action` is not a field; use import_compound"))
        payload[String(k)] = v
    end
    ids = sort!([k for k in keys(payload) if k in _COMPOUND_UNIQUE_KEYS && !isnothing(payload[k])])
    if !overwrite_existing
        for key in ids
            c = _find_compound(key, payload[key])
            isnothing(c) || throw(ArgumentError(
                "create_compound: compound $(c["id"]) (\"$(get(c, "name", ""))\") already has " *
                "$key = $(payload[key]). Creating would overwrite that shared compound (name, " *
                "molecular weight, hazard flags). Use compound $(c["id"]) instead, or pass " *
                "overwrite_existing=true if you really mean to overwrite it."))
        end
    end
    # No automatic repetition: while waiting, somebody else may create the compound,
    # and the repeated request would overwrite it
    response = _elabftw_post(url, payload; retry=false)
    id = _parse_id_from_response(response)
    isempty(ids) || _warn_if_compound_upserted(id, "create_compound", join(ids, ", "),
        "name and the fields you sent, molecular weight reset to 0, and unset hazard flags cleared")
    return id
end

# Identifiers the server treats as unique (Compounds::UNIQUE_KEYS in eLabFTW
# 6.1). Creating a compound with one that already exists does not fail: the
# server returns the existing compound and overwrites its fields (name
# included) with the non-empty values sent.
const _COMPOUND_UNIQUE_KEYS = Set([
    "cas_number", "chebi_id", "chembl_id", "dea_number", "drugbank_id",
    "dsstox_id", "ec_number", "hmdb_id", "inchi_key", "kegg_id",
    "metabolomics_wb_id", "nci_code", "nikkaji_number", "pharmgkb_id",
    "pharos_ligand_id", "pubchem_cid", "rxcui", "unii", "wikidata", "wikipedia",
])

# The readable compound whose `key` equals `value`, or `nothing`. The text search
# also returns partial matches, so every page is read before deciding that there
# is no exact one; by ID, because the server's own order (last change) has ties, which
# may come in another order on the next page. The database compares text without regard to case.
function _find_compound(key::String, value)
    text = strip(string(value))
    isempty(text) && return nothing
    want = lowercase(text)
    hits = _collect_pages(offset -> list_compounds(q=text, limit=100, offset=offset, order=:id, sort=:asc))
    for c in hits
        # A list row that leaves the column out says nothing about its value.
        row = haskey(c, key) ? c : get_compound(Int(c["id"]))
        haskey(row, key) || throw(ParseError("the server sent compound $(c["id"]) without its $key, " *
            "so whether that $key is already taken is unknown; nothing was created"))
        v = row[key]
        isnothing(v) || lowercase(strip(string(v))) != want || return row
    end
    return nothing
end

function _warn_if_compound_upserted(id::Int, fname::String, identifiers::String, effect::String)
    c = try
        get_compound(id)
    catch e
        e isa ElabFTWError || rethrow()
        return nothing
    end
    created = _parse_elab_datetime(get(c, "created_at", nothing))
    modified = _parse_elab_datetime(get(c, "modified_at", nothing))
    (isnothing(created) || isnothing(modified)) && return nothing
    if modified - created > Dates.Second(60)
        @warn "$fname matched existing compound $id (created $(c["created_at"])) " *
              "by a unique identifier ($identifiers). Instead of creating a new compound, the " *
              "server overwrote that one: $effect."
    end
    return nothing
end

function _parse_elab_datetime(s)
    s isa AbstractString || return nothing
    return tryparse(Dates.DateTime, replace(first(s, 19), " " => "T"))
end

"""
    get_compound(id::Int) -> Dict

Retrieve a compound by ID.
"""
function get_compound(id::Int)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/compounds/$id"
    response = _elabftw_request(url)
    return _json(response)
end

"""
    update_compound(id::Int; kwargs...) -> Dict

Update a compound's fields. Keyword arguments are forwarded to the server
(there are ~30 accepted fields, so an open interface is more practical than
a full kwarg enumeration), except that hazard flags are converted as below.

Commonly updated fields:
- `name::String`, `cas_number::String`, `smiles::String`, `inchi::String`
- `inchi_key::String`, `iupac_name::String`, `molecular_formula::String`
- `pubchem_cid::Int`
- Hazard flags (`true`/`false` or `1`/`0`): `is_corrosive`, `is_flammable`,
  `is_toxic`, `is_explosive`, `is_oxidising`, `is_radioactive`,
  `is_hazardous2env`, `is_hazardous2health`, `is_serious_health_hazard`, ...
  On PATCH the server only treats the string `"on"` as set and stores
  anything else, `1` and `true` included, as `0`. This function sends
  `"on"` / `"off"` for you.
- `ghs_signal_word`, `ghs_statements` (codes), `canread_base`, `canwrite_base`,
  `canread`, `canwrite` — see [`create_compound`](@ref) for their meaning.

Read responses carry `ghs_signal_word`, `ghs_codes` (comma-separated) and, for
a single compound, `ghs_statements` (full statement objects) and
`has_write_access`.

Returns the updated compound record.

!!! note
    The OpenAPI spec does not document PATCH on `/compounds/{id}`, but the
    server accepts it. This function may break if eLabFTW later removes the
    endpoint.

# Example
```julia
update_compound(42; name="Caffeine (verified)", is_toxic=1)
```
"""
function update_compound(id::Int; kwargs...)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/compounds/$id"
    payload = Dict{String, Any}(String(k) => _compound_patch_value(String(k), v) for (k, v) in kwargs)
    isempty(payload) && return get_compound(id)
    response = _elabftw_patch(url, payload)
    return _json(response)
end

# eLabFTW 6.1 CompoundParams runs every `is_*` flag through
# Filter::onToBinary on PATCH: only "on" becomes 1, so a plain 1/true would
# silently clear the flag. (Create takes booleans, so create_compound is fine.)
function _compound_patch_value(key::String, v)
    startswith(key, "is_") || return v
    v in (true, "on", "1") && return "on"
    v in (false, "off", "0") && return "off"
    throw(ArgumentError("update_compound: $key must be true/false or 1/0; got $(repr(v))"))
end

"""
    import_compound(; cas=nothing, cid=nothing, overwrite_existing=false) -> Int

Import a compound from PubChem by CAS registry number or PubChem CID.
Returns the compound ID.

If a compound with that CAS or CID is already in the database, its ID is
returned and nothing is sent. The server would otherwise overwrite that
compound, which is shared across the whole instance and has no revision
history, with the PubChem data. Pass `overwrite_existing=true` to do that on
purpose, for example to restore a damaged record.

The search only sees compounds you can read, and it can't see a match on
another identifier (an import by `cid` whose CAS number is already there). A
warning is logged if the server reports a compound it had already.

Exactly one of `cas` or `cid` must be provided.

# Example
```julia
caffeine = import_compound(cas="58-08-2")
aspirin  = import_compound(cid=2244)
```

# Throws
- `ArgumentError` — neither or both of `cas` / `cid` were provided, or `cas` is blank.
"""
function import_compound(;
    cas::Union{AbstractString, Nothing}=nothing,
    cid::Union{Integer, Nothing}=nothing,
    overwrite_existing::Bool=false,
)
    _check_enabled()
    isnothing(cas) == isnothing(cid) &&
        throw(ArgumentError("import_compound: specify exactly one of `cas` or `cid`"))
    cid isa Bool && throw(ArgumentError("import_compound: `cid` must be a number"))
    isnothing(cas) || !isempty(strip(cas)) ||
        throw(ArgumentError("import_compound: `cas` is blank"))
    key, value = isnothing(cid) ? ("cas_number", String(strip(cas))) : ("pubchem_cid", Int(cid))
    if !overwrite_existing
        c = _find_compound(key, value)
        if !isnothing(c)
            @info "import_compound: already in eLabFTW, nothing imported" id=c["id"] name=get(c, "name", "")
            return Int(c["id"])
        end
    end
    url = "$(_elabftw_config.url)/api/v2/compounds"
    payload = Dict{String, Any}("action" => "duplicate", (isnothing(cid) ? "cas" : "cid") => value)
    # No automatic repetition: while waiting, somebody else may create the compound,
    # and the repeated request would overwrite it
    response = _elabftw_post(url, payload; retry=false)
    id = _parse_id_from_response(response)
    _warn_if_compound_upserted(id, "import_compound", key, "its fields now hold the PubChem data")
    return id
end

"""
    delete_compound(id::Int)

Delete a compound. Compounds are shared across the whole instance, so check
that no other team uses it first.
"""
function delete_compound(id::Int)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/compounds/$id"
    _elabftw_delete(url)
    return nothing
end

"""
    link_compound(entity_type::Symbol, entity_id::Int, compound_id::Int)

Link a compound to an experiment or item.

`entity_type` is `:experiments` or `:items`.

# Example
```julia
link_compound(:experiments, 42, 7)
```
"""
function link_compound(entity_type::Symbol, entity_id::Int, compound_id::Int)
    _check_enabled()
    etype = _etype(entity_type)
    url = "$(_elabftw_config.url)/api/v2/$etype/$entity_id/compounds_links/$compound_id"
    _elabftw_post(url, Dict{String, Any}())
    return nothing
end

"""
    list_compound_links(entity_type::Symbol, entity_id::Int) -> Vector{Dict}

List compounds linked to an experiment or item.

# Example
```julia
compounds = list_compound_links(:experiments, 42)
```
"""
function list_compound_links(entity_type::Symbol, entity_id::Int)
    _check_enabled()
    etype = _etype(entity_type)
    url = "$(_elabftw_config.url)/api/v2/$etype/$entity_id/compounds_links"
    response = _elabftw_request(url)
    return _json(response)
end

"""
    list_ghs_statements() -> Vector{Dict}

List the reference GHS hazard (`H`, `EUH`) and precautionary (`P`) statements
that can be added to a compound (`GET /ghs_statements`). Each entry has `id`,
`code`, `kind`, `statement` and `is_deprecated` (withdrawn statements cannot be
added by hand). Codes are case-sensitive: `H360FD` and `H360Fd` differ.

# Example
```julia
stmts = list_ghs_statements()
filter(s -> s["kind"] == "H" && s["is_deprecated"] == 0, stmts)
```
"""
function list_ghs_statements()
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/ghs_statements"
    response = _elabftw_request(url)
    return _json(response)
end

"""
    list_compound_ghs_statements(cid::Int) -> Vector{Dict}

List the GHS statements of compound `cid`: hazard (`H`, `EUH`) statements
first, then precautionary (`P`) ones.
"""
function list_compound_ghs_statements(cid::Int)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/compounds/$cid/ghs_statements"
    response = _elabftw_request(url)
    return _json(response)
end

"""
    get_compound_ghs_statement(cid::Int, sid::Int) -> Dict

Retrieve one GHS statement of compound `cid`. `sid` is the statement ID from
[`list_ghs_statements`](@ref).
"""
function get_compound_ghs_statement(cid::Int, sid::Int)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/compounds/$cid/ghs_statements/$sid"
    response = _elabftw_request(url)
    return _json(response)
end

"""
    add_compound_ghs_statement(cid::Int, code::AbstractString) -> Int

Add the GHS statement with the given `code` (e.g. `"H225"`, `"P301+P316"`) to
compound `cid`. Returns the statement ID. The code must be in
[`list_ghs_statements`](@ref) and not withdrawn, otherwise the server answers
400; adding the same statement twice changes nothing.

# Example
```julia
cid = create_compound(name="Ethanol", cas_number="64-17-5")
add_compound_ghs_statement(cid, "H225")
```
"""
function add_compound_ghs_statement(cid::Int, code::AbstractString)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/compounds/$cid/ghs_statements"
    response = _elabftw_post(url, Dict{String, Any}("code" => String(code)))
    return _parse_id_from_response(response)
end

"""
    remove_compound_ghs_statement(cid::Int, sid::Int)

Remove the GHS statement `sid` (a statement ID, not a code) from compound `cid`.
"""
function remove_compound_ghs_statement(cid::Int, sid::Int)
    _check_enabled()
    url = "$(_elabftw_config.url)/api/v2/compounds/$cid/ghs_statements/$sid"
    _elabftw_delete(url)
    return nothing
end
