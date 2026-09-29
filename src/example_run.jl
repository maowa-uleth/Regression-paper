include(joinpath(@__DIR__, "run_all_opf.jl"))

# Put this opf_separate folder next to your existing data folder.
# Alternatively, set project_dir to the absolute path of your project.
project_dir = dirname(@__DIR__)
case = "case118"

case_file = joinpath(project_dir, "cases", case * ".m")
coefficient_file = joinpath(
    project_dir, "data", case, case * "_branch_specific_regression_coefficients.csv"
)

# Edit this list once. All four functions receive the same values.
demand_multipliers = [
    1.0, 1.05, 1.01, 1.08, 0.98,
    0.975, 1.03, 1.05, 0.98, 1.01,
]

results = run_all_opf(
    case_file;
    coefficient_file = coefficient_file,
    demand_multipliers = demand_multipliers,
    output_root = joinpath(project_dir, "data", case),
    silent = true,  # Use false to see Ipopt iteration logs.
)

# # The same fields are available for AC, DC, Quadratic, and Regression.
# display(results.AC.average_bus)
# display(results.AC.average_gen)
# display(results.Regression.cost_results)
# display(results.cost_comparison)
