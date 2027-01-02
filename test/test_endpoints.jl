# Checks run on every row of endpoints.jl. The mock's routes are bypassed: a
# hook answers each request with a fixed reply, or with the bad one under test.

# The result of a call follows from its last request: a listing or record as the
# server sent it, the ID of a new entry, or nothing.
function returned_as_expected(result, r)
    method, path = r.method, first(split(r.target, "?"))
    sent = canned_answer(method, r.target)
    occursin("/containers", path) && method == "GET" && result == 98 && return true   # from create_container
    occursin("limit=100", r.target) && return result == []                            # a batch with no match
    method == "DELETE" && return isnothing(result) || result isa HTTP.Response
    result isa HTTP.Response && return true                                           # elabftw_http
    if method == "POST"
        new = occursin(r"(/tags|_links/\d+|/favtags)$", path) ? nothing : 99
        return result == new || result == 99 && occursin("/experiments/99/", path)    # created, then tagged
    end
    endswith(path, "/users/me") && return isnothing(result)
    occursin("format=", r.target) &&
        return (result isa String ? read(result) : result) == Vector{UInt8}(String(sent.body))
    endswith(path, "/compounds/99") && return result == 99                            # a check after the import
    occursin("/uploads", path) && result isa NamedTuple && return isempty(result.files)
    # These give nothing back; every other PATCH gives the record
    method == "PATCH" && occursin(NO_RECORD, path * String(copy(r.body))) && return isnothing(result)
    return result == JSON.parse(String(sent.body))
end

const NO_RECORD = Regex("/event/\\d+\\{|updateowner|/steps/|/tags/|/comments/|/storage_units/|" *
    "/(experiments|items)(_templates|_types)?/\\d+\\{(?!\"action\")|/containers/\\d+\\{(?!.*destroy)")

