# Mock routes for /{entity_type}/{id}/reactions[/{subid}] (eLabFTW 6.1.0).
#
# State lives on the owning entity:
#   entity["_reactions"]          Dict{Int, Dict}  current records (incl. soft-deleted, flagged "_deleted")
#   entity["_reaction_snapshots"] Vector{Dict}     immutable revision snapshots, one per saved version

const _MOCK_REACTION_FIELDS = ("title", "scheme", "rxn", "preview_png", "temperature_c",
    "duration_s", "pressure_pa", "atmosphere", "conditions_notes",
    "reference_component_key", "yield_basis_component_key")

function _mock_uuid4()
    h = string(rand(UInt128); base=16, pad=32)
    h = h[1:12] * "4" * h[14:16] * "8" * h[18:32]
    return "$(h[1:8])-$(h[9:12])-$(h[13:16])-$(h[17:20])-$(h[21:32])"
end

# Tiny base64 decoder (Base64 is not a test dependency).
function _mock_base64decode(s::AbstractString)
    alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    vals = Dict(c => i - 1 for (i, c) in enumerate(alphabet))
    out = UInt8[]
    buf = 0; nbits = 0
    for c in s
        c == '=' && break
        haskey(vals, c) || continue
        buf = (buf << 6) | vals[c]; nbits += 6
        if nbits >= 8
            nbits -= 8
            push!(out, UInt8((buf >> nbits) & 0xff))
        end
    end
    return out
end

_mock_dec(x::Nothing) = nothing
_mock_dec(x::Number) = Float64(x)
_mock_dec(x::AbstractString) = isempty(x) ? nothing : tryparse(Float64, x)
_mock_dec(x) = nothing
_mock_decstr(x) = isnothing(x) ? nothing : string(x)

const _MOCK_DECIMAL_COMPONENT_FIELDS = ("molecular_weight", "purity_percent", "density_g_ml",
    "concentration_mol_l", "coefficient", "planned_value", "actual_value")

# Amount in mol for a (value, unit) pair; `eq` needs the reference amount.
function _mock_amount_mol(c::Dict, value, unit, ref_mol)
    v = _mock_dec(value)
    (isnothing(v) || isnothing(unit)) && return nothing
    mw = _mock_dec(get(c, "molecular_weight", nothing))
    purity = something(_mock_dec(get(c, "purity_percent", nothing)), 100.0) / 100
    unit == "mol" && return v
    unit == "mmol" && return v / 1000
    unit == "eq" && return isnothing(ref_mol) ? nothing : v * ref_mol
    if unit in ("g", "mg")
        g = unit == "g" ? v : v / 1000
        return isnothing(mw) ? nothing : g * purity / mw
    end
    if unit in ("mL", "uL")
        ml = unit == "mL" ? v : v / 1000
        if get(c, "material_form", "neat") == "solution"
            conc = _mock_dec(get(c, "concentration_mol_l", nothing))
            return isnothing(conc) ? nothing : conc * ml / 1000
        end
        d = _mock_dec(get(c, "density_g_ml", nothing))
        return (isnothing(d) || isnothing(mw)) ? nothing : ml * d * purity / mw
    end
    return nothing
end

function _mock_quantities(c::Dict, amount, ref_mol, ref_coef, theoretical)
    mw = _mock_dec(get(c, "molecular_weight", nothing))
    d = _mock_dec(get(c, "density_g_ml", nothing))
    coef = something(_mock_dec(get(c, "coefficient", nothing)), 1.0)
    mass = (isnothing(amount) || isnothing(mw)) ? nothing : amount * mw
    vol = (isnothing(mass) || isnothing(d)) ? nothing : mass / d
    eq = (isnothing(amount) || isnothing(ref_mol) || ref_mol == 0) ? nothing :
        (amount / ref_mol) * ref_coef / coef
    yld = (isnothing(amount) || isnothing(theoretical) || theoretical == 0) ? nothing :
        100 * amount / theoretical
    return Dict{String, Any}("mass_g" => mass, "volume_ml" => vol, "amount_mol" => amount,
        "equivalents" => eq, "theoretical_amount_mol" => theoretical, "yield_percent" => yld)
end

