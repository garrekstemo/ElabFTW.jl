@testset "Event recurrences and approvals" begin
    item_id = create_item(title="Cryostat")
    other_item = create_item(title="Glovebox")
    events_col = mock.state.collections["events"]

    @testset "list_item_events" begin
        e1 = create_event(item=item_id, title="Solo",
            start="2026-03-01 09:00:00", end_="2026-03-01 10:00:00")
        e2 = create_event(item=other_item, title="Elsewhere",
            start="2026-03-01 09:00:00", end_="2026-03-01 10:00:00")
        evs = list_item_events(item_id)
        @test evs isa Vector
        @test [e["id"] for e in evs] == [e1]
        @test [e["id"] for e in list_item_events(other_item)] == [e2]
        @test isempty(list_item_events(999_999))
        delete_event(e1)
        delete_event(e2)
    end

    @testset "recurring create (count)" begin
        id = create_event(item=item_id, title="Weekly",
            start="2026-03-02 09:00:00", end_="2026-03-02 10:30:00",
            recurrence=Dict("frequency" => "weekly", "interval" => 1, "count" => 4))
        @test id isa Int
        occ = list_event_recurrences(id)
        @test length(occ) == 4
        @test occ[1]["id"] == id   # Location points at the first occurrence
        @test [o["recurrence_index"] for o in occ] == 0:3
        @test length(unique(o["recurrence_id"] for o in occ)) == 1
        @test [o["start"] for o in occ] == ["2026-03-02 09:00:00", "2026-03-09 09:00:00",
                                             "2026-03-16 09:00:00", "2026-03-23 09:00:00"]
        @test all(o -> o["end"][12:end] == "10:30:00", occ)
        # any occurrence identifies the recurrence
        @test [o["id"] for o in list_event_recurrences(occ[3]["id"])] == [o["id"] for o in occ]
        @test length(list_item_events(item_id)) == 4

        # whole-recurrence title update (default) returns the patched event
        patched = update_event_recurrences(occ[2]["id"]; title="Renamed")
        @test patched["id"] == occ[2]["id"]
        @test all(o -> o["title"] == "Renamed", list_event_recurrences(id))

        # future=true only touches the selected and later occurrences
        update_event_recurrences(occ[3]["id"]; title="Later", future=true)
        @test [o["title"] for o in list_event_recurrences(id)] ==
              ["Renamed", "Renamed", "Later", "Later"]

        # datetime shift, future only; title may accompany it
        update_event_recurrences(occ[3]["id"];
            start="2026-03-16 10:00:00", end_=DateTime(2026, 3, 16, 11, 30), future=true,
            title="Shifted")
        starts = [o["start"] for o in list_event_recurrences(id)]
        @test starts == ["2026-03-02 09:00:00", "2026-03-09 09:00:00",
                         "2026-03-16 10:00:00", "2026-03-23 10:00:00"]
        @test list_event_recurrences(id)[4]["title"] == "Shifted"

        # shift the whole recurrence
        update_event_recurrences(id; start="2026-03-02 08:00:00", end_="2026-03-02 09:30:00")
        @test list_event_recurrences(id)[1]["start"] == "2026-03-02 08:00:00"
        @test list_event_recurrences(id)[4]["start"] == "2026-03-23 09:00:00"

        # argument validation
        @test_throws ArgumentError update_event_recurrences(id; start="2026-03-02 08:00:00")
        @test_throws ArgumentError update_event_recurrences(id; end_="2026-03-02 08:00:00")
        @test_throws ArgumentError update_event_recurrences(id)

        # delete this and the following occurrences
        delete_event_recurrences(occ[3]["id"]; following=true)
        @test [o["id"] for o in list_event_recurrences(id)] == [occ[1]["id"], occ[2]["id"]]
        # delete the whole recurrence
        delete_event_recurrences(occ[2]["id"])
        @test_throws NotFoundError get_event(occ[1]["id"])
        @test_throws NotFoundError list_event_recurrences(occ[1]["id"])
    end

    @testset "recurrence variants" begin
        # until (inclusive), NamedTuple + Date
        id = create_event(item=item_id, title="Daily",
            start="2026-04-01 09:00:00", end_="2026-04-01 10:00:00",
            recurrence=(frequency="daily", interval=2, until=Date(2026, 4, 7)))
        @test [o["start"][1:10] for o in list_event_recurrences(id)] ==
              ["2026-04-01", "2026-04-03", "2026-04-05", "2026-04-07"]
        delete_event_recurrences(id)

        # weekly on selected weekdays (2026-04-06 is a Monday)
        id = create_event(item=item_id, title="MonWed",
            start="2026-04-06 09:00:00", end_="2026-04-06 10:00:00",
            recurrence=(frequency="weekly", interval=1, weekdays=[1, 3], count=4))
        @test [o["start"][1:10] for o in list_event_recurrences(id)] ==
              ["2026-04-06", "2026-04-08", "2026-04-13", "2026-04-15"]
        delete_event_recurrences(id)

        # monthly keeps the day of month
        id = create_event(item=item_id, title="Monthly",
            start=DateTime(2026, 4, 15, 9), end_=DateTime(2026, 4, 15, 10),
            recurrence=(frequency="monthly", interval=1, count=3))
        @test [o["start"][1:10] for o in list_event_recurrences(id)] ==
              ["2026-04-15", "2026-05-15", "2026-06-15"]
        delete_event_recurrences(id)
    end

    @testset "invalid recurrences are rejected by the server" begin
        mk(rec) = create_event(item=item_id, title="Bad",
            start="2026-01-31 09:00:00", end_="2026-01-31 10:00:00", recurrence=rec)
        # both or neither of count / until
        @test_throws ClientError mk((frequency="daily", interval=1))
        @test_throws ClientError mk((frequency="daily", interval=1, count=2, until="2026-02-10"))
        @test_throws ClientError mk((frequency="yearly", interval=1, count=2))
        @test_throws ClientError mk((frequency="daily", interval=0, count=2))
        @test_throws ClientError mk((frequency="daily", interval=1, count=101))
        # monthly from the 31st fails when a month has no such day
        @test_throws ClientError mk((frequency="monthly", interval=1, count=2))
        # weekdays must include the first booking's weekday (2026-01-31 is a Saturday)
        @test_throws ClientError mk((frequency="weekly", interval=1, weekdays=[1], count=2))
        @test isempty(filter(e -> e["title"] == "Bad", list_events(limit=100)))
    end

    @testset "non-recurring event" begin
        id = create_event(item=item_id, title="Plain",
            start="2026-05-01 09:00:00", end_="2026-05-01 10:00:00")
        @test_throws ClientError list_event_recurrences(id)
        delete_event(id)
    end

    @testset "update_event item" begin
        id = create_event(item=item_id, title="Series",
            start="2026-06-01 09:00:00", end_="2026-06-01 10:00:00",
            recurrence=(frequency="daily", interval=1, count=3))
        occ = list_event_recurrences(id)
        update_event(occ[2]["id"]; item=other_item)
        @test get_event(occ[2]["id"])["items_id"] == other_item
        # the moved occurrence is detached from the recurrence
        @test [o["id"] for o in list_event_recurrences(id)] == [occ[1]["id"], occ[3]["id"]]
        @test [e["id"] for e in list_item_events(other_item)] == [occ[2]["id"]]
        @test_throws NotFoundError update_event(occ[1]["id"]; item=999_999)
        delete_event_recurrences(id)
        delete_event(occ[2]["id"])
    end

    @testset "approvals" begin
        pending = create_event(item=item_id, title="Needs approval",
            start="2026-07-01 09:00:00", end_="2026-07-01 10:00:00")
        rejected_later = create_event(item=item_id, title="Also pending",
            start="2026-07-02 09:00:00", end_="2026-07-02 10:00:00")
        plain = create_event(item=item_id, title="No approval",
            start="2026-07-03 09:00:00", end_="2026-07-03 10:00:00")
        for id in (pending, rejected_later)
            events_col[id]["approval_status"] = 1
            events_col[id]["_approvers"] = [7]
        end
        events_col[pending]["userid"] = 5

        @test_throws NotFoundError decide_event_approval(999_999, :approved)
        @test_throws ArgumentError decide_event_approval(pending, :maybe)
        @test_throws ArgumentError decide_event_approval(pending, :pending)
        # cannot decide a booking that is not pending
        @test_throws ClientError decide_event_approval(plain, :approved)

        decide_event_approval(pending, :approved)
        e = get_event(pending)
        @test e["approval_status"] == 2
        @test e["approval_comment"] === nothing
        # already decided
        @test_throws ClientError decide_event_approval(pending, :rejected)

        decide_event_approval(rejected_later, :rejected; comment="Maintenance")
        e = get_event(rejected_later)
        @test e["approval_status"] == 3
        @test e["approval_comment"] == "Maintenance"

        # list filters; the default status set is 0,1,2 so rejected is hidden
        ids(evs) = sort([x["id"] for x in evs])
        @test ids(list_events(limit=100)) == sort([pending, plain])
        @test ids(list_events(limit=100, approval_status=3)) == [rejected_later]
        @test ids(list_events(limit=100, approval_status=[2, 3])) == sort([pending, rejected_later])
        @test ids(list_events(limit=100, approval_status="0,2,3")) == sort([pending, rejected_later, plain])
        @test ids(list_events(limit=100, userid=5)) == [pending]
        @test ids(list_events(limit=100, approver=7, approval_status=[0, 1, 2, 3])) ==
              sort([pending, rejected_later])
        @test isempty(list_events(limit=100, approver=8))
        @test ids(list_events(limit=100, start="2026-07-02", end_="2026-07-03")) == [plain]
        @test ids(list_events(limit=100, start=Date(2026, 7, 1), end_=Date(2026, 7, 1))) == [pending]
        @test ids(list_events(limit=100, start=DateTime(2026, 7, 3))) == [plain]

        for id in (pending, rejected_later, plain)
            delete_event(id)
        end
    end

    delete_item(item_id)
    delete_item(other_item)
end
