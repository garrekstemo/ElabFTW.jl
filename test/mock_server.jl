# A small stand-in for an eLabFTW 6.1 server, and helpers to make it misbehave.
#
# It keeps entries, tags, steps, uploads and compounds in memory, because the
# functions tested against it (batch, log_to_elab, pull, compounds) read back
# what they wrote. Where the real server does something surprising, the mock
# does the same and a comment says so. Requests that only need to be *sent*
# correctly are checked in test_endpoints.jl and have no routes here.

mutable struct Mock
    server::Any
    port::Int
    next_id::Int
    tables::Dict{String, Dict{Int, Dict{String, Any}}}
    lock::ReentrantLock
end

# Every request since the last `empty!`, oldest first.
const LOG = NamedTuple[]
# Called with (method, path segments, request) before the mock's own routes. A
# hook answers the request by returning a response, or passes by returning nothing.
const HOOKS = Function[]

function start_mock_server()
    tables = Dict(t => Dict{Int, Dict{String, Any}}()
                  for t in ("experiments", "items", "experiments_templates", "compounds"))
    m = Mock(nothing, 0, 1, tables, ReentrantLock())
    socket = Sockets.listen(Sockets.IPv4("127.0.0.1"), 0)
    m.port = Int(Sockets.getsockname(socket)[2])
    close(socket)
    m.server = HTTP.serve!(req -> handle(m, req), "127.0.0.1", m.port)
    sleep(0.3)
    return m
end

segments(req) = String.(split(split(String(req.target), "?")[1], "/"; keepempty=false)[3:end])

function handle(m::Mock, req)
    lock(m.lock) do
        push!(LOG, (method=String(req.method), target=String(req.target), body=Vector{UInt8}(String(copy(req.body))),
                    auth=HTTP.header(req, "Authorization", ""), accept=HTTP.header(req, "Accept", ""),
                    content_type=HTTP.header(req, "Content-Type", "")))
    end
    for h in copy(HOOKS)
        # invokelatest: tests add hooks while the server is running
        r = Base.invokelatest(h, String(req.method), segments(req), req)
        isnothing(r) || return r
    end
    return answer(m, req)
end

# What the mock answers when no hook interferes.
answer(m::Mock, req) = lock(m.lock) do
    try
        route(m, String(req.method), segments(req), req)
    catch e
        @error "The mock server itself failed" exception=(e, catch_backtrace())
        HTTP.Response(500, "mock error")
    end
end

# Files as the server makes them, and the shortest contents that pass for complete ones
named(body; type="application/octet-stream") =
    HTTP.Response(200, ["Content-Type" => type, "Content-Disposition" => "inline; filename=\"f\""], body isa String ? body : copy(body))
const WHOLE = Dict("pdf" => "%PDF-1.7\n%%EOF\n", "png" => b"\x89PNG....IEND\xaeB`\x82", "zip" => vcat(b"PK\x03\x04..PK\x05\x06", zeros(UInt8, 18)),
    "svg" => "<svg><path/></svg>\n", "html" => "<!DOCTYPE HTML>\n<html><script type='application/ld+json'>{}</script></html>\n")
reply(data; status=200) = HTTP.Response(status, ["Content-Type" => "application/json"], JSON.json(data))
created(path) = HTTP.Response(201, ["Location" => "/api/v2/$path"], "")
not_found() = HTTP.Response(404, "Not Found")
visible(d) = Dict(k => v for (k, v) in d if !startswith(k, "_"))
new_id!(m) = (m.next_id += 1) - 1
json_body(req) = isempty(req.body) ? Dict{String, Any}() : Dict{String, Any}(JSON.parse(String(copy(req.body))))

function query(req)
    parts = split(String(req.target), "?"; limit=2)
    length(parts) == 2 || return Pair{String, String}[]
    return [String(k) => HTTP.unescapeuri(v) for (k, v) in split.(split(parts[2], "&"), "="; limit=2)]
end
query(req, key, default) = something(findfirst(p -> p.first == key, query(req)) |>
    i -> isnothing(i) ? nothing : query(req)[i].second, default)

function route(m::Mock, method, rest, req)
    table = get(m.tables, rest[1], nothing)
    isnothing(table) && return not_found()
    if length(rest) == 1
        method == "GET" && return reply(visible.(search(rest[1], table, req)))
        return rest[1] == "compounds" ? create_compound!(m, json_body(req)) : create_entry!(m, rest[1], json_body(req))
    end
    entry = get(table, parse(Int, rest[2]), nothing)
    isnothing(entry) && return not_found()
    length(rest) == 2 || return subresource(m, method, rest, entry, req)
    method == "GET" && return reply(visible(entry))
    method == "DELETE" && (delete!(table, entry["id"]); return HTTP.Response(204, ""))
    data = json_body(req)
    # `metadata` is a JSON string column; the server refuses a nested object (error 3140)
    get(data, "metadata", "") isa Union{String, Nothing} || return HTTP.Response(400, "metadata must be a string")
    if get(data, "action", "") == "lock"                    # a toggle
        entry["locked"] = 1 - entry["locked"]
    elseif get(data, "action", "") in ("forcelock", "forceunlock")
        entry["locked"] = Int(data["action"] == "forcelock")
    else
        for (k, v) in data
            # Compound flags are only set by "on"; 1 and true clear them
            k == "bodyappend" && (entry["body"] = something(entry["body"], "") * v; continue)
            entry[k] = rest[1] == "compounds" && startswith(k, "is_") ? Int(v == "on") : v
        end
    end
    return reply(visible(entry))
