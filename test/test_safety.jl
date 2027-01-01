# Tests for what must not happen: repeated or unintended writes, wrong files,
# and results that depend on the order the server answers in.

# Requests the mock saw while running `f`, as "METHOD /path".
function requests_during(f)
    empty!(E610_LOG)
    f()
    return ["$(r.method) $(r.target)" for r in E610_LOG]
end
writes(reqs) = filter(r -> !startswith(r, "GET "), reqs)
caught(f) = try f(); nothing catch e; e end
bad_json(id) = (state, method, rest, req) ->
    rest == ["experiments", string(id)] ? HTTP.Response(200, "<html>Sign in</html>") : nothing

# Run `f` with an extra mock route in front of the others.
function with_route(f, hook)
    pushfirst!(MOCK_ROUTE_HOOKS, hook)
    try f() finally filter!(h -> h !== hook, MOCK_ROUTE_HOOKS) end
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

@testset "Safety" begin
    cfg = ElabFTW._elabftw_config
    saved = [f => getfield(cfg, f) for f in fieldnames(typeof(cfg))]
    cfg.max_retries = 2
    cfg.retry_base_delay = 0.01

    try
        @testset "Writes are not repeated after a server error" begin
            id = create_experiment(title="safety-retry")
            path = "/api/v2/experiments/$id"
            f = joinpath(mktempdir(), "a.txt"); write(f, "a")
            for (call, target) in (
                    (() -> create_experiment(title="x"), "/api/v2/experiments"),
                    (() -> lock_experiment(id), path),
                    (() -> delete_experiment(id), path),
                    (() -> upload_to_experiment(id, f), "$path/uploads"),
                    (() -> import_file(f), "/api/v2/import"))
                queue_failure!(mock.state, target, 502)
                @test caught(call) isa ServerError
                @test isempty(mock.state.inject_failures)
            end
            @test get(get_experiment(id), "locked", 0) == 0
            @test isempty(list_experiment_uploads(id))

            # 429 means "not processed", so a write is repeated
            queue_failure!(mock.state, path, 429; retry_after=0)
            update_experiment(id; title="safety-retried")
            @test get_experiment(id)["title"] == "safety-retried"

            # A very long Retry-After is reported, not slept through
            queue_failure!(mock.state, path, 429; retry_after=3600)
            e = caught(() -> get_experiment(id))
            @test e isa RateLimitError && e.retry_after == 3600
            delete_experiment(id)
        end

        @testset "Redirects, timeouts and non-JSON answers are errors" begin
            redirect = (state, method, rest, req) -> method == "PATCH" ?
                HTTP.Response(302, ["Location" => "https://other.example.com/"], "") : nothing
            id = create_experiment(title="safety-http")
            with_route(redirect) do
                e = caught(() -> update_experiment(id; title="y"))
                @test e isa ClientError && e.status == 302
            end
            with_route(bad_json(id)) do
                @test caught(() -> get_experiment(id)) isa ParseError
            end
            slow = (state, method, rest, req) -> (method == "PATCH" && sleep(3); nothing)
            cfg.timeout = 1.0
            with_route(slow) do
                e = caught(() -> update_experiment(id; title="z"))
                @test e isa NetworkError
                @test occursin("may still have been applied", sprint(showerror, e))
            end
            cfg.timeout = 300.0
            delete_experiment(id)

            url = cfg.url
            cfg.url = "http://127.0.0.1:1"
            e = caught(() -> create_experiment(title="x"))
            cfg.url = url
            @test e isa NetworkError
            @test !occursin(cfg.api_key, sprint(showerror, e))
        end

        @testset "Read-only mode" begin
            id = create_experiment(title="safety-readonly")
            f = joinpath(mktempdir(), "a.txt"); write(f, "a")
            cfg.readonly = true
            reqs = requests_during() do
                for call in (() -> create_experiment(title="x"),
                             () -> update_experiment(id; title="x"),
                             () -> delete_experiment(id),
                             () -> upload_to_experiment(id, f),
                             () -> import_file(f),
                             () -> elabftw_http("DELETE", "/api/v2/experiments/$id"))
                    @test caught(call) isa ReadOnlyError
                end
            end
            @test isempty(reqs)
            @test get_experiment(id)["title"] == "safety-readonly"
            @test occursin("read-only", sprint(showerror, ReadOnlyError("POST", "u")))
            cfg.readonly = false
            delete_experiment(id)

            for (v, want) in ("1" => true, "true" => true, "yse" => true, "0" => false, "No" => false, "" => false)
                @test withenv(ElabFTW._env_readonly, "ELABFTW_READONLY" => v) == want
            end
        end

        @testset "Configuration checks" begin
            ok(url; kw...) = ElabFTW._check_url(url, get(kw, :allow_http, false))
            @test ok("https://lab.example.com/") == "https://lab.example.com"
            @test ok("http://localhost:8080") == "http://localhost:8080"
            @test ok("http://lab.example.com"; allow_http=true) == "http://lab.example.com"
            for bad in ("http://lab.example.com", "http://localhost.example.com",
                        "http://127.0.0.1.example.com", "lab.example.com", "")
                @test_throws ArgumentError ok(bad)
            end
            before = cfg.url
            @test_throws ArgumentError configure_elabftw(url="https://lab.example.com", api_key=" ")
            @test cfg.url == before                     # a rejected call changes nothing
            @test !occursin(cfg.api_key, sprint(show, cfg))
            @test !occursin(cfg.api_key, sprint(show, MIME"text/plain"(), cfg))
            @test_throws ArgumentError list_containers(:experiment, 1)
            # A Dict query is always encoded in the same order
            @test ElabFTW._encode_query(Dict("b" => 1, "a" => 2, "c" => 3)) == "a=2&b=1&c=3"
        end

        @testset "Cached downloads are never mixed up" begin
            dir = mktempdir()
            put(name, text) = (p = joinpath(mkpath(joinpath(dir, text)), name); write(p, text); p)
            id = create_experiment(title="safety-cache")
            up1 = upload_to_experiment(id, put("data.csv", "one"))
            up2 = upload_to_experiment(id, put("data.csv", "two"))
            # An item with the experiment's ID
            item = Dict{String, Any}(deepcopy(mock.state.collections["experiments"][id]))
            item["uploads"] = Any[Dict{String, Any}("id" => up1, "real_name" => "data.csv",
                                                    "state" => 1, "_bytes" => b"item")]
            mock.state.collections["items"][id] = item
            paths = [download_experiment_upload(id, up1; filename="data.csv"),
                     download_experiment_upload(id, up2; filename="data.csv"),
                     download_item_upload(id, up1; filename="data.csv")]
            @test [read(p, String) for p in paths] == ["one", "two", "item"]
            @test isempty(requests_during(() -> download_experiment_upload(id, up1; filename="data.csv")))
            p = download_experiment_upload(id, up1; filename="../../../evil.csv")
            @test startswith(p, ElabFTW._cache_root()) && basename(p) == ".._.._.._evil.csv"

            # Clearing the cache leaves the user's own files alone
            mine = joinpath(cfg.cache_dir, "mine.txt"); write(mine, "x")
            clear_elabftw_cache()
            @test isfile(mine) && elabftw_cache_info().files == 0
            rm(mine)
            delete!(mock.state.collections["items"], id)
            delete_experiment(id)
        end

        @testset "Batch filters, order and failures" begin
            reqs = requests_during() do
                for call in (() -> delete_experiments(query=""; dry_run=false),
                             () -> delete_experiments(query="  "; dry_run=false),
                             () -> delete_items(tags=[""]; dry_run=false),
                             () -> tag_experiments(""; query="a"),
                             () -> update_items(query=" "; new_body="x"),
                             () -> update_items(query="a"; new_body="x", append_body="y"),
                             () -> delete_experiments(query="a"; scope=0))
                    @test caught(call) isa ArgumentError
                end
            end
            @test isempty(reqs)

            ids = [create_experiment(title="safety-batch $i", body="<p>$i</p>", content_type=1) for i in 1:3]
            reqs = requests_during(() -> @test(delete_experiments(query="safety-batch") == ids))
            @test isempty(writes(reqs))
            @test all(r -> occursin("scope=1", r), reqs)
            @test all(r -> occursin("scope=2", r),
                      requests_during(() -> delete_experiments(query="safety-batch", scope=2)))

            # Appending keeps the entry's own body type
            update_experiments(query="safety-batch 1"; append_body="<p>more</p>")
            e = get_experiment(ids[1])
            @test e["body"] == "<p>1</p><p>more</p>" && e["content_type"] == 1

            # A failure says what was done and what was not
            queue_failure!(mock.state, "/api/v2/experiments/$(ids[2])", 500)
            @test_logs (:error, "Batch operation stopped") match_mode=:any begin
                @test caught(() -> delete_experiments(query="safety-batch"; dry_run=false)) isa ServerError
            end
            @test delete_experiments(query="safety-batch") == ids[2:3]
            delete_experiments(query="safety-batch"; dry_run=false)

            # Paging: short pages and repeated rows lose and repeat nothing
            rows = [Dict{String, Any}("id" => i) for i in 1:250]
            pages = ElabFTW._collect_pages(o -> rows[o+1:min(end, o + 100)])
            @test [r["id"] for r in pages] == 1:250
            pages = ElabFTW._collect_pages(o -> rows[max(1, o - 4):min(end, o + 95)])
            @test allunique(r["id"] for r in pages)
        end

        @testset "Asking for a state instead of a toggle" begin
            id = create_experiment(title="safety-state")
            step = add_step(id, "measure")
            done() = only(list_steps(id))["finished"]
            for _ in 1:2
                finish_step(id, step; finished=true)
                @test done() == 1
                @test lock_experiment(id; locked=true)["locked"] == 1
            end
            @test isempty(writes(requests_during(() -> lock_experiment(id; locked=true))))
            lock_experiment(id; locked=false)
            finish_step(id, step; finished=false)
            @test done() == 0 && get_experiment(id)["locked"] == 0
            @test_throws ArgumentError finish_step(id, step + 1000; finished=true)
            delete_experiment(id)
        end

        @testset "Shared compounds are not overwritten" begin
            id = create_compound(name="Safety methanol", cas_number="67-56-1x")
            update_compound(id; molecular_weight=32.04)
            reqs = requests_during(() -> @test(import_compound(cas="67-56-1X") == id))
            @test isempty(writes(reqs))
            @test get_compound(id)["molecular_weight"] == 32.04
            @test length(writes(requests_during(
                () -> import_compound(cas="67-56-1x"; overwrite_existing=true)))) == 1
            @test_throws ArgumentError import_compound(cas=" ")

            # The exact match is found behind more than a page of partial ones
            others = [create_compound(name="decoy 777-77-7 $i") for i in 1:105]
            target = create_compound(name="exact", cas_number="777-77-7")
            reqs = requests_during() do
                @test caught(() -> create_compound(name="again", cas_number="777-77-7")) isa ArgumentError
            end
            @test isempty(writes(reqs))
            foreach(delete_compound, [others; target; id])
        end

        @testset "log_to_elab marker file" begin
            as_script() do dir
                marker = joinpath(dir, ".elab_id")
                a = log_to_elab(title="safety A", body="a")
                b = log_to_elab(title="safety B", body="b")
                @test a != b
                @test log_to_elab(title="safety A", body="a2") == a
                @test log_to_elab(title="safety B", body="b2") == b
                # Older versions read the top-level fields
                @test JSON.parsefile(marker)["id"] isa Integer

                # An ID from another server means nothing on this one
                write(marker, JSON.json(Dict("id" => a, "title" => "safety A", "entries" =>
                    [Dict("id" => a, "title" => "safety A", "url" => "https://other.example.com")])))
                c = log_to_elab(title="safety A")
                @test c != a
                # The format of version 0.4 still works
                write(marker, JSON.json(Dict("id" => b, "title" => "safety B")))
                @test log_to_elab(title="safety B", body="b3") == b

                # An unreadable marker must not lead to a duplicate
                for text in ("", "{\"id\": 1", "{\"title\": \"safety B\"}", "[1]")
                    write(marker, text)
                    reqs = requests_during() do
                        @test caught(() -> log_to_elab(title="safety B")) isa ParseError
                    end
                    @test isempty(reqs)
                end
                foreach(delete_experiment, (a, b, c))
            end
        end

        @testset "log_to_elab continues after a failure" begin
            as_script() do dir
                f = joinpath(dir, "fit.csv"); write(f, "1")
                # Bad attachments are found before anything is sent
                mkdir(joinpath(dir, "sub")); g = joinpath(dir, "sub", "fit.csv"); write(g, "2")
                reqs = requests_during() do
                    @test caught(() -> log_to_elab(title="safety C", attachments=["/nonexistent"])) isa ArgumentError
                    @test caught(() -> log_to_elab(title="safety C", attachments=[f, g])) isa ArgumentError
                end
                @test isempty(reqs)

                # The upload fails after the experiment exists: the next run finds it
                failing = (state, method, rest, req) ->
                    method == "POST" && last(rest) == "uploads" ? HTTP.Response(500, "") : nothing
                with_route(failing) do
                    @test caught(() -> log_to_elab(title="safety C", attachments=[f])) isa ServerError
                end
                before = length(mock.state.collections["experiments"])
                id = log_to_elab(title="safety C", body="text", attachments=[f], tags=["t1", "t2"])
                @test length(mock.state.collections["experiments"]) == before
                @test length(list_experiment_uploads(id)) == 1

                # An unchanged run uploads nothing, changes no tags and keeps the body
                reqs = requests_during(() -> log_to_elab(title="safety C", attachments=[f], tags=["t1", "t2"]))
                @test writes(reqs) == ["PATCH /api/v2/experiments/$id"]
                @test get_experiment(id)["body"] == "text"
                # Only the difference in tags is sent
                reqs = requests_during(() -> log_to_elab(title="safety C", attachments=[f], tags=["t2", "t3"]))
                @test length(writes(reqs)) == 3
                @test sort([t["tag"] for t in list_experiment_tags(id)]) == ["t2", "t3"]

                # A failed replacement keeps the old file
                write(f, "changed")
                with_route(failing) do
                    @test caught(() -> log_to_elab(title="safety C", attachments=[f])) isa ServerError
                end
                @test only(list_experiment_uploads(id))["hash"] == bytes2hex(ElabFTW.SHA.sha256("1"))
                log_to_elab(title="safety C", attachments=[f])
                @test only(list_experiment_uploads(id))["hash"] == bytes2hex(ElabFTW.SHA.sha256("changed"))
                delete_experiment(id)
            end
        end

        @testset "log_to_elab keeps the template's fields on later runs" begin
            tmpl = create_experiment_template(title="safety template", body="Template body")
            field = Dict("type" => "select", "options" => ["a", "b"], "value" => "")
            elabftw_http("PATCH", "/api/v2/experiments_templates/$tmpl"; body=Dict(
                "metadata" => JSON.json(Dict("extra_fields" => Dict("Sample" => field, "Other" => field)))))
            as_script() do _
                local id
                for v in ("a", "b")
                    id = log_to_elab(title="safety D", template=tmpl, metadata=Dict(
                        "run" => v, "extra_fields" => Dict("Sample" => Dict("value" => v))))
                    e = get_experiment(id)
                    md = JSON.parse(e["metadata"])
                    @test md["run"] == v
                    @test md["extra_fields"]["Sample"]["value"] == v
                    @test md["extra_fields"]["Sample"]["options"] == ["a", "b"]
                    @test haskey(md["extra_fields"], "Other")
                    @test e["body"] == "Template body"
                end
                delete_experiment(id)
            end
            delete_experiment_template(tmpl)
        end

        @testset "tags_from_sample has a fixed order" begin
            @test tags_from_sample(Dict("solvent" => "DMF", "concentration" => "1.0M", "solute" => "NH4SCN")) ==
                  ["1.0M", "NH4SCN", "DMF"]
        end

        @testset "pull: names, order and checksums" begin
            id = create_experiment(title="safety-pull")
            up(uid, name, text; kw...) = Dict{String, Any}("id" => uid, "real_name" => name, "state" => 1,
                "_bytes" => Vector{UInt8}(text), "filesize" => length(text), "hash_algorithm" => "sha256",
                "hash" => bytes2hex(ElabFTW.SHA.sha256(text)), (String(k) => v for (k, v) in kw)...)
            set(ups...) = (mock.state.collections["experiments"][id]["uploads"] = Any[ups...])
            pull(dest) = pull_experiment_files(id, dest; fields=false)
            names(r) = [f.name => read(f.path, String) for f in r.files]

            # The same names whatever order the server lists the uploads in
            ups = [up(11, "run.csv", "first"), up(12, "RUN.csv", "second")]
            for order in (ups, reverse(ups))
                set(order...)
                @test names(pull(mktempdir())) == ["run.csv" => "first", "12_RUN.csv" => "second"]
            end

            # A name cannot lead out of the folder
            set(up(13, "../../evil.csv", "x"))
            dest = mktempdir()
            r = pull(dest)
            @test dirname(only(r.files).path) == dest && readdir(dest) == [".._.._evil.csv"]

            # Wrong content is an error and leaves no file
            set(up(14, "bad.csv", "x"; hash="0"^64))
            dest = mktempdir()
            @test caught(() -> pull(dest)) isa ChecksumError
            @test isempty(readdir(dest))

            # Without a server hash, an existing file is compared with a fresh download
            set(up(15, "old.csv", "server"; hash=nothing))
            write(joinpath(dest, "old.csv"), "local")
            @test caught(() -> pull(dest)) isa ChecksumError
            @test read(joinpath(dest, "old.csv"), String) == "local"
            write(joinpath(dest, "old.csv"), "server")
            @test only(pull(dest).files).verified == false
            set(up(15, "old.csv", "server"))
            reqs = requests_during(() -> @test(only(pull(dest).files).verified))
            @test !any(r -> occursin("format=binary", r), reqs)   # not downloaded again

            # A folder with the name of a download is kept, with its content
            set(up(16, "raw.csv", "x"))
            kept = joinpath(mktempdir(), "raw.csv")
            write(joinpath(mkdir(kept), "precious.txt"), "precious")
            png = (state, method, rest, req) -> occursin("format=", req.target) ? HTTP.Response(200, "x") : nothing
            for f in (() -> pull(dirname(kept)), () -> download_export(:experiments, id, kept),
                      () -> download_reaction_preview(:experiments, id, 1, kept),
                      () -> download_storage_unit_hazards(1, kept))
                @test with_route(() -> caught(f), png) isa ArgumentError
                @test readdir(dirname(kept)) == ["raw.csv"] && readdir(kept) == ["precious.txt"]
            end
            # A file is still replaced
            old = joinpath(dirname(kept), "export.eln"); write(old, "old")
            with_route(() -> download_export(:experiments, id, old), png)
            @test read(old, String) == "x" && filemode(old) & 0o777 == 0o644
            delete_experiment(id)
        end
    finally
        foreach(((f, v),) -> setfield!(cfg, f, v), saved)
        empty!(mock.state.inject_failures)
    end
end
