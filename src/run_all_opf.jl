# Every model's full formulation is in its own file.
include(joinpath(@__DIR__, "ac_opf.jl"))
include(joinpath(@__DIR__, "dc_opf.jl"))
include(joinpath(@__DIR__, "quadratic_opf.jl"))
include(joinpath(@__DIR__, "regression_opf.jl"))
include(joinpath(@__DIR__, "save_results.jl"))

"""
    run_all_opf(case_file; coefficient_file, demand_multipliers, output_root, silent=true)

For each multiplier, call AC, DC, quadratic, and regression separately.
Each model deep-copies the same original case before scaling its demands.
The precomputed regression coefficients are loaded once and reused.

Results are written to output_root/AC, /DC, /Quadratic, and /Regression.
With a case at data/cases/case118.m, the default root is data/case118.
Return .AC, .DC, .Quadratic, and .Regression tables, plus .cost_comparison.
"""
function run_all_opf(
    case_file::AbstractString;
    coefficient_file::AbstractString,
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
    ref = PowerModels.build_ref(base_data)[:it][:pm][:nw][0]
    _validate_regression_coefficients(coefficients, ref; warn_parallel = true)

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
    for folder in (ac_dir, dc_dir, quadratic_dir, regression_dir)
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
    end

    # Average va/vm by bus and pg by generator within each method.
    ac = save_averages(ac_tables, ac_dir)
    dc = save_averages(dc_tables, dc_dir)
    quadratic = save_averages(quadratic_tables, quadratic_dir)
    regression = save_averages(regression_tables, regression_dir)

    cost_comparison = copy(demand_scenarios)
    all_success = trues(length(multipliers))
    for (method, batch) in pairs((AC = ac, DC = dc, Quadratic = quadratic, Regression = regression))
        prefix = lowercase(string(method))
        cost_comparison[!, Symbol(prefix, "_cost")] = copy(batch.cost_results.cost)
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

    if any(batch -> batch.cost_results.success != ac.cost_results.success, (dc, quadratic, regression))
        @warn "Methods succeeded on different scenario sets. Their averages use different subsets; cost_comparison.csv marks shared successes with all_success."
    end

    return (
        AC = ac, DC = dc, Quadratic = quadratic, Regression = regression,
        demand_scenarios = demand_scenarios,
        cost_comparison = cost_comparison,
        baseMVA = Float64(base_data["baseMVA"]),
        output_root = root,
    )
end