end

# Compounds::UNIQUE_KEYS of the server, version 6.1
const COMPOUND_KEYS = split("cas_number chebi_id chembl_id dea_number drugbank_id dsstox_id ec_number hmdb_id inchi_key kegg_id " *
    "metabolomics_wb_id nci_code nikkaji_number pharmgkb_id pharos_ligand_id pubchem_cid rxcui unii wikidata wikipedia")

function search(name, table, req)
    q = lowercase(query(req, "q", ""))
    keys = name == "compounds" ? ("name", COMPOUND_KEYS...) : ("title",)
    tags = [p.second for p in query(req) if p.first == "tags[]"]
    hits = [e for e in values(table)
            if any(k -> occursin(q, lowercase(string(get(e, k, "")))), keys) &&
               issubset(tags, [t["tag"] for t in get(e, "_tags", [])])]
    sort!(hits; by=e -> e["id"], rev=query(req, "sort", "asc") == "desc")
    # By default compounds come by date, and those of the same second in any order
    name == "compounds" && query(req, "order", "") != "id" && reverse!(hits, 1, rand(0:length(hits)))
    offset, limit = parse(Int, query(req, "offset", "0")), parse(Int, query(req, "limit", "20"))
    return hits[offset+1:min(end, offset + limit)]
end

function create_entry!(m, name, data)
    get(data, "metadata", "") isa Union{String, Nothing} || return HTTP.Response(400, "metadata must be a string")
    if haskey(data, "template")
        # Only the title and the extra fields of the request are used. Fields of
        # the template keep their definition and take the new value.
        tmpl = m.tables["experiments_templates"][data["template"]]
        md = JSON.parse(something(get(tmpl, "metadata", nothing), "{}"))
        fields = get!(md, "extra_fields", Dict{String, Any}())
        for (k, f) in get(JSON.parse(something(get(data, "metadata", nothing), "{}")), "extra_fields", Dict())
            haskey(fields, k) ? (fields[k]["value"] = f["value"]) : (fields[k] = f)
        end
        data = Dict{String, Any}("title" => get(data, "title", tmpl["title"]), "body" => tmpl["body"],
                                 "metadata" => JSON.json(md),
                                 "_tags" => deepcopy(tmpl["_tags"]), "_uploads" => deepcopy(tmpl["_uploads"]))
    end
    id = new_id!(m)
    # A field that was never set is null, not an empty string
    m.tables[name][id] = merge(Dict{String, Any}("id" => id, "title" => "Untitled", "body" => nothing,
        "metadata" => nothing, "content_type" => 1, "locked" => 0, "_tags" => Any[], "_steps" => Any[],
        "_uploads" => Any[]), data)
    return created("$name/$id")
end

# Creating a compound whose CAS number or CID is already there overwrites that
# compound and clears the molecular weight and every hazard flag not sent.
function create_compound!(m, data)
    table = m.tables["compounds"]
    if get(data, "action", "") == "duplicate"               # import from PubChem
        data = Dict{String, Any}("name" => "from PubChem", haskey(data, "cid") ?
            "pubchem_cid" => data["cid"] : "cas_number" => data["cas"])
    end
    same(c, k) = !(get(data, k, nothing) in (nothing, "")) && lowercase(string(get(c, k, ""))) == lowercase(string(data[k]))
    old = [c for c in values(table) if any(k -> same(c, k), COMPOUND_KEYS)]
    now = Dates.format(Dates.now(), "yyyy-mm-dd HH:MM:SS")
    id = isempty(old) ? new_id!(m) : only(old)["id"]
    c = get!(table, id, Dict{String, Any}("id" => id, "created_at" => now,
                                                "cas_number" => nothing, "pubchem_cid" => nothing))
    foreach(k -> startswith(k, "is_") && (c[k] = 0), collect(keys(c)))
    merge!(c, data, Dict("modified_at" => now, "molecular_weight" => 0))
    return created("compounds/$id")
end

