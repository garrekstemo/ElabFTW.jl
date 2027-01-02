# Every public function that talks to eLabFTW, with the exact requests it must
# send. test_endpoints.jl checks these requests and runs the safety checks
# (read-only mode, no repeated writes, errors on unusable answers) on each row.
#
# A row is `call => requests`. A request is `"METHOD path"`, or
# `"METHOD path" => body` for a JSON body. Requests are answered by
# `canned_answer` in test_endpoints.jl, not by the mock server's own routes.

const ANY_FILE = joinpath(@__DIR__, "runtests.jl")     # some file to upload
const MULTIPART = :multipart                            # body checked elsewhere
const Q20 = "limit=20&offset=0&order=date&sort=desc"

const FILTERS = (limit=5, offset=10, order=:title, sort=:asc, cat=[1, 2], owner=3, state=2, status=4, scope=2,
    related=8, related_origin=:items, full=1, compound=9, extra_fields=["A", "B c"], reaction_q="Pd(PPh3)4",
    reaction_structure="c1=C#N", reaction_structure_type=:smarts, reaction_role=:catalyst,
    reaction_compound=10, reaction_item=11, reaction_key="ab"^32)
const FILTERS_1 = "limit=5&offset=10&order=title&sort=asc"
const FILTERS_2 = "category=1,2&owner=3&state=2&status=4&scope=2"
const FILTERS_3 = "related=8&related_origin=items&full=1&compound=9&extra_fields[]=A&extra_fields[]=B%20c" *
    "&reaction_q=Pd%28PPh3%294&reaction_structure=c1%3DC%23N&reaction_structure_type=smarts" *
    "&reaction_role=catalyst&reaction_compound=10&reaction_item=11&reaction_key=" * "ab"^32

