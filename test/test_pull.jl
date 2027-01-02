@testset "Pulling raw data" begin
    @testset "is_generated_file" begin
        @test !is_generated_file("bim100_c-02-1-1.csv")
        @test !is_generated_file("bim100_c-02-1-1_metadata.csv")
        @test !is_generated_file("15K_50ns_50g.img")
        @test is_generated_file("bim100_c-02-1-1_spectrum.csv")
        @test is_generated_file("decay_fit.txt")
        @test is_generated_file("Spectrum.PNG")
        @test is_generated_file("analysis.jl")
        @test is_generated_file("report.pdf")
    end

    @testset "measurement_fields" begin
        md = Dict("extra_fields" => Dict(
            "operating_temperature" => Dict("value" => "25", "unit" => "°C", "type" => "number"),
            "excitation wavelength" => Dict("value" => "355", "unit" => "nm"),
            "atmosphere" => Dict("value" => "N2"),
            "sampleManager" => Dict("value" => "A. Person"),
            "dataOwner" => Dict("value" => "A. Person"),
            "contact email" => Dict("value" => "a@example.com", "type" => "email"),
            "remark" => Dict("value" => "free text"),
            "laser operator" => Dict("value" => "A. Person"),        # looks like a setting, but is a person
            "sample mass note" => Dict("value" => "ask A. Person"),
            "experimentId" => Dict("value" => "123"),
        ))
        f = measurement_fields(Dict("metadata" => JSON.json(md)))
        @test [x.name for x in f] == ["atmosphere", "excitation wavelength", "operating_temperature"]
        @test only(filter(x -> x.name == "operating_temperature", f)).unit == "°C"
        # A Dict as metadata works too; missing or empty metadata gives nothing
        @test length(measurement_fields(Dict("metadata" => md))) == 3
        @test isempty(measurement_fields(Dict("metadata" => nothing)))
        @test isempty(measurement_fields(Dict("metadata" => "")))
        @test isempty(measurement_fields(Dict{String, Any}()))
        # Custom selection
        g = measurement_fields(Dict("metadata" => md); include=r"remark", exclude=r"^$")
        @test [x.name for x in g] == ["remark"]
    end

    @testset "form_fields" begin
        rowform = """
        <table><tr><th>項目 Item</th><th>データ抽出用キー Data extraction key</th><th>記入欄 Entry column</th><th>備考欄 Notes</th></tr>
        <tr><td>依頼者 Requester</td><td>requester</td><td>A. Person</td><td></td></tr>
        <tr><td>励起光波長(nm) Excitation wavelength</td><td>excitationWavelength</td><td><p>385&nbsp;nm</p></td><td>template note</td></tr>
        <tr><td>発光波長(nm) Emission wavelength</td><td>emissionWavelength</td><td></td><td></td></tr></table>
        <table><tr><td>測定温度 Measurement Temperature</td><td>measurementTemperature</td><td>25 °C</td><td></td></tr></table>"""
        f = form_fields(rowform, ["excitationWavelength", "emissionWavelength", "measurementTemperature"])
        @test [(x.name, x.value) for x in f] == [("excitationWavelength", "385 nm"), ("measurementTemperature", "25 °C")]
        @test isempty(form_fields(rowform, String[]))
        @test isempty(form_fields(nothing, ["excitationWavelength"]))
        # The first filled-in row of a key counts; entities are decoded
        twice = "<table><tr><td>a</td><td>k</td><td></td></tr><tr><td>a</td><td>k</td><td>&lt;5 &amp; &gt;1</td></tr>" *
                "<tr><td>a</td><td>k</td><td>later</td></tr><tr><td>short</td></tr></table>"
        @test only(form_fields(twice, ["k"])).value == "<5 & >1"

        @test only(form_fields("<table><tr><td>a</td><td>k</td><td>385 &nbsp;&nbsp;nm</td></tr></table>", ["k"])).value == "385 nm"
        # Merged cells keep the columns together; if cells are missing, nothing is guessed
        merged = "<table><tr><td>metadata_key</td><td>temp</td><td>power</td><td>name</td></tr>" *
                 "<tr><td>Entry field</td><td colspan=\"2\">N/A</td><td>A. Person</td></tr></table>"
        value(html) = [x.value for x in form_fields(html, ["power"])]
        @test value(merged) == ["N/A"]
        @test value("<table><tr><td>metadata_key</td><td colspan='2'>sample</td><td>power</td><td>time</td><td>notes</td></tr>" *
                    "<tr><td>Entry field</td><td>S1</td><td>S2</td><td>50</td><td colspan=2>10 min</td></tr></table>") == ["50"]
        @test isempty(value(replace(merged, " colspan=\"2\"" => "")))

        # Cells merged downwards: each row has the value, and the notes stay notes
        down = "<table><tr><td>Sample</td><td>t</td><td rowspan=\"3\">25</td><td>Measured</td></tr>" *
               "<tr><td>Reference</td><td>tRef</td><td>Room temperature</td></tr>" *
               "<tr><td>Air</td><td>tAir</td><td>n</td></tr><tr><td>Other</td><td>tOther</td><td>30</td><td>n</td></tr></table>"
        @test [x.name => x.value for x in form_fields(down, ["t", "tRef", "tAir", "tOther"])] ==
              ["t" => "25", "tAir" => "25", "tOther" => "30", "tRef" => "25"]

        # Merged in both directions; "0" means down to the end of the table
        both = "<table><tr><td colspan=\"2\">Sample</td><td>25</td><td rowspan=\"2\">Check probe</td></tr>" *
               "<tr><td>Reference</td><td>tRef</td><td>30</td></tr></table>"
        @test only(form_fields(both, ["tRef"])).value == "30"
        group = "<table><tr><td rowspan=\"0\">Laser</td><td>w</td><td>355 nm</td></tr><tr><td>p</td><td>15 mW</td><td>n</td></tr></table>"
        @test [x.value for x in form_fields(group, ["w", "p"])] == ["15 mW", "355 nm"]

        # A short row in between does not end the merged cell
        short = "<table><tr><td>S</td><td>t</td><td rowspan=\"3\">25</td><td>n</td></tr><tr><td>Reference</td></tr>" *
                "<tr><td>Air</td><td>tAir</td><td>Room temperature</td></tr></table>"
        @test only(form_fields(short, ["tAir"])).value == "25"

        sideways = """
        <table><tr><td>項目</td><td>形状・サイズ / shape-size</td><td>測定元素・軌道 /Element-orbital</td><td>氏名 / Name</td></tr>
        <tr><td>metadata_key</td><td>shapeAndSize</td><td>elementOrbital</td><td>userName</td></tr>
        <tr><td>Example Entry field</td><td>powder</td><td>C1s</td><td>Example</td></tr>
        <tr><td>記入欄/Entry field</td><td>crystals on tape</td><td>Zn2p, Co2p</td><td>A. Person</td></tr></table>"""
        g = form_fields(sideways, ["shapeAndSize", "elementOrbital"])
        @test [(x.name, x.value) for x in g] == [("elementOrbital", "Zn2p, Co2p"), ("shapeAndSize", "crystals on tape")]
    end

    md = Dict("extra_fields" => Dict("laser power" => Dict("value" => "15", "unit" => "µW"),
                                     "sampleManager" => Dict("value" => "A. Person"), "odd" => "not a field"))
    body = "<p>secret</p><table><tr><td>Excitation</td><td>excitationWavelength</td><td>355 nm</td></tr></table>"
    id = create_experiment(title="pull", body=body, metadata=md)
    entry = mock.tables["experiments"][id]
    entry["category_title"] = "XRD"
    entry["items_links"] = [Dict("title" => "Sample 1"), Dict("title" => nothing), Dict("id" => 4)]
    set(ups...) = (entry["_uploads"] = collect(Any, ups); entry["uploads"] = visible.(entry["_uploads"]))
    up(id, name, text; kw...) = merge(upload_row(id, name, text), Dict{String, Any}(String(k) => v for (k, v) in kw))
    list(dest) = pull_experiment_files(id, dest; fields=false)
    contents(r) = [f.name => read(f.path, String) for f in r.files]

    @testset "What is returned and what is written" begin
        set(up(1, "raw.csv", "1,2\n"), up(2, "raw_fit.csv", "x"), up(3, "plot.png", "x"), up(4, "gone.csv", "x"; state=3))
        dest = joinpath(mktempdir(), "new", "folder")
        clear_elabftw_cache()
        r = pull_experiment_files(id, dest)
        @test (r.id, r.title, r.category, r.item_titles) == (id, "pull", "XRD", ["Sample 1"])
        @test r.files == [(path=joinpath(dest, "raw.csv"), name="raw.csv", upload_id=1, filesize=4,
                           sha256=bytes2hex(ElabFTW.SHA.sha256("1,2\n")), verified=true)]
        @test r.skipped == ["raw_fit.csv", "plot.png"]
        @test r.fields == [(name="laser power", value="15", unit="µW")] && isempty(r.form)
        # Only the raw file is written: no entry text, and no copy in the cache
        @test readdir(dest) == ["raw.csv"] && read(joinpath(dest, "raw.csv"), String) == "1,2\n"
        @test elabftw_cache_info().files == 0

        r = pull_experiment_files(id, dest; keys=["sampleManager"], form_keys=["excitationWavelength"])
        @test [f.name for f in r.fields] == ["laser power", "sampleManager"]
        @test r.form == [(name="excitationWavelength", value="355 nm", unit=nothing)]
        r = pull_experiment_files(id, dest; include=r"manager", exclude=r"laser", keep=endswith(".png"))
        @test [f.name for f in r.fields] == [] && [f.name for f in r.files] == ["plot.png"]
        # Without the fields, the entry itself is not even fetched
        reqs = requests_during(() -> @test(isnothing(list(dest).title)))
        @test reqs == ["GET /experiments/$id/uploads"]       # and the file on disk is recognised

        # An answer without the uploads does not mean there are none
        delete!(entry, "uploads")
        @test [f.name for f in pull_experiment_files(id, dest).files] == ["raw.csv"]

        # An entry with nothing in it
        bare = create_item(title="bare")
        r = pull_item_files(bare, joinpath(dest, "bare"); form_keys=["k"])
        @test isempty(r.files) && isempty(r.fields) && isempty(r.form) && isempty(r.item_titles)
    end

    @testset "Names do not depend on the server's order and stay in the folder" begin
        ups = [up(11, "run.csv", "first"), up(12, "RUN.csv", "second"), up(13, "run.csv", "third")]
        for order in (ups, reverse(ups), ups[[2, 3, 1]])
            set(order...)
            @test contents(list(mktempdir())) == ["run.csv" => "first", "12_RUN.csv" => "second", "13_run.csv" => "third"]
        end
        # An attachment must not become the marker file of log_to_elab
        set(up(1, ".elab_id", "{}"), up(2, ".ELAB_ID", "{}"))
        @test isempty(filter(f -> lowercase(f.name) == ".elab_id", list(mktempdir()).files))
        # Not even when a made-up name is already taken
        set(up(1, "3_run.csv", "a"), up(2, "run.csv", "b"), up(3, "run.csv", "c"))
        @test contents(list(mktempdir())) == ["3_run.csv" => "a", "run.csv" => "b", "3_3_run.csv" => "c"]
        set(up(1, "../../evil.csv", "a"), up(2, "/etc/evil", "b"), up(3, "..", "c"), up(4, "a\\b\0.csv", "d"), up(5, "データ.csv", "e"))
        dest = mktempdir()
        r = list(dest)
        @test all(f -> dirname(f.path) == dest, r.files) && length(readdir(dest)) == 5
        @test last.(contents(r)) == ["a", "b", "c", "d", "e"]
    end

    @testset "Wrong content is never accepted" begin
        good, bad = "server", "local!"
        dest = mktempdir(); path = joinpath(dest, "x.csv")
        # The download does not match the server's hash: no file is left
        set(up(1, "x.csv", good; hash="0"^64))
        @test caught(() -> list(dest)) isa ChecksumError && isempty(readdir(dest))
        # A different file of that name is there: it is kept, with or without a hash to compare
        for hash in (bytes2hex(ElabFTW.SHA.sha256(good)), nothing, "")
            set(up(1, "x.csv", good; hash=hash))
            write(path, bad)
            @test caught(() -> list(dest)) isa ChecksumError
            @test read(path, String) == bad
            write(path, good)
            known = hash isa String && !isempty(hash)
            reqs = requests_during(() -> @test(only(list(dest).files).verified == known))
            @test any(r -> occursin("format=binary", r), reqs) != known       # compared without a download
        end
        # A folder with the name of a download is kept, with its content
        set(up(1, "x.csv", good))
        folder = joinpath(mktempdir(), "x.csv")
        write(joinpath(mkdir(folder), "precious.txt"), "precious")
        @test caught(() -> list(dirname(folder))) isa ArgumentError
        @test readdir(dirname(folder)) == ["x.csv"] && readdir(folder) == ["precious.txt"]
        # A hash in capitals is the same hash; another algorithm is no help
        set(up(1, "x.csv", good; hash=uppercase(bytes2hex(ElabFTW.SHA.sha256(good)))))
        @test only(list(dest).files).verified
        set(up(1, "x.csv", good; hash_algorithm="md5"))
        @test !only(list(dest).files).verified
        # Without a hash, the size shows a cut-off download
        set(up(1, "y.csv", good; hash=nothing, filesize=100))
        @test caught(() -> list(dest)) isa ChecksumError && readdir(dest) == ["x.csv"]
        set(up(1, "y.csv", good; hash=nothing, filesize=nothing))
        for page in (HTTP.Response(200, ["Content-Type" => "text/html"], "<html>log in</html>"), HTTP.Response(206, "half"),
                     HTTP.Response(200, ["Content-Type" => "text/plain"], "Service unavailable"))
            bad = (m, r, req) -> query(req, "format", "") == "binary" ? page : nothing
            @test with_hook(() -> caught(() -> list(dest)), bad) isa ParseError && readdir(dest) == ["x.csv"]
        end
        @test only(list(dest).files).filesize === nothing
        # The instrument writes a file of that name while the download is running
        dest = mktempdir(); set(up(1, "x.csv", good))
        meanwhile(m, r, req) = (query(req, "format", "") == "binary" && write(joinpath(dest, "x.csv"), "new data"); nothing)
        @test with_hook(() -> caught(() -> list(dest)), meanwhile) isa ChecksumError
        @test readdir(dest) == ["x.csv"] && read(joinpath(dest, "x.csv"), String) == "new data"
        # Or it replaces the file that is being compared
        dest = mktempdir(); write(joinpath(dest, "x.csv"), good); set(up(1, "x.csv", good; hash=nothing))
        @test with_hook(() -> caught(() -> list(dest)), meanwhile) isa ChecksumError
        @test read(joinpath(dest, "x.csv"), String) == "new data"
        # Files of an item
        item = create_item(title="sample"); f = joinpath(mktempdir(), "i.csv"); write(f, "item data")
        upload_to_item(item, f)
        @test read(only(pull_item_files(item, mktempdir(); fields=false).files).path, String) == "item data"
        # One bad file among good ones stops the pull; a second run finishes it
        dest = mktempdir()
        set(up(1, "a.csv", "a"), up(2, "b.csv", "b"; hash="0"^64), up(3, "c.csv", "c"))
        @test caught(() -> list(dest)) isa ChecksumError && readdir(dest) == ["a.csv"]
        set(up(1, "a.csv", "a"), up(2, "b.csv", "b"), up(3, "c.csv", "c"))
        @test contents(list(dest)) == ["a.csv" => "a", "b.csv" => "b", "c.csv" => "c"]
        set(merge(up(1, "a.csv", "a"), Dict("real_name" => nothing)))
        @test caught(() -> list(dest)) isa ParseError
    end
    empty!(mock.tables["experiments"]); empty!(mock.tables["items"])
end
