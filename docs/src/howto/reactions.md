# Reactions and stoichiometry

eLabFTW 6.1.0 can attach structured reactions to an entry. A reaction holds its conditions (temperature, time, pressure, atmosphere) and a list of components, each with a role and a planned and/or actual quantity. The server then works out the amounts, equivalents, and yield for you. This guide logs a room-temperature ZIF-8 synthesis (zinc nitrate hexahydrate and 2-methylimidazole in methanol) as a reaction on an experiment.

Reactions need an eLabFTW 6.1.0 server or newer.

## Units

Decimal fields use fixed internal units: `temperature_c` in °C, `duration_s` in seconds, `pressure_pa` in Pa, `molecular_weight` in g/mol, `density_g_ml` in g/mL, `concentration_mol_l` in mol/L, and `purity_percent` in %. You can send them as Julia numbers. The server returns them as decimal strings (`"25"`, `"297.49"`), so call `parse(Float64, x)` before doing arithmetic on them.

## Building the components

[`reaction_component`](@ref) builds one row of the stoichiometry table. `role` must be one of [`REACTION_ROLES`](@ref); any other `reaction_component` field is passed through as a keyword argument:

```julia
using ElabFTW

zn = reaction_component(role="reactant", name="Zinc nitrate hexahydrate",
    molecular_formula="Zn(NO3)2·6H2O", molecular_weight=297.49,
    planned_value=0.595, planned_unit="g", planned_basis="mass")

hmim = reaction_component(role="reactant", name="2-Methylimidazole",
    smiles="Cc1ncc[nH]1", molecular_formula="C4H6N2", molecular_weight=82.10,
    planned_value=8, planned_unit="eq", planned_basis="equivalents")

meoh = reaction_component(role="solvent", name="Methanol", smiles="CO",
    molecular_weight=32.04, density_g_ml=0.792,
    planned_value=40, planned_unit="mL", planned_basis="volume")

zif8 = reaction_component(role="product", name="ZIF-8",
    molecular_formula="Zn(C4H5N2)2", molecular_weight=227.6)
```

A planned quantity is a `planned_value` plus a `planned_unit` (`g`, `mg`, `mL`, `uL`, `mol`, `mmol`, or `eq`) and a `planned_basis` (`mass`, `volume`, `amount`, or `equivalents`). Here the 2-methylimidazole is given as 8 equivalents of the zinc salt instead of a mass, and the server converts it to mol and grams. For a stock solution, set `material_form="solution"` and `concentration_mol_l`, and give a volume.

Each component also gets a random `component_key` (a UUID). The key lets you name a component before the reaction exists, for example as the equivalents reference. You can link a component to the Compounds database with `compound_id`, or to a specific bottle or batch resource with `item_id`. Creating a reaction never changes the Compounds database or the inventory.

Passing a role that is not in `REACTION_ROLES` throws an `ArgumentError` before anything is sent to the server:

```julia
reaction_component(role="oxidant", name="H2O2")   # ArgumentError
```

## Checking the numbers first

[`calculate_reaction`](@ref) sends the table to the server and returns the calculated quantities without saving anything. Use it to check the stoichiometry before writing to the notebook:

```julia
exp_id = create_experiment(title="ZIF-8 synthesis, RT, MeOH, batch 12")

calc = calculate_reaction(:experiments, exp_id;
    components=[zn, hmim, meoh, zif8],
    reference_component_key=zn["component_key"],
    yield_basis_component_key=zif8["component_key"])

for c in calc["components"]
    p = c["planned"]
    println(rpad(c["name"], 26), p["amount_mol"], " mol  ", p["mass_g"], " g")
end
```

`reference_component_key` sets which component counts as 1 equivalent, here the zinc salt (about 2.0 mmol). The 2-methylimidazole should come out at about 16 mmol, or 1.31 g to weigh out. Each component's `planned` and `actual` objects hold `mass_g`, `volume_ml`, `amount_mol`, `equivalents`, `theoretical_amount_mol`, and `yield_percent`. Any value the server can't work out is `nothing`.