# Functions that exist once for experiments and once for items.
function entity_rows(p, f)
    [
    (() -> f.get(7)) => ["GET /$p/7"],
    (() -> f.list()) => ["GET /$p?$Q20"],
    (() -> f.list(; FILTERS...)) => ["GET /$p?$FILTERS_1&$FILTERS_2&$FILTERS_3"],
    (() -> f.list(reaction_structure="CC", reaction_exact=true)) => ["GET /$p?$Q20&reaction_structure=CC&reaction_exact=1"],
    (() -> f.search(; query="a&b c", tags=["x y", "z"], extended="rating:>3", FILTERS...)) =>
        ["GET /$p?$FILTERS_1&q=a%26b%20c&tags[]=x%20y&tags[]=z&$FILTERS_2&extended=rating%3A%3E3&$FILTERS_3"],
    (() -> f.create(title="T", body="B", category=3, metadata=Dict("a" => 1))) =>
        ["POST /$p" => Dict("title" => "T", "body" => "B", "content_type" => 2, "category" => 3, "metadata" => "{\"a\":1}")],
    (() -> f.update(7; title="T", body="<p>", content_type=1, metadata="{}", rating=4)) =>
        ["PATCH /$p/7" => Dict("title" => "T", "body" => "<p>", "content_type" => 1, "metadata" => "{}", "rating" => 4)],
    (() -> f.update(7; title="T")) => ["PATCH /$p/7" => Dict("title" => "T")],
    (() -> f.delete(7)) => ["DELETE /$p/7"],
    (() -> f.duplicate(7)) => ["POST /$p/7" => Dict("action" => "duplicate", "copyFiles" => false, "linkToOriginal" => true)],
    (() -> f.duplicate(7; copy_files=true, link_to_original=false)) =>
        ["POST /$p/7" => Dict("action" => "duplicate", "copyFiles" => true, "linkToOriginal" => false)],
    (() -> f.tag(7, "t")) => ["POST /$p/7/tags" => Dict("tag" => "t")],
    (() -> f.tag(7, ["t", "u"])) => ["POST /$p/7/tags" => Dict("tag" => "t"), "POST /$p/7/tags" => Dict("tag" => "u")],
    (() -> f.untag(7, 8)) => ["PATCH /$p/7/tags/8" => Dict("action" => "unreference")],
    (() -> f.list_tags(7)) => ["GET /$p/7/tags"],
    (() -> f.clear_tags(7)) => ["DELETE /$p/7/tags"],
    (() -> f.add_step(7, "S")) => ["POST /$p/7/steps" => Dict("body" => "S")],
    (() -> f.add_step(7, "S"; group_id=5)) => ["POST /$p/7/steps" => Dict("body" => "S", "group_id" => 5)],
    (() -> f.list_steps(7)) => ["GET /$p/7/steps"],
    (() -> f.finish_step(7, 8)) => ["PATCH /$p/7/steps/8" => Dict("action" => "finish")],
    (() -> f.update_step(7, 8; body="S", deadline=Dates.DateTime(2026, 5, 1, 12), is_immutable=1, group_id=3)) =>
        ["PATCH /$p/7/steps/8" => Dict("body" => "S", "deadline" => "2026-05-01 12:00:00", "is_immutable" => 1, "group_id" => 3)],
    (() -> f.update_step(7, 8; group_id=:default)) => ["PATCH /$p/7/steps/8" => Dict("group_id" => nothing)],
    (() -> f.notif_step(7, 8)) => ["PATCH /$p/7/steps/8" => Dict("action" => "notif")],
    (() -> f.delete_step(7, 8)) => ["DELETE /$p/7/steps/8"],
    (() -> f.upload(7, ANY_FILE)) => ["POST /$p/7/uploads" => MULTIPART],
    (() -> f.upload(7, ANY_FILE; group_id=4)) => ["POST /$p/7/uploads" => MULTIPART],
    (() -> f.list_uploads(7)) => ["GET /$p/7/uploads"],
    (() -> f.list_uploads(7; state=2)) => ["GET /$p/7/uploads?state=2"],
    (() -> f.list_uploads(7; state=[1, 2])) => ["GET /$p/7/uploads?state=1,2"],
    (() -> f.update_upload(7, 8; real_name="n", comment="c", state=2)) =>
        ["PATCH /$p/7/uploads/8" => Dict("action" => "update", "real_name" => "n", "comment" => "c", "state" => 2)],
    (() -> f.replace_upload(7, 8, ANY_FILE)) => ["POST /$p/7/uploads/8" => MULTIPART],
    (() -> f.delete_upload(7, 8)) => ["DELETE /$p/7/uploads/8"],
    (() -> f.download(7, 8)) => ["GET /$p/7/uploads/8?format=binary"],
    (() -> f.pull(7, mktempdir(); fields=false)) => ["GET /$p/7/uploads"],
    (() -> f.lock(7)) => ["PATCH /$p/7" => Dict("action" => "lock")],
    (() -> f.pin(7)) => ["PATCH /$p/7" => Dict("action" => "pin")],
    (() -> f.timestamp(7)) => ["PATCH /$p/7" => Dict("action" => "timestamp")],
    (() -> f.force_lock(7)) => ["PATCH /$p/7" => Dict("action" => "forcelock")],
    (() -> f.force_unlock(7)) => ["PATCH /$p/7" => Dict("action" => "forceunlock")],
    (() -> f.sign(7; passphrase="p", meaning=:review)) =>
        ["PATCH /$p/7" => Dict("action" => "sign", "passphrase" => "p", "meaning" => 40)],
    (() -> f.transfer(7; userid=21, team=5)) => ["PATCH /$p/7" => Dict("action" => "updateowner", "userid" => 21, "team" => 5)],
    (() -> f.comment(7, "c")) => ["POST /$p/7/comments" => Dict("comment" => "c")],
    (() -> f.list_comments(7)) => ["GET /$p/7/comments"],
    (() -> f.delete_many(query="q")) => ["GET /$p?limit=100&offset=0&order=id&sort=asc&q=q&scope=1"],
    (() -> f.tag_many("t"; query="q", scope=2)) => ["GET /$p?limit=100&offset=0&order=id&sort=asc&q=q&scope=2"],
    (() -> f.tag_many(["t"]; tags=["a"])) => ["GET /$p?limit=100&offset=0&order=id&sort=asc&tags[]=a&scope=1"],
    (() -> f.update_many(query="q", new_body="b")) => ["GET /$p?limit=100&offset=0&order=id&sort=asc&q=q&scope=1"],
    ]
