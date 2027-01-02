@testset "HTTP layer" begin
    cfg = ElabFTW._elabftw_config
    id = create_experiment(title="http")
    get_it() = get_experiment(id)
    update_it() = update_experiment(id; title="changed")
    this(method, rest) = rest == ["experiments", string(id)]

    @testset "Each error status has its own type, which names the address" begin
        for (status, T) in (400 => ClientError, 401 => AuthError, 403 => PermissionError, 404 => NotFoundError,
                            422 => ClientError, 429 => RateLimitError, 500 => ServerError, 503 => ServerError)
            e = with_config(max_retries=0) do
                with_failures(() -> caught(get_it), this, status)
            end
            @test e isa T && e isa HTTPError
            @test e.url == "$(cfg.url)/api/v2/experiments/$id"
            text = sprint(showerror, e)
            @test occursin(string(status), text) && occursin(e.url, text)
            # The server's own explanation is passed on
            T in (ClientError, ServerError) && @test e.status == status && occursin("injected", text)
        end
        for e in (NotConfiguredError(), ReadOnlyError("POST", "u"), ParseError("m"), ChecksumError("m"), NetworkError("m", nothing))
            @test e isa ElabFTWError && !(e isa HTTPError)
        end
    end

    @testset "What is repeated, and when" begin
        with_config(max_retries=2, retry_base_delay=0.0) do
            tries(f, statuses...; kw...) = length(requests_during(() -> with_failures(f, this, statuses...; kw...)))
            @test tries(get_it, 500, 503) == 3                         # and the third try succeeds
            @test tries(() -> caught(get_it), 500, 500, 500, 500) == 3
            @test tries(() -> caught(get_it), 422, 422) == 1           # the request itself is wrong
            # A file is sent again in full
            exp = create_experiment(title="retry"); path = tempname(); write(path, "0123456789")
            with_failures(() -> upload_to_experiment(exp, path), (m, r) -> "uploads" in r, 429, 429)
            @test read(download_experiment_upload(exp, list_experiment_uploads(exp)[1]["id"]), String) == "0123456789"
            for (send, name) in ((() -> upload_to_experiment(exp, path; group_id=3), "uploads"), (() -> import_file(path), "import"))
                sent = Bool[]
                caught(() -> with_hook(send, (m, r, req) -> name in r && m == "POST" ?
                    (push!(sent, occursin("0123456789", String(copy(req.body)))); HTTP.Response(429, ["Retry-After" => "0"], "")) : nothing))
                @test sent == [true, true, true]
            end
            # 429 means the request was not processed, so a write is repeated too
            create_it() = with_failures(() -> create_experiment(title="x"), (m, r) -> m == "POST", 429, 429)
            @test length(requests_during(create_it)) == 3
            @test tries(update_it, 429, 429) == 3
            @test get_it()["title"] == "changed"
            e = with_failures(() -> caught(get_it), this, 429, 429, 429; headers=["Retry-After" => "0"])
            @test e isa RateLimitError && e.retry_after == 0
            @test occursin("Retry-After=0", sprint(showerror, e))
        end
        # The wait doubles, unless the server names one. A date instead of seconds is not understood.
        wait(attempt, status, after...) = ElabFTW._retry_delay(0.5, attempt,
            HTTP.Response(status, ["Retry-After" => a for a in after], ""), status)
        @test [wait(i, 503) for i in 1:4] == [0.5, 1, 2, 4]
        @test wait(3, 429) == 2 && wait(3, 429, "7") == 7 && wait(1, 503, "7") == 0.5
        @test wait(1, 429, "Wed, 21 Oct 2026 07:28:00 GMT") == 0.5 && wait(1, 429, "-5") == 0
        # A very long wait is reported instead of slept through
        @test @elapsed(@test(with_failures(() -> caught(get_it), this, 429;
            headers=["Retry-After" => "3600"]).retry_after == 3600)) < 30
    end

    @testset "A redirect is an error and the key stays here" begin
        other = start_mock_server()
        to_other = (method, rest, req) -> endswith(HTTP.header(req, "Host"), ":$(other.port)") ? nothing :
            HTTP.Response(302, ["Location" => "http://127.0.0.1:$(other.port)/api/v2/info"], "")
        for f in (get_it, update_it, () -> delete_experiment(id))
            reqs = requests_during() do
                e = with_hook(() -> caught(f), to_other)
                @test e isa ClientError && e.status == 302 && occursin("redirect", sprint(showerror, e))
            end
            @test length(reqs) == 1
        end
        close(other.server)
    end

    @testset "Broken connections" begin
        ok = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n"
        replies = ("nothing" => "", "half a status line" => "HTTP/1.", "not HTTP" => "\x00\x01\x02 hello\r\n\r\n",
                   "cut off in the headers" => ok, "cut off in the body" => ok * "Content-Length: 500\r\n\r\n{\"id\": 1,",
                   "cut off between chunks" => ok * "Transfer-Encoding: chunked\r\n\r\n9\r\n{\"id\": 1,\r\n")
        f = joinpath(mktempdir(), "a.txt"); write(f, "a")
        for (what, bytes) in replies
            e, n = with_raw_server(get_it, bytes)
            @test e isa NetworkError
            @test !occursin("may still have been applied", sprint(showerror, e))
            for write in (() -> create_experiment(title="x"), update_it, () -> delete_experiment(id),
                          () -> upload_to_experiment(id, f), () -> import_file(f))
                e, n = with_raw_server(write, bytes)
                @test n == 1                                # never sent twice
                @test e isa NetworkError && occursin("may still have been applied", sprint(showerror, e))
                @test !occursin(cfg.api_key, sprint(showerror, e))
            end
        end
        # A download that breaks off leaves no file, and keeps one that was there
        dest = joinpath(mktempdir(), "export.eln")
        write(dest, "old")
        e, _ = with_raw_server(() -> download_export(:items, 1, dest), ok * "Content-Length: 500\r\n\r\nhalf")
        @test e isa NetworkError
        @test readdir(dirname(dest)) == ["export.eln"] && read(dest, String) == "old"
        # Nobody is listening: nothing was sent, so nothing can have been applied
        e = with_config(() -> caught(update_it); url="http://127.0.0.1:1")
        @test e isa NetworkError && !occursin("may still", sprint(showerror, e))
        # HTTP.jl's own errors hold the request with its headers; the key must not come along
        cut = with_raw_server(get_it, "")[1]
        for err in (e, cut)
            @test err isa NetworkError && !occursin("mock-api-key", sprint(show, err) * sprint(showerror, err) * sprint(dump, err))
        end
    end

    @testset "A server that stops answering" begin
        slow = (method, rest, req) -> (sleep(3); nothing)
        with_config(timeout=1.0) do
            for f in (get_it, update_it)
                reqs = requests_during(() -> @test(with_hook(() -> caught(f), slow) isa NetworkError))
                @test length(reqs) == 1
            end
        end
        sleep(2.5)                                          # let the mock finish
    end

    @testset "An answer that is no object or list is not passed on" begin
        for body in ("null", "3", "\"text\"", "true", "NaN", "[1", "")
            hook = (method, rest, req) -> HTTP.Response(200, body)
            @test with_hook(() -> caught(get_it), hook) isa ParseError
        end
    end

    @testset "An error message never contains the key" begin
        echo = (method, rest, req) -> HTTP.Response(400, "got Authorization: " * HTTP.header(req, "Authorization"))
        @test sprint(showerror, with_hook(() -> caught(get_it), echo)) |> t -> occursin("***", t) && !occursin(cfg.api_key, t)
        for answer in (key -> HTTP.Response(302, ["Location" => "https://login.example/?k=" * key], ""),
                       key -> HTTP.Response(200, "got " * key), key -> HTTP.Response(500, "got " * key))
            e = with_config(() -> with_hook(() -> caught(update_it), (_, _, _) -> answer(cfg.api_key)); max_retries=0)
            @test e isa ElabFTWError && !occursin(cfg.api_key, sprint(showerror, e) * sprint(show, e))
        end
        # Logging an error prints its cause as well
        leak = ElabFTW._network_error(ErrorException("Authorization: " * cfg.api_key), "GET")
        @test !occursin(cfg.api_key, sprint(show, leak)) && !occursin(cfg.api_key, sprint(showerror, leak))
        # HTTP.jl puts parts of the request in some of its messages
        e = ElabFTW._network_error(ErrorException("sent: Authorization: $(cfg.api_key)"), "GET")
        @test sprint(showerror, e) == "eLabFTW network error: sent: Authorization: ***"
    end

    @testset "Headers" begin
        empty!(LOG)
        get_it(); update_it()
        # eLabFTW expects the bare key, without "Bearer"
        @test all(r -> r.auth == cfg.api_key && r.accept == "application/json", LOG)
        @test [r.content_type for r in LOG] == ["", "application/json"]
    end

    @testset "Text survives the round trip" begin
        for text in ("ZIF-62 ガラス µW °C 😀", "a\"b\\c\n\t\r<b>&amp;</b>", "\u2028\0\x1f", "x"^5_000_000)
            other = create_experiment(title="t", body=text, metadata=Dict("k" => text))
            e = get_experiment(other)
            @test e["body"] == text
            @test JSON.parse(e["metadata"])["k"] == text
            delete_experiment(other)
        end
    end

    @testset "Requests at the same time do not mix" begin
        shuffled = (method, rest, req) -> (sleep(0.05 * rand()); nothing)
        ids = with_hook(shuffled) do
            asyncmap(i -> create_experiment(title="parallel $i"), 1:40; ntasks=20)
        end
        titles = with_hook(shuffled) do
            asyncmap(i -> get_experiment(i)["title"], ids; ntasks=20)
        end
        @test allunique(ids) && titles == ["parallel $i" for i in 1:40]
        foreach(delete_experiment, ids)
    end

    @testset "A request that is only queued has no result" begin
        queued = (_, _, _) -> HTTP.Response(202, ["Location" => "/api/v2/jobs/42"], "[]")
        for f in (get_it, update_it, () -> delete_experiment(id), () -> create_experiment(title="x"), () -> tag_experiment(id, "x"))
            @test with_hook(() -> caught(f), queued) isa ParseError
        end
    end

    @testset "The ID of a new entry is read or refused, never guessed" begin
        parse_id(loc, body="") = ElabFTW._parse_id_from_response(
            HTTP.Response(201, isnothing(loc) ? [] : ["Location" => loc], body))
        for loc in ("/api/v2/items/42", "https://x.org/api/v2/items/42/", "/api/v2/items/42?a=7", "/api/v2/items/42#7")
            @test parse_id(loc) == 42
        end
        @test parse_id(nothing, "{\"id\": 42}") == parse_id(nothing, "{\"id\": \"42\"}") == 42
        for loc in ("/api/v2/items/", "/api/v2/items/4x", "/api/v2/items/x42", "/api/v2/items/42/tags", "42", "/jobs/42",
                    "https://x.org/queue/42", "/jobs/42?for=/api/v2/items/42", "/api/v2/items/" * "9"^30)
            @test_throws ParseError parse_id(loc)
        end
        for body in ("", "{}", "[]", "[42]", "{\"id\": null}", "{\"id\": \"x\"}", "{\"id\": 4.5}", "{\"id\": true}", "<html>")
            @test_throws ParseError parse_id(nothing, body)
        end
    end

    @testset "elabftw_http" begin
        @test elabftw_http("GET", "/api/v2/experiments/$id").status == 200
        reqs = requests_during(() -> @test_throws(ArgumentError, elabftw_http("OPTIONS", "/api/v2/info")))
        @test isempty(reqs)
        # A Dict is always sent in the same order; a Vector keeps its own
        @test ElabFTW._encode_query(Dict("b" => 1, "a" => "x&y=é", "c" => 3)) == "a=x%26y%3D%C3%A9&b=1&c=3"
        @test ElabFTW._encode_query(["b" => 1, "a" => 2, "b" => 3]) == "b=1&a=2&b=3"
    end
    delete_experiment(id)
end
