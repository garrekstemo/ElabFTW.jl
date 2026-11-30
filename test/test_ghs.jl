@testset "GHS statements" begin
    stmts = list_ghs_statements()
    @test stmts isa Vector
    @test !isempty(stmts)
    @test all(s -> all(k -> haskey(s, k), ("id", "code", "kind", "statement", "is_deprecated")), stmts)
    by_code = Dict(s["code"] => s for s in stmts)
    # codes are case-sensitive
    @test haskey(by_code, "H360FD") && haskey(by_code, "H360Fd")
    @test by_code["H360FD"]["id"] != by_code["H360Fd"]["id"]
    @test any(s -> s["is_deprecated"] == 1, stmts)
    deprecated_code = first(s["code"] for s in stmts if s["is_deprecated"] == 1)

    cid = create_compound(name="Ethanol", cas_number="64-17-5",
        ghs_signal_word="Danger", canread_base=40, canwrite_base=20)
    @test cid isa Int
    @test isempty(list_compound_ghs_statements(cid))

    # add returns the statement id, in the Location header
    sid_p = add_compound_ghs_statement(cid, "P210")
    sid_h = add_compound_ghs_statement(cid, "H225")
    sid_euh = add_compound_ghs_statement(cid, "EUH001")
    @test sid_p isa Int
    @test sid_h == by_code["H225"]["id"]
    @test sid_p == by_code["P210"]["id"]

    # hazard statements first, then precautionary
    listed = list_compound_ghs_statements(cid)
    @test [s["code"] for s in listed] == ["H225", "EUH001", "P210"]

    # adding twice is idempotent
    @test add_compound_ghs_statement(cid, "H225") == sid_h
    @test length(list_compound_ghs_statements(cid)) == 3

    s = get_compound_ghs_statement(cid, sid_h)
    @test s["code"] == "H225"
    @test s["kind"] == "H"
    @test_throws NotFoundError get_compound_ghs_statement(cid, by_code["H319"]["id"])

    # unknown or withdrawn codes are rejected
    err = try add_compound_ghs_statement(cid, "H9999") catch e; e end
    @test err isa ClientError && err.status == 400
    err = try add_compound_ghs_statement(cid, deprecated_code) catch e; e end
    @test err isa ClientError && err.status == 400
    @test_throws ClientError add_compound_ghs_statement(cid, "h225")  # case-sensitive

    remove_compound_ghs_statement(cid, sid_h)
    @test [s["code"] for s in list_compound_ghs_statements(cid)] == ["EUH001", "P210"]
    @test_throws NotFoundError get_compound_ghs_statement(cid, sid_h)

    # unknown compound
    @test_throws NotFoundError list_compound_ghs_statements(999_999)
    @test_throws NotFoundError add_compound_ghs_statement(999_999, "H225")

    # new compound fields are forwarded verbatim
    update_compound(cid; ghs_signal_word="Warning", canread_base=30)
    @test get_compound(cid)["name"] == "Ethanol"

    delete_compound(cid)
end

@testset "create_compound refuses to overwrite an existing compound" begin
    first_id = create_compound(name="Methanol", cas_number="67-56-1-upsert-test")
    update_compound(first_id; molecular_weight=32.04, is_flammable=true)
    err = try
        create_compound(name="renamed by mistake", cas_number="67-56-1-upsert-test"); nothing
    catch e
        e
    end
    @test err isa ArgumentError
    @test occursin("compound $first_id", err.msg) && occursin("overwrite_existing", err.msg)
    c = get_compound(first_id)   # untouched
    @test c["name"] == "Methanol" && c["molecular_weight"] == 32.04 && c["is_flammable"] == 1
    # A partial match is not a match
    id2 = create_compound(name="other", cas_number="67-56")
    @test id2 != first_id
    # Opting in reaches the server, which overwrites; the warning says so
    second_id = @test_logs (:warn, r"matched existing compound") create_compound(
        name="renamed on purpose", cas_number="67-56-1-upsert-test", overwrite_existing=true)
    @test second_id == first_id
    c = get_compound(first_id)
    @test c["name"] == "renamed on purpose" && c["molecular_weight"] == 0.0 && c["is_flammable"] == 0
    @test any(x -> x["id"] == first_id, list_compounds(q="67-56-1-upsert-test"))
    # No unique identifier sent: no extra request, no warning
    @test_logs create_compound(name="no identifiers")
end

@testset "update_compound sends hazard flags as on/off" begin
    id = create_compound(name="flag test")
    @test update_compound(id; is_toxic=1, is_flammable=true)["is_toxic"] == 1
    c = get_compound(id)
    @test c["is_toxic"] == 1 && c["is_flammable"] == 1
    update_compound(id; is_toxic=0, is_flammable=false)
    c = get_compound(id)
    @test c["is_toxic"] == 0 && c["is_flammable"] == 0
    @test_throws ArgumentError update_compound(id; is_toxic=2)
    @test update_compound(id; name="renamed")["name"] == "renamed"
end