end

const EXPERIMENT_FUNCTIONS = (
    get=get_experiment, list=list_experiments, search=search_experiments, create=create_experiment,
    update=update_experiment, delete=delete_experiment, duplicate=duplicate_experiment,
    tag=tag_experiment, untag=untag_experiment, list_tags=list_experiment_tags, clear_tags=clear_experiment_tags,
    add_step=add_step, list_steps=list_steps, finish_step=finish_step, update_step=update_step,
    notif_step=notif_step, delete_step=delete_step, upload=upload_to_experiment,
    list_uploads=list_experiment_uploads, update_upload=update_experiment_upload,
    replace_upload=replace_experiment_upload, delete_upload=delete_experiment_upload,
    download=download_experiment_upload, pull=pull_experiment_files, lock=lock_experiment, pin=pin_experiment,
    timestamp=timestamp_experiment, force_lock=force_lock_experiment, force_unlock=force_unlock_experiment,
    sign=sign_experiment, transfer=transfer_experiment_owner, comment=comment_experiment,
    list_comments=list_experiment_comments, delete_many=delete_experiments, tag_many=tag_experiments,
    update_many=update_experiments)

const ITEM_FUNCTIONS = (
    get=get_item, list=list_items, search=search_items, create=create_item,
    update=update_item, delete=delete_item, duplicate=duplicate_item,
    tag=tag_item, untag=untag_item, list_tags=list_item_tags, clear_tags=clear_item_tags,
    add_step=add_item_step, list_steps=list_item_steps, finish_step=finish_item_step, update_step=update_item_step,
    notif_step=notif_item_step, delete_step=delete_item_step, upload=upload_to_item,
    list_uploads=list_item_uploads, update_upload=update_item_upload,
    replace_upload=replace_item_upload, delete_upload=delete_item_upload,
    download=download_item_upload, pull=pull_item_files, lock=lock_item, pin=pin_item,
    timestamp=timestamp_item, force_lock=force_lock_item, force_unlock=force_unlock_item,
    sign=sign_item, transfer=transfer_item_owner, comment=comment_item,
    list_comments=list_item_comments, delete_many=delete_items, tag_many=tag_items,
    update_many=update_items)

# Functions that exist once for step groups and once for upload groups.
group_rows(kind, f) = [
    (() -> f.list(:items, 7)) => ["GET /items/7/$(kind)_groups"],
    (() -> f.get(:items, 7, 3)) => ["GET /items/7/$(kind)_groups/3"],
    (() -> f.create(:experiments_templates, 7, "G")) => ["POST /experiments_templates/7/$(kind)_groups" => Dict("title" => "G")],
    (() -> f.rename(:items, 7, 3, "H")) => ["PATCH /items/7/$(kind)_groups/3" => Dict("title" => "H")],
    (() -> f.delete(:items, 7, 3)) => ["DELETE /items/7/$(kind)_groups/3"],
    (() -> f.reorder(:items, 7, [3, 2])) => ["PATCH /items/7/$(kind)_groups" => Dict("ordering" => [3, 2])],
    (() -> f.move(:items, 7, [nothing => [1], 3 => [5, 4]])) => ["PATCH /items/7/$(kind)s" =>
        Dict("grouped_ordering" => [Dict("group_id" => nothing, "$(kind)_ids" => [1]), Dict("group_id" => 3, "$(kind)_ids" => [5, 4])])],
]
const STEP_GROUP_FUNCTIONS = (list=list_step_groups, get=get_step_group, create=create_step_group,
    rename=rename_step_group, delete=delete_step_group, reorder=reorder_step_groups, move=reorder_steps)
