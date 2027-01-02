# Compounds are shared by everyone on the server and have no history, so an
# overwritten one is lost.
@testset "Shared compounds are not overwritten by accident" begin
    id = create_compound(name="Methanol", cas_number="67-56-1", is_flammable=1)
    # Flags go out as the "on" and "off" of the web form
    update_compound(id; molecular_weight=32.04, is_flammable=true, is_toxic=1, is_explosive="on", is_corrosive="1")
    update_compound(id; is_explosive="0", is_corrosive=0)
    before = get_compound(id)
    @test before["is_flammable"] == before["is_toxic"] == 1 && before["is_explosive"] == before["is_corrosive"] == 0
    @test before["molecular_weight"] == 32.04

    reqs = requests_during() do
        e = caught(() -> create_compound(name="mistake", cas_number="67-56-1"))
        @test e isa ArgumentError && occursin("compound $id", e.msg) && occursin("overwrite_existing", e.msg)
        # However the number is written
        @test caught(() -> create_compound(name="mistake", cas_number=" 67-56-1 ")) isa ArgumentError
        @test import_compound(cas="67-56-1") == import_compound(cas=" 67-56-1\n") == id
    end
    @test !any(startswith(r"[A-Z]+ /compounds/"), reqs)       # the list was enough
    @test isempty(writes(reqs)) && get_compound(id) == before

    # An exact match behind more than a page of partial ones, and ending differently
    others = [create_compound(name="decoy 777-77-7a $i") for i in 1:105]
    target = create_compound(name="exact", cas_number="777-77-7A")
    reqs = requests_during(() -> @test(caught(() -> create_compound(name="again", cas_number="777-77-7a")) isa ArgumentError))
    @test isempty(writes(reqs))
    partial = create_compound(name="partial", cas_number="777-77-7")
    @test !(partial in (target, others...))

    # Each identifier the server takes for unique is looked up
    for key in Symbol.(COMPOUND_KEYS)
        create_compound(; name="first", key => "only-$key")
        reqs = requests_during(() -> @test(caught(() -> create_compound(; name="second", key => "only-$key")) isa ArgumentError))
        @test isempty(writes(reqs))
    end

    # Somebody else creates the compound while a 429 makes us wait
    posts = 0
    limited = (method, rest, req) -> method == "POST" && (posts += 1) > 0 ? HTTP.Response(429, ["Retry-After" => "0"], "") : nothing
    for f in (() -> create_compound(name="x", cas_number="5-5-5"), () -> import_compound(cid=987))
        posts = 0
        @test with_hook(() -> caught(f), limited) isa RateLimitError && posts == 1
    end

    # Identifiers other than the CAS number, and a clash in only one of two
    other = create_compound(name="other", pubchem_cid=4321)
    for ids in ((pubchem_cid=4321,), (cas_number="9-9-9", pubchem_cid=4321))
        reqs = requests_during(() -> @test(caught(() -> create_compound(; name="x", ids...)) isa ArgumentError))
        @test isempty(writes(reqs)) && get_compound(other)["name"] == "other"
    end

    # No identifier, or an empty one: nothing to look up
    for kw in ((;), (cas_number=nothing,), (smiles="CO",), (cas_number="",))
        reqs = requests_during(() -> push!(others, create_compound(; name="plain", kw...)))
        @test reqs[1] == "POST /compounds"
    end

    # When asked to overwrite, it does, and says so
    mock.tables["compounds"][id]["created_at"] = "2020-01-01 00:00:00.123456"
    @test_logs (:warn, r"matched existing compound .*cas_number") match_mode=:any begin
        @test create_compound(name="on purpose", cas_number="67-56-1", overwrite_existing=true) == id
    end
    @test get_compound(id)["name"] == "on purpose" && get_compound(id)["is_flammable"] == 0
    @test_logs (:warn, r"import_compound matched existing") match_mode=:any import_compound(cas="67-56-1"; overwrite_existing=true)
    new = @test_logs min_level=Base.CoreLogging.Warn import_compound(cid=2244)         # new: no warning
    @test import_compound(cid=2244) == new

    # The compound exists even if the check afterwards fails
    made = with_failures((m, r) -> m == "GET" && length(r) == 2, 500, 500, 500, 500) do
        with_config(() -> create_compound(name="late", cas_number="1-1-1"); retry_base_delay=0.0)
    end
    @test get_compound(made)["name"] == "late"

    # A list that leaves the column out says nothing about its value
    short = (method, rest, req) -> method == "GET" && rest == ["compounds"] ?
        reply(query(req, "offset", "0") == "0" ? [Dict("id" => partial, "name" => "partial")] : []) : nothing
    with_hook(short) do
        @test import_compound(cas="777-77-7") == partial
    end
    # Nor does a record without it: whether the number is taken stays unknown
    vague = (method, rest, req) -> method == "GET" && length(rest) == 2 ? reply(Dict("id" => partial)) : short(method, rest, req)
    reqs = requests_during() do
        @test with_hook(() -> caught(() -> create_compound(name="x", cas_number="777-77-7")), vague) isa ParseError
    end
    @test isempty(writes(reqs))
    empty!(mock.tables["compounds"])
end
