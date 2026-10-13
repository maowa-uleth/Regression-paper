# Every model's full formulation is in its own file.
include(joinpath(@__DIR__, "ac_opf.jl"))
include(joinpath(@__DIR__, "dc_opf.jl"))
include(joinpath(@__DIR__, "quadratic_opf.jl"))
include(joinpath(@__DIR__, "regression_opf.jl"))
include(joinpath(@__DIR__, "linear_opf.jl"))
include(joinpath(@__DIR__, "save_results.jl"))

"""
    run_all_opf(case_file; coefficient_file, linear_reference_file, demand_multipliers, output_root, silent=true)

For each multiplier, call AC, DC, quadratic, regression, and Linear separately.
Each model deep-copies the same original case before scaling its demands.
The precomputed regression coefficients are loaded once and reused.

Results are written to output_root/AC, /DC, /Quadratic, /Regression, and /Linear.
With a case at data/cases/case118.m, the default root is data/case118.
Return .AC, .DC, .Quadratic, .Regression, and .Linear tables, plus .cost_comparison.
"""
function run_all_opf(
    case_file::AbstractString;
    coefficient_file::AbstractString,
    linear_reference_file::AbstractString,
    linear_reference_angle_mode::Symbol = :voltage_difference,
    linear_penalty_weight::Real = 1.0,
    demand_multipliers,
    output_root = nothing,
    silent::Bool = true,
)
    multipliers = Float64.(collect(demand_multipliers))
    if isempty(multipliers) || !all(x -> isfinite(x) && x >= 0.0, multipliers)
        throw(ArgumentError("Provide a nonempty list of finite, nonnegative demand multipliers."))
    end

    # No function receives the previous scenario's already-scaled data.
    base_data = PowerModels.parse_file(case_file)
    coefficients = load_regression_coefficients(coefficient_file)
    linear_reference = load_linear_reference(linear_reference_file)
    linear_reference_angle_mode in (:voltage_difference, :angle_difference) ||
        error("Invalid linear_reference_angle_mode")
    isfinite(linear_penalty_weight) && linear_penalty_weight >= 0 ||
        error("linear_penalty_weight must be finite and nonnegative")
    ref = PowerModels.build_ref(base_data)[:it][:pm][:nw][0]
    _validate_regression_coefficients(coefficients, ref; warn_parallel = true)
    if linear_reference_angle_mode == :voltage_difference
        @warn "Linear preserves the supplied voltage-magnitude difference as its Taylor angle reference. Use :angle_difference with va_fr/va_to to change this."
    end

    if !isempty(ref[:dcline])
        @warn "This case has active HVDC lines. Your supplied DC model includes them; your supplied AC, quadratic, and regression formulations omit them."
    end

    case_name = splitext(basename(case_file))[1]
    root = isnothing(output_root) ?
        joinpath(dirname(dirname(abspath(case_file))), case_name) : abspath(output_root)
    ac_dir = joinpath(root, "AC")
    dc_dir = joinpath(root, "DC")
    quadratic_dir = joinpath(root, "Quadratic")
    regression_dir = joinpath(root, "Regression")
    linear_dir = joinpath(root, "Linear")
    for folder in (ac_dir, dc_dir, quadratic_dir, regression_dir, linear_dir)
        mkpath(folder)
    end

    demand_scenarios = DataFrame(
        run_id = collect(1:length(multipliers)),
        demand_multiplier = copy(multipliers),
    )
    CSV.write(joinpath(root, "demand_scenarios.csv"), demand_scenarios)

    ac_tables = new_result_tables()
    dc_tables = new_result_tables()
    quadratic_tables = new_result_tables()
    regression_tables = new_result_tables()
    linear_tables = new_result_tables()
    # Record which fixed snapshot and model settings were used.
    CSV.write(joinpath(linear_dir, "reference_settings.csv"), DataFrame(
        reference_file = [abspath(linear_reference_file)],
        reference_angle_mode = [string(linear_reference_angle_mode)],
        penalty_weight = [Float64(linear_penalty_weight)],
    ))

    for (run_id, multiplier) in enumerate(multipliers)
        println("\nRun $run_id/$(length(multipliers)): demand multiplier = $multiplier")

        # 1. AC: use this run's multiplier and save to data/<case>/AC.
        ac_seconds = @elapsed ac_result = run_ac_opf(
            base_data; demand_multiplier = multiplier, run_id = run_id, silent = silent,
        )
        save_run!(ac_tables, ac_result, ac_dir;
            run_id = run_id, demand_multiplier = multiplier, wall_time_seconds = ac_seconds,
        )

        # 2. DC: exactly the same multiplier; save to data/<case>/DC.
        dc_seconds = @elapsed dc_result = run_dc_opf(
            base_data; demand_multiplier = multiplier, run_id = run_id, silent = silent,
        )
        save_run!(dc_tables, dc_result, dc_dir;
            run_id = run_id, demand_multiplier = multiplier, wall_time_seconds = dc_seconds,
        )

        # 3. Quadratic: the same multiplier; save to data/<case>/Quadratic.
        quadratic_seconds = @elapsed quadratic_result = run_quadratic_opf(
            base_data; demand_multiplier = multiplier, run_id = run_id, silent = silent,
        )
        save_run!(quadratic_tables, quadratic_result, quadratic_dir;
            run_id = run_id, demand_multiplier = multiplier,
            wall_time_seconds = quadratic_seconds,
        )

        # 4. Regression: the same multiplier and the same precomputed coefficients.
        regression_seconds = @elapsed regression_result = run_regression_opf(
            base_data; coefficients = coefficients,
            demand_multiplier = multiplier, run_id = run_id, silent = silent,
        )
        save_run!(regression_tables, regression_result, regression_dir;
            run_id = run_id, demand_multiplier = multiplier,
            wall_time_seconds = regression_seconds,
        )
        # 5. Linear: the same multiplier, using the fixed reference snapshot.
        linear_seconds = @elapsed linear_result = run_linear_opf(
            base_data; reference = linear_reference,
            reference_angle_mode = linear_reference_angle_mode,
            penalty_weight = linear_penalty_weight,
            demand_multiplier = multiplier, run_id = run_id, silent = silent,
        )
        save_run!(linear_tables, linear_result, linear_dir;
            run_id = run_id, demand_multiplier = multiplier,
            wall_time_seconds = linear_seconds,
        )
    end

    # Average va/vm by bus and pg by generator within each method.
    ac = save_averages(ac_tables, ac_dir)
    dc = save_averages(dc_tables, dc_dir)
    quadratic = save_averages(quadratic_tables, quadratic_dir)
    regression = save_averages(regression_tables, regression_dir)
    linear = save_averages(linear_tables, linear_dir)

    cost_comparison = copy(demand_scenarios)
    all_success = trues(length(multipliers))
    for (method, batch) in pairs((AC = ac, DC = dc, Quadratic = quadratic, Regression = regression, Linear = linear))
        prefix = lowercase(string(method))
        cost_comparison[!, Symbol(prefix, "_cost")] = copy(batch.cost_results.cost)
        cost_comparison[!, Symbol(prefix, "_generation_cost")] = copy(batch.cost_results.generation_cost)
        cost_comparison[!, Symbol(prefix, "_penalty_cost")] = copy(batch.cost_results.penalty_cost)
        cost_comparison[!, Symbol(prefix, "_solver_time_seconds")] =
            copy(batch.cost_results.solver_time_seconds)
        cost_comparison[!, Symbol(prefix, "_wall_time_seconds")] =
            copy(batch.cost_results.wall_time_seconds)
        cost_comparison[!, Symbol(prefix, "_success")] = copy(batch.cost_results.success)
        cost_comparison[!, Symbol(prefix, "_status")] = copy(batch.cost_results.status)
        all_success = all_success .& batch.cost_results.success
    end
    cost_comparison.all_success = all_success
    CSV.write(joinpath(root, "cost_comparison.csv"), cost_comparison)

    if any(batch -> batch.cost_results.success != ac.cost_results.success, (dc, quadratic, regression, linear))
        @warn "Methods succeeded on different scenario sets. Their averages use different subsets; cost_comparison.csv marks shared successes with all_success."
    end

    return (
        AC = ac, DC = dc, Quadratic = quadratic, Regression = regression, Linear = linear,
        demand_scenarios = demand_scenarios,
        cost_comparison = cost_comparison,
        baseMVA = Float64(base_data["baseMVA"]),
        output_root = root,
    )
end
