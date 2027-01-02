@testset "Configuration" begin
    cfg = ElabFTW._elabftw_config
    good = (url="https://lab.example.com", api_key="key-123")
    configure(; kw...) = configure_elabftw(; good..., cache_dir=mktempdir(), kw...)
    state() = [getfield(cfg, f) for f in fieldnames(typeof(cfg))]

    with_config() do
        @testset "The API key only goes to https or to this machine" begin
            for (url, want) in ("https://lab.example.com/" => "https://lab.example.com",
                                " https://lab.example.com:8443// " => "https://lab.example.com:8443",
                                "HTTPS://Lab.Example.com:443/Elab" => "https://lab.example.com/Elab",
                                "http://localhost:8080" => "http://localhost:8080",
                                "http://127.0.0.1:80" => "http://127.0.0.1",
                                "http://[::1]:8080" => "http://[::1]:8080")
                configure(; url=url)
                @test cfg.url == want
            end
            configure(; url="http://lab.example.com", allow_http=true)
            @test cfg.url == "http://lab.example.com"

            before = state()
            for url in ("http://lab.example.com", "http://localhost.example.com", "lab.example.com", "",
                        "http://127.0.0.1.example.com", "http://127.0.0.1@example.com",
                        "https://example.com/api/v2/experiments/7?view=1", "https://example.com#x",
                        "http://localhost:80@example.com", "https://user:pw@example.com", "ftp://lab.example.com")
                @test_throws ArgumentError configure(; url=url)
            end
            a_file = tempname(); write(a_file, "x")
            @test caught(() -> configure(; cache_dir=a_file)) isa Exception      # no folder can be made there
            for bad in ((cache_dir="",), (url="https://example.com/key-123",), (timeout=Inf,), (retry_base_delay=-1,), (retry_base_delay=NaN,), (max_retries=-1,), (api_key="",), (api_key=" \n",), (timeout=0,), (connect_timeout=0,), (timeout=-1,))
                @test_throws ArgumentError configure(; bad...)
            end
            @test state() == before                       # a rejected call changes nothing
        end

        @testset "A relative cache folder stays where it was after a cd" begin
            here, there = realpath(mktempdir()), mktempdir()
            cd(() -> configure(; cache_dir="cache"), here)
            @test cd(() -> cfg.cache_dir, there) == joinpath(here, "cache")
        end

        @testset "Settings are stored, and defaults are safe" begin
            dir = joinpath(mktempdir(), "new", "cache")
            configure_elabftw(; good..., api_key=" key-456\n", cache_dir=dir, max_retries=7,
                              retry_base_delay=2, readonly=true, connect_timeout=4, timeout=5)
            @test state() == [good.url, "key-456", true, dir, 7, 2.0, true, 4.0, 5.0]
            @test isdir(dir)
            configure()
            @test (cfg.max_retries, cfg.retry_base_delay, cfg.readonly) == (3, 0.5, false)
            @test (cfg.connect_timeout, cfg.timeout) == (30, 300)
            @test ElabFTW._default_cache_dir() == joinpath(homedir(), ".cache", "elabftw")
        end

        @testset "Read-only mode from the environment" begin
            # Anything that is not clearly "no" counts as yes, typos included
            for (v, want) in ("1" => true, "true" => true, "yse" => true, "0" => false, "No" => false,
                              " off " => false, "FALSE" => false, "" => false)
                withenv(configure, "ELABFTW_READONLY" => v)
                @test cfg.readonly == want
            end
        end

        @testset "Loading the package with the settings in the environment" begin
            code = "using ElabFTW; c = ElabFTW._elabftw_config; print(elabftw_enabled(), ' ', c.readonly, ' ', c.cache_dir)"
            function load(url, key, home)
                io = IOBuffer()
                cmd = addenv(`$(Base.julia_cmd()) --project=$(Base.active_project()) -e $code`,
                             "ELABFTW_URL" => url, "ELABFTW_API_KEY" => key, "ELABFTW_READONLY" => "1",
                             "HOME" => home, "USERPROFILE" => home, "JULIA_DEPOT_PATH" => join(DEPOT_PATH, Sys.iswindows() ? ';' : ':'))
                run(pipeline(cmd; stdout=io, stderr=io))
                return String(take!(io))
            end
            home = mktempdir()
            a_file = tempname(); write(a_file, "x")
            normal, swapped, no_home = asyncmap(a -> load(a...), [("https://example.com", "secret-key", home),
                ("secret-key", "secret-key", home), ("https://example.com", "secret-key", a_file)])
            @test endswith(normal, "\ntrue true $(joinpath(home, ".cache", "elabftw"))") && !occursin("secret-key", normal)
            # A mistake must not stop the package from loading, nor put the key into a log
            for out in (swapped, no_home)
                @test occursin("not configured", out) && occursin(r"\nfalse (true|false) $", out)
                @test !occursin("secret-key", out)
            end
        end

        @testset "The key is never shown" begin
            configure()
            @test !occursin("key-123", sprint(show, cfg))
            @test !occursin("key-123", sprint(show, MIME"text/plain"(), cfg))
            @test !occursin("key-123", repr([cfg]))
        end

        @testset "Switching off and on" begin
            disable_elabftw()
            @test !elabftw_enabled()
            enable_elabftw()
            @test elabftw_enabled()
            disable_elabftw()
            cfg.url = nothing
            @test_throws NotConfiguredError enable_elabftw()
            @test !elabftw_enabled()
        end
    end
end
