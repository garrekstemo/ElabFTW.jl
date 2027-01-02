"""
# ElabFTW.jl — Julia client for eLabFTW API v2

Full read/write access to eLabFTW for experiment logging,
item/resource management, batch operations, analysis steps, cross-entity
linking, comments, templates, scheduler events (including recurring
bookings), compounds with GHS hazard statements, chemical reactions, and
step and attachment groups.

# Configuration

Set up eLabFTW connection (typically in startup.jl or environment):

```julia
using ElabFTW
configure_elabftw(
    url = "https://your-instance.elabftw.net",
    api_key = ENV["ELABFTW_API_KEY"]
)
test_connection()  # Verify credentials
```

Or set `ELABFTW_URL` and `ELABFTW_API_KEY` environment variables for
automatic configuration on package load. Set `ELABFTW_READONLY=1` as well (or
pass `readonly=true`) for scripts that must never change anything in eLabFTW.

# Usage

```julia
# Log analysis results
log_to_elab(title="FTIR fit", body="Results here")

# Track analysis steps
id = create_experiment(title="TA kinetics analysis")
s1 = add_step(id, "Load and inspect raw data")
s2 = add_step(id, "Fit single exponential with IRF")
finish_step(id, s1)

# Link related experiments
link_experiments(id, previous_id)

# Manage lab resources
sample_id = create_item(title="MoS2 sample A", category=5)
link_experiment_to_item(id, sample_id)

# Browse experiments and items
exps = search_experiments(tags=["ftir"])
print_experiments(exps)
```

# Caching

Downloaded files are cached in `~/.cache/elabftw/`. The cache is checked
before making API requests. Clear with `clear_elabftw_cache()`.
"""
module ElabFTW

using HTTP, JSON, Dates
import SHA
using FileWatching.Pidfile: mkpidlock

# Infrastructure (must be loaded first)
include("errors.jl")
include("config.jl")
include("http.jl")
include("cache.jl")

# Generic helpers (used by entity-specific wrappers)
include("entity_helpers.jl")
include("subresource_helpers.jl")

# Entity-specific public APIs
include("experiments.jl")
include("items.jl")
include("actions.jl")

# Cross-cutting features
include("links.jl")
include("comments.jl")
include("templates.jl")
include("team.jl")

# Batch operations
include("batch.jl")

# Additional API coverage
include("events.jl")
include("compounds.jl")
include("reactions.jl")
include("storage.jl")
include("revisions.jl")
include("groups.jl")
include("utility.jl")

# Raw-data retrieval without keeping the entry
include("pull.jl")

# High-level provenance and printing
include("provenance.jl")
include("printing.jl")

# Configuration
export configure_elabftw, elabftw_enabled, disable_elabftw, enable_elabftw
export test_connection

# HTTP escape hatch
export elabftw_http

# Errors
export ElabFTWError, HTTPError, NotConfiguredError
export AuthError, PermissionError, NotFoundError
export RateLimitError, ServerError, ClientError
export NetworkError, ParseError, ReadOnlyError, ChecksumError

# Cache
export clear_elabftw_cache, elabftw_cache_info
export download_elabftw_file, download_item_upload, download_experiment_upload

# Raw-data retrieval
export pull_experiment_files, pull_item_files, is_generated_file, measurement_fields, form_fields

# Experiments
export create_experiment, create_from_template
export update_experiment, upload_to_experiment
export tag_experiment, untag_experiment
export list_experiment_tags, clear_experiment_tags
export get_experiment, delete_experiment, duplicate_experiment
export list_experiments, search_experiments
export list_experiment_uploads, delete_experiment_upload
export add_step, list_steps, finish_step, delete_step
export update_step, notif_step
export link_experiments, list_experiment_links, unlink_experiments
export update_experiment_upload, replace_experiment_upload

# Items
export create_item, get_item, update_item, delete_item, duplicate_item
export list_items, search_items
export tag_item, untag_item, list_item_tags, clear_item_tags
export upload_to_item, list_item_uploads, delete_item_upload
export update_item_upload, replace_item_upload
export add_item_step, list_item_steps, finish_item_step, delete_item_step
export update_item_step, notif_item_step

# Actions (PatchAction on experiments/items)
export lock_experiment, pin_experiment, timestamp_experiment, sign_experiment
export lock_item, pin_item, timestamp_item, sign_item
export force_lock_experiment, force_unlock_experiment
export force_lock_item, force_unlock_item
export transfer_experiment_owner, transfer_item_owner
export SIGN_MEANING

# Cross-entity links
export link_experiment_to_item, unlink_experiment_from_item, list_experiment_item_links
export link_item_to_experiment, unlink_item_from_experiment, list_item_experiment_links
export link_items, unlink_items, list_item_links

# Comments
export create_comment, list_comments, get_comment, update_comment, delete_comment
export comment_experiment, list_experiment_comments
export comment_item, list_item_comments

# Templates
export list_experiment_templates, create_experiment_template
export get_experiment_template, update_experiment_template
export delete_experiment_template, duplicate_experiment_template
export list_items_types, create_items_type, get_items_type
export update_items_type, delete_items_type
export update_entries_from_template

# Team
export list_team_tags, rename_team_tag, delete_team_tag
export list_experiments_categories, list_items_categories
export create_category, get_category, update_category, delete_category
export list_status, create_status, get_status, update_status, delete_status

# Batch
export delete_experiments, tag_experiments, update_experiments
export delete_items, tag_items, update_items

# Events
export list_events, create_event, get_event, update_event, delete_event
export list_item_events, decide_event_approval
export list_event_recurrences, update_event_recurrences, delete_event_recurrences

# Compounds
export list_compounds, create_compound, get_compound, delete_compound
export update_compound, import_compound
export link_compound, list_compound_links
export list_ghs_statements, list_compound_ghs_statements, get_compound_ghs_statement
export add_compound_ghs_statement, remove_compound_ghs_statement

# Reactions
export REACTION_ROLES, reaction_component
export list_reactions, get_reaction, create_reaction, update_reaction, delete_reaction
export calculate_reaction, download_reaction_preview

# Storage units and containers
export list_storage_units, get_storage_unit, create_storage_unit
export update_storage_unit, rename_storage_unit, delete_storage_unit
export list_containers, get_container, create_container
export update_container, delete_container, destroy_container
export download_storage_unit_hazards

# Revisions
export list_revisions, get_revision, restore_revision

# Step and upload groups
export list_step_groups, get_step_group, create_step_group, rename_step_group
export delete_step_group, reorder_step_groups, reorder_steps
export list_upload_groups, get_upload_group, create_upload_group, rename_upload_group
export delete_upload_group, reorder_upload_groups, reorder_uploads

# Utility
export instance_info, post_instance_action
export list_favorite_tags, add_favorite_tag, remove_favorite_tag
export import_file, create_export, download_export
export search_extra_fields_keys, create_upload_from_string

# Printing
export print_experiments, print_items, print_tags

# Provenance
export log_to_elab, tags_from_sample

# Auto-configure from environment variables
function __init__()
    _PROGRAM[] = (Base.PROGRAM_FILE, abspath(Base.PROGRAM_FILE))
    url = get(ENV, "ELABFTW_URL", nothing)
    key = get(ENV, "ELABFTW_API_KEY", nothing)
    if !isnothing(url) && !isnothing(key) && !isempty(url) && !isempty(key)
        # A bad value must not stop the package from loading.
        try
            configure_elabftw(url=url, api_key=key)
        catch e
            @warn "eLabFTW not configured from the environment" reason=sprint(showerror, e)
        end
    end
end

end # module ElabFTW