@testset "Every function that talks to eLabFTW" begin
    cfg = ElabFTW._elabftw_config
    saved = (cfg.max_retries, cfg.retry_base_delay, cfg.cache_dir)
    cfg.max_retries, cfg.retry_base_delay = 2, 0.0
    # Rows without the dry-run listings that find nothing and then stop
    writing = [f => w for (f, w) in ENDPOINTS if any(r -> !startswith(r isa Pair ? r.first : r, "GET"), w)]
    fresh() = (cfg.cache_dir = mktempdir())        # so that no download is answered from the cache
    label(w) = w[1] isa Pair ? w[1].first : w[1]

    try
        @testset "sends exactly these requests" begin
            for (f, want) in ENDPOINTS
                fresh()
                result, got = with_answers(f, canned_answer)
                @test returned_as_expected(result, last(got))
                @test method_path.(got) == [w isa Pair ? w.first : w for w in want]
                for (r, w) in zip(got, want)
                    body = w isa Pair ? w.second : nothing
                    @test body === MULTIPART ? startswith(r.content_type, "multipart/form-data") :
                          (isempty(r.body) ? nothing : JSON.parse(String(copy(r.body)))) == body
                end
            end
        end

        @testset "uses only requests the published API has" begin
            spec = Set{Tuple{String, String}}()
            path = ""
            for line in eachline(joinpath(@__DIR__, "..", "upstream", "openapi.yaml"))
                m = match(r"^  ['\"]?(/[^'\":]*)['\"]?:\s*$", line)
                isnothing(m) || (path = replace(m.captures[1], r"\{[^}]*\}" => "*"))
                m = match(r"^    (get|post|patch|delete):", line)
                isnothing(m) || push!(spec, (uppercase(m.captures[1]), path))
            end
            @test length(spec) > 100
            inspec(method, parts) = any(spec) do (m, p)
                q = split(p, "/")
                m == method && length(q) == length(parts) && all(a == "*" || a == b for (a, b) in zip(q, parts))
            end
            # In use, and accepted by the server, but missing from the document
            undocumented = ["PATCH /compounds/7"]
            requests = unique(w isa Pair ? w.first : w for (_, want) in ENDPOINTS for w in want)
            missing_ones = filter(requests) do r
                method, target = split(r, " "; limit=2)
                !inspec(method, split(first(split(target, "?")), "/"))
            end
            @test missing_ones == undocumented
        end

        @testset "is listed in endpoints.jl" begin
            text = read(joinpath(@__DIR__, "endpoints.jl"), String)
            fns = [n for n in names(ElabFTW) if getglobal(ElabFTW, n) isa Function && !(n in NO_REQUEST)]
            @test isempty(filter(n -> !occursin(Regex("\\b$n\\b"), text), fns))
        end

        @testset "does nothing when not configured" begin
            disable_elabftw()
            for (f, want) in ENDPOINTS
                result, got = with_answers(f, canned_answer)
                @test result isa NotConfiguredError
                @test isempty(got)
            end
            enable_elabftw()
        end

        @testset "sends no write in read-only mode" begin
            cfg.readonly = true
            for (f, want) in ENDPOINTS
                fresh()
                result, got = with_answers(f, canned_answer)
                @test !any(iswrite, got)
                writes = any(r -> !startswith(r isa Pair ? r.first : r, "GET"), want)
                @test writes ? result isa ReadOnlyError : !(result isa Exception)
            end
            cfg.readonly = false
        end

        @testset "never repeats a failed write, and retries reads" begin
            failing(bad) = (method, target) -> bad(method) ? HTTP.Response(503, "down") : canned_answer(method, target)
            for (f, want) in writing
                result, got = with_answers(f, failing(!=("GET")))
                @test result isa ServerError
                @test count(iswrite, got) == 1
            end
            for (f, want) in ENDPOINTS
                startswith(label(want), "GET") || continue
                fresh()
                result, got = with_answers(f, failing(==("GET")))
                @test result isa ServerError
                @test length(got) == 1 + cfg.max_retries
            end
        end

        @testset "reports an unusable answer as an ElabFTWError" begin
            html = "<!DOCTYPE html><html>Sign in</html>"
            replies = (
                html = () -> HTTP.Response(200, ["Content-Type" => "text/html"], html),
                created_html = () -> HTTP.Response(201, ["Content-Type" => "text/html"], html),
                empty = () -> HTTP.Response(200, ""),
                null = () -> HTTP.Response(200, "null"),
                text = () -> HTTP.Response(200, "503 Service Unavailable"),
                truncated = () -> HTTP.Response(200, "[{\"id\": 7, \"ti"),
                list = () -> HTTP.Response(200, "[]"),
                odd_list = () -> HTTP.Response(200, "[1, null, {}]"),
                object = () -> HTTP.Response(200, "{}"),
                odd_id = () -> HTTP.Response(201, ["Location" => "/api/v2/things/99999999999999999999"], ""),
                redirect = () -> HTTP.Response(302, ["Location" => "https://login.example.com/"], ""))
            for (f, want) in ENDPOINTS, (name, bad) in pairs(replies)
                fresh()
                result, got = with_answers(f, (_, _) -> bad())
                if result isa Exception && !(result isa ElabFTWError)
                    @error "not an ElabFTWError" request=label(want) answer=name result
                end
                @test result isa ElabFTWError || !(result isa Exception)
                name === :redirect && @test result isa ClientError
                # A login page must not pass for a successful write, a listing or a file
                result isa HTTP.Response && continue                            # elabftw_http gives the answer as it is
                name in (:html, :created_html) && @test result isa ElabFTWError
                # Nor must half an answer pass for a listing or a record
                name in (:text, :truncated) && iswrite(got[1]) && @test result isa ElabFTWError
                name in (:text, :empty, :null, :truncated) && !iswrite(last(got)) && !occursin("format=", last(got).target) &&
                    @test result isa ElabFTWError
            end
        end
    finally
        cfg.max_retries, cfg.retry_base_delay, cfg.cache_dir = saved
        cfg.readonly = false
        enable_elabftw()
    end
end
