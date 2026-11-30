# eLabFTW 6.1.0 additions to the existing entity surface: step and upload
# groups, create_from_string uploads, qrsvg export, storage unit hazards PDF,
# category color_fg, extra_fields_keys type filter, updateentries on templates.
# Mock routes: test/mock_entity_610.jl.

e610_body() = JSON.parse(E610_LAST[].body)

@testset "6.1.0 entity additions" begin
    @testset "steps: group_id" begin
        id = create_experiment(title="e610 steps")
        s0 = add_step(id, "default group step")
        @test e610_body() == Dict("body" => "default group step")  # unchanged payload
        s1 = add_step(id, "grouped step"; group_id=5)
        @test E610_LAST[].method == "POST"
        @test e610_body() == Dict("body" => "grouped step", "group_id" => 5)
        steps = list_steps(id)
        @test only(filter(s -> s["id"] == s1, steps))["group_id"] == 5

        update_step(id, s0; group_id=3)
        @test E610_LAST[].method == "PATCH"
        @test endswith(E610_LAST[].target, "/experiments/$id/steps/$s0")
        @test e610_body() == Dict("group_id" => 3)   # no action key
        @test only(filter(s -> s["id"] == s0, list_steps(id)))["group_id"] == 3

        update_step(id, s0; group_id=:default, body="moved back")
        b = e610_body()
        @test haskey(b, "group_id") && isnothing(b["group_id"])
        @test b["body"] == "moved back"
        @test !haskey(b, "action")
        st = only(filter(s -> s["id"] == s0, list_steps(id)))
        @test isnothing(st["group_id"])
        @test st["body"] == "moved back"

        # Without group_id the PATCH is the same as before.
        update_step(id, s0; body="plain")
        @test e610_body() == Dict("body" => "plain")

        @test_throws ArgumentError update_step(id, s0; group_id=:other)
        @test_throws ArgumentError update_step(id, s0)

        it = create_item(title="e610 item steps")
        t1 = add_item_step(it, "item grouped"; group_id=9)
        @test e610_body() == Dict("body" => "item grouped", "group_id" => 9)
        update_item_step(it, t1; group_id=:default)
        @test e610_body() == Dict{String, Any}("group_id" => nothing)
        @test isnothing(only(list_item_steps(it))["group_id"])
        add_item_step(it, "item default")
        @test e610_body() == Dict("body" => "item default")
    end

    @testset "uploads: group_id form field" begin
        tmp = tempname() * ".txt"
        write(tmp, "grouped-bytes")
        id = create_experiment(title="e610 uploads")
        u0 = upload_to_experiment(id, tmp; comment="plain")
        @test !occursin("name=\"group_id\"", E610_LAST[].body)
        u1 = upload_to_experiment(id, tmp; comment="grouped", group_id=4)
        @test startswith(E610_LAST[].content_type, "multipart/form-data")
        @test occursin("name=\"group_id\"\r\n\r\n4\r\n", E610_LAST[].body)
        ups = Dict(u["id"] => u for u in list_experiment_uploads(id))
        @test ups[u1]["group_id"] == 4
        @test ups[u1]["comment"] == "grouped"
        @test !haskey(ups[u0], "group_id")

        it = create_item(title="e610 item uploads")
        v1 = upload_to_item(it, tmp; group_id=11)
        @test occursin("name=\"group_id\"\r\n\r\n11\r\n", E610_LAST[].body)
        @test only(list_item_uploads(it))["group_id"] == 11
        rm(tmp; force=true)
    end

    @testset "create_upload_from_string" begin
        id = create_experiment(title="e610 from string")
        uid = create_upload_from_string(:experiments, id;
            real_name="fit.json", file_type="json", content="{\"k\": 1}")
        @test E610_LAST[].method == "POST"
        @test endswith(E610_LAST[].target, "/api/v2/experiments/$id/uploads")
        @test startswith(E610_LAST[].content_type, "application/json")
        @test e610_body() == Dict("action" => "create_from_string", "real_name" => "fit.json",
                                  "file_type" => "json", "content" => "{\"k\": 1}")
        up = only(filter(u -> u["id"] == uid, list_experiment_uploads(id)))
        @test up["real_name"] == "fit.json"
        @test read(download_experiment_upload(id, uid; filename="fit.json"), String) == "{\"k\": 1}"

        tid = create_items_type(title="e610 type for strings")
        create_upload_from_string(:items_types, tid;
            real_name="s.mol", file_type=:mol, content="mol", group_id=2)
        @test e610_body()["group_id"] == 2
        @test e610_body()["file_type"] == "mol"
        @test endswith(E610_LAST[].target, "/api/v2/items_types/$tid/uploads")

        @test_throws ArgumentError create_upload_from_string(:experiments, id;
            real_name="a.txt", file_type="txt", content="x")
        @test_throws ArgumentError create_upload_from_string(:compounds, id;
            real_name="a.json", file_type="json", content="x")
    end

    @testset "qrsvg export" begin
        id = create_item(title="e610 qr")
        data = create_export(:items, id; format="qrsvg")
        @test occursin("?format=qrsvg", E610_LAST[].target)
        @test startswith(String(data), "<svg")
        f = tempname() * ".svg"
        download_export(:experiments, create_experiment(title="e610 qr exp"), f; format="qrsvg")
        @test startswith(read(f, String), "<svg")
        rm(f; force=true)
        @test_throws ArgumentError create_export(:items, id; format="qrjpg")
    end

    @testset "download_storage_unit_hazards" begin
        uid = create_storage_unit(name="e610 freezer")
        f = tempname() * ".pdf"
        @test download_storage_unit_hazards(uid, f) == f
        @test E610_LAST[].target == "/api/v2/storage_units/$uid?format=pdf"
        @test startswith(read(f, String), "%PDF")
        rm(f; force=true)
        # Plain GET still returns JSON.
        @test get_storage_unit(uid)["name"] == "e610 freezer"
        @test_throws NotFoundError download_storage_unit_hazards(999_999, tempname())
    end

    @testset "category color_fg" begin
        cid = create_category(:experiments; title="e610 plain", color="111111")
        @test e610_body() == Dict("name" => "e610 plain", "color" => "111111")
        cid2 = create_category(:items; title="e610 fg", color="f1c40f", color_fg="000000")
        @test e610_body() == Dict("name" => "e610 fg", "color" => "f1c40f", "color_fg" => "000000")
        @test get_category(:items, cid2)["color_fg"] == "000000"

        r = update_category(:experiments, cid; color_fg="eeeeee")
        @test E610_LAST[].method == "PATCH"
        @test e610_body() == Dict("color_fg" => "eeeeee")
        @test r["color_fg"] == "eeeeee"
        update_category(:experiments, cid; title="e610 renamed")
        @test e610_body() == Dict("title" => "e610 renamed")
        @test_throws ArgumentError update_category(:experiments, cid)
        # Statuses have no color_fg.
        @test_throws MethodError update_status(:experiments, 1; color_fg="000000")
    end

    @testset "search_extra_fields_keys type" begin
        search_extra_fields_keys(q="conc")
        @test E610_LAST[].target == "/api/v2/extra_fields_keys?q=conc&limit=0"
        push!(mock.state.extra_fields_keys,
              Dict{String, Any}("extra_fields_key" => "e610 tmpl key", "frequency" => 2,
                                "_type" => "items_types"))
        rows = search_extra_fields_keys(q="e610", type=:items_types)
        @test E610_LAST[].target == "/api/v2/extra_fields_keys?q=e610&limit=0&type=items_types"
        @test [r["extra_fields_key"] for r in rows] == ["e610 tmpl key"]
        @test isempty(search_extra_fields_keys(q="e610", type="experiments"))
        @test_throws ArgumentError search_extra_fields_keys(type=:compounds)
    end

    @testset "update_entries_from_template" begin
        schema = Dict("extra_fields" => Dict(
            "Lot" => Dict("type" => "text", "value" => ""),
            "Purity" => Dict("type" => "number", "value" => "", "unit" => "%")))
        tid = create_items_type(title="e610 propagate", metadata=schema)
        keep = Dict("extra_fields" => Dict("Lot" => Dict("type" => "text", "value" => "A-17")))
        i1 = create_item(title="e610 from type 1", category=tid, metadata=keep)
        i2 = create_item(title="e610 from type 2", category=tid)
        i3 = create_item(title="e610 from type locked", category=tid)
        lock_item(i3)

        res = update_entries_from_template(:items_types, tid)
        @test E610_LAST[].method == "PATCH"
        @test E610_LAST[].target == "/api/v2/items_types/$tid"
        @test e610_body() == Dict("action" => "updateentries")
        @test res == Dict("updated" => 2, "skipped" => 1)
        f1 = JSON.parse(get_item(i1)["metadata"])["extra_fields"]
        @test f1["Lot"]["value"] == "A-17"   # existing value kept
        @test haskey(f1, "Purity")
        @test haskey(JSON.parse(get_item(i2)["metadata"])["extra_fields"], "Lot")

        et = create_experiment_template(title="e610 exp template")
        @test update_entries_from_template(:experiments_templates, et) ==
              Dict("updated" => 0, "skipped" => 0)
        @test E610_LAST[].target == "/api/v2/experiments_templates/$et"
        @test_throws ArgumentError update_entries_from_template(:experiments, 1)
    end
end
