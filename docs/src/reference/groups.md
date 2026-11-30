# Step and Upload Groups

Organise steps and attachments of experiments, resources and their templates
into named groups (eLabFTW 6.1.0). The Default group is implicit; its members
have a `null` `group_id`. Entity types: `:experiments`, `:items`,
`:experiments_templates`, `:items_types`.

## Step groups

```@docs
list_step_groups
get_step_group
create_step_group
rename_step_group
delete_step_group
reorder_step_groups
reorder_steps
```

## Upload groups

```@docs
list_upload_groups
get_upload_group
create_upload_group
rename_upload_group
delete_upload_group
reorder_upload_groups
reorder_uploads
```
