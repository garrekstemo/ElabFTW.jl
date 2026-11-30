@testset "Reactions" begin
    zif_components() = [
        reaction_component(role="reactant", name="Zinc nitrate hexahydrate",
            molecular_weight=297.49, planned_value=0.595, planned_unit="g", planned_basis="mass"),
        reaction_component(role=:reactant, name="2-Methylimidazole", smiles="Cc1ncc[nH]1",
            molecular_weight=82.10, planned_value=8, planned_unit="eq", planned_basis="equivalents"),
        reaction_component(role="solvent", name="Methanol", smiles="CO",
            planned_value=40, planned_unit="mL", planned_basis="volume"),
        reaction_component(role="product", name="ZIF-8", molecular_weight=227.6,
            actual_value=0.38, actual_unit="g", actual_basis="mass"),
    ]

    @testset "reaction_component" begin
        c = reaction_component(role="catalyst", name="Pd(PPh3)4", compound_id=3, planned_value=0.05)
        @test c["role"] == "catalyst"
        @test c["name"] == "Pd(PPh3)4"
        @test c["compound_id"] == 3
        @test c["planned_value"] == 0.05
        @test occursin(r"^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$", c["component_key"])
        @test reaction_component(role="reagent", name="x")["component_key"] != c["component_key"]
        @test reaction_component(role="solvent", name="x", component_key="k1")["component_key"] == "k1"
        @test !haskey(reaction_component(role="solvent", name="x", component_key=nothing), "component_key")
        @test reaction_component(role=:product, name="y")["role"] == "product"
        @test_throws ArgumentError reaction_component(role="oxidant", name="H2O2")
        @test_throws ArgumentError reaction_component(role=:Reactant, name="x")
        @test REACTION_ROLES == ("reactant", "reagent", "catalyst", "solvent", "product")
    end

    @testset "CRUD round trip on experiments" begin
        exp_id = create_experiment(title="ZIF-8 synthesis")
        @test list_reactions(:experiments, exp_id) == []

        comps = zif_components()
        zn_key = comps[1]["component_key"]
        rid = create_reaction(:experiments, exp_id; title="ZIF-8 room-temperature synthesis",
            components=comps, reference_component_key=zn_key,
            yield_basis_component_key=comps[4]["component_key"],
            temperature_c=25, duration_s=86400, atmosphere="air")
        @test rid isa Int

        r = get_reaction(:experiments, exp_id, rid)
        @test r["id"] == rid
        @test r["version"] == 1
        @test r["title"] == "ZIF-8 room-temperature synthesis"
        @test r["temperature_c"] == "25"
        @test r["atmosphere"] == "air"
        @test length(r["components"]) == 4
        @test [c["role"] for c in r["components"]] == ["reactant", "reactant", "solvent", "product"]
        @test r["components"][1]["component_key"] == zn_key
        @test r["components"][2]["planned"]["amount_mol"] ≈ 0.016 rtol=1e-3
        @test r["reaction_smiles"] == "Cc1ncc[nH]1>CO>"

        rs = list_reactions(:experiments, exp_id)
        @test length(rs) == 1 && rs[1]["id"] == rid

        r2 = update_reaction(:experiments, exp_id, rid; version=r["version"],
            conditions_notes="White precipitate after 1 h")
        @test r2 isa AbstractDict
        @test r2["version"] == 2
        @test r2["conditions_notes"] == "White precipitate after 1 h"
        @test r2["title"] == r["title"]                 # omitted fields retained
        @test length(r2["components"]) == 4

        delete_reaction(:experiments, exp_id, rid)
        @test list_reactions(:experiments, exp_id) == []
        @test_throws NotFoundError get_reaction(:experiments, exp_id, rid)

        # Soft delete keeps the revision snapshots.
        hist = list_reactions(:experiments, exp_id; history_of=rid)
        @test length(hist) == 2
        @test [h["version"] for h in hist] == [1, 2]
        @test all(h -> !haskey(h, "preview_png"), hist)

        delete_experiment(exp_id)
    end

    @testset "Optimistic locking" begin
        exp_id = create_experiment(title="Locking")
        rid = create_reaction(:experiments, exp_id; title="v1")
        update_reaction(:experiments, exp_id, rid; version=1, title="v2")
        # Stale version is rejected.
        err = try
            update_reaction(:experiments, exp_id, rid; version=1, title="stale")
            nothing
        catch e
            e
        end
        @test err isa ClientError
        @test err.status == 400
        @test get_reaction(:experiments, exp_id, rid)["title"] == "v2"

        # Omitted version is fetched first.
        r = update_reaction(:experiments, exp_id, rid; title="v3")
        @test r["version"] == 3
        @test r["title"] == "v3"
        @test length(list_reactions(:experiments, exp_id; history_of=rid)) == 3
        delete_experiment(exp_id)
    end

    @testset "components replace the list atomically" begin
        exp_id = create_experiment(title="Replace components")
        rid = create_reaction(:experiments, exp_id; title="ZIF-8", components=zif_components())
        r = get_reaction(:experiments, exp_id, rid)
        kept = r["components"][1]
        r2 = update_reaction(:experiments, exp_id, rid; version=r["version"],
            components=[kept, reaction_component(role="reagent", name="Triethylamine")])
        @test length(r2["components"]) == 2
        @test r2["components"][1]["component_key"] == kept["component_key"]
        @test r2["components"][2]["name"] == "Triethylamine"
        # Updating another field leaves the components alone.
        r3 = update_reaction(:experiments, exp_id, rid; atmosphere="N2")
        @test length(r3["components"]) == 2
        @test_throws ArgumentError update_reaction(:experiments, exp_id, rid;
            components=[Dict("role" => "oxidant", "name" => "x")])
        @test_throws ArgumentError create_reaction(:experiments, exp_id; title="bad",
            components=[Dict("role" => "oxidant", "name" => "x")])
        delete_experiment(exp_id)
    end

    @testset "calculate does not persist" begin
        exp_id = create_experiment(title="Calculate")
        comps = zif_components()
        calc = calculate_reaction(:experiments, exp_id; components=comps,
            reference_component_key=comps[1]["component_key"],
            yield_basis_component_key=comps[4]["component_key"])
        @test calc isa AbstractDict
        cs = calc["components"]
        @test length(cs) == 4
        @test cs[1]["planned"]["amount_mol"] ≈ 0.002 rtol=1e-3
        @test cs[1]["planned"]["equivalents"] ≈ 1.0
        @test cs[2]["planned"]["amount_mol"] ≈ 0.016 rtol=1e-3
        @test cs[2]["planned"]["mass_g"] ≈ 1.3136 rtol=1e-3
        @test cs[4]["actual"]["theoretical_amount_mol"] ≈ 0.002 rtol=1e-3
        @test cs[4]["actual"]["yield_percent"] ≈ 83.5 rtol=1e-2
        @test isnothing(cs[3]["planned"]["amount_mol"])   # no density/MW for methanol
        @test list_reactions(:experiments, exp_id) == []
        @test isempty(list_reactions(:experiments, exp_id; history_of=1))
        delete_experiment(exp_id)
    end

    @testset "preview download" begin
        exp_id = create_experiment(title="Preview")
        png = UInt8[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x01]
        b64 = "iVBORw0KGgoAAQ=="                          # base64 of `png`
        with = create_reaction(:experiments, exp_id; title="with preview", preview_png=b64)
        without = create_reaction(:experiments, exp_id; title="no preview")
        dir = mktempdir()
        path = joinpath(dir, "sub", "scheme.png")
        @test download_reaction_preview(:experiments, exp_id, with, path) == path
        @test read(path) == png
        @test_throws NotFoundError download_reaction_preview(:experiments, exp_id, without,
            joinpath(dir, "none.png"))
        @test !isfile(joinpath(dir, "none.png"))
        rm(dir; recursive=true)
        delete_experiment(exp_id)
    end

    @testset "works on items" begin
        item_id = create_item(title="ZIF-8 batch 12")
        rid = create_reaction(:items, item_id; title="Batch synthesis", components=zif_components())
        @test length(list_reactions(:items, item_id)) == 1
        r = update_reaction(:items, item_id, rid; duration_s=3600)
        @test r["duration_s"] == "3600"
        @test r["version"] == 2
        calc = calculate_reaction(:items, item_id; components=zif_components())
        @test length(calc["components"]) == 4
        delete_reaction(:items, item_id, rid)
        @test isempty(list_reactions(:items, item_id))
        delete_item(item_id)
    end

    @testset "Error paths" begin
        @test_throws ArgumentError list_reactions(:compounds, 1)
        @test_throws ArgumentError get_reaction(:experiment, 1, 1)
        @test_throws NotFoundError list_reactions(:experiments, 999999)
        exp_id = create_experiment(title="Errors")
        @test_throws NotFoundError get_reaction(:experiments, exp_id, 999999)
        @test_throws NotFoundError delete_reaction(:experiments, exp_id, 999999)
        @test_throws NotFoundError update_reaction(:experiments, exp_id, 999999; title="x")
        delete_experiment(exp_id)
    end
    @testset "quantity basis inferred from unit (live server rule)" begin
        c = reaction_component(role=:solvent, name="methanol", planned_value=20, planned_unit="mL")
        @test c["planned_basis"] == "volume"
        @test !haskey(c, "actual_basis")
        @test reaction_component(role=:reactant, name="x", planned_unit="mmol", actual_unit="mg",
                                 planned_basis="amount")["actual_basis"] == "mass"
        e = create_experiment(title="basis inference")
        # Raw dicts and NamedTuples get the basis filled in too
        rid = create_reaction(:experiments, e; title="r",
            components=[Dict("role" => "solvent", "name" => "MeOH", "planned_value" => 5, "planned_unit" => "mL"),
                        (role="reactant", name="Zn", planned_value=1, planned_unit="mmol")])
        comps = get_reaction(:experiments, e, rid)["components"]
        @test Set(c["planned_basis"] for c in comps) == Set(["volume", "amount"])
        # An explicit basis that contradicts the unit is still rejected by the server
        @test_throws ElabFTW.ClientError create_reaction(:experiments, e; title="bad",
            components=[reaction_component(role=:solvent, name="MeOH", planned_unit="mL", planned_basis="mass")])
    end
end
