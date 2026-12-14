using Documenter
using Documenter.Remotes: GitHub
using ElabFTW

makedocs(
    sitename = "ElabFTW.jl",
    modules = [ElabFTW],
    repo = GitHub("garrekstemo", "ElabFTW.jl"),
    checkdocs = :exports,
    format = Documenter.HTML(
        prettyurls = get(ENV, "CI", nothing) == "true",
        repolink = "https://github.com/garrekstemo/ElabFTW.jl",
    ),
    pages = [
        "Home" => "index.md",
        "Tutorials" => [
            "Iterative Experiment" => "tutorials/iterative_experiment.md",
            "Items and Linking" => "tutorials/items_and_linking.md",
        ],
        "How-To Guides" => [
            "Tagging Conventions" => "howto/tagging_conventions.md",
            "Idempotent Logging" => "howto/idempotent_logging.md",
            "Batch Operations" => "howto/batch_operations.md",
            "Compounds and Chemical Inventory" => "howto/compounds.md",
            "Reactions and Stoichiometry" => "howto/reactions.md",
            "Scheduler Events and Bookings" => "howto/events.md",
            "Metadata Forms and Extra Fields" => "howto/extra_fields.md",
        ],
        "Reference" => [
            "Configuration" => "reference/configuration.md",
            "Errors and HTTP" => "reference/errors.md",
            "Experiments" => "reference/experiments.md",
            "Items" => "reference/items.md",
            "Actions" => "reference/actions.md",
            "Links" => "reference/links.md",
            "Comments" => "reference/comments.md",
            "Templates" => "reference/templates.md",
            "Team" => "reference/team.md",
            "Batch Operations" => "reference/batch.md",
            "Events" => "reference/events.md",
            "Compounds" => "reference/compounds.md",
            "Reactions" => "reference/reactions.md",
            "Storage" => "reference/storage.md",
            "Revisions" => "reference/revisions.md",
            "Step and Upload Groups" => "reference/groups.md",
            "Utility" => "reference/utility.md",
            "Cache" => "reference/cache.md",
            "Raw-data Retrieval" => "reference/pull.md",
            "Provenance" => "reference/provenance.md",
            "Printing" => "reference/printing.md",
        ],
    ],
)

deploydocs(
    repo = "github.com/garrekstemo/ElabFTW.jl.git",
    devbranch = "main",
    push_preview = true,
)
