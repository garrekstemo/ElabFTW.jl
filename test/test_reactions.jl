@testset "Reaction components" begin
    c = reaction_component(role=:catalyst, name="Pd(PPh3)4", compound_id=3, planned_value=0.05)
    key = pop!(c, "component_key")
    @test c == Dict("role" => "catalyst", "name" => "Pd(PPh3)4", "compound_id" => 3, "planned_value" => 0.05)
    # Random version-4 UUIDs (RFC 4122)
    keys = [reaction_component(role="reagent", name="x")["component_key"] for _ in 1:200]
    @test allunique([keys; key])
    @test all(contains(r"^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$"), [keys; key])
    @test reaction_component(role="solvent", name="x", component_key="k1")["component_key"] == "k1"
    @test !haskey(reaction_component(role="solvent", name="x", component_key=nothing), "component_key")
    for role in REACTION_ROLES
        @test reaction_component(role=role, name="x")["role"] == role
    end
    @test_throws ArgumentError reaction_component(role="oxidant", name="H2O2")
    @test_throws ArgumentError reaction_component(role=:Reactant, name="x")
    @test caught(() -> create_reaction(:items, 7; title="R", components=["water"])) isa ArgumentError
end

# The server takes a missing basis for "mass" and then refuses any other unit.
@testset "The basis of a quantity follows from its unit" begin
    for (unit, basis) in ("g" => "mass", "mg" => "mass", "mL" => "volume", "uL" => "volume", "mol" => "amount",
                          "mmol" => "amount", "eq" => "equivalents")
        c = reaction_component(role=:reactant, name="x", planned_unit=unit)
        @test c["planned_basis"] == basis && !haskey(c, "actual_basis")
    end
    c = reaction_component(role=:reactant, name="x", planned_unit="mmol", actual_unit="mg", planned_basis="mine")
    @test c["planned_basis"] == "mine" && c["actual_basis"] == "mass"
    @test !haskey(reaction_component(role=:reactant, name="x", planned_unit="drops"), "planned_basis")
    # Also for components written by hand
    sent(call) = JSON.parse(String(last(with_answers(call, canned_answer))[end].body))["components"]
    by_hand = [Dict("role" => "solvent", "planned_unit" => "mL"), Dict(:role => "solvent", :planned_unit => "mL"),
               (role="solvent", planned_unit="mL"), Dict{Any, Any}("name" => "no role", "planned_unit" => "mL"),
               Dict(:role => :solvent, :planned_unit => :mL),
               Dict("role" => "solvent", "planned_unit" => "mL", "planned_basis" => nothing)]    # as the server sends it
    before = deepcopy(by_hand)
    for call in (() -> create_reaction(:items, 7; title="R", components=by_hand),
                 () -> update_reaction(:items, 7, 3; version=1, components=by_hand),
                 () -> calculate_reaction(:items, 7; components=by_hand))
        @test [c["planned_basis"] for c in sent(call)] == fill("volume", 6)
        @test by_hand == before                              # the caller's own components are left as they are
    end
end

@testset "A reaction changed by someone else is not overwritten" begin
    # The server refuses a stale version with 400. The client must neither repeat
    # the request nor fetch the newer version behind the caller's back.
    stale = (method, target) -> method == "PATCH" ? HTTP.Response(400, "version mismatch") : canned_answer(method, target)
    result, reqs = with_answers(() -> update_reaction(:items, 7, 3; version=1, title="x"), stale)
    @test result isa ClientError && occursin("version mismatch", sprint(showerror, result))
    @test method_path.(reqs) == ["PATCH /items/7/reactions/3"]
end
