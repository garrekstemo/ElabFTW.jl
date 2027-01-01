# Raw-data Retrieval

Download the instrument files of an entry into a project's own folder, with
the measurement settings needed to index them, and keep nothing else from the
entry: no body, comments, links or personal fields, and no copy in the
download cache.

```julia
r = pull_experiment_files(16552, "data/elab/16552")
r.files     # (path, name, upload_id, filesize, sha256, verified) of each raw file
r.skipped   # names of plots, photos, documents and processed exports
r.fields    # measurement extra fields: (name, value, unit)
r.form      # request-form rows named in form_keys
```

```@docs
pull_experiment_files
pull_item_files
is_generated_file
measurement_fields
form_fields
```
