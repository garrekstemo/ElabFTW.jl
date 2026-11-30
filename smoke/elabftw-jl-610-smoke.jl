# Live smoke test of ElabFTW.jl PR #49 (eLabFTW API 6.1.0) against makimono.
#
# Usage (on Garrek's Mac, interactive zsh so ELABFTW_URL / ELABFTW_API_KEY are set):
#   julia --project=<ElabFTW.jl checkout of api-6.1.0> elabftw-jl-610-smoke.jl <outdir>
#
# Creates ONE experiment and ONE compound, both titled with SMOKE_TAG, and
# writes every created id to <outdir>/smoke-created.json for cleanup.
# Touches nothing else: no bookings, no template updates, no existing entries.
# Pass `cleanup` as the second argument to delete what smoke-created.json lists.

using ElabFTW, JSON, Dates

const OUT = abspath(get(ARGS, 1, "."))
const CREATED = joinpath(OUT, "smoke-created.json")
const SMOKE_TAG = "[ElabFTW.jl 6.1.0 smoke test]"
mkpath(OUT)

elabftw_enabled() || error("ELABFTW_URL / ELABFTW_API_KEY not set")

if get(ARGS, 2, "") == "cleanup"
    c = JSON.parsefile(CREATED)
    for (kind, f) in (("experiments", delete_experiment), ("compounds", delete_compound))
        for id in get(c, kind, Any[])
            try
                f(Int(id)); println("deleted $kind $id")
            catch e
                println("FAILED to delete $kind $id: ", sprint(showerror, e))
            end
        end
    end
    exit(0)
end

results = Tuple{String, String, String}[]   # (check, PASS/FAIL/INFO, detail)
created = Dict{String, Vector{Int}}("experiments" => Int[], "compounds" => Int[])
if isfile(CREATED)   # keep ids from earlier runs so one cleanup removes everything
    for (k, v) in JSON.parsefile(CREATED)
        append!(get!(created, k, Int[]), Int.(v))
    end
end
save_created() = open(io -> JSON.print(io, created, 2), CREATED, "w")

function check(f, name)
    try
        detail = f()
        push!(results, (name, "PASS", string(something(detail, ""))))
    catch e
        msg = sprint(showerror, e)
        push!(results, (name, "FAIL", first(replace(msg, '\n' => ' '), 400)))
    end
end

info = instance_info()
ver = get(info, "elabftw_version", "?")
push!(results, ("server version", "INFO", string(ver)))
v = tryparse(VersionNumber, replace(string(ver), r"[^0-9.].*$" => ""))
if v === nothing || v < v"6.1.0"
    println("Server is eLabFTW $ver; the 6.1.0 endpoints need 6.1.0 or later. Stopping before any write.")
    exit(2)
end

# --- One test experiment -----------------------------------------------------
eid = Ref(0)
check("create test experiment") do
    title = "$SMOKE_TAG $(Dates.format(now(), "yyyy-mm-dd HH:MM"))"
    eid[] = try
        create_experiment(title=title, body="Temporary entry made by the ElabFTW.jl 6.1.0 smoke test. Safe to delete.")
    catch e
        haskey(ENV, "ELABFTW_TEMPLATE_ID") || rethrow()
        create_from_template(parse(Int, ENV["ELABFTW_TEMPLATE_ID"]); title=title)
    end
    push!(created["experiments"], eid[]); save_created()
    "experiment $(eid[])"
end
eid[] == 0 && (println(results); error("could not create the test experiment"))
E = eid[]

# --- Reactions ---------------------------------------------------------------
rid = Ref(0)
check("create_reaction (ZIF-8 synthesis)") do
    rid[] = create_reaction(:experiments, E; title="ZIF-8 synthesis (smoke test)",
        components=[
            reaction_component(role=:reactant, name="zinc nitrate hexahydrate",
                               molecular_weight=297.49, planned_value=0.297, planned_unit="g"),
            reaction_component(role=:reactant, name="2-methylimidazole", smiles="Cc1ncc[nH]1",
                               molecular_weight=82.10, planned_value=0.657, planned_unit="g"),
            reaction_component(role=:solvent, name="methanol", smiles="CO",
                               planned_value=20, planned_unit="mL"),
        ],
        temperature_c=25, duration_s=86400, atmosphere="air")
    "reaction $(rid[])"
end
check("get_reaction") do
    r = get_reaction(:experiments, E, rid[])
    "title=$(r["title"]), version=$(get(r, "version", "?")), $(length(get(r, "components", []))) components, reaction_smiles=$(get(r, "reaction_smiles", "?"))"
end
check("list_reactions") do
    "$(length(list_reactions(:experiments, E))) reaction(s)"
end
check("update_reaction (auto-fetches version)") do
    r = update_reaction(:experiments, E, rid[]; conditions_notes="stirred, room temperature")
    "version now $(get(r, "version", "?"))"
end
check("list_reactions history_of") do
    h = list_reactions(:experiments, E; history_of=rid[])
    "$(length(h)) snapshot(s); keys of first: $(isempty(h) ? "-" : join(sort(collect(keys(h[1]))), ","))"
