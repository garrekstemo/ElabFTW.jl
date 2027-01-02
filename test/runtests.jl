# Loading ElabFTW connects to the server named in the environment. Tests must
# only ever talk to the mock, so forget that server first.
foreach(k -> delete!(ENV, k), ("ELABFTW_URL", "ELABFTW_API_KEY", "ELABFTW_READONLY"))

using Test
using ElabFTW
import HTTP, JSON, Sockets, Dates
using Aqua

# log_to_elab leaves a marker file next to the running script. Tests that need
# one use `as_script`; the others must not leave one here.
Base.PROGRAM_FILE = ""

include("mock_server.jl")
include("endpoints.jl")

# All tests, or the named ones: `Pkg.test(test_args=["http", "pull"])`
const ALL = ["config", "endpoints", "http", "files", "checks", "batch", "compounds", "reactions",
             "log_to_elab", "pull", "printing"]
const WANTED = isempty(ARGS) ? ALL : ARGS

# The tests check the messages that matter; printing the others hides failures.
Base.CoreLogging.global_logger(Base.CoreLogging.SimpleLogger(stderr, Base.CoreLogging.Error))

@testset "ElabFTW.jl" begin
    isempty(ARGS) && @testset "Code quality (Aqua.jl)" begin
        Aqua.test_all(ElabFTW; deps_compat=(check_extras=false,))
    end
    global mock = start_mock_server()
    configure_elabftw(url="http://127.0.0.1:$(mock.port)", api_key="mock-api-key",
                      cache_dir=mktempdir(), retry_base_delay=0.01)
    try
        foreach(name -> include("test_$name.jl"), WANTED)
    finally
        close(mock.server)
    end
end