# Normalize components (keys, decimal strings) and attach computed planned/actual.
function _mock_compute_components!(rec::Dict)
    comps = get(rec, "components", Any[])
    for c in comps
        haskey(c, "component_key") && !isnothing(c["component_key"]) ||
            (c["component_key"] = _mock_uuid4())
        for f in _MOCK_DECIMAL_COMPONENT_FIELDS
            haskey(c, f) && (c[f] = _mock_decstr(c[f]))
        end
    end
    isempty(comps) && return rec
    refkey = get(rec, "reference_component_key", nothing)
    ref = something(findfirst(c -> c["component_key"] == refkey, comps),
                    findfirst(c -> get(c, "role", "") == "reactant", comps), Some(nothing))
    ref_planned = ref_actual = nothing
    ref_coef = 1.0
    if !isnothing(ref)
        rc = comps[ref]
        ref_coef = something(_mock_dec(get(rc, "coefficient", nothing)), 1.0)
        ref_planned = _mock_amount_mol(rc, get(rc, "planned_value", nothing), get(rc, "planned_unit", nothing), nothing)
        ref_actual = _mock_amount_mol(rc, get(rc, "actual_value", nothing), get(rc, "actual_unit", nothing), nothing)
    end
    ref_basis = isnothing(ref_actual) ? ref_planned : ref_actual  # may be nothing
    for c in comps
        coef = something(_mock_dec(get(c, "coefficient", nothing)), 1.0)
        planned = _mock_amount_mol(c, get(c, "planned_value", nothing), get(c, "planned_unit", nothing), ref_planned)
        actual = _mock_amount_mol(c, get(c, "actual_value", nothing), get(c, "actual_unit", nothing), ref_planned)
        is_product = get(c, "role", "") == "product"
        th_p = (is_product && !isnothing(ref_planned)) ? ref_planned * coef / ref_coef : nothing
        th_a = (is_product && !isnothing(ref_basis)) ?
            ref_basis * coef / ref_coef : nothing
        c["planned"] = _mock_quantities(c, planned, ref_planned, ref_coef, th_p)
        c["actual"] = _mock_quantities(c, actual, ref_basis, ref_coef, th_a)
    end
    return rec
end

function _mock_reaction_smiles(rec::Dict)
    part(roles) = join([c["smiles"] for c in rec["components"]
                        if get(c, "role", "") in roles && !isempty(get(c, "smiles", ""))], ".")
    return string(part(("reactant",)), ">", part(("reagent", "catalyst", "solvent")), ">", part(("product",)))
end

function _mock_apply_reaction_fields!(rec::Dict, data::Dict)
    for f in _MOCK_REACTION_FIELDS
        haskey(data, f) || continue
        v = data[f]
        rec[f] = f in ("temperature_c", "duration_s", "pressure_pa") ? _mock_decstr(v) : v
    end
    if haskey(data, "components")
        rec["components"] = [Dict{String, Any}(c) for c in data["components"]]
    end
    _mock_compute_components!(rec)
    rec["reaction_smiles"] = _mock_reaction_smiles(rec)
    return rec
end

function _mock_validate_reaction(data::Dict)
    comps = get(data, "components", Any[])
    comps isa AbstractVector || return "components must be an array"
    length(comps) > 128 && return "too many components"
    for c in comps
        c isa AbstractDict || return "component must be an object"
        r = get(c, "role", nothing)
        isnothing(r) || r in ("reactant", "reagent", "catalyst", "solvent", "product") ||
            return "invalid role: $r"
        # Mirrors the server (ReactionParams): basis defaults to "mass", and the
        # unit (default for the basis) must belong to that basis.
        units = Dict("g" => "mass", "mg" => "mass", "mL" => "volume", "uL" => "volume",
                     "mol" => "amount", "mmol" => "amount", "eq" => "equivalents")
        defaults = Dict("mass" => "g", "volume" => "mL", "amount" => "mol", "equivalents" => "eq")
        for phase in ("planned", "actual")
            basis = get(c, "$(phase)_basis", "mass")
            haskey(defaults, basis) || return "Invalid material form or quantity basis."
            unit = get(c, "$(phase)_unit", defaults[basis])
            get(units, unit, nothing) == basis || return "The quantity unit does not match its basis."
        end
    end
    return nothing
end

