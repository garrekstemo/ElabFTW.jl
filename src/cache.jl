# eLabFTW file cache management

"""
    download_elabftw_file(item_id::Int, upload_id::Int; filename) -> String

Download a file attachment from an eLabFTW item and cache locally.
Returns the local file path.

!!! note "Deprecated"
    Use `download_item_upload` instead. This function is kept for backward compatibility.
"""
function download_elabftw_file(item_id::Int, upload_id::Int; filename::String="")
    return download_item_upload(item_id, upload_id; filename=filename)
end

"""
    download_item_upload(item_id::Int, upload_id::Int; filename) -> String

Download a file attachment from an eLabFTW item and cache locally.
Returns the local file path.

Files are cached per server, entry and upload, so two attachments with the same
name never stand in for each other. `filename` only sets the name on disk.
"""
download_item_upload(item_id::Int, upload_id::Int; filename::String="") =
    _download_upload("items", item_id, upload_id, filename)

"""
    download_experiment_upload(experiment_id::Int, upload_id::Int; filename) -> String

Download a file attachment from an eLabFTW experiment and cache locally.
Returns the local file path. See [`download_item_upload`](@ref).
"""
download_experiment_upload(experiment_id::Int, upload_id::Int; filename::String="") =
    _download_upload("experiments", experiment_id, upload_id, filename)

function _download_upload(entity_type::String, id::Int, upload_id::Int, filename::String)
    _check_enabled()
    cache_path = _get_cache_path(entity_type, id, upload_id, filename)
    isfile(cache_path) && return cache_path

    url = "$(_elabftw_config.url)/api/v2/$entity_type/$id/uploads/$upload_id?format=binary"
    response = _elabftw_request(url; accept="application/octet-stream")
    _check_download(response)
    _atomic_write(cache_path, response.body)
    @info "Downloaded and cached" path=cache_path
    return cache_path
end

# Everything this package caches lives under one subfolder of `cache_dir`, so
# clearing the cache cannot touch other files when `cache_dir` is a shared or
# mistyped folder.
_cache_root() = joinpath(_elabftw_config.cache_dir, "elabftw-uploads")

"""
    clear_elabftw_cache()

Clear the local eLabFTW file cache. Only the package's own `elabftw-uploads`
subfolder of `cache_dir` is removed. Files cached by version 0.4 and earlier sit
next to it in numbered folders; they are no longer used and can be deleted by
hand.
"""
function clear_elabftw_cache()
    isempty(_elabftw_config.cache_dir) && return         # not configured yet
    root = _cache_root()
    if isdir(root)
        rm(root; recursive=true)
        @info "eLabFTW cache cleared" path=root
    end
end

"""
    elabftw_cache_info() -> NamedTuple

Get information about the eLabFTW cache.
"""
function elabftw_cache_info()
    cache_dir = _elabftw_config.cache_dir
    root = _cache_root()
    if isempty(cache_dir) || !isdir(root)
        return (files=0, size_mb=0.0, path=cache_dir)
    end

    files = String[]
    total_size = 0
    for (root, dirs, filenames) in walkdir(root)
        for f in filenames
            path = joinpath(root, f)
            push!(files, path)
            total_size += filesize(path)
        end
    end

    return (
        files = length(files),
        size_mb = round(total_size / 1024^2, digits=2),
        path = cache_dir
    )
end

function _get_cache_path(entity_type::String, id::Int, upload_id::Int, filename::String)
    # No server-provided name: the content type is unknown, so use a neutral
    # extension rather than ".csv" (which falsely implies a CSV file).
    name = isempty(filename) ? "upload_$upload_id.bin" : _safe_filename(filename)
    server = replace(something(_elabftw_config.url, ""), r"^https?://"i => "")
    # The hash tells apart addresses that look the same once made safe for a path
    server = replace(server, r"[^A-Za-z0-9.-]" => "_") * "-" *
             bytes2hex(SHA.sha256(something(_elabftw_config.url, "")))[1:8]
    return joinpath(_cache_root(), server, entity_type, string(id), string(upload_id), name)
end
