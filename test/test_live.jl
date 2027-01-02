# Checks against a real eLabFTW server. Not part of the test suite. Run by hand,
# with ELABFTW_URL and ELABFTW_API_KEY set:
#
#     julia --project test/test_live.jl
#
# That only reads. If ELABFTW_LIVE_TEST is set to the same address as
# ELABFTW_URL, it also creates one experiment, changes only that one, and
# deletes it again. It adds no tags or compounds, because those would stay
# behind for the whole team. If your team only allows experiments made from a
# template, set ELABFTW_TEMPLATE_ID.
using ElabFTW, Test
const E = ElabFTW
configure_elabftw(url=ENV["ELABFTW_URL"], api_key=ENV["ELABFTW_API_KEY"], cache_dir=mktempdir(), readonly=true)
Base.PROGRAM_FILE = ""                                      # no marker file here
println("Server: ", E._elabftw_config.url, ", version ", instance_info()["elabftw_version"])
const ME = E._json(elabftw_http("GET", "/api/v2/users/me"))["userid"]

@testset "Live, read-only" begin
    @test_throws ReadOnlyError create_experiment(title="must not be sent")
    @test_throws NotFoundError get_experiment(999_999_999)
    mine, team = (E._find_all_entities("experiments"; scope=s) for s in (1, 2))
    ids(rows) = [r["id"] for r in rows]
    @test issorted(ids(mine)) && allunique(ids(mine)) && all(r -> r["userid"] == ME, mine)
    @test issorted(ids(team)) && allunique(ids(team)) && issubset(ids(mine), ids(team))

    # A compound that exists is found by its number, so importing it sends nothing
    known = findfirst(c -> !isempty(something(get(c, "cas_number", nothing), "")), list_compounds(limit=100))
    if !isnothing(known)
        c = list_compounds(limit=100)[known]
        @test import_compound(cas=c["cas_number"]) == c["id"]
    end
    # The first small file found comes back with the server's checksum
    for e in reverse(team)
        u = filter(u -> 0 < something(u["filesize"], 0) < 2_000_000, list_experiment_uploads(e["id"]))
        isempty(u) && continue
        r = pull_experiment_files(e["id"], mktempdir(); keep=(==(u[1]["real_name"])), fields=false)
        @test r.files[1].verified && filesize(r.files[1].path) == r.files[1].filesize
        break
    end
end

get(ENV, "ELABFTW_LIVE_TEST", "") == ENV["ELABFTW_URL"] && @testset "Live, one experiment" begin
    title = "TEST ElabFTW.jl, safe to delete"
    E._elabftw_config.readonly = false
    mine() = [e["id"] => get(e, "modified_at", "") for e in E._find_all_entities("experiments"; scope=1)]
    before = mine()
    template = get(ENV, "ELABFTW_TEMPLATE_ID", "")
    dir = mktempdir()
    id = isempty(template) ? create_experiment(title=title) :
         create_from_template(parse(Int, template); title=title)
    try
        update_experiment(id; body="<p>first</p>", content_type=1, metadata=Dict("extra_fields" =>
            Dict("Sample / 試料" => Dict("type" => "text", "value" => "a"))))
        field() = E._metadata_dict(get_experiment(id)["metadata"])["extra_fields"]["Sample / 試料"]["value"]
        @test field() == "a"
        update_experiment(id; metadata=E._merge_metadata(get_experiment(id)["metadata"],
            Dict("extra_fields" => Dict("Sample / 試料" => Dict("value" => "b")))))
        @test field() == "b"
        # Only go on if the search finds this experiment and no other
        delete_experiments(query=title) == [id] || error("the search for \"$title\" finds other experiments")
        @test update_experiments(query=title; append_body="<p>second</p>") == [id]
        e = get_experiment(id)
        @test occursin("first", e["body"]) && occursin("second", e["body"]) && e["content_type"] == 1

        # Attachments: replaced when changed, left alone when not
        f = joinpath(dir, "データ.csv")
        uploads = map(("v1", "v1", "v2")) do text
            write(f, text)
            E._replace_attachments(id, [f])
            only(list_experiment_uploads(id))
        end
        @test uploads[1]["id"] == uploads[2]["id"] != uploads[3]["id"]
        @test read(download_experiment_upload(id, uploads[3]["id"]), String) == "v2"

        step = add_step(id, "measure")
        for want in (true, true, false)
            finish_step(id, step; finished=want)
            @test E._flag(only(list_steps(id)), "finished") == want
        end
        @test delete_experiments(query=title) == [id] && id in first.(mine())     # a dry run
    finally
        delete_experiment(id)
    end
    @test mine() == before
end
