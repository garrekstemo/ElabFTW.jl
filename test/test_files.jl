@testset "Uploads, downloads and the cache" begin
    cfg = ElabFTW._elabftw_config
    id = create_experiment(title="files")

    @testset "Files arrive as they are, whatever their name" begin
        every_byte = collect(0x00:0xff)
        contents = (UInt8[], every_byte, repeat(every_byte, 8000), Vector{UInt8}("\r\n--boundary\r\n\r\n"))
        names = ("empty.csv", "データ µ.csv", "a b;c=d'.csv", "x.tar.gz")
        for (name, bytes) in zip(names, contents)
            f = joinpath(mktempdir(), name); write(f, bytes)
            for up in (upload_to_experiment(id, f; comment="コメント"), upload_to_experiment(id, f; comment="コメント", group_id=4))
                row = only(filter(u -> u["id"] == up, list_experiment_uploads(id)))
                @test row["real_name"] == name && row["comment"] == "コメント"
                @test read(download_experiment_upload(id, up; filename=name)) == bytes
            end
            form = multipart(LOG[findlast(r -> r.method == "POST", LOG)].content_type, LOG[findlast(r -> r.method == "POST", LOG)].body)
            @test String(form["group_id"].bytes) == "4"
        end
        f = joinpath(mktempdir(), "import.eln"); write(f, "eln")
        empty!(LOG)
        with_answers(() -> import_file(f; entity_type=:items, category=3), canned_answer)
        form = multipart(LOG[1].content_type, LOG[1].body)
        @test form["file"] == (filename="import.eln", bytes=b"eln")
        @test String(form["entity_type"].bytes) == "items" && String(form["category"].bytes) == "3"
    end

    @testset "A missing file is found before anything is sent" begin
        reqs = requests_during() do
            for f in (p -> upload_to_experiment(id, p), p -> upload_to_item(id, p; group_id=1),
                      p -> replace_experiment_upload(id, 1, p), import_file)
                @test caught(() -> f("/nonexistent/a.csv")) isa Union{ArgumentError, ParseError}
            end
        end
        @test isempty(reqs)
        locked = tempname(); write(locked, "a"); chmod(locked, 0o000)
        if !isnothing(caught(() -> read(locked)))            # root can read it anyway
            @test caught(() -> upload_to_experiment(id, locked)) isa SystemError
        end
    end

    @testset "Cached downloads are never mixed up" begin
        put(text) = (f = joinpath(mktempdir(), "data.csv"); write(f, text); f)
        up1, up2 = upload_to_experiment(id, put("one")), upload_to_experiment(id, put("two"))
        # An item with the same ID, and an upload with the same ID on it
        mock.tables["items"][id] = Dict{String, Any}("id" => id, "_uploads" => [upload_row(up1, "data.csv", "item")])
        get1() = download_experiment_upload(id, up1; filename="data.csv")
        paths = [get1(), download_experiment_upload(id, up2; filename="data.csv"),
                 download_item_upload(id, up1; filename="data.csv"), download_elabftw_file(id, up1)]
        @test [read(p, String) for p in paths] == ["one", "two", "item", "item"]
        @test endswith(paths[4], "upload_$up1.bin")          # no name given
        # Downloaded once per server
        @test isempty(requests_during(get1))
        other = start_mock_server()
        here = cfg.url
        with_config(() -> @test(caught(get1) isa NotFoundError); url="http://127.0.0.1:$(other.port)")
        close(other.server)
        # Nor servers whose addresses differ only in characters a path cannot hold
        at(url) = with_config(() -> ElabFTW._get_cache_path("items", 1, 2, "a"); url=url)
        @test allunique(at.(["https://a.org/b/c", "https://a.org/b_c", "http://a.org/b/c", "https://a.org/b"]))
        # On Windows "D:run.csv" is a file on another drive
        @test ElabFTW._safe_filename("D:run<1>.csv"; windows=true) == "D_run_1_.csv"
        for (name, safe) in ("aux.csv" => "_aux.csv", "CON" => "_CON", "auxiliary.csv" => "auxiliary.csv",
                             "run.csv. " => "run.csv", ".elab_id." => "_elab_id", "..." => "_")
            @test ElabFTW._safe_filename(name; windows=true) == safe
        end
        # A name cannot lead out of the cache
        for name in ("../../../evil.csv", "/etc/evil", "..", "a\\b\0c")
            p = download_experiment_upload(id, up1; filename=name)
            @test dirname(p) == dirname(paths[1]) && read(p, String) == "one"
        end
        delete!(mock.tables["items"], id)
    end

    @testset "A failed download is not cached" begin
        up = upload_to_experiment(id, ANY_FILE)
        get_it() = download_experiment_upload(id, up; filename="late.jl")
        with_config(max_retries=0) do
            with_failures(() -> @test(caught(get_it) isa ServerError), (m, r) -> true, 500)
        end
        # A login page with status 200 is no file either, unless the server says it is
        html = "\n<!DOCTYPE html><html>Sign in</html>"
        page = (method, rest, req) -> HTTP.Response(200, html)
        old = tempname(); write(old, "good")
        for f in (get_it, () -> download_export(:items, 1, old; format="pdf"), () -> create_export(:items, 1),
                  () -> download_storage_unit_hazards(7, old), () -> download_reaction_preview(:items, 1, 2, old))
            @test with_hook(() -> caught(f), page) isa ParseError
        end
        for bad in (HTTP.Response(200, "<!-- down -->\n<html>"), HTTP.Response(200, ["Content-Type" => "text/html"], "Down"),
                    HTTP.Response(206, "half a fi"), HTTP.Response(204, ""))
            @test with_hook(() -> caught(get_it), (_, _, _) -> bad) isa ParseError
        end
        # Nor is an empty answer, or the record instead of the file
        for answer in (HTTP.Response(200, ""), HTTP.Response(200, "Service unavailable"), reply(Dict("id" => 1))), f in (
                [() -> download_export(:items, 1, old; format=f) for f in ElabFTW._EXPORT_FORMATS if !(f in ("csv", "json"))]...,
                () -> download_storage_unit_hazards(7, old), () -> download_reaction_preview(:items, 1, 2, old))
            @test with_hook(() -> caught(f), (_, _, _) -> answer) isa ParseError
        end
        for answer in (HTTP.Response(200, ""), HTTP.Response(200, ["Content-Type" => "application/json"], "{}"))
            @test with_hook(() -> caught(() -> download_export(:items, 1, old; format="csv")), (_, _, _) -> answer) isa ParseError
        end
        @test with_hook(() -> caught(() -> download_export(:items, 1, old; format="json")), (_, _, _) -> HTTP.Response(200, "Down")) isa ParseError
        # A plain-text message of a proxy is no CSV file and no attachment
        text = (_, _, _) -> HTTP.Response(200, ["Content-Type" => "text/plain"], "Service temporarily unavailable")
        for f in (get_it, () -> download_export(:items, 1, old; format="csv"))
            @test with_hook(() -> caught(f), text) isa ParseError
        end
        # A file that lacks its end is refused, a complete one is saved
        for (format, whole) in ("pdf" => "pdf", "pdfa" => "pdf", "qrpdf" => "pdf", "qrpng" => "png", "qrsvg" => "svg", "eln" => "zip", "zip" => "zip", "zipa" => "zip", "elnhtml" => "html")
            body = WHOLE[whole]
            get_export(bytes) = with_hook(() -> caught(() -> download_export(:items, 1, old; format=format)),
                (_, _, _) -> format == "elnhtml" ? HTTP.Response(200, ["Content-Type" => "text/html"], bytes) : named(bytes))
            write(old, "good")
            for n in (length(body) ÷ 2, length(body) - 4)
                @test get_export(body[1:n]) isa ParseError && read(old, String) == "good"
            end
            @test isnothing(get_export(body)) && read(old) == Vector{UInt8}(body)
        end
        write(old, "good")
        @test read(old, String) == "good"
        # A zip file may end in a comment
        @test ElabFTW._is_whole("zip", vcat(WHOLE["zip"][1:end-2], [0x02, 0x00], b"hi"))
        @test JSON.parse(String(with_hook(() -> create_export(:items, 1; format="json"), (_, _, _) -> reply(Dict("id" => 1))))) == Dict("id" => 1)
        report = (_, _, _) -> HTTP.Response(200, ["Content-Type" => "text/html", "Content-Disposition" => "attachment; filename=r.html"], html)
        @test caught(() -> with_hook(() -> download_experiment_upload(id, up; filename="r.html"), page)) isa ParseError
        @test read(with_hook(() -> download_experiment_upload(id, up; filename="r.html"), report), String) == html
        @test read(get_it()) == read(ANY_FILE)
    end

    @testset "Saving a file never removes a folder" begin
        dir = mktempdir()
        mkdir(joinpath(dir, "data")); write(joinpath(dir, "data", "raw.csv"), "precious")
        set_aside = joinpath(dir, "data")
        for f in (() -> download_export(:items, 1, set_aside), () -> download_storage_unit_hazards(7, set_aside),
                  () -> download_reaction_preview(:items, 1, 2, set_aside), () -> ElabFTW._atomic_write(set_aside, "x"))
            result, _ = with_answers(f, canned_answer)
            @test result isa ArgumentError && read(joinpath(set_aside, "raw.csv"), String) == "precious"
        end
        # An interrupted write leaves the old file and nothing else
        old = joinpath(dir, "a.csv"); write(old, "old")
        @test caught(() -> ElabFTW._atomic_write(old, nothing)) isa MethodError
        @test read(old, String) == "old" && read(joinpath(set_aside, "raw.csv"), String) == "precious"
        @test readdir(dir) == ["a.csv", "data"]
        ElabFTW._atomic_write(old, "new")
        @test read(old, String) == "new" && filemode(old) & 0o777 == 0o644
        # A file only its owner may read stays that way
        chmod(old, 0o600)
        ElabFTW._atomic_write(old, "newer")
        @test read(old, String) == "newer" && filemode(old) & 0o777 == 0o600
        chmod(old, 0o400)
        @test caught(() -> ElabFTW._atomic_write(old, "x")) isa ArgumentError && read(old, String) == "newer"
        chmod(old, 0o600)
        # Two programs fetch the same new file: one of them gets the error
        both = joinpath(dir, "both")
        done = asyncmap(i -> caught(() -> ElabFTW._atomic_write(both, "$i"; overwrite=false)), 1:8)
        @test count(isnothing, done) == 1 && count(e -> e isa ChecksumError, done) == 7
        @test read(both, String) == string(findfirst(isnothing, done))
        rm(both)
        # The same on a drive without hard links
        nolink(_, _) = throw(Base.IOError("link", Base.UV_ENOTSUP))
        place(text) = (tmp = tempname(dir); write(tmp, text); e = caught(() -> ElabFTW._place_new(tmp, both; link=nolink)); rm(tmp; force=true); e)
        done = asyncmap(place, string.(1:8))
        @test count(isnothing, done) == 1 && count(e -> e isa ChecksumError, done) == 7
        @test read(both, String) == string(findfirst(isnothing, done))
        rm(both)
        symlink(joinpath(dir, "not mounted"), both)                 # a link to a drive that is away
        @test caught(() -> ElabFTW._atomic_write(both, "x"; overwrite=false)) isa ChecksumError && islink(both)
        rm(both)
        # Someone else makes the file while it is being downloaded
        @test caught(() -> ElabFTW._atomic_write(old, "late"; overwrite=false)) isa ChecksumError
        @test read(old, String) == "newer" && readdir(dir) == ["a.csv", "data"]
    end

    @testset "Clearing the cache leaves other files alone" begin
        with_config(cache_dir=mktempdir()) do
            @test elabftw_cache_info() == (files=0, size_mb=0.0, path=cfg.cache_dir)
            f = joinpath(mktempdir(), "big"); write(f, zeros(UInt8, 3 * 1024^2 + 40000))
            up = upload_to_experiment(id, f)
            download_experiment_upload(id, up)
            download_experiment_upload(id, up; filename="b")
            mine = joinpath(cfg.cache_dir, "mine.txt"); write(mine, "x")
            @test elabftw_cache_info() == (files=2, size_mb=6.08, path=cfg.cache_dir)
            clear_elabftw_cache()
            @test readdir(cfg.cache_dir) == ["mine.txt"] && elabftw_cache_info().files == 0
            clear_elabftw_cache()                            # nothing to clear is fine
            # Without a configured folder there is no cache, whatever the current folder holds
            cfg.cache_dir = ""
            dir = mktempdir(); mkdir(joinpath(dir, "elabftw-uploads"))
            cd(clear_elabftw_cache, dir)
            @test readdir(dir) == ["elabftw-uploads"]
            @test cd(elabftw_cache_info, dir) == (files=0, size_mb=0.0, path="")
        end
    end
    delete_experiment(id)
end
