# Each pair of functions runs through the same tests, once for experiments and
# once for items.
const BATCH = (
    (create=create_experiment, get=get_experiment, tags=list_experiment_tags, tag_one=tag_experiment,
     delete=delete_experiments, tag=tag_experiments, update=update_experiments, path="experiments"),
    (create=create_item, get=get_item, tags=list_item_tags, tag_one=tag_item,
     delete=delete_items, tag=tag_items, update=update_items, path="items"))

# What `f` prints, and its result
function printed(f)
    out = tempname()
    result = open(io -> redirect_stdout(f, io), out, "w")
    return read(out, String), result
end

@testset "Batch operations on $(b.path)" for b in BATCH
    tag_names(id) = [t["tag"] for t in b.tags(id)]
    exists(id) = haskey(mock.tables[b.path], id)

    @testset "A filter that would match everything is refused" begin
        reqs = requests_during() do
            for bad in ((;), (query="",), (query=" \n",), (tags=[""],), (tags=["a", " "],), (query="", tags=["a"]),
                        (query="a", scope=0), (query="a", scope=4))
                @test_throws ArgumentError b.delete(; dry_run=false, bad...)
                @test_throws ArgumentError b.tag("t"; bad...)
                @test_throws ArgumentError b.tag(["t", "u"]; bad...)
                @test_throws ArgumentError b.update(; new_body="x", bad...)
            end
            @test_throws ArgumentError b.tag(" "; query="a")
            @test_throws ArgumentError b.tag(["t", ""]; query="a")
            @test_throws ArgumentError b.update(query="a")
            @test_throws ArgumentError b.update(query="a", new_body="x", append_body="y")
            @test b.tag(String[]; query="a") == []
        end
        @test isempty(reqs)
    end

    # More than one page, next to entries that must not be touched
    ids = [b.create(title="batch $i", body="<p>$i</p>") for i in 1:205]
    other = b.create(title="bystander", body="mine")
    untouched() = (e = b.get(other); e["body"] == "mine" && isempty(tag_names(other)))

    @testset "All pages are found, in a fixed order, and nothing else" begin
        reqs = requests_during(() -> @test(b.delete(query="batch") == ids))      # a dry run by default
        @test isempty(writes(reqs)) && all(exists, ids)
        # Own entries by default
        for f in (b.delete, (; kw...) -> b.tag("t"; kw...), (; kw...) -> b.tag(["t", "u"]; kw...),
                  (; kw...) -> b.update(; new_body="x", kw...))
            reqs = requests_during(() -> f(query="no such entry"))
            @test length(reqs) == 1 && occursin("scope=1", reqs[1])
        end
        @test all(r -> occursin("scope=3", r), requests_during(() -> b.delete(query="batch 1", scope=3)))
        b.tag_one(ids[3], "x"); b.tag_one(ids[9], "x"); b.tag_one(other, "x")
        @test b.delete(query="batch", tags=["x"]) == ids[[3, 9]]
        @test b.delete(tags=["x"]) == [ids[[3, 9]]; other]
        mock.tables[b.path][other]["_tags"] = Any[]
        @test b.delete(query="no such entry") == b.tag("t"; query="no such entry") ==
              b.update(query="no such entry", new_body="x") == []
    end

    @testset "The user is told what would be or was changed" begin
        what = chop(b.path)
        text, found = printed(() -> b.delete(query="batch 20"))
        @test found == ids[[20; 200:205]]
        @test startswith(text, "Would delete 7 $what(s):\n  $(ids[20]): batch 20\n  $(ids[200]): batch 200\n")
        for (scope, whose) in (1 => "your own", 2 => "the team's", 3 => "all readable")
            @test printed(() -> b.delete(query="nothing like it"; scope)) ==
                  ("No $(what)s match the criteria (searched $whose entries)\n", Int[])
        end
        @test printed(() -> b.tag("x"; query="batch 205"))[1] == "Adding tag 'x' to 1 $what(s)...\nDone\n"
        @test printed(() -> b.tag(["y", "z"]; query="batch 205"))[1] == "Adding 2 tag(s) to 1 $what(s)...\nDone\n"
        mock.tables[b.path][ids[205]]["_tags"] = Any[]
    end

    @testset "Tagging and updating" begin
        # A tag given twice is sent once
        @test length(writes(requests_during(() -> printed(() -> b.tag(["w", "w"]; query="batch 205"))))) == 1
        @test b.tag("one"; query="batch 20") == b.tag(["two", "three"]; query="batch 20") == ids[[20; 200:205]]
        @test tag_names(ids[20]) == ["one", "two", "three"] && isempty(tag_names(ids[21]))
        # Appending keeps the body and its type (1 is HTML); replacing sets both
        b.update(query="batch 20", append_body="<p>more</p>")
        e = b.get(ids[20])
        @test e["body"] == "<p>20</p><p>more</p>" && e["content_type"] == 2
        mock.tables[b.path][ids[20]]["content_type"] = 1
        b.update(query="batch 20", append_body="!")
        @test b.get(ids[20])["content_type"] == 1
        b.update(query="batch 20", new_body="new")
        @test b.get(ids[20])["body"] == "new" && b.get(ids[20])["content_type"] == 2
        b.update(query="batch 20", new_body="new", content_type=1)
        @test b.get(ids[20])["content_type"] == 1
        # An entry that never had a body has a null one
        mock.tables[b.path][ids[21]]["body"] = nothing
        b.update(query="batch 21", append_body="first")
        @test b.get(ids[21])["body"] == "first"
        @test untouched()
    end

    @testset "Appending does not undo what others write meanwhile" begin
        id = ids[30]
        meanwhile = (method, rest, req) -> begin
            method == "PATCH" && (mock.tables[b.path][id]["body"] = "<p>30</p><p>by someone else</p>")
            nothing
        end
        with_hook(() -> b.update(query="batch 30", append_body="<p>mine</p>"), meanwhile)
        @test b.get(id)["body"] == "<p>30</p><p>by someone else</p><p>mine</p>"
    end

    @testset "Read-only mode" begin
        ElabFTW._elabftw_config.readonly = true
        try
            for f in (() -> b.update(query="batch 30", new_body="x"), () -> b.update(query="batch 30", append_body="x"),
                      () -> b.tag("x"; query="batch 30"), () -> b.delete(query="batch 30", dry_run=false))
                @test isempty(writes(requests_during(() -> @test(caught(f) isa ReadOnlyError))))
            end
        finally
            ElabFTW._elabftw_config.readonly = false
        end
    end

    @testset "A failure stops the run and says what was done" begin
        stop = ids[204]
        here(method, rest) = method != "GET" && rest[1:2] == [b.path, string(stop)]
        for f in (() -> b.tag("late"; query="batch 20"), () -> b.update(query="batch 20", new_body="late"),
                  () -> b.delete(query="batch 20", dry_run=false))
            logs, e = Test.collect_test_logs(() -> with_failures(() -> caught(f), here, 500))
            @test e isa ServerError
            r = only(filter(l -> l.level == Base.CoreLogging.Error, logs))
            @test r.message == "Batch operation stopped"
            @test r.kwargs[:done] == ids[[20; 200:203]]
            @test r.kwargs[:failed] == stop && r.kwargs[:not_attempted] == [ids[205]]
            @test exists(stop) && exists(ids[205])
        end
        @test !any(exists, ids[200:203])                     # deleted before the failure
        @test b.get(stop)["body"] == "new" && !("late" in tag_names(stop))
        @test b.delete(query="batch 20") == ids[204:205]     # a second run has only the rest left
    end

    b.delete(query="batch", dry_run=false)
    @test !any(exists, ids) && exists(other) && untouched()
    delete!(mock.tables[b.path], other)