end
check("calculate_reaction (response shape)") do
    r = calculate_reaction(:experiments, E;
        components=[reaction_component(role=:reactant, name="A", molecular_weight=100, planned_value=1, planned_unit="g"),
                    reaction_component(role=:product, name="B", molecular_weight=200, coefficient=1)])
    "top-level keys: $(join(sort(collect(keys(r))), ","))"
end

# --- Reaction search ---------------------------------------------------------
check("search reaction_q") do
    ids = [x["id"] for x in search_experiments(reaction_q="methylimidazole", limit=50)]
    E in ids || error("test experiment not found; got $(ids)")
    "found ($(length(ids)) hit(s))"
end
check("search reaction_structure + role") do
    ids = [x["id"] for x in search_experiments(reaction_structure="Cc1ncc[nH]1", reaction_role=:reactant, limit=50)]
    E in ids || error("test experiment not found; got $(ids)")
    "found ($(length(ids)) hit(s))"
end
check("search extra_fields (no filtering, values returned)") do
    xs = search_experiments(query="smoke test", extra_fields=["Concentration"], limit=5)
    "$(length(xs)) result(s); extra_fields_values present on first: $(isempty(xs) ? "-" : haskey(xs[1], "extra_fields_values"))"
end

# --- Step groups -------------------------------------------------------------
check("step groups + reorder_steps + group_id") do
    s1 = add_step(E, "Dissolve zinc nitrate in 10 mL MeOH")
    s2 = add_step(E, "Dissolve 2-MeIm in 10 mL MeOH")
    gid = create_step_group(:experiments, E, "Synthesis")
    s3 = add_step(E, "Mix and stir 24 h"; group_id=gid)
    reorder_steps(:experiments, E, [nothing => [s1], gid => [s3, s2]])
    steps = list_steps(E)
    groups = Dict(st["id"] => get(st, "group_id", "?") for st in steps)
    rename_step_group(:experiments, E, gid, "Synthesis (renamed)")
    update_step(E, s2; group_id=:default)
    after = Dict(st["id"] => get(st, "group_id", "?") for st in list_steps(E))
    "group $gid; after reorder $(groups); after moving s2 to default $(after); groups now $(length(list_step_groups(:experiments, E)))"
end

# --- Upload groups + upload from string --------------------------------------
check("upload groups + create_upload_from_string") do
    ug = create_upload_group(:experiments, E, "Raw data")
    up = create_upload_from_string(:experiments, E; real_name="smoke.json", file_type="json",
                                   content="{\"smoke\": true}", group_id=ug)
    ups = list_experiment_uploads(E)
    "upload group $ug, upload $up; uploads listed $(length(ups)); group_id on upload: $(get(first(filter(u -> u["id"] == up, ups), 1) |> x -> isempty(x) ? Dict() : x[1], "group_id", "?"))"
end

# --- Compound + GHS ----------------------------------------------------------
cid = Ref(0)
check("list_ghs_statements") do
    s = list_ghs_statements()
    "$(length(s)) statements; first: $(isempty(s) ? "-" : get(s[1], "code", "?"))"
end
check("compound GHS add/list/remove") do
    cid[] = create_compound(name="$SMOKE_TAG methanol", cas_number="67-56-1", smiles="CO")
    push!(created["compounds"], cid[]); save_created()
    sid = add_compound_ghs_statement(cid[], "H225")
    n = length(list_compound_ghs_statements(cid[]))
    remove_compound_ghs_statement(cid[], sid)
    "compound $(cid[]); H225 -> statement $sid; listed $n, then removed"
end

# --- Compound links path question --------------------------------------------
check("link_compound (existing path /compounds)") do
    link_compound(:experiments, E, cid[])
    "links: $(length(list_compound_links(:experiments, E)))"
end
check("raw GET /compounds_links (spec path)") do
    r = elabftw_http("GET", "/api/v2/experiments/$E/compounds_links")
    "status $(r.status): $(first(String(r.body), 200))"
end

# --- Read-only checks ---------------------------------------------------------
check("list_events filters (read only)") do
    "$(length(list_events(approval_status=[0, 1]))) events"
end
check("search_extra_fields_keys type") do
    "$(length(search_extra_fields_keys(type=:experiments))) keys"
end
check("download_reaction_preview") do
    p = joinpath(OUT, "reaction-preview.png")
    try
        download_reaction_preview(:experiments, E, rid[], p); "saved $(filesize(p)) bytes"
    catch e
        e isa NotFoundError ? "no preview (404, expected for API-made reactions)" : rethrow()
    end
end

# --- Report -------------------------------------------------------------------
report = joinpath(OUT, "smoke-report.md")
open(report, "w") do io
    println(io, "# ElabFTW.jl 6.1.0 smoke test, $(now())\n")
    println(io, "Test experiment: $(E) ($(ENV["ELABFTW_URL"])/experiments.php?mode=view&id=$E)\n")
    println(io, "| Check | Result | Detail |\n|---|---|---|")
    for (n, s, d) in results
        println(io, "| $n | $s | $(replace(d, "|" => "\\|")) |")
    end
end
println(read(report, String))
println("Created ids saved to $CREATED")
