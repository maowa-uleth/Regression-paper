The four OPF formulations are in separate Julia files. Each model constructs
and solves its own optimization problem. `run_all_opf.jl` calls all four for
each demand multiplier and saves their outputs separately.

| File | Function or purpose |
| --- | --- |
| `ac_opf.jl` | `run_ac_opf` |
| `dc_opf.jl` | `run_dc_opf` |
| `quadratic_opf.jl` | `run_quadratic_opf` |
| `regression_opf.jl` | `run_regression_opf` and the coefficient CSV loader |
| `save_results.jl` | CSV writing and averages |
| `run_all_opf.jl` | Shared multiplier loop with four explicit function calls |
| `example_run.jl` | Editable case, coefficient path, and multiplier list |

Put the `opf_separate` folder beside your existing `data` folder. In
`example_run.jl`, edit the case name, coefficient path, and multipliers. From
the project directory, run:

```julia
include("opf_separate/example_run.jl")
```

The required packages are PowerModels, JuMP, Ipopt, CSV, and DataFrames, plus
Julia's Statistics standard library. Use the Julia environment in which your
original OPF scripts run. These files preserve the supplied equations and
Ipopt settings. They have not been executed numerically in this environment
because Julia, your case file, and your coefficient CSV are unavailable here.

The example uses `data/cases/case118.m` and
`data/Sigma_0.01/case118/Regression/case118_branch_specific_regression_coefficients.csv`.
The coefficient CSV is loaded once and reused in all scenarios. Its columns
must match your original regression code. Missing, nonfinite, or duplicate
coefficient entries cause an error rather than skipping branch equations.
The optional `branch_index` column supports distinct coefficients for parallel
lines; otherwise each oriented `fromBus_toBus` ID selects one shared row.

Outputs go into `data/case118/AC`, `data/case118/DC`,
`data/case118/Quadratic`, and `data/case118/Regression`. Set `output_root`
to choose a different parent folder.

Each method's folder contains:

| Path within method folder | Contents |
| --- | --- |
| `run_01/bus_results.csv` | `va` and `vm` for each bus in run 1 |
| `run_01/gen_results.csv` | `pg` for each generator in run 1 |
| `run_01/cost_results.csv` | Cost, times, multiplier, and solve status for run 1 |
| `run_02/`, etc. | The corresponding files for subsequent runs |
| `all_bus_results.csv` | Bus results from all successful runs |
| `all_gen_results.csv` | Generator results from all successful runs |
| `cost_results.csv` | One row for every requested run, including failures |
| `average_bus_results.csv` | `va_avg` and `vm_avg` for each bus |
| `average_gen_results.csv` | `pg_avg` for each generator |

Branch results are also saved when returned by the model. Quadratic and
regression generator files retain `qg`. At the parent level,
`demand_scenarios.csv` records the shared multipliers and `cost_comparison.csv`
compares all four methods' costs, times, and statuses by run.

`solver_time_seconds` comes from `JuMP.solve_time(model)`.
`wall_time_seconds` times the entire model function call, including data copying,
model construction, optimization, result extraction, and any Julia compilation.
It excludes file I/O and the initial shared case/CSV reads. First calls can
take longer because of compilation; use the solver-time column to compare
reported solve durations.

Every model starts from the same original case. A multiplier of 1.05 sets
each original load's `pd` and `qd` to 1.05 times their original values. It does
not multiply the preceding run's demands. DC does not model reactive demand.

The saved `va` values are in radians. `vm` and `pg` are per unit. Multiply `pg`
by `baseMVA` to obtain MW. DC uses the fixed voltage magnitude `vm = 1.0`.
Generation costs use the parsed case's objective units without extra scaling.

Averages are calculated separately for each bus or generator using that
method's successful runs. `n_successful_runs` gives the denominator. Failed
solves have missing costs and header-only per-run bus/generator files. If all
runs fail, average tables are empty. `all_success` in the comparison table
identifies scenarios solved successfully by all four methods. An average of
solved states need not itself be a feasible state.

To load the functions without launching a batch:

```julia
include("opf_separate/run_all_opf.jl")
```

To call only one model, include just its file and pass a parsed case:

```julia
include("opf_separate/regression_opf.jl")
base_data = PowerModels.parse_file(case_file)
coefficients = load_regression_coefficients(coefficient_file)
one_run = run_regression_opf(
    base_data;
    coefficients = coefficients,
    demand_multiplier = 1.05,
    run_id = 1,
)
```

The individual model functions return their results. The driver uses
`save_run!` and `save_averages` to write the CSV files. The regression file also
retains `run_linear_opf` as an alias for earlier code. Its squared-voltage terms,
quadratic objective, and thermal constraints are preserved as supplied.

After a batch, access the outputs directly:

```julia
results.AC.all_bus
results.DC.all_gen
results.Quadratic.average_bus
results.Regression.average_gen
results.Regression.cost_results
results.cost_comparison
```

Rerunning with the same output root replaces files for the same method and run
IDs. Use a different output root if you want to retain an earlier experiment.