end

@testset "Paging copes with a moving list" begin
    rows = [Dict{String, Any}("id" => i) for i in 1:250]
    pages(fetch) = [r["id"] for r in ElabFTW._collect_pages(fetch)]
    @test pages(o -> rows[o+1:min(end, o + 100)]) == 1:250
    @test pages(o -> rows[o+1:min(end, o + 7)]) == 1:250                     # the server caps the page size
    # Entries added or deleted while the pages are read: in the end exactly those
    # that match, none missed and none that is no longer there
    for (at_request, gone) in (2 => 1:1, 2 => 1:60, 3 => 50:120, 2 => 1:100, 3 => 199:250), deleted in (true, false)
        n = 0
        got = pages() do o
            n += 1
            left = (n < at_request) == deleted ? rows : rows[setdiff(1:250, gone)]
            left[o+1:min(end, o + 100)]
        end
        @test got == (deleted ? setdiff(1:250, gone) : 1:250)
    end
    # A list that never stands still is an error, not an incomplete list
    n = 0
    @test caught(() -> pages(o -> (n += 1; rows[max(1, o+1-n):min(end, o + 100 - n)]))) isa ParseError
    # A server that ignores `offset`: the page may not be everything
    @test caught(() -> pages(o -> rows[1:10])) isa ParseError
    @test caught(() -> pages(o -> rows[1:100])) isa ParseError
    @test pages(o -> rows[o+1:min(end, o + 1)]) == 1:250                     # one row per page
    @test pages(o -> [rows[1:3]; rows[1:3]][o+1:end]) == 1:3
    @test pages(o -> []) == []
end