_mock_bad_request(msg) = HTTP.Response(400, JSON.json(Dict("code" => 400, "message" => "Bad Request", "description" => msg)))

function _mock_reaction_view(rec::Dict)
    return Dict{String, Any}(k => v for (k, v) in rec if !startswith(k, "_"))
end

function _mock_snapshot!(entity::Dict, rec::Dict)
    snaps = get!(entity, "_reaction_snapshots", Any[])
    snap = _mock_reaction_view(deepcopy(rec))
    delete!(snap, "preview_png")
    snap["reaction_id"] = rec["id"]
    snap["id"] = length(snaps) + 1
    push!(snaps, snap)
end

push!(MOCK_SUBRESOURCE_HOOKS, function (state, method, entity, collection, entity_id, subresource, rest, req)
    subresource == "reactions" || return nothing
    collection in ("experiments", "items", "experiments_templates", "items_types") || return not_found()
    reactions = get!(entity, "_reactions", Dict{Int, Dict{String, Any}}())
    n = length(rest)
    if n == 0
        if method == "GET"
            params = parse_query(req.target)
            if haskey(params, "history_of")
                rid = tryparse(Int, params["history_of"])
                isnothing(rid) && return _mock_bad_request("history_of must be an integer")
                snaps = [s for s in get(entity, "_reaction_snapshots", Any[]) if s["reaction_id"] == rid]
                return json_response(snaps)
            end
            current = [_mock_reaction_view(r) for (_, r) in sort(collect(reactions); by=first)
                       if !get(r, "_deleted", false)]
            return json_response(current)
        elseif method == "POST"
            data = parse_json_body(req)
            err = _mock_validate_reaction(data)
            isnothing(err) || return _mock_bad_request(err)
            rid = new_id!(state)
            rec = Dict{String, Any}("id" => rid, "version" => 1, "title" => "", "scheme" => nothing,
                "rxn" => "", "preview_png" => nothing, "temperature_c" => nothing,
                "duration_s" => nothing, "pressure_pa" => nothing, "atmosphere" => "",
                "conditions_notes" => "", "reference_component_key" => nothing,
                "yield_basis_component_key" => nothing, "reaction_key" => nothing,
                "components" => Any[])
            _mock_apply_reaction_fields!(rec, data)
            reactions[rid] = rec
            _mock_snapshot!(entity, rec)
            return created_response("/api/v2/$collection/$entity_id/reactions/$rid")
        elseif method == "PATCH"
            data = parse_json_body(req)
            get(data, "action", nothing) == "calculate" ||
                return _mock_bad_request("action must be calculate")
            err = _mock_validate_reaction(data)
            isnothing(err) || return _mock_bad_request(err)
            rec = Dict{String, Any}("components" => Any[])
            _mock_apply_reaction_fields!(rec, data)
            return json_response(Dict("components" => rec["components"],
                "reaction_smiles" => rec["reaction_smiles"]))
        end
        return HTTP.Response(405, "Method Not Allowed")
    elseif n == 1
        rid = tryparse(Int, rest[1])
        isnothing(rid) && return not_found()
        rec = get(reactions, rid, nothing)
        (isnothing(rec) || get(rec, "_deleted", false)) && return not_found()
        if method == "GET"
            if get(parse_query(req.target), "format", "") == "binary"
                png = get(rec, "preview_png", nothing)
                (isnothing(png) || isempty(png)) && return not_found()
                resp = HTTP.Response(200, _mock_base64decode(png))
                push!(resp.headers, "Content-Type" => "image/png")
                return resp
            end
            return json_response(_mock_reaction_view(rec))
        elseif method == "PATCH"
            data = parse_json_body(req)
            v = get(data, "version", nothing)
            v isa Integer || return _mock_bad_request("version is required")
            v == rec["version"] || return _mock_bad_request("stale version: $v (current $(rec["version"]))")
            err = _mock_validate_reaction(data)
            isnothing(err) || return _mock_bad_request(err)
            _mock_apply_reaction_fields!(rec, data)
            rec["version"] += 1
            _mock_snapshot!(entity, rec)
            return json_response(_mock_reaction_view(rec))
        elseif method == "DELETE"
            rec["_deleted"] = true
            return HTTP.Response(204, "")
        end
        return HTTP.Response(405, "Method Not Allowed")
    end
    return not_found()
end)
