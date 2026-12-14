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

    @testset "pull_experiment_files" begin
        md = Dict("extra_fields" => Dict(
            "laser power" => Dict("value" => "15", "unit" => "µW"),
            "sampleManager" => Dict("value" => "A. Person")))
        id = create_experiment(title="Pull test", body="<p>entry text that must not be saved</p>",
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
