# eLabFTW 6.1.0 search parameters on list_*/search_* (experiments and items).
# Mock routes: test/mock_entity_610.jl.

e610_target() = E610_LAST[].target
e610_query(t=e610_target()) = split(t, "?"; limit=2)[2]

@testset "6.1.0 search parameters" begin
    @testset "defaults leave URLs unchanged" begin
        list_experiments()
        @test e610_target() == "/api/v2/experiments?limit=20&offset=0&order=date&sort=desc"
        search_items(query="x")
        @test e610_target() == "/api/v2/items?limit=20&offset=0&order=date&sort=desc&q=x"
        list_items(full=1)
        @test e610_target() == "/api/v2/items?limit=20&offset=0&order=date&sort=desc&full=1"
        search_experiments(reaction_exact=false, extra_fields=String[])
        @test e610_target() == "/api/v2/experiments?limit=20&offset=0&order=date&sort=desc"
    end

    @testset "each keyword reaches the server" begin
        key = repeat("ab", 32)
        search_experiments(compound=42, extra_fields=["Concentration", "Solvent A"],
            reaction_q="Pd(PPh3)4", reaction_structure="c1ccccc1",
            reaction_structure_type=:smarts, reaction_exact=true,
            reaction_role=:catalyst, reaction_compound=7, reaction_item=8,
            reaction_key=key)
        q = e610_query()
        @test occursin("compound=42", q)
        @test occursin("extra_fields[]=Concentration&extra_fields[]=Solvent%20A", q)
        @test occursin("reaction_q=Pd%28PPh3%294", q)
        @test occursin("reaction_structure=c1ccccc1", q)
        @test occursin("reaction_structure_type=smarts", q)
        @test occursin("reaction_exact=1", q)
        @test occursin("reaction_role=catalyst", q)
        @test occursin("reaction_compound=7", q)
        @test occursin("reaction_item=8", q)
        @test occursin("reaction_key=$key", q)
        # New parameters come after the old ones.
        @test startswith(q, "limit=20&offset=0&order=date&sort=desc&compound=42")

        list_items(reaction_role="product", reaction_structure="LFQSCWFLJHTTHZ-UHFFFAOYSA-N")
        q = e610_query()
        @test occursin("reaction_structure=LFQSCWFLJHTTHZ-UHFFFAOYSA-N", q)
        @test occursin("reaction_role=product", q)
        @test !occursin("reaction_exact", q)

        list_experiments(compound=3)
        @test endswith(e610_target(), "&sort=desc&compound=3")
        search_items(extra_fields=["Lot"])
        @test endswith(e610_target(), "&sort=desc&extra_fields[]=Lot")
    end

    @testset "validation" begin
        too_many = ["f$i" for i in 1:21]
        @test_throws ArgumentError list_experiments(extra_fields=too_many)
        @test_throws ArgumentError search_items(extra_fields=too_many)
        @test list_items(extra_fields=["f$i" for i in 1:20]) isa Vector
        @test_throws ArgumentError list_items(extra_fields=[repeat("x", 256)])
        @test_throws ArgumentError list_experiments(reaction_role=:enzyme)
        @test_throws ArgumentError search_items(reaction_role="Reactant")
        @test_throws ArgumentError search_experiments(reaction_structure_type=:smiles)
        @test_throws ArgumentError list_items(reaction_key="ABC")
        @test_throws ArgumentError list_items(reaction_key=repeat("A", 64))
    end

    @testset "compound filter" begin
        cmp = create_compound(name="search610-benzene")
        linked = create_experiment(title="s610 linked to compound")
        other = create_experiment(title="s610 not linked")
        link_compound(:experiments, linked, cmp)
        ids = [e["id"] for e in list_experiments(compound=cmp, limit=100)]
        @test linked in ids
        @test !(other in ids)
        it = create_item(title="s610 item linked")
        link_compound(:items, it, cmp)
        @test [i["id"] for i in search_items(compound=cmp)] == [it]
    end

    @testset "extra_fields values" begin
        md = Dict("extra_fields" => Dict(
            "Concentration" => Dict("type" => "number", "value" => "1.5", "unit" => "M"),
            "Solvent" => Dict("type" => "select", "value" => ["DMF", "H2O"]),
        ))
        with_fields = create_item(title="s610 ef full", metadata=md)
        without = create_item(title="s610 ef none")
        rows = search_items(query="s610 ef", extra_fields=["Concentration", "Solvent", "Absent"])
        byid = Dict(r["id"] => r for r in rows)
        v = byid[with_fields]["extra_fields_values"]
        @test v["Concentration"]["value"] == "1.5"
        @test v["Concentration"]["unit"] == "M"
        @test v["Solvent"]["value"] == "DMF,H2O"
        @test v["Solvent"]["values"] == ["DMF", "H2O"]
        @test !haskey(v, "Absent")
        @test !haskey(byid[without], "extra_fields_values")
        # Not a filter: both entries are returned.
        @test haskey(byid, without)
        # The stored entity is not modified by the projection.
        @test !haskey(get_item(with_fields), "extra_fields_values")
    end

    @testset "reaction filters" begin
        a = create_experiment(title="s610 rx Suzuki")
        b = create_experiment(title="s610 rx esterification")
        c = create_experiment(title="s610 rx none")
        key = repeat("0f", 32)
        cols = mock.state.collections["experiments"]
        cols[a]["_reactions"] = Any[Dict{String, Any}(
            "title" => "Suzuki coupling", "conditions_notes" => "80 C", "atmosphere" => "N2",
            "reaction_key" => key,
            "components" => Any[
                Dict{String, Any}("role" => "reactant", "name" => "bromobenzene",
                    "smiles" => "Brc1ccccc1", "inchi_key" => "QARVLSVVCXYDNA-UHFFFAOYSA-N",
                    "compound_id" => 101),
                Dict{String, Any}("role" => "catalyst", "name" => "Pd(PPh3)4",
                    "molecular_formula" => "C72H60P4Pd", "item_id" => 202),
            ])]
        cols[b]["_reactions"] = Any[Dict{String, Any}(
            "title" => "Fischer esterification",
            "components" => Any[
                Dict{String, Any}("role" => "solvent", "name" => "ethanol", "smiles" => "CCO",
                    "inchi_key" => "LFQSCWFLJHTTHZ-UHFFFAOYSA-N"),
            ])]
        rx(; kw...) = sort([e["id"] for e in search_experiments(query="s610 rx"; limit=100, kw...)])

        @test rx() == sort([a, b, c])
        @test rx(reaction_q="pd(pph3)4") == [a]
        @test rx(reaction_q="esterification") == [b]
        @test rx(reaction_structure="c1ccccc1") == [a]
        @test rx(reaction_structure="c1ccccc1", reaction_role=:catalyst) == Int[]
        @test rx(reaction_structure="LFQSCWFLJHTTHZ-XXXXXXXXXX-N") == [b]
        @test rx(reaction_structure="LFQSCWFLJHTTHZ-XXXXXXXXXX-N", reaction_exact=true) == Int[]
        @test rx(reaction_compound=101) == [a]
        @test rx(reaction_compound=101, reaction_role=:reactant) == [a]
        @test rx(reaction_item=202, reaction_role=:solvent) == Int[]
        @test rx(reaction_key=key) == [a]
        @test rx(reaction_role=:solvent) == sort([a, b, c])  # role alone does not filter
    end

    @testset "reaction filters on reactions made with create_reaction" begin
        e = create_experiment(title="s610 live ZIF-8")
        other = create_experiment(title="s610 live blank")
        rid = create_reaction(:experiments, e; title="ZIF-8 synthesis",
            components=[
                reaction_component(role=:reactant, name="zinc nitrate hexahydrate"),
                reaction_component(role=:reactant, name="2-methylimidazole", smiles="Cc1ncc[nH]1"),
                reaction_component(role=:solvent, name="methanol", smiles="CO"),
            ])
        ids(; kw...) = sort([x["id"] for x in search_experiments(query="s610 live"; limit=100, kw...)])
        @test ids(reaction_q="methylimidazole") == [e]
        @test ids(reaction_structure="ncc", reaction_role=:reactant) == [e]
        @test ids(reaction_structure="ncc", reaction_role=:solvent) == Int[]
        delete_reaction(:experiments, e, rid)
        @test ids(reaction_q="methylimidazole") == Int[]
        @test ids() == sort([e, other])
    end
end