function subresource(m, method, rest, entry, req)
    rows = get(entry, "_" * rest[3], nothing)
    isnothing(rows) && return not_found()
    if length(rest) == 3
        method == "GET" && return reply(visible.(rows))
        id = new_id!(m)
        push!(rows, rest[3] == "uploads" ? upload_row(id, req) :
                    rest[3] == "tags" ? Dict{String, Any}("tag_id" => id, "tag" => json_body(req)["tag"]) :
                    merge(Dict{String, Any}("id" => id, "finished" => 0), json_body(req)))
        return created("$(join(rest, "/"))/$id")
    end
    i = findfirst(r -> string(get(r, "tag_id", get(r, "id", 0))) == rest[4], rows)
    isnothing(i) && return not_found()
    if method == "DELETE" || rest[3] == "tags"              # PATCH removes a tag from the entry
        deleteat!(rows, i)
        return HTTP.Response(204, "")
    elseif method == "GET"
        return named(rows[i]["_bytes"])
    elseif method == "POST"                                 # replace an upload: the old one is archived
        rows[i]["state"] = 2
        push!(rows, upload_row(new_id!(m), req))
        return created("$(join(rest[1:3], "/"))/$(rows[end]["id"])")
    end
    rows[i]["finished"] = 1 - rows[i]["finished"]           # action=finish is a toggle
    return reply(rows[i])
end

upload_row(id, name::String, bytes) = Dict{String, Any}("id" => id, "real_name" => name, "state" => 1,
    "_bytes" => Vector{UInt8}(bytes), "filesize" => sizeof(bytes), "hash_algorithm" => "sha256",
    "hash" => bytes2hex(ElabFTW.SHA.sha256(bytes)))
function upload_row(id, req)
    form = multipart(HTTP.header(req, "Content-Type"), Vector{UInt8}(String(copy(req.body))))
    return merge(upload_row(id, form["file"].filename, form["file"].bytes),
                 Dict("comment" => String(copy(form["comment"].bytes))))
end

# Fields of a multipart/form-data body: name => (filename, bytes).
function multipart(content_type, body)
    sep = Vector{UInt8}("\r\n--" * match(r"boundary=\"?([^\";]+)", content_type).captures[1])
    bytes = [UInt8[0x0d, 0x0a]; body]
    at = [first(r) for r in findall(sep, bytes)]
    form = Dict{String, NamedTuple{(:filename, :bytes), Tuple{Union{String, Nothing}, Vector{UInt8}}}}()
    for (a, b) in zip(at, at[2:end])
        part = bytes[a+length(sep)+2:b-1]
        gap = findfirst(b"\r\n\r\n", part)
        head = String(part[1:first(gap)-1])
        file = match(r"filename=\"((?:[^\"\\]|\\.)*)\"", head)
        form[match(r"[ ;]name=\"([^\"]*)\"", head).captures[1]] =
            (filename=isnothing(file) ? nothing : String(file.captures[1]), bytes=part[last(gap)+1:end])
    end
    return form
end

# --- Helpers ---------------------------------------------------------------

# Requests the server saw while running `f`, as "METHOD /path".
function requests_during(f)
    empty!(LOG)
    f()
    return ["$(r.method) $(replace(r.target, "/api/v2" => ""; count=1))" for r in LOG]
end
writes(reqs) = filter(r -> !startswith(r, "GET "), reqs)
caught(f) = try f(); nothing catch e; e end

# Run `f` with a hook in front of the mock's routes.
function with_hook(f, hook)
    pushfirst!(HOOKS, hook)
    try f() finally filter!(h -> h !== hook, HOOKS) end
end

# Answer the next requests for which `matches(method, segments)` holds with
# `statuses`, one each.
function with_failures(f, matches, statuses...; headers=Pair{String, String}[])
    left = collect(Int, statuses)
    with_hook((method, rest, req) -> !isempty(left) && matches(method, rest) ?
              HTTP.Response(popfirst!(left), headers, "injected") : nothing) do
        f()
    end
end

# Run `f(dir)` as if it were a script in a new folder.
function as_script(f)
    dir = mktempdir()
    saved = Base.PROGRAM_FILE
    write(joinpath(dir, "script.jl"), "")
    try
        Base.PROGRAM_FILE = joinpath(dir, "script.jl")
        f(dir)
    finally
        Base.PROGRAM_FILE = saved
    end
end

# Run `f` with some settings changed.
function with_config(f; settings...)
    cfg = ElabFTW._elabftw_config
    saved = [k => getfield(cfg, k) for k in fieldnames(typeof(cfg))]
    try
        foreach(((k, v),) -> setproperty!(cfg, k, v), pairs(settings))
        f()
    finally
        foreach(((k, v),) -> setfield!(cfg, k, v), saved)
    end
end

# Talk to a server that reads one request per connection, sends `bytes` and hangs
# up. Returns f's result or exception and the number of connections made.
function with_raw_server(f, bytes)
    socket = Sockets.listen(Sockets.IPv4("127.0.0.1"), 0)
    port = Int(Sockets.getsockname(socket)[2])
    n = Ref(0)
    task = @async while isopen(socket)
        c = try Sockets.accept(socket) catch; break end
        n[] += 1
        try readuntil(c, "\r\n\r\n"); write(c, bytes) catch end
        close(c)
    end
    result = with_config(url="http://127.0.0.1:$port") do
        try f() catch e; e end
    end
    close(socket); wait(task)
    return result, n[]
end
