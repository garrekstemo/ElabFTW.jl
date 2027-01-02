@testset "log_to_elab" begin
    experiments() = mock.tables["experiments"]
    tag_names(id) = sort([t["tag"] for t in list_experiment_tags(id)])
    files(id) = sort([u["real_name"] => String(copy(u["_bytes"])) for u in experiments()[id]["_uploads"] if u["state"] == 1])
    fields(id) = JSON.parse(get_experiment(id)["metadata"])["extra_fields"]
    put(dir, name, text) = (f = joinpath(dir, name); write(f, text); f)

    @testset "The marker file" begin
        as_script() do dir
            marker = joinpath(dir, ".elab_id")
            a, b = log_to_elab(title="A", body="1"), log_to_elab(title="B", body="1")
            @test a != b
            @test log_to_elab(title="A", body="2") == a && log_to_elab(title="B", body="2") == b
            @test get_experiment(a)["body"] == "2"
            @test JSON.parsefile(marker)["id"] == b            # where versions up to 0.4 look

            # The same server, written differently
            port = mock.port
            for url in ("HTTP://127.0.0.1:$port", "http://127.0.0.1:$port/")
                write(marker, JSON.json(Dict("entries" => [Dict("id" => a, "title" => "A", "url" => url)])))
                @test log_to_elab(title="A") == a
            end
            # Two experiments for one title, as after merging two folders: neither is changed
            both = [Dict("id" => i, "title" => "A", "url" => ElabFTW._elabftw_config.url) for i in (a, b)]
            old_format = Dict("id" => b, "title" => "A")
            for entries in (both, [both[1], old_format], [old_format, both[1]])
                write(marker, JSON.json(Dict("entries" => entries)))
                @test isempty(requests_during(() -> @test(caught(() -> log_to_elab(title="A", body="x")) isa ParseError)))
            end
            write(marker, JSON.json(Dict("entries" => both[[1, 1]])))
            @test log_to_elab(title="A") == a

            # An ID from another server means nothing on this one, and is kept for when it is used again
            elsewhere = Dict("id" => a, "title" => "A", "url" => "https://other.example.com")
            write(marker, JSON.json(Dict("id" => a, "title" => "A", "entries" => [elsewhere])))
            c = log_to_elab(title="A")
            @test c != a && elsewhere in JSON.parsefile(marker)["entries"]
            # The format of version 0.4
            write(marker, JSON.json(Dict("id" => b, "title" => "B")))
            @test log_to_elab(title="B", body="3") == b

            # That format does not name the server. An experiment with another title
            # is somebody else's, or from another server, and must not be changed.
            other = create_experiment(title="not B", body="mine")
            write(marker, JSON.json(Dict("id" => other, "title" => "B")))
            reqs = requests_during(() -> @test(caught(() -> log_to_elab(title="B", body="x")) isa ParseError))
            @test isempty(writes(reqs)) && get_experiment(other)["body"] == "mine"

            # A marker that cannot be read must not lead to a second experiment
            for text in ("", "{\"id\": 1", "{\"title\": \"B\"}", "[1]", "{\"id\": \"x\", \"title\": \"B\"}", "null",
                         "{\"id\": true, \"title\": \"B\"}", "{\"id\": 0, \"title\": \"B\"}")
                write(marker, text)
                @test isempty(requests_during(() -> @test(caught(() -> log_to_elab(title="B")) isa ParseError)))
                @test read(marker, String) == text
            end
            # The experiment was deleted on the server: an error, not a silent new one
            write(marker, JSON.json(Dict("id" => b, "title" => "B")))
            delete_experiment(b)
            n = length(experiments())
            @test caught(() -> log_to_elab(title="B", body="4")) isa NotFoundError
            @test length(experiments()) == n
        end
        # If the marker cannot be written, the next run would create the experiment
        # again, so none is created in the first place
        as_script() do dir
            mkdir(joinpath(dir, ".elab_id"))
            @test isempty(requests_during(() -> @test(caught(() -> log_to_elab(title="N")) isa ArgumentError)))
            rm(joinpath(dir, ".elab_id"))
            symlink(joinpath(dir, "drive not mounted"), joinpath(dir, ".elab_id"))
            @test isempty(requests_during(() -> @test(caught(() -> log_to_elab(title="N")) isa ArgumentError)))
        end
        as_script() do dir
            log_to_elab(title="first")
            chmod(joinpath(dir, ".elab_id"), 0o400)
            @test isempty(requests_during(() -> @test(caught(() -> log_to_elab(title="N")) isa ArgumentError)))
        end
        # A link to a marker on a shared drive stays a link, and the shared file is written
        as_script() do dir
            shared = joinpath(mktempdir(), "marker")
            write(shared, JSON.json(Dict("entries" => [])))
            symlink(shared, joinpath(dir, ".elab_id"))
            id = log_to_elab(title="N")
            @test islink(joinpath(dir, ".elab_id")) && JSON.parsefile(shared)["id"] == id
            @test log_to_elab(title="N") == id
        end
        # Read-only mode sends nothing and leaves no file behind
        as_script() do dir
            @test isempty(requests_during(() -> @test(caught(() -> with_config(() -> log_to_elab(title="N"); readonly=true)) isa ReadOnlyError)))
            @test readdir(dir) == ["script.jl"]
        end
        # Another script that holds the lock is waited for
        as_script() do dir
            lock = ElabFTW.mkpidlock(joinpath(dir, ".elab_id.lock"))
            writing = @async ElabFTW._write_elab_id(5, "N")
            sleep(0.3)
            @test !istaskdone(writing) && !isfile(joinpath(dir, ".elab_id"))
            close(lock)
            wait(writing)
            @test ElabFTW._read_elab_id("N") == 5
        end
        as_script() do dir
            chmod(dir, 0o555)
            if !isnothing(caught(() -> touch(joinpath(dir, "probe"))))         # root can write anyway
                @test isempty(requests_during(() -> @test(caught(() -> log_to_elab(title="N")) isa ArgumentError)))
            end
            chmod(dir, 0o755)
        end
        # Scripts of one folder that finish at the same moment
        as_script() do dir
            @sync for i in 1:20
                @async ElabFTW._write_elab_id(i, "title $i")
            end
            @test sort([e["id"] for e in ElabFTW._read_elab_entries(joinpath(dir, ".elab_id"))]) == 1:20
            @test !ispath(joinpath(dir, ".elab_id.lock"))
        end
        # `julia analyze.jl`, which then changes to the data folder
        mktempdir() do dir
            code = """
                using ElabFTW
                cd(mktempdir())
                print(ElabFTW._elab_id_path())
                """
            write(joinpath(dir, "analyze.jl"), code)
            out = read(Cmd(`$(Base.julia_cmd()) --project=$(Base.active_project()) analyze.jl`; dir=dir), String)
            @test out == joinpath(realpath(dir), ".elab_id")
        end
        # The folder was changed before the package was loaded, or the script is gone
        Base.PROGRAM_FILE = "no such script.jl"
        @test isempty(requests_during(() -> @test(caught(() -> log_to_elab(title="N")) isa ArgumentError)))
        Base.PROGRAM_FILE = ""
        # Without a script (in the REPL) there is no marker, so every call makes an entry
        Base.PROGRAM_FILE == "" && @test log_to_elab(title="C") != log_to_elab(title="C")
    end

    @testset "Bad attachments are found before anything is sent" begin
        as_script() do dir
            f = put(dir, "fit.csv", "1"); g = put(mkdir(joinpath(dir, "sub")), "fit.csv", "2")
            for bad in (["/nonexistent"], [f, "/nonexistent"], [f, g], [dir])
                reqs = requests_during(() -> @test(caught(() -> log_to_elab(title="C", attachments=bad)) isa ArgumentError))
                @test isempty(reqs)
            end
            chmod(f, 0o000)                                                # the script may not read it
            isnothing(caught(() -> read(f))) || @test isempty(requests_during(() -> @test(caught(() -> log_to_elab(title="C", attachments=[f])) isa ArgumentError)))
            chmod(f, 0o600)
            # A proxy that only queues the request: its job number is no experiment
            queued = (_, _, _) -> HTTP.Response(202, ["Location" => "/jobs/42"], "")
            reqs = requests_during(() -> @test(with_hook(() -> caught(() -> log_to_elab(title="C", attachments=[f])), queued) isa ParseError))
            @test length(reqs) == 1
            @test !isfile(joinpath(dir, ".elab_id"))
        end
    end

    @testset "A failed rerun never leaves fewer tags" begin
        as_script() do dir
            id = log_to_elab(title="T", tags=["calibration"])
            with_failures((m, r) -> m == "POST" && "tags" in r, 403) do
                @test caught(() -> log_to_elab(title="T", tags=["validated"])) isa ElabFTWError
            end
            @test tag_names(id) == ["calibration"]
        end
    end

    @testset "A rerun sends only what changed" begin
        as_script() do dir
            f, g = put(dir, "a.csv", "1"), put(dir, "b.csv", "2")
            run(; kw...) = log_to_elab(; title="D", attachments=[f, g], tags=["t1", "t2", "t1"], kw...)
            id = run(body="text", metadata=Dict("v" => 1))
            @test tag_names(id) == ["t1", "t2"] && files(id) == ["a.csv" => "1", "b.csv" => "2"]
            upload_to_experiment(id, put(mktempdir(), "by hand.txt", "x"))

            @test writes(requests_during(run)) == ["PATCH /experiments/$id"]
            @test get_experiment(id)["body"] == "text"                   # no body given: kept
            put(dir, "a.csv", "changed")
            reqs = writes(requests_during(() -> run(tags=["t2", "t3"])))
            @test first.(split.(reqs)) == ["PATCH", "POST", "POST", "PATCH"]       # new tags first; nothing is deleted
            @test tag_names(id) == ["t2", "t3"]
            # Files added by hand in eLabFTW stay
            @test files(id) == ["a.csv" => "changed", "b.csv" => "2", "by hand.txt" => "x"]
            run(tags=String[], body="new", category=4, metadata=Dict("v" => 2), content_type=1)
            e = get_experiment(id)
            @test isempty(tag_names(id)) && e["body"] == "new" && e["category"] == 4 && e["content_type"] == 1
            @test JSON.parse(e["metadata"]) == Dict("v" => 2)
        end
    end

    tmpl = create_experiment_template(title="template", body="Template body")
    field = Dict("type" => "select", "options" => ["a", "b"], "value" => "")
    mock.tables["experiments_templates"][tmpl]["metadata"] =
        JSON.json(Dict("extra_fields" => Dict("Sample" => field, "Other" => field), "elabftw" => Dict("x" => 1)))

    @testset "From a template, its fields are kept" begin
        as_script() do _
            for v in ("a", "b"), text in ("", "text $v")
                id = log_to_elab(title="E", body=text, template=tmpl, category=3, metadata=Dict("run" => v,
                    "extra_fields" => Dict("Sample" => Dict("value" => v, "type" => "text"), "Mine" => Dict("value" => v))))
                e = get_experiment(id)
                md = JSON.parse(e["metadata"])
                @test md["run"] == v && md["elabftw"] == Dict("x" => 1)
                @test md["extra_fields"] == Dict("Sample" => merge(field, Dict("value" => v)), "Other" => field,
                                                 "Mine" => Dict("value" => v))
                @test e["title"] == "E" && e["category"] == 3
                # An empty body leaves the one that is there
                @test e["body"] == (v == "a" && text == "" ? "Template body" : text == "" ? "text a" : text)
            end
        end
        # The template's own tags and files: the first run and the next end the same
        full = create_experiment_template(title="Full")
        merge!(mock.tables["experiments_templates"][full],
               Dict("_tags" => Any[Dict("tag_id" => 901, "tag" => "default")],
                    "_uploads" => Any[upload_row(902, "cal.csv", "old")]))
        as_script() do dir
            cal = put(dir, "cal.csv", "new")
            for (title, kw, want) in (("omitted", (;), ["default"]), ("given", (tags=["a"],), ["a"]))
                run() = log_to_elab(; title=title, template=full, attachments=[cal], kw...)
                id = run()
                @test tag_names(id) == want && files(id) == ["cal.csv" => "new"]
                @test run() == id && tag_names(id) == want && files(id) == ["cal.csv" => "new"]
                # A file added by hand later is not the template's
                upload_to_experiment(id, put(mktempdir(), "fit.csv", "by hand"))
                log_to_elab(title=title, template=full, attachments=[put(dir, "fit.csv", "script")])
                @test issubset(["fit.csv" => "by hand", "fit.csv" => "script"], files(id))
            end
        end
        # PHP writes an empty object as a list
        @test ElabFTW._merge_metadata("{\"extra_fields\": []}", Dict("extra_fields" => Dict("T" => Dict("value" => 1)))) ==
              Dict("extra_fields" => Dict("T" => Dict("value" => 1)))
        # Null adds nothing, and must not wipe the fields that are there
        there = Dict("extra_fields" => Dict("T" => Dict("value" => 1)))
        for none in (Dict("extra_fields" => nothing), Dict("extra_fields" => Dict("T" => nothing)))
            @test ElabFTW._merge_metadata(JSON.json(there), none) == there
        end
        @test ElabFTW._merge_metadata(JSON.json(there), (extra_fields=(U=(value=2,),),)) ==
              Dict("extra_fields" => Dict("T" => Dict("value" => 1), "U" => Dict("value" => 2)))
        @test caught(() -> ElabFTW._merge_metadata(JSON.json(there), Dict("extra_fields" => 3))) isa ArgumentError
        @test ElabFTW._merge_metadata("[]", Dict("a" => 1)) == Dict("a" => 1)
        @test caught(() -> ElabFTW._merge_metadata("{\"extra_fields\": [1]}", Dict("extra_fields" => Dict()))) isa ParseError

        # An answer without the metadata must not be taken for "no metadata"
        as_script() do _
            id = log_to_elab(title="M", template=tmpl, metadata=Dict("run" => 1))
            hook = (m, rest, req) -> m == "GET" ? reply(Dict("id" => id, "title" => "M")) : nothing
            reqs = requests_during() do
                @test with_hook(() -> caught(() -> log_to_elab(title="M", template=tmpl, metadata=Dict("run" => 2))), hook) isa ParseError
            end
            @test isempty(writes(reqs))
        end
        # Metadata may come as JSON text, and the entry may have none
        merged(a, b) = ElabFTW._merge_metadata(a, b)
        @test merged(nothing, "{\"a\": 1}") == merged("", "{\"a\": 1}") == merged(" ", Dict(:a => 1)) == Dict("a" => 1)
        @test merged("{\"extra_fields\": null}", Dict("extra_fields" => Dict("N" => Dict("value" => 1)))) ==
              Dict("extra_fields" => Dict("N" => Dict("value" => 1)))
        @test_throws ParseError merged("[1]", Dict())
        @test_throws ParseError merged("{broken", Dict())
    end

    # Let the n-th writing request of a run fail, either before or after the
    # server carried it out, and run the script again. The result must be the
    # same as without the failure.
    @testset "Interrupted at any point, a second run completes it ($when the change)" for when in ("before", "after")
        for from in (nothing, tmpl), start in ("first run", "rerun")
            completed = false
            for n in 1:20
                completed && break
                as_script() do dir
                    f, g = put(dir, "a.csv", "old"), put(dir, "b.csv", "same")
                    run(; kw...) = log_to_elab(; title="F $n", template=from, kw...)
                    existing = start == "rerun" ?
                        run(body="old", attachments=[f, g], tags=["old", "both"]) : nothing
                    put(dir, "a.csv", "new")
                    script() = run(body="new", attachments=[f, g], tags=["both", "new"],
                                   metadata=Dict("extra_fields" => Dict("Sample" => Dict("value" => "b"))))
                    total = length(experiments())
                    count = 0
                    fail_nth = function (method, rest, req)
                        method == "GET" && return nothing
                        (count += 1) == n || return nothing
                        when == "after" && answer(mock, req)
                        return HTTP.Response(502, "")
                    end
                    e = with_hook(() -> caught(script), fail_nth)
                    completed = count < n                          # fewer than n writes: nothing failed
                    @test completed ? isnothing(e) : e isa ServerError
                    id = script()
                    isnothing(existing) || @test id == existing
                    # If the very first request was carried out but its answer lost, the
                    # script cannot know the ID. Only then is there a second entry.
                    lost = when == "after" && start == "first run" && n == 1
                    @test length(experiments()) == total + isnothing(existing) + lost
                    @test files(id) == ["a.csv" => "new", "b.csv" => "same"]
                    @test tag_names(id) == ["both", "new"]
                    @test get_experiment(id)["body"] == "new" && get_experiment(id)["title"] == "F $n"
                    @test fields(id)["Sample"]["value"] == "b"
                    isnothing(from) || @test haskey(fields(id), "Other")
                end
            end
            @test completed
        end
    end

    @testset "Nothing attached to an experiment is ever lost" begin
        as_script() do dir
            f = put(dir, "a.csv", "old")
            id = log_to_elab(title="G", attachments=[f])
            put(dir, "a.csv", "new")
            with_failures((m, r) -> m == "POST" && "uploads" in r, 500) do
                @test caught(() -> log_to_elab(title="G", attachments=[f])) isa ServerError
            end
            @test files(id) == ["a.csv" => "old"]
            log_to_elab(title="G", attachments=[f])
            all_files() = [(String(copy(u["_bytes"])), u["state"]) for u in experiments()[id]["_uploads"]]
            @test all_files() == [("old", 2), ("new", 1)]                     # 2 is archived
            # Someone adds another file of the same name: it stays as it is
            upload_to_experiment(id, put(mktempdir(), "a.csv", "by hand"))
            log_to_elab(title="G", attachments=[f])
            @test all_files() == [("old", 2), ("new", 1), ("by hand", 1)]
            put(dir, "a.csv", "newer")
            log_to_elab(title="G", attachments=[f])
            @test ("by hand", 1) in all_files() && ("new", 2) in all_files() && ("newer", 1) in all_files()
            @test length(all_files()) == 4
            # Also if the script never attached a file of that name before
            upload_to_experiment(id, put(mktempdir(), "b.csv", "also by hand"))
            log_to_elab(title="G", attachments=[put(dir, "b.csv", "script")])
            @test issubset([("also by hand", 1), ("script", 1)], all_files())
        end
    end
    empty!(experiments()); empty!(mock.tables["experiments_templates"])
end

@testset "tags_from_sample" begin
    sample = Dict{Any, Any}("solute" => "NH4SCN", :solvent => "DMF", "concentration" => "1.0M", "again" => "DMF", "_id" => "x",
        "path" => "p", "date" => "d", "pathlength" => "12", "thickness" => 12.0, "note" => "", "missing" => nothing)
    @test tags_from_sample(sample) == ["DMF", "1.0M", "NH4SCN"]         # by key, each once
    @test tags_from_sample(sample; include=[:solute, :solvent, :path]) == ["NH4SCN", "DMF"]
    @test tags_from_sample(sample; include=[:path, :date], exclude=["date"]) == ["p"]
end
