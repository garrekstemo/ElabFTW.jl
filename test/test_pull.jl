@testset "Raw-data pull" begin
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
        # The requester row is never returned unless asked for by key
        @test all(x -> x.name != "requester", form_fields(rowform, ["excitationWavelength"]))

        sideways = """
        <table><tr><td>項目</td><td>形状・サイズ / shape-size</td><td>測定元素・軌道 /Element-orbital</td><td>氏名 / Name</td></tr>
        <tr><td>metadata_key</td><td>shapeAndSize</td><td>elementOrbital</td><td>userName</td></tr>
        <tr><td>Example Entry</td><td>powder</td><td>C1s</td><td>Example</td></tr>
        <tr><td>記入欄/Entry field</td><td>crystals on tape</td><td>Zn2p, Co2p</td><td>A. Person</td></tr></table>"""
        g = form_fields(sideways, ["shapeAndSize", "elementOrbital"])
        @test [(x.name, x.value) for x in g] == [("elementOrbital", "Zn2p, Co2p"), ("shapeAndSize", "crystals on tape")]
    end

    @testset "pull_experiment_files" begin
        md = Dict("extra_fields" => Dict(
            "laser power" => Dict("value" => "15", "unit" => "µW"),
            "sampleManager" => Dict("value" => "A. Person")))
        body = "<p>entry text that must not be saved</p><table><tr><td>Excitation</td>" *
               "<td>excitationWavelength</td><td>355 nm</td><td></td></tr></table>"
        id = create_experiment(title="Pull test", body=body,
                               metadata=JSON.json(md))
        src = mktempdir()
        for (name, content) in (("raw.csv", "1,2\n3,4\n"), ("raw_metadata.csv", "Laser,532\n"),
                                ("raw_spectrum.csv", "processed"), ("plot.png", "png"))
            p = joinpath(src, name); write(p, content)
            upload_to_experiment(id, p)
        end
        dest = joinpath(mktempdir(), "exp")
        try
            r = pull_experiment_files(id, dest)
            @test r.id == id
            @test r.title == "Pull test"
            @test sort([f.name for f in r.files]) == ["raw.csv", "raw_metadata.csv"]
            @test sort(r.skipped) == ["plot.png", "raw_spectrum.csv"]
            @test sort(readdir(dest)) == ["raw.csv", "raw_metadata.csv"]   # nothing else written
            @test read(joinpath(dest, "raw.csv"), String) == "1,2\n3,4\n"
            @test [x.name for x in r.fields] == ["laser power"]
            @test isempty(r.form)                                          # no form_keys given
            rk = pull_experiment_files(id, dest; keys=["sampleManager"], form_keys=["excitationWavelength"])
            @test sort([x.name for x in rk.fields]) == ["laser power", "sampleManager"]
            @test [(x.name, x.value) for x in rk.form] == [("excitationWavelength", "355 nm")]
            @test all(f -> length(f.sha256) == 64, r.files)
            @test elabftw_cache_info().files == 0                         # cache not used

            # Second pull keeps the files; fields=false asks only for the upload list
            r2 = pull_experiment_files(id, dest; fields=false)
            @test sort([f.name for f in r2.files]) == ["raw.csv", "raw_metadata.csv"]
            @test r2.title === nothing && isempty(r2.fields)

            # A custom filter
            r3 = pull_experiment_files(id, joinpath(dest, "png"); keep=n -> endswith(n, ".png"), fields=false)
            @test [f.name for f in r3.files] == ["plot.png"]
        finally
            delete_experiment(id)
            rm(src; recursive=true, force=true)
        end
    end
end
