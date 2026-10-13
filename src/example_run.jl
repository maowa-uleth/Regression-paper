include(joinpath(@__DIR__, "run_all_opf.jl"))


# set project_dir to the absolute path of your project.
project_dir = dirname(@__DIR__)
case = "case5"

case_file = joinpath(project_dir, "cases", case * ".m")
coefficient_file = joinpath(
    project_dir, "data", case, case * "_branch_specific_regression_coefficients.csv"
)

# Fixed reference snapshot used by Linear for every demand multiplier.
# scene_id = 2
linear_reference_file = joinpath(
    project_dir, "data", "results", "1runs",
    case * ".csv",
)

# Edit this list once. All five functions receive the same values.
demand_multipliers = [
    1.0, 1.05, 1.01, 1.08, 0.98,
    0.975, 1.03, 1.05, 0.98, 1.01,
]

results = run_all_opf(
    case_file;
    coefficient_file = coefficient_file,
    linear_reference_file = linear_reference_file,
    # Preserve the attached formula. To use CSV va_fr/va_to instead, choose
    # :angle_difference (angles must be in radians).
    linear_reference_angle_mode = :voltage_difference,
    linear_penalty_weight = 1.0,
    demand_multipliers = demand_multipliers,
    output_root = joinpath(project_dir, "data", case),
    silent = true,  # Use false to see Ipopt iteration logs.
)

# The same fields are available for AC, DC, Quadratic, Regression, and Linear.
# display(results.AC.average_bus)
# display(results.AC.average_gen)
# display(results.Regression.cost_results)
# display(results.cost_comparison)

# # New method's values and successful-run averages:
# display(results.Linear.average_bus)
# display(results.Linear.average_gen)
# display(results.Linear.average_cost)

# Run your existing error/plot scripts separately after producing these CSVs.
# Add "Linear" to their method lists to include the fifth method.
