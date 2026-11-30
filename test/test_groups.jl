@testset "Step and upload groups" begin
    # step id => group_id projection
    gids(xs) = Dict(x["id"] => get(x, "group_id", nothing) for x in xs)

    @testset "Step groups CRUD and reorder" begin
        exp_id = create_experiment(title="Groups exp")
        @test isempty(list_step_groups(:experiments, exp_id))

        g1 = create_step_group(:experiments, exp_id, "Prep")
        g2 = create_step_group(:experiments, exp_id, "Measure")
        @test g1 isa Int
        groups = list_step_groups(:experiments, exp_id)
        @test [g["title"] for g in groups] == ["Prep", "Measure"]
        @test get_step_group(:experiments, exp_id, g2)["entity_id"] == exp_id

        renamed = rename_step_group(:experiments, exp_id, g1, "Preparation")
        @test renamed["title"] == "Preparation"
        @test get_step_group(:experiments, exp_id, g1)["title"] == "Preparation"

        res = reorder_step_groups(:experiments, exp_id, [g2, g1])
        @test [g["id"] for g in res] == [g2, g1]
        @test [g["id"] for g in list_step_groups(:experiments, exp_id)] == [g2, g1]
        @test_throws ElabFTW.ClientError reorder_step_groups(:experiments, exp_id, [g1, 999999])
        @test_throws ElabFTW.ClientError create_step_group(:experiments, exp_id, "")

        delete_step_group(:experiments, exp_id, g1)
        @test [g["id"] for g in list_step_groups(:experiments, exp_id)] == [g2]
        @test_throws ElabFTW.NotFoundError get_step_group(:experiments, exp_id, g1)
        delete_experiment(exp_id)
    end

    @testset "reorder_steps and group deletion" begin
        exp_id = create_experiment(title="Move steps exp")
        s = [add_step(exp_id, "step $i") for i in 1:4]
        g = create_step_group(:experiments, exp_id, "Group A")

        res = reorder_steps(:experiments, exp_id, [nothing => [s[1]], g => [s[4], s[3]]])
        @test res isa Vector
        steps = list_steps(exp_id)
        gm = gids(steps)
        @test gm[s[1]] === nothing && gm[s[2]] === nothing
        @test gm[s[3]] == g && gm[s[4]] == g
        # Default group first, then the named group in the requested order
        @test [x["id"] for x in steps][end-1:end] == [s[4], s[3]]

        # Move one back to Default
        reorder_steps(:experiments, exp_id, [nothing => [s[3]]])
        gm = gids(list_steps(exp_id))
        @test gm[s[3]] === nothing
        @test gm[s[4]] == g

        # Bad ids
        @test_throws ElabFTW.ClientError reorder_steps(:experiments, exp_id, [424242 => [s[1]]])
        @test_throws ElabFTW.ClientError reorder_steps(:experiments, exp_id, [nothing => [999999]])
        @test_throws ElabFTW.ClientError reorder_steps(:experiments, exp_id, [nothing => [s[1]], g => [s[1]]])

        # Deleting the group keeps the steps, in Default
        delete_step_group(:experiments, exp_id, g)
        steps = list_steps(exp_id)
        @test length(steps) == 4
        @test all(isnothing, values(gids(steps)))
        delete_experiment(exp_id)
    end

    @testset "Upload groups" begin
        item_id = create_item(title="Upload groups item")
        f = tempname(); write(f, "data")
        u = [upload_to_item(item_id, f) for _ in 1:3]
        g1 = create_upload_group(:items, item_id, "Raw")
        g2 = create_upload_group(:items, item_id, "Processed")
        groups = list_upload_groups(:items, item_id)
        @test [g["title"] for g in groups] == ["Raw", "Processed"]
        @test get_upload_group(:items, item_id, g1)["entity_type"] == 2
        @test rename_upload_group(:items, item_id, g2, "Results")["title"] == "Results"
        @test [g["id"] for g in reorder_upload_groups(:items, item_id, [g2, g1])] == [g2, g1]

        reorder_uploads(:items, item_id, [g1 => [u[2], u[1]], nothing => [u[3]]])
        ups = gids(list_item_uploads(item_id))
        @test ups[u[1]] == g1 && ups[u[2]] == g1 && ups[u[3]] === nothing
        @test_throws ElabFTW.ClientError reorder_uploads(:items, item_id, [999999 => [u[1]]])

        delete_upload_group(:items, item_id, g1)
        ups = gids(list_item_uploads(item_id))
        @test length(ups) == 3 && all(isnothing, values(ups))
        @test [g["id"] for g in list_upload_groups(:items, item_id)] == [g2]
        rm(f)
        delete_item(item_id)
    end

    @testset "Templates (experiments_templates)" begin
        tid = create_experiment_template(title="Group template")
        sid = ElabFTW._add_entity_step("experiments_templates", tid, "tmpl step")
        g = create_step_group(:experiments_templates, tid, "T group")
        reorder_steps(:experiments_templates, tid, [g => [sid]])
        steps = ElabFTW._list_entity_steps("experiments_templates", tid)
        @test only(steps)["group_id"] == g
        ug = create_upload_group(:experiments_templates, tid, "T uploads")
        @test get_upload_group(:experiments_templates, tid, ug)["entity_type"] == 3
        delete_experiment_template(tid)
    end

    @testset "Invalid entity_type" begin
        @test_throws ArgumentError list_step_groups(:users, 1)
        @test_throws ArgumentError create_step_group(:compounds, 1, "x")
        @test_throws ArgumentError reorder_steps(:events, 1, [nothing => [1]])
        @test_throws ArgumentError list_upload_groups(:bogus, 1)
        @test_throws ArgumentError reorder_uploads(:bogus, 1, [nothing => [1]])
    end
end
