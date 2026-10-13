# Five separate OPF methods

This folder runs AC, DC, Quadratic, Regression, and the supplied reference-based
Linear formulation for exactly the same demand multipliers.

| File | Function |
| --- | --- |
| ac_opf.jl | run_ac_opf |
| dc_opf.jl | run_dc_opf |
| quadratic_opf.jl | run_quadratic_opf |
| regression_opf.jl | run_regression_opf |
| linear_opf.jl | run_linear_opf and load_linear_reference |
| run_all_opf.jl | Calls the five functions for every multiplier |
| save_results.jl | Saves individual runs and successful-run averages |
| example_run.jl | Editable paths, case, multipliers, and settings |
| average_errors.jl | Earlier, optional average-results error utilities |

## Run

Put `opf_separate` beside your existing `data` folder. Edit `example_run.jl`:
choose your case, regression coefficient file, and Linear reference file.
The default case is case118; change it to case300 to match your attached example.
Use the Julia environment where your original scripts work, with PowerModels,
JuMP, Ipopt, CSV, DataFrames, and Statistics available. From the project directory:

```julia
include("opf_separate/example_run.jl")
```

Or call the driver directly:

```julia
include("opf_separate/run_all_opf.jl")
case = "case300"
results = run_all_opf(
    joinpath("data", "cases", case * ".m");
    coefficient_file = joinpath("data", "Sigma_0.01", case, "Regression",
        case * "_branch_specific_regression_coefficients.csv"),
    linear_reference_file = joinpath("data", "results", "dataset", case,
        case * "_splitset_1.csv"),
    demand_multipliers = [1.0, 1.05, 1.01, 1.08, 0.98, 0.975, 1.03, 1.05, 0.98, 1.01],
    linear_reference_angle_mode = :voltage_difference,
    linear_penalty_weight = 1.0,
    output_root = joinpath("data", case),
    silent = true,
)
```

Each function deep-copies the original parsed case and scales its original `pd`
and `qd` once. Scaling never accumulates between runs. DC omits reactive demand.
The regression coefficients and Linear reference CSV are each loaded once.
The Linear reference is a **fixed snapshot**, reused for all demand multipliers;
`scene_id` selects that snapshot, not the demand-run number.

## Linear reference input and equations

Required CSV columns:

- `branch_id`: oriented `fromBus_toBus`, matching the MATPOWER branch.
- `volatge_magnitude_from` and `volatge_magnitude_to`: finite, positive per-unit
  reference magnitudes. This spelling matches your file. `vm_fr`/`vm_to` and
  `voltage_magnitude_from`/`voltage_magnitude_to` are also accepted.
- Optional `branch_index`: use MATPOWER/PowerModels branch IDs to distinguish
  parallel branches. Without it, each oriented bus pair selects a shared row.

Supply one snapshot per reference file. Duplicate keys and missing branches
cause an error before solving rather than leaving unconstrained branch flows.
Unused reference rows are permitted.

**Your source sets the Taylor reference angle to a voltage-magnitude difference.**
The default `:voltage_difference` explicitly preserves this behavior. To instead
use the reference voltage-angle difference, supply `va_fr` and `va_to` columns
in radians and choose `linear_reference_angle_mode = :angle_difference`.
This option changes the model coefficients; it is not enabled silently.

The four branch-flow equations, two slack inequalities, bounds, thermal limits,
and penalty are retained from your supplied source. Unused `x` and `y` variables
were omitted. Although named Linear, this model retains squared voltage variables,
quadratic generator costs, and quadratic thermal constraints; it still uses Ipopt.
The old alias that mapped `run_linear_opf` to Regression has been removed.
Use `run_regression_opf` for that earlier method.

To call Linear alone:

```julia
include("opf_separate/linear_opf.jl")
base_data = PowerModels.parse_file("data/cases/case300.m")
reference = load_linear_reference("data/results/dataset/case300/case300_splitset_1.csv")
one_run = run_linear_opf(base_data;
    reference = reference, demand_multiplier = 1.05, run_id = 1)
```

Individual model functions return tables; the shared driver handles CSV writes.

## Saved results

Each of `data/<case>/AC`, `DC`, `Quadratic`, `Regression`, and `Linear` contains:

| File | Contents |
| --- | --- |
| run_01/bus_results.csv, etc. | Each bus's vm and va for that run |
| run_01/gen_results.csv, etc. | Each generator's pg (and qg where modeled) |
| run_01/cost_results.csv, etc. | Costs, times, demand multiplier, solve status |
| run_01/branch_results.csv, etc. | Branch results where returned by the method |
| all_bus_results.csv | All successful bus results |
| all_gen_results.csv | All successful generator results |
| cost_results.csv | Every requested run, including failed solves |
| average_bus_results.csv | vm_avg and va_avg by bus |
| average_gen_results.csv | pg_avg by generator |
| average_cost_results.csv | Mean costs and successful-scenario metadata |

Linear also saves `reference_settings.csv` with its input path and settings.
At the parent level, `demand_scenarios.csv` records the shared multipliers, and
`cost_comparison.csv` contains cost, generation cost, penalty, solver time,
wall time, status, and success columns for all five methods. `all_success` means
all five solved that scenario successfully.

**Cost definitions:** `cost` (and `linear_cost`) is the complete objective,
including Linear's `penalty_weight * sum(z)`. `generation_cost` excludes that
penalty; `penalty_cost` records it separately. For the other four methods,
generation cost equals objective and penalty is zero. Use the
`*_generation_cost` columns for comparisons of generation costs alone.
Average files retain `cost_avg` and additionally provide `generation_cost_avg`
and `penalty_cost_avg`.

`solver_time_seconds` is JuMP's reported solve duration. `wall_time_seconds`
includes copying, building, solving, extracting results, and Julia compilation,
but excludes CSV writing and initial shared input-file reads.

Angles are in radians; vm and pg are per unit. Multiply pg by baseMVA for MW.
DC saves fixed vm = 1.0. Each method averages only its successful runs. Failed
solves have missing cost and empty per-run value files; all-failed average bus
and generator tables are empty. Different successful scenario sets generate a
warning. Their independently calculated means need not represent feasible states.
Rerunning the same output root replaces files for the same method/run IDs.

Access the new results through `results.Linear.average_bus`, `.average_gen`,
`.average_cost`, and `.cost_results`.

## Existing error and plot scripts

The example produces OPF outputs without automatically executing error or plot
scripts. Add `Linear` / `linear` to the method/prefix lists in your existing
scripts to include it. The bundled `average_errors.jl` is the earlier utility
for DC, Quadratic, and Regression and uses the mean of individual relative
errors. It is **not** the later ratio-of-sums error formula you requested;
keep using your separate `opf_errors_ratio_of_sums.jl` for that formula.

## Validation

The integration and copied branch equations were checked statically. Numerical
OPF runs have not been performed here: Julia and your MATPOWER/reference/
coefficient input files are unavailable in this environment. Run the example
in your existing Julia project to check feasibility and numerical results.