const UPLOAD_GROUP_FUNCTIONS = (list=list_upload_groups, get=get_upload_group, create=create_upload_group,
    rename=rename_upload_group, delete=delete_upload_group, reorder=reorder_upload_groups, move=reorder_uploads)

const COMPONENT = Dict("role" => "solvent", "name" => "MeOH")

const ENDPOINTS = Pair[
    entity_rows("experiments", EXPERIMENT_FUNCTIONS)
    entity_rows("items", ITEM_FUNCTIONS)
    group_rows("step", STEP_GROUP_FUNCTIONS)
    group_rows("upload", UPLOAD_GROUP_FUNCTIONS)
    Pair[
    test_connection => ["GET /users/me"],
    instance_info => ["GET /info"],
    (() -> elabftw_http("GET", "api/v2/info"; query=Dict("b" => "x y", "a" => 1))) => ["GET /info?a=1&b=x%20y"],
    (() -> elabftw_http("GET", "api/v2/items?state=2"; query=Dict("limit" => 5))) => ["GET /items?state=2&limit=5"],
    (() -> elabftw_http("GET", "api/v2/items"; query=Dict())) => ["GET /items"],
    (() -> elabftw_http("patch", "/api/v2/items/7"; body=Dict("title" => "x"))) => ["PATCH /items/7" => Dict("title" => "x")],
    (() -> elabftw_http("POST", "/api/v2/items")) => ["POST /items" => Dict()],
    (() -> elabftw_http("DELETE", "/api/v2/items/7")) => ["DELETE /items/7"],
    (() -> create_from_template(5; title="T", tags=["a"])) =>
        ["POST /experiments" => Dict("template" => 5), "PATCH /experiments/99" => Dict("title" => "T"),
         "POST /experiments/99/tags" => Dict("tag" => "a")],
    (() -> create_from_template(5; body="B", tags=["a"])) =>
        ["POST /experiments" => Dict("template" => 5), "PATCH /experiments/99" => Dict("body" => "B", "content_type" => 2),
         "POST /experiments/99/tags" => Dict("tag" => "a")],
    (() -> download_elabftw_file(7, 9)) => ["GET /items/7/uploads/9?format=binary"],
    (() -> log_to_elab(title="T", body="B", tags=["a"], attachments=[ANY_FILE])) =>
        ["POST /experiments" => Dict("title" => "T", "body" => "B", "content_type" => 2),
         "POST /experiments/99/uploads" => MULTIPART, "POST /experiments/99/tags" => Dict("tag" => "a")],
    # Links
    (() -> link_experiments(7, 8)) => ["POST /experiments/7/experiments_links/8" => Dict()],
    (() -> unlink_experiments(7, 8)) => ["DELETE /experiments/7/experiments_links/8"],
    (() -> list_experiment_links(7)) => ["GET /experiments/7/experiments_links"],
    (() -> link_experiment_to_item(7, 8)) => ["POST /experiments/7/items_links/8" => Dict()],
    (() -> unlink_experiment_from_item(7, 8)) => ["DELETE /experiments/7/items_links/8"],
    (() -> list_experiment_item_links(7)) => ["GET /experiments/7/items_links"],
    (() -> link_item_to_experiment(7, 8)) => ["POST /items/7/experiments_links/8" => Dict()],
    (() -> unlink_item_from_experiment(7, 8)) => ["DELETE /items/7/experiments_links/8"],
    (() -> list_item_experiment_links(7)) => ["GET /items/7/experiments_links"],
    (() -> link_items(7, 8)) => ["POST /items/7/items_links/8" => Dict()],
    (() -> unlink_items(7, 8)) => ["DELETE /items/7/items_links/8"],
    (() -> list_item_links(7)) => ["GET /items/7/items_links"],
    # Comments and revisions
    (() -> create_comment(:items, 7, "c")) => ["POST /items/7/comments" => Dict("comment" => "c")],
    (() -> list_comments(:items, 7)) => ["GET /items/7/comments"],
    (() -> get_comment(:items, 7, 8)) => ["GET /items/7/comments/8"],
    (() -> update_comment(:items, 7, 8, "d")) => ["PATCH /items/7/comments/8" => Dict("comment" => "d")],
    (() -> delete_comment(:items, 7, 8)) => ["DELETE /items/7/comments/8"],
    (() -> list_revisions(:items, 7)) => ["GET /items/7/revisions"],
    (() -> get_revision(:items, 7, 8)) => ["GET /items/7/revisions/8"],
    (() -> restore_revision(:items, 7, 8)) => ["PATCH /items/7/revisions/8" => Dict("action" => "replace")],
    # Templates
    (() -> list_experiment_templates(limit=5, offset=2)) => ["GET /experiments_templates?limit=5&offset=2"],
    (() -> create_experiment_template(title="T", body="B")) => ["POST /experiments_templates" => Dict("title" => "T", "body" => "B", "content_type" => 2)],
    (() -> get_experiment_template(7)) => ["GET /experiments_templates/7"],
    (() -> update_experiment_template(7; title="T", body="B", content_type=1)) => 
        ["PATCH /experiments_templates/7" => Dict("title" => "T", "body" => "B", "content_type" => 1)],
    (() -> delete_experiment_template(7)) => ["DELETE /experiments_templates/7"],
    (() -> duplicate_experiment_template(7)) => ["POST /experiments_templates/7" => Dict("action" => "duplicate")],
    (() -> list_items_types(limit=5, offset=2)) => ["GET /items_types?limit=5&offset=2"],
    (() -> create_items_type(title="T", body="B", metadata=Dict("a" => 1))) => 
        ["POST /items_types" => Dict("title" => "T", "body" => "B", "content_type" => 2, "metadata" => "{\"a\":1}")],
    (() -> get_items_type(7)) => ["GET /items_types/7"],
    (() -> update_items_type(7; title="T", body="B", metadata=Dict("a" => 1))) => 
        ["PATCH /items_types/7" => Dict("title" => "T", "body" => "B", "content_type" => 2, "metadata" => "{\"a\":1}")],
    (() -> delete_items_type(7)) => ["DELETE /items_types/7"],
    (() -> update_entries_from_template(:items_types, 7)) => ["PATCH /items_types/7" => Dict("action" => "updateentries")],
    # Team. The server says "resources" for item categories but "items" for item statuses.
    list_team_tags => ["GET /teams/current/tags"],
    (() -> rename_team_tag(7, "n")) => ["PATCH /teams/current/tags/7" => Dict("action" => "updatetag", "tag" => "n")],
    (() -> delete_team_tag(7)) => ["DELETE /teams/current/tags/7"],
    list_experiments_categories => ["GET /teams/current/experiments_categories"],
    list_items_categories => ["GET /teams/current/resources_categories"],
    (() -> create_category(:items; title="T", color="aaaaaa", color_fg="000000")) =>
        ["POST /teams/current/resources_categories" => Dict("name" => "T", "color" => "aaaaaa", "color_fg" => "000000")],
    (() -> create_category(:experiments; title="T")) => ["POST /teams/current/experiments_categories" => Dict("name" => "T")],
    (() -> get_category(:items, 7)) => ["GET /teams/current/resources_categories/7"],
    (() -> update_category(:experiments, 7; title="T", color="a", color_fg="b")) =>
        ["PATCH /teams/current/experiments_categories/7" => Dict("title" => "T", "color" => "a", "color_fg" => "b")],
    (() -> delete_category(:experiments, 7)) => ["DELETE /teams/current/experiments_categories/7"],
    (() -> list_status(:items)) => ["GET /teams/current/items_status"],
    (() -> create_status(:experiments; title="T", color="a")) =>
        ["POST /teams/current/experiments_status" => Dict("name" => "T", "color" => "a")],
    (() -> get_status(:items, 7)) => ["GET /teams/current/items_status/7"],
    (() -> update_status(:items, 7; title="T", color="a")) =>
        ["PATCH /teams/current/items_status/7" => Dict("title" => "T", "color" => "a")],
    (() -> delete_status(:items, 7)) => ["DELETE /teams/current/items_status/7"],
    # Events. /events/{id} takes an item ID, /event/{id} an event ID.
    list_events => ["GET /events?limit=20&offset=0"],
    (() -> list_events(limit=5, offset=1, approval_status=[2, 3], userid=5, approver=7,
                       start=Dates.DateTime(2026, 7, 1, 9), end_="2026-07-02")) =>
        ["GET /events?limit=5&offset=1&approval_status=2%2C3&userid=5&approver=7&start=2026-07-01&end=2026-07-02"],
    (() -> list_item_events(7)) => ["GET /events/7"],
    (() -> create_event(item=7, title="T", start=Dates.DateTime(2026, 3, 1, 9), end_="2026-03-01 10:00:00",
                        recurrence=(frequency="daily", interval=2, until=Dates.Date(2026, 4, 7)))) =>
        ["POST /events/7" => Dict("title" => "T", "start" => "2026-03-01 09:00:00", "end" => "2026-03-01 10:00:00",
                                  "recurrence" => Dict("frequency" => "daily", "interval" => 2, "until" => "2026-04-07"))],
    (() -> get_event(7)) => ["GET /event/7"],
    # The API changes one field per request
    (() -> update_event(7; title="T", start="s", end_="e", experiment=1, item_link=2, item=3)) =>
        ["PATCH /event/7" => Dict("target" => "title", "content" => "T"),
         "PATCH /event/7" => Dict("target" => "datetime", "start" => "s", "end" => "e"),
         "PATCH /event/7" => Dict("target" => "experiment", "id" => 1),
         "PATCH /event/7" => Dict("target" => "item_link", "id" => 2),
         "PATCH /event/7" => Dict("target" => "item", "id" => 3)],
    (() -> delete_event(7)) => ["DELETE /event/7"],
    (() -> list_event_recurrences(7)) => ["GET /event/7/recurrences"],
    (() -> update_event_recurrences(7; title="T")) => ["PATCH /event/7/recurrences" => Dict("target" => "title", "title" => "T")],
    (() -> update_event_recurrences(7; title="T", start="s", end_="e", future=true)) =>
        ["PATCH /event/7/recurrences?future=true" => Dict("target" => "datetime", "start" => "s", "end" => "e", "title" => "T")],
    (() -> delete_event_recurrences(7)) => ["DELETE /event/7/recurrences"],
    (() -> delete_event_recurrences(7; following=true)) => ["DELETE /event/7/recurrences?recursive=true"],
    (() -> decide_event_approval(7, :rejected; comment="c")) =>
        ["PATCH /event/7" => Dict("action" => "update", "target" => "approval", "decision" => "rejected", "comment" => "c")],
    # Compounds
    list_compounds => ["GET /compounds?limit=20&offset=0"],
    (() -> list_compounds(q="a b", limit=5, offset=2)) => ["GET /compounds?limit=5&offset=2&q=a%20b"],
    (() -> list_compounds(order=:id, sort=:asc)) => ["GET /compounds?limit=20&offset=0&order=id&sort=asc"],
    (() -> create_compound(name="N", is_toxic=true)) => ["POST /compounds" => Dict("name" => "N", "is_toxic" => true)],
    (() -> get_compound(7)) => ["GET /compounds/7"],
    (() -> update_compound(7; name="N", is_toxic=1, is_flammable=false)) =>
        ["PATCH /compounds/7" => Dict("name" => "N", "is_toxic" => "on", "is_flammable" => "off")],
    (() -> import_compound(cid=2244)) =>     # looks for an existing one first, and afterwards at what it got
        ["GET /compounds?limit=100&offset=0&q=2244&order=id&sort=asc", "POST /compounds" => Dict("action" => "duplicate", "cid" => 2244),
         "GET /compounds/99"],
    (() -> delete_compound(7)) => ["DELETE /compounds/7"],
    (() -> link_compound(:items, 7, 8)) => ["POST /items/7/compounds_links/8" => Dict()],
    (() -> list_compound_links(:items, 7)) => ["GET /items/7/compounds_links"],
    list_ghs_statements => ["GET /ghs_statements"],
    (() -> list_compound_ghs_statements(7)) => ["GET /compounds/7/ghs_statements"],
    (() -> get_compound_ghs_statement(7, 8)) => ["GET /compounds/7/ghs_statements/8"],
    (() -> add_compound_ghs_statement(7, "H225")) => ["POST /compounds/7/ghs_statements" => Dict("code" => "H225")],
    (() -> remove_compound_ghs_statement(7, 8)) => ["DELETE /compounds/7/ghs_statements/8"],
    # Reactions
    (() -> list_reactions(:items, 7)) => ["GET /items/7/reactions"],
    (() -> list_reactions(:items, 7; history_of=3)) => ["GET /items/7/reactions?history_of=3"],
    (() -> get_reaction(:items, 7, 3)) => ["GET /items/7/reactions/3"],
    (() -> create_reaction(:items, 7; title="R", components=[COMPONENT], atmosphere="N2")) =>
        ["POST /items/7/reactions" => Dict("title" => "R", "components" => [COMPONENT], "atmosphere" => "N2")],
    (() -> update_reaction(:items, 7, 3; version=4, title="S")) => ["PATCH /items/7/reactions/3" => Dict("version" => 4, "title" => "S")],
    (() -> update_reaction(:items, 7, 3; components=[COMPONENT])) =>      # reads the version first
        ["GET /items/7/reactions/3", "PATCH /items/7/reactions/3" => Dict("version" => 6, "components" => [COMPONENT])],
    (() -> delete_reaction(:items, 7, 3)) => ["DELETE /items/7/reactions/3"],
    (() -> calculate_reaction(:items, 7; components=[COMPONENT])) =>
        ["PATCH /items/7/reactions" => Dict("action" => "calculate", "components" => [COMPONENT])],
    (() -> download_reaction_preview(:items, 7, 3, tempname())) => ["GET /items/7/reactions/3?format=binary"],
    # Storage
    list_storage_units => ["GET /storage_units"],
    (() -> list_storage_units(hierarchy=true)) => ["GET /storage_units?hierarchy=true"],
    (() -> get_storage_unit(7)) => ["GET /storage_units/7"],
    (() -> create_storage_unit(name="F", parent_id=2, capacity=3)) =>
        ["POST /storage_units" => Dict("name" => "F", "parent_id" => 2, "capacity" => 3)],
    (() -> update_storage_unit(7; name="F", parent_id=2, capacity=3)) =>
        ["PATCH /storage_units/7" => Dict("name" => "F", "parent_id" => 2, "capacity" => 3)],
    (() -> rename_storage_unit(7, "F"; parent_id=2)) => ["PATCH /storage_units/7" => Dict("name" => "F", "parent_id" => 2)],
    (() -> delete_storage_unit(7)) => ["DELETE /storage_units/7"],
    (() -> download_storage_unit_hazards(7, tempname())) => ["GET /storage_units/7?format=pdf"],
    (() -> list_containers(:items, 7)) => ["GET /items/7/containers"],
    (() -> get_container(:items, 7, 8)) => ["GET /items/7/containers/8"],
    (() -> create_container(:items, 7; storage_id=3, qty_stored=5, qty_unit="g")) =>
        ["GET /items/7/containers",
         "POST /items/7/containers/3" => Dict("storage_id" => 3, "qty_stored" => 5, "qty_unit" => "g"), "GET /items/7/containers"],
    (() -> update_container(:items, 7, 8; qty_stored=2, qty_unit="g", storage_id=3)) =>
        ["PATCH /items/7/containers/8" => Dict("qty_stored" => 2, "qty_unit" => "g", "storage_id" => 3)],
    (() -> delete_container(:items, 7, 8)) => ["DELETE /items/7/containers/8"],
    (() -> destroy_container(:items, 7, 8; deletion_reason=70, deletion_comment="c")) =>
        ["PATCH /items/7/containers/8" => Dict("action" => "destroy", "deletion_reason" => 70, "deletion_comment" => "c")],
    # Utility
    (() -> post_instance_action("test"; email="a@example.org")) => ["POST /instance" => Dict("action" => "test", "email" => "a@example.org")],
    list_favorite_tags => ["GET /favtags"],
    (() -> add_favorite_tag("t")) => ["POST /favtags" => Dict("tag" => "t")],
    (() -> remove_favorite_tag(7)) => ["DELETE /favtags/7"],
    (() -> import_file(ANY_FILE; category=3)) => ["POST /import" => MULTIPART],
    (() -> create_export(:items, 7)) => ["GET /items/7?format=eln"],
    (() -> download_export(:items, 7, tempname(); format="pdf")) => ["GET /items/7?format=pdf"],
    (() -> search_extra_fields_keys(q="a b", limit=5, type=:items)) => ["GET /extra_fields_keys?q=a%20b&limit=5&type=items"],
    (() -> create_upload_from_string(:items, 7; real_name="f.json", file_type=:json, content="{}", group_id=2)) =>
        ["POST /items/7/uploads" => Dict("action" => "createfromstring", "real_name" => "f.json", "file_type" => "json",
                                         "content" => "{}", "group_id" => 2)],
    ]
]

