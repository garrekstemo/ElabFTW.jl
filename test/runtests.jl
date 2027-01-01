# Loading ElabFTW connects to the server named in the environment. Tests must
# only ever talk to the mock, so forget that server first.
foreach(k -> delete!(ENV, k), ("ELABFTW_URL", "ELABFTW_API_KEY", "ELABFTW_READONLY"))

using Test
using ElabFTW
import HTTP, JSON, Sockets, Dates
using Aqua

include("mock_server.jl")

# `Pkg.test(test_args=["reactions"])` runs only the named new-feature test files.
const RUN_ALL = isempty(ARGS)
want(name) = RUN_ALL || name in ARGS
maybe_include(name) = want(name) && isfile(joinpath(@__DIR__, "test_$(name).jl")) && include("test_$(name).jl")

@testset "ElabFTW.jl" begin

    if RUN_ALL
        @testset "Code quality (Aqua.jl)" begin
            Aqua.test_all(ElabFTW; deps_compat=(check_extras=false,))
        end
        # Pure tests (no HTTP server needed)
        include("test_pure.jl")
        include("test_printing.jl")
    end

    # Start mock HTTP server (global so test files can queue failures on it)
    global mock = start_mock_server()
    cache_dir = mktempdir()
    configure_elabftw(
        url = "http://127.0.0.1:$(mock.port)",
        api_key = "mock-api-key",
        cache_dir = cache_dir
    )

    try
        if RUN_ALL
            include("test_provenance.jl")
            include("test_experiments.jl")
            include("test_pull.jl")
            include("test_items.jl")
            include("test_comments.jl")
            include("test_templates.jl")
            include("test_team.jl")
            include("test_events.jl")
            include("test_compounds.jl")
            include("test_storage.jl")
            include("test_revisions.jl")
            include("test_actions.jl")
            include("test_utility.jl")
            include("test_batch.jl")
            include("test_errors.jl")
            include("test_safety.jl")
        end
        # Safety tests can also be run on their own: test_args=["safety"]
        RUN_ALL || maybe_include("safety")
        # eLabFTW 6.1.0 surface
        for name in ("reactions", "groups", "ghs", "recurrences", "search_610", "entity_610")
            maybe_include(name)
        end
    finally
        stop_mock_server(mock.server)
        rm(cache_dir; recursive=true, force=true)
    end
end
