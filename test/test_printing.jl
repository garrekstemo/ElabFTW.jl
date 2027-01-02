@testset "Tables" begin
    shown(f, rows) = sprint(io -> f(rows; io=io))
    lines(f, rows) = split(chomp(shown(f, rows)), "\n")[3:end]       # below the header
    long = repeat("研", 60)

    # Tags come as "a|b" on an entry and as objects from list_*_tags. Fields can
    # be null, and cutting text must not split a multibyte character.
    @test lines(print_experiments, [
        Dict("id" => 42, "title" => "First", "date" => "2026-02-09T12:00:00", "tags" => "ftir|nh4scn"),
        Dict("id" => 43, "title" => long, "date" => "2026-02-09", "tags" => [Dict("tag" => "vsc"), Dict("tag" => nothing), "x"]),
        Dict("id" => 44, "title" => nothing, "date" => nothing, "tags" => nothing), Dict()]) == [
        rpad("42", 8) * rpad("2026-02-09", 12) * rpad("First", 52) * "ftir, nh4scn",
        rpad("43", 8) * rpad("2026-02-09", 12) * rpad(repeat("研", 47) * "...", 52) * "vsc, , x",
        rpad("44", 72), " "^72]
    @test lines(print_items, [
        Dict("id" => 7, "title" => "x"^42, "category_title" => "量子フォトサイエンス研究室サンプル", "tags" => "a"),
        Dict("id" => 8, "title" => "x"^43, "category" => 5, "tags" => nothing)]) == [
        rpad("7", 8) * rpad("量子フォトサイエンス研...", 16) * rpad("x"^42, 44) * "a",
        rpad("8", 8) * rpad("5", 16) * rpad("x"^39 * "...", 44)]
    @test lines(print_tags, [Dict("tag" => "ftir", "tag_id" => 7), Dict("tag" => "raman", "tag_id" => 12)]) ==
          [rpad("7", 8) * "ftir", rpad("12", 8) * "raman"]
    @test lines(print_tags, [Dict("id" => 3, "tag" => "raman", "item_count" => 5)]) == [rpad("3", 8) * rpad("raman", 32) * "5"]
    for (f, what) in (print_experiments => "experiments", print_items => "items", print_tags => "tags")
        @test shown(f, []) == "No $what found.\n"
    end
end