## Logging the reaction

When the numbers look right, save the reaction with [`create_reaction`](@ref). It returns the reaction ID:

```julia
rid = create_reaction(:experiments, exp_id;
    title="ZIF-8 (Zn(NO3)2 + 2-MeIm, 1:8, MeOH)",
    components=[zn, hmim, meoh, zif8],
    reference_component_key=zn["component_key"],
    yield_basis_component_key=zif8["component_key"],
    temperature_c=25, duration_s=24 * 3600, atmosphere="air",
    conditions_notes="Zn salt and 2-MeIm each in 20 mL MeOH; combined, stirred 24 h.")

r = get_reaction(:experiments, exp_id, rid)
r["version"]           # 1
r["reaction_smiles"]   # reactants>agents>products, from the components' SMILES
```

The server also computes `reaction_key`, a hash of the InChIKeys of the reactants and products. Two reactions with the same key are the same transformation. It is `nothing` when a reactant or product has no InChIKey.

## Recording the result

When the product has been collected, dried, and weighed, add the actual mass. A `components` list sent to [`update_reaction`](@ref) **replaces the whole list**, so start from the stored components (which carry their server `component_key`s) and edit them:

```julia
r = get_reaction(:experiments, exp_id, rid)
comps = [Dict{String, Any}(c) for c in r["components"]]
product = only(filter(c -> c["role"] == "product", comps))
product["actual_value"] = 0.38
product["actual_unit"] = "g"
product["actual_basis"] = "mass"

r = update_reaction(:experiments, exp_id, rid; version=r["version"],
    components=comps,
    conditions_notes=r["conditions_notes"] * " Centrifuged, washed 3× MeOH, dried 80 °C.")

product = only(filter(c -> c["role"] == "product", r["components"]))
product["actual"]["yield_percent"]   # about 83 (0.38 g of a theoretical 0.455 g)
```

Fields you leave out keep their stored values. To change only the conditions, leave out `components` and the component list stays as it is.

## Concurrent edits

Every update needs the `version` you last read. The server increments it on each save, and a stale version fails with a 400 `ClientError`, so a script can't overwrite a colleague's change without noticing:

```julia
try
    update_reaction(:experiments, exp_id, rid; version=1, atmosphere="N2")
catch e
    e isa ClientError && e.status == 400 || rethrow()
    @warn "Reaction changed since it was read; re-fetching"
end
```

If you leave out `version`, `update_reaction` fetches the reaction first and uses its current version. That is fine for a one-off script, but it gives up the protection above.

## History, deletion, and previews

Every saved version is kept as a revision snapshot:

```julia
for s in list_reactions(:experiments, exp_id; history_of=rid)
    println("v", s["version"], ": ", s["title"])
end
```

[`delete_reaction`](@ref) is a soft delete. The reaction disappears from `list_reactions` and `get_reaction`, but `history_of` still returns its snapshots.

If the reaction was saved with a drawing (`preview_png`, a base64 PNG, usually written by the Ketcher editor in the web UI), [`download_reaction_preview`](@ref) saves it to disk. It throws `NotFoundError` when there is no preview:

```julia
try
    download_reaction_preview(:experiments, exp_id, rid, "figures/zif8_scheme.png")
catch e
    e isa NotFoundError || rethrow()
end
```

## Reactions on resources and templates

The same functions work on `:items`, `:experiments_templates`, and `:items_types`. For example, you can attach the reaction to the item for the ZIF-8 batch rather than the experiment, or keep a standard recipe on a template:

```julia
batch = create_item(title="ZIF-8 batch 12")
create_reaction(:items, batch; title="ZIF-8 synthesis", components=[zn, hmim, meoh, zif8])
```

## See also

- [Reactions](../reference/reactions.md): the full API reference
- [Compounds and Chemical Inventory](compounds.md): compound records to link with `compound_id`
