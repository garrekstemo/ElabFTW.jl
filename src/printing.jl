# Pretty-printing for eLabFTW entities

# The entity-level `tags` field arrives from the API as a nullable pipe-joined
# string ("vsc|ftir" or JSON null → `nothing`). Tag-object arrays (the shape
# returned by the /tags subresource, e.g. `list_experiment_tags`) are accepted
# too for convenience.
# Character-safe truncation to a column width. NEVER slice strings with byte
# ranges (s[1:n]) after a char-count check — that throws StringIndexError on
# multibyte UTF-8 (e.g. Japanese titles). `first(s, n)` counts characters.
function _truncate(s::AbstractString, maxchars::Int)
    return length(s) > maxchars ? first(s, maxchars - 3) * "..." : s
end

# Nullable API fields print as blanks, not as the word "nothing".
_text(x) = isnothing(x) ? "" : string(x)

_format_tags(::Nothing) = ""
_format_tags(tags::AbstractString) = join(split(tags, '|'), ", ")
function _format_tags(tags::AbstractVector)
    return join([t isa AbstractDict ? _text(get(t, "tag", "")) : string(t) for t in tags], ", ")
end

"""
    print_experiments(experiments; io=stdout)

Print a formatted table of experiments. Pure formatting function — no API calls.

# Arguments
- `experiments::Vector` — Vector of experiment dicts (from `list_experiments` or `search_experiments`)
- `io::IO` — Output stream (default: stdout)

# Example
```julia
exps = search_experiments(tags=["ftir"])
print_experiments(exps)
```
"""
function print_experiments(experiments::Vector; io::IO=stdout)
    if isempty(experiments)
        println(io, "No experiments found.")
        return
    end

    println(io, rpad("ID", 8), rpad("Date", 12), rpad("Title", 52), "Tags")
    println(io, repeat("-", 80))

    for exp in experiments
        id = _text(get(exp, "id", ""))
        date = first(_text(get(exp, "date", "")), 10)
        t = _truncate(_text(get(exp, "title", "")), 50)
        tags_str = _format_tags(get(exp, "tags", nothing))
        println(io, rpad(id, 8), rpad(date, 12), rpad(t, 52), tags_str)
    end
end

"""
    print_items(items; io=stdout)

Print a formatted table of items/resources. Pure formatting function — no API calls.

# Arguments
- `items::Vector` — Vector of item dicts (from `list_items` or `search_items`)
- `io::IO` — Output stream (default: stdout)

# Example
```julia
items = search_items(tags=["instrument"])
print_items(items)
```
"""
function print_items(items::Vector; io::IO=stdout)
    if isempty(items)
        println(io, "No items found.")
        return
    end

    println(io, rpad("ID", 8), rpad("Category", 16), rpad("Title", 44), "Tags")
    println(io, repeat("-", 80))

    for item in items
        id = _text(get(item, "id", ""))
        cat = _truncate(_text(get(item, "category_title", get(item, "category", ""))), 14)
        t = _truncate(_text(get(item, "title", "")), 42)
        tags_str = _format_tags(get(item, "tags", nothing))
        println(io, rpad(id, 8), rpad(cat, 16), rpad(t, 44), tags_str)
    end
end

"""
    print_tags(tags::Vector; io::IO=stdout)

Pretty-print tag lists from `list_tags` (entity tags) or `list_team_tags` (team tags).

# Examples
```julia
print_tags(list_experiment_tags(experiment_id))
print_tags(list_team_tags())
```
"""
function print_tags(tags::Vector; io::IO=stdout)
    if isempty(tags)
        println(io, "No tags found.")
        return
    end

    # Detect entity vs team tags by key presence
    is_team = haskey(first(tags), "item_count")

    if is_team
        println(io, rpad("ID", 8), rpad("Tag", 32), "Experiments")
        println(io, repeat("-", 52))
        for t in tags
            id = _text(get(t, "id", ""))
            tag = _text(get(t, "tag", ""))
            count = _text(get(t, "item_count", ""))
            println(io, rpad(id, 8), rpad(tag, 32), count)
        end
    else
        println(io, rpad("ID", 8), "Tag")
        println(io, repeat("-", 32))
        for t in tags
            id = _text(get(t, "tag_id", ""))
            tag = _text(get(t, "tag", ""))
            println(io, rpad(id, 8), tag)
        end
    end
end
