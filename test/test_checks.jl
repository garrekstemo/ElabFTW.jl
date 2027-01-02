# Checks the package makes itself, before or after talking to the server.

@testset "Checks" begin
    @testset "Invalid arguments are refused before anything is sent" begin
        calls = (
            # Wrong or misspelt entry type
            (() -> f(:experiment, 1) for f in (list_comments, list_revisions, list_containers, list_compound_links,
                list_step_groups, list_upload_groups, list_reactions, create_export))...,
            () -> reorder_steps(:events, 1, [nothing => [1]]),
            () -> create_category(:templates; title="x"),
            () -> list_status(:templates),
            () -> update_entries_from_template(:items, 1),
            () -> search_extra_fields_keys(type=:compounds),
            () -> create_upload_from_string(:compounds, 1; real_name="a", file_type="json", content="{}"),
            () -> import_file(ANY_FILE; entity_type=:item),
            # Nothing to change
            () -> update_step(1, 2),
            () -> update_experiment_upload(1, 2),
            () -> update_category(:items, 1),
            () -> update_status(:items, 1),
            () -> update_storage_unit(1),
            () -> update_event_recurrences(1),
            # Half of a pair
            () -> update_event(1; title="x", start="2026-01-01 00:00:00"),
            () -> update_event(1; title="x", end_="2026-01-01 00:00:00"),
            () -> update_event_recurrences(1; title="x", start="2026-01-01 00:00:00"),
            () -> import_compound(),
            () -> import_compound(cas="50-00-0", cid=712),
            () -> import_compound(cas=" "),
            # Values the server does not have
            () -> update_step(1, 2; is_immutable=2),
            () -> update_step(1, 2; group_id=:other),
            () -> update_item_upload(1, 2; state=4),
            () -> update_item_upload(1, 2; state=0),
            () -> sign_experiment(1; passphrase="p", meaning=60),
            () -> sign_item(1; passphrase="p", meaning=:aproval),
            () -> decide_event_approval(1, :maybe),
            () -> create_export(:items, 1; format="docx"),
            () -> create_upload_from_string(:items, 1; real_name="a", file_type="txt", content="x"),
            () -> update_compound(1; is_toxic=2),
            () -> update_compound(1; is_toxic=nothing),
            () -> update_compound(1; is_toxic="yes"),
            () -> import_compound(cid=true),
            () -> post_instance_action("test"; action="email", target="active_users"),
            () -> search_experiments(reaction_structure="CC", reaction_structure_type=:smarts, reaction_exact=true),
            () -> list_experiments(reaction_key="a"^64 * "\n"),
            () -> update_reaction(:items, 7, 3; version=1, components=Dict()),     # would empty the list
            # An empty filter would be read as no filter, and give everything
            () -> list_experiments(cat=Int[]), () -> search_items(owner=Int[]),
            () -> list_experiment_uploads(1; state=Int[]), () -> list_events(approval_status=Int[]),
            () -> create_compound(name="x", action="duplicate", cid=2244),     # an import in disguise
            () -> create_reaction(:items, 1; title="x", components=[(role="oxidant", name="O2")]),
            () -> update_reaction(:items, 1, 2; components=[Dict("role" => "oxidant")]),
            () -> update_reaction(:items, 1, 2; components=[Dict(:role => "oxidant")]),
            () -> list_items(extra_fields=["f$i" for i in 1:21]),
            () -> list_items(extra_fields=["x"^256]),
            () -> list_items(reaction_role=:enzyme),
            () -> list_items(reaction_structure_type=:smiles),
            () -> list_items(reaction_key="A"^64),
            () -> list_items(reaction_key="a"^63))
        for f in calls
            result, reqs = with_answers(f, canned_answer)
            @test result isa ArgumentError
            @test isempty(reqs)
        end
        # The largest values still allowed
        for f in (() -> list_items(extra_fields=["f"^255 for i in 1:20]), () -> update_step(1, 2; is_immutable=0),
                  () -> update_item_upload(1, 2; state=3), () -> sign_item(1; passphrase="p", meaning=50))
            @test !(first(with_answers(f, canned_answer)) isa Exception)
        end
    end

    @testset "A call that changes nothing sends nothing" begin
        for f in (() -> update_experiment_template(1), () -> update_items_type(1), () -> update_container(:items, 1, 2),
                  () -> update_event(1), () -> tag_item(1, String[]))
            result, reqs = with_answers(f, canned_answer)
            @test isnothing(result) && isempty(reqs)
        end
        reqs = requests_during(() -> @test_logs((:warn, r"no fields"), update_item(1)))
        @test isempty(reqs)
        @test method_path.(last(with_answers(() -> update_compound(7), canned_answer))) == ["GET /compounds/7"]
    end

    @testset "Optional arguments that are left out are not sent" begin
        body(f) = JSON.parse(String(only(filter(iswrite, last(with_answers(f, canned_answer)))).body))
        for (f, want) in (
                (() -> create_item(title="T")) => Dict("title" => "T"),
                (() -> create_item(title="T", metadata="{\"a\": 1}")) => Dict("title" => "T", "metadata" => "{\"a\": 1}"),
                (() -> create_category(:items; title="T")) => Dict("name" => "T"),     # an empty color is refused
                (() -> create_storage_unit(name="F")) => Dict("name" => "F"),
                (() -> create_container(:items, 7; storage_id=3, qty_stored=1)) => Dict("storage_id" => 3, "qty_stored" => 1),
                (() -> destroy_container(:items, 7, 8)) => Dict("action" => "destroy"),
                (() -> decide_event_approval(7, :approved)) =>
                    Dict("action" => "update", "target" => "approval", "decision" => "approved"),
                (() -> create_experiment_template(title="T")) => Dict("title" => "T"),
                (() -> create_items_type(title="T")) => Dict("title" => "T"),
                (() -> create_event(item=7, title="T", start="a", end_="b")) => Dict("title" => "T", "start" => "a", "end" => "b"))
            @test body(f) == want
        end
    end

    @testset "Asking for a state instead of a toggle" begin
        for (create, get, lock, add, list, finish) in (
                (create_experiment, get_experiment, lock_experiment, add_step, list_steps, finish_step),
                (create_item, get_item, lock_item, add_item_step, list_item_steps, finish_item_step))
            id = create(title="state")
            steps = [add(id, "step $i") for i in 1:3]
            for want in (true, true, false, false)
                finish(id, steps[2]; finished=want)
                @test [s["finished"] for s in list(id)] == [0, want, 0]
                @test lock(id; locked=want)["locked"] == want
                @test get(id)["locked"] == want
            end
            # In the wanted state already, only the reading request is sent
            @test isempty(writes(requests_during(() -> (lock(id; locked=false); finish(id, steps[2]; finished=false)))))
            # Without a wanted state it stays the plain toggle
            lock(id); finish(id, steps[1])
            @test get(id)["locked"] == 1 && list(id)[1]["finished"] == 1
            reqs = requests_during(() -> @test_throws(ArgumentError, finish(id, 10^6; finished=true)))
            @test isempty(writes(reqs))
        end
        # The server may send the state as a string or a Boolean
        for (flag, state) in ("0" => false, "1" => true, 0 => false, true => true)
            _, reqs = with_answers(() -> lock_item(7; locked=true), (m, t) -> reply(Dict("id" => 7, "locked" => flag)))
            @test any(iswrite, reqs) == !state
        end
        # Two scripts asking for the same state at once must not undo each other, so
        # the request names the state. (For steps the server only has a toggle.)
        for (want, action) in (true => "forcelock", false => "forceunlock")
            _, reqs = with_answers(() -> lock_experiment(7; locked=want), (m, t) -> reply(Dict("id" => 7, "locked" => !want)))
            @test JSON.parse(String(last(reqs).body)) == Dict("action" => action)
        end
        # A server that does not say which state it is in: no guess, no write
        for flag in (nothing, 2, "yes", 0.5), key in ("locked", "finished")
            odd = (method, target) -> reply(key == "locked" ? Dict("id" => 7, key => flag) : [Dict("id" => 8, key => flag)])
            f = key == "locked" ? () -> lock_item(7; locked=true) : () -> finish_item_step(7, 8; finished=true)
            result, reqs = with_answers(f, odd)
            @test result isa ParseError && !any(iswrite, reqs)
        end
    end

    @testset "Several requests in one call stop at the first failure" begin
        third_fails = let n = 0
            (method, target) -> (n += 1) == 3 ? HTTP.Response(500, "") : canned_answer(method, target)
        end
        result, reqs = with_answers(() -> update_event(7; title="T", start="s", end_="e", experiment=1, item_link=2, item=3), third_fails)
        @test result isa ServerError && length(reqs) == 3
    end

    @testset "The body type can be changed on its own" begin
        for f in (() -> update_experiment(7; content_type=1), () -> update_item(7; content_type=1),
                  () -> update_experiment_template(7; content_type=1), () -> update_items_type(7; content_type=1),
                  () -> create_from_template(5; content_type=1),)
            @test JSON.parse(String(last(with_answers(f, canned_answer))[end].body)) == Dict("content_type" => 1)
        end
    end

    @testset "The body type of a new, empty entry" begin
        for f in (create_experiment, create_item, create_experiment_template, create_items_type)
            @test JSON.parse(String(last(with_answers(() -> f(title="T", content_type=1), canned_answer))[1].body)) ==
                  Dict("title" => "T", "content_type" => 1)
        end
    end

    @testset "A write answered by a web page or plain text was not applied" begin
        for f in (() -> tag_experiment(7, "t"), () -> update_experiment(7; title="x"), () -> delete_item(7)),
            text in ("<html>log in</html>", "503 Service Unavailable")
            @test first(with_answers(f, (_, _) -> HTTP.Response(200, text))) isa ParseError
        end
    end

    @testset "A POST that got an empty 200 was not applied" begin
        for f in (() -> tag_experiment(7, "t"), () -> link_items(7, 8), () -> add_favorite_tag("t"))
            for answer in (HTTP.Response(200, ""), HTTP.Response(200, "\n"), HTTP.Response(204, ""))
                @test first(with_answers(f, (_, _) -> answer)) isa ParseError
            end
        end
        # The published API allows this answer for compounds
        @test first(with_answers(() -> create_compound(name="x"), (_, _) ->
            HTTP.Response(200, ["Location" => "https://example.com/api/v2/compounds/42"], ""))) == 42
    end

    @testset "Giving an entry away works although the giver can no longer read it" begin
        for f in (transfer_experiment_owner, transfer_item_owner)
            result, _ = with_answers(() -> f(7; userid=21, team=5), (m, t) -> HTTP.Response(200, ""))
            @test isnothing(result)
        end
    end

    @testset "create_container finds the row it made, or says it cannot" begin
        rows(before, added...) = (method, target) -> method == "POST" ? created("x/3") :
            reply([Dict("id" => id, "storage_id" => s)
                   for (id, s) in (any(r -> r.method == "POST", LOG) ? [before; added...] : before)])
        make() = create_container(:items, 7; storage_id=3, qty_stored=1)
        @test first(with_answers(make, rows([5 => 3, 9 => 3], 7 => 3, 11 => 4))) == 7
        @test first(with_answers(make, rows([5 => 3], 11 => 4))) isa ParseError
        # Meanwhile one that was there before is moved to this place, and the new one away
        moved = (method, target) -> method == "POST" ? created("x/3") : reply(any(r -> r.method == "POST", LOG) ?
            [Dict("id" => 9, "storage_id" => 3), Dict("id" => 10, "storage_id" => 4)] : [Dict("id" => 9, "storage_id" => 4)])
        @test first(with_answers(make, moved)) isa ParseError
        # The listing fails after the container was made: do not invite a second try
        broken = (method, target) -> method == "POST" ? created("x/3") :
            any(r -> r.method == "POST", LOG) ? HTTP.Response(500, "") : reply([])
        @test occursin("was created", sprint(showerror, first(with_answers(make, broken))))
        # Someone else adds one to the same place at the same moment
        @test first(with_answers(make, rows([5 => 3], 9 => 3, 10 => 3))) isa ParseError
    end

    @testset "post_instance_action without a new ID" begin
        for loc in ([], ["Location" => "/api/v2/instance"], ["Location" => "/api/v2/instance/x"])
            result, _ = with_answers(() -> post_instance_action("test"), (m, t) -> HTTP.Response(201, loc, ""))
            @test isnothing(result)
        end
    end

    @testset "test_connection" begin
        out = tempname()
        show_user(user) = (open(io -> redirect_stdout(() -> with_answers(test_connection, (m, t) -> reply(user)), io), out, "w"); read(out, String))
        @test show_user(Dict("fullname" => "A. Person", "email" => "a@example.org")) == "Connected to eLabFTW as A. Person (a@example.org)\n"
        @test show_user(Dict("userid" => 1)) == "Connected to eLabFTW as Unknown ()\n"
    end
end