# Exported functions that never send a request.
const NO_REQUEST = Set([
    :configure_elabftw, :elabftw_enabled, :disable_elabftw, :enable_elabftw, :clear_elabftw_cache,
    :elabftw_cache_info, :is_generated_file, :measurement_fields, :form_fields, :reaction_component,
    :print_experiments, :print_items, :print_tags, :tags_from_sample])

# What a healthy server would say. A POST creates entry 99.
function canned_answer(method, target)
    method == "POST" && return HTTP.Response(201, ["Location" => "/api/v2/things/99"], "")
    method == "DELETE" && return HTTP.Response(204, "")
    path = first(split(target, "?"))
    occursin("=elnhtml", target) && return HTTP.Response(200, ["Content-Type" => "text/html; charset=UTF-8"], WHOLE["html"])
    occursin("/reactions/", target) && occursin("format=", target) && return HTTP.Response(200, ["Content-Type" => "image/png"], WHOLE["png"])
    occursin("format=", target) && return named(occursin("pdf", target) ? WHOLE["pdf"] :
        occursin("png", target) ? WHOLE["png"] : occursin(r"=(eln|zip)", target) ? WHOLE["zip"] : occursin("svg", target) ? WHOLE["svg"] : "the file")
    # Endings of listings; everything else is a single record
    one = occursin(r"/(\d+|me|info)$", path) && !occursin(r"/events/\d+$", path) || method == "PATCH"
    # create_container compares the listings before and after its POST
    endswith(path, "/containers") && return reply([Dict("id" => i, "storage_id" => 3)
        for i in (97, 98) if i == 97 || any(r -> r.method == "POST", LOG)])
    return reply(one ? Dict("id" => 7, "version" => 6, "name" => "N") : [])
end

# Answer every request with `respond(method, target)` while running `f`, and
# return f's result (or exception) with the requests that arrived.
function with_answers(@nospecialize(f), @nospecialize(respond))
    empty!(LOG)
    result = with_hook(() -> try f() catch e; e end, (method, rest, req) -> respond(method, String(req.target)))
    return result, copy(LOG)
end

method_path(r) = "$(r.method) $(replace(r.target, "/api/v2" => ""; count=1))"
iswrite(r) = r.method != "GET"
