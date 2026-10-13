using CSV
using DataFrames
using Statistics

include(joinpath(@__DIR__, "average_errors.jl"))

# Each model gets its own tables. All rows include run_id and demand_multiplier.
function new_result_tables()
    return (
        all_bus = DataFrame(
            run_id = Int[], demand_multiplier = Float64[],
            bus_id = Int[], vm = Float64[], va = Float64[],
        ),
        all_gen = DataFrame(
            run_id = Int[], demand_multiplier = Float64[],
            gen_id = Int[], bus_id = Int[], pg = Float64[],
        ),
        cost_results = DataFrame(
            run_id = Int[], demand_multiplier = Float64[],
            success = Bool[], status = String[], primal_status = String[],
            cost = Union{Missing, Float64}[],
            generation_cost = Union{Missing, Float64}[],
            penalty_cost = Union{Missing, Float64}[],
            solver_time_seconds = Float64[], wall_time_seconds = Float64[],
            baseMVA = Float64[],
        ),
    )
end

"""
Save one model's result immediately and append its values to that model's tables.

solver_time_seconds is the time reported by JuMP/Ipopt.
wall_time_seconds measures the complete OPF function call, excluding CSV writes.
Failed solves retain their status and times, with missing cost and empty values.
"""
function save_run!(tables, result, method_dir;
    run_id, demand_multiplier, wall_time_seconds,
)
    run_dir = joinpath(method_dir, "run_" * lpad(string(run_id), 2, '0'))
    mkpath(run_dir)

    push!(tables.cost_results, (
        run_id, demand_multiplier, result.success,
        result.status, result.primal_status, result.objective,
        hasproperty(result, :generation_cost) ? result.generation_cost : result.objective,
        hasproperty(result, :penalty_cost) ? result.penalty_cost : (result.success ? 0.0 : missing),
        result.solver_time_seconds, wall_time_seconds, result.baseMVA,
    ))

    # Header-only files on failed solves replace any values from an earlier run.
    CSV.write(joinpath(run_dir, "bus_results.csv"), result.bus_results)
    CSV.write(joinpath(run_dir, "gen_results.csv"), result.gen_results)
    if hasproperty(result, :branch_results)
        CSV.write(joinpath(run_dir, "branch_results.csv"), result.branch_results)
    end
    last_row = nrow(tables.cost_results)
    CSV.write(
        joinpath(run_dir, "cost_results.csv"),
        tables.cost_results[last_row:last_row, :],
    )

    # Update the cost/time record after every solve, including failed solves.
    CSV.write(joinpath(method_dir, "cost_results.csv"), tables.cost_results)

    if result.success
        append!(tables.all_bus, result.bus_results)
        append!(tables.all_gen, result.gen_results; cols = :union)
        println("  $(basename(method_dir)): cost = $(result.objective), " *
                "solver time = $(result.solver_time_seconds) s")
    else
        @warn "$(basename(method_dir)) run $run_id excluded from averages: $(result.status), $(result.primal_status)."
    end
    return nothing
end

"""
Save the combined values and arithmetic averages for a single method.
Each bus and generator is averaged across that method's successful runs.
"""
function save_averages(tables, method_dir)
    average_bus = DataFrame(
        bus_id = Int[], vm_avg = Float64[], va_avg = Float64[],
        n_successful_runs = Int[],
    )
    average_gen = DataFrame(
        gen_id = Int[], bus_id = Int[], pg_avg = Float64[],
        n_successful_runs = Int[],
    )

    if nrow(tables.all_bus) > 0
        average_bus = combine(
            groupby(tables.all_bus, :bus_id),
            :vm => mean => :vm_avg,
            :va => mean => :va_avg,
            nrow => :n_successful_runs,
        )
        sort!(average_bus, :bus_id)
    end
    if nrow(tables.all_gen) > 0
        average_gen = combine(
            groupby(tables.all_gen, [:gen_id, :bus_id]),
            :pg => mean => :pg_avg,
            nrow => :n_successful_runs,
        )
        sort!(average_gen, :gen_id)
    end

    mkpath(method_dir)
    CSV.write(joinpath(method_dir, "all_bus_results.csv"), tables.all_bus)
    CSV.write(joinpath(method_dir, "all_gen_results.csv"), tables.all_gen)
    CSV.write(joinpath(method_dir, "cost_results.csv"), tables.cost_results)
    CSV.write(joinpath(method_dir, "average_bus_results.csv"), average_bus)
    CSV.write(joinpath(method_dir, "average_gen_results.csv"), average_gen)

    # One mean cost per method, for comparisons that use only averaged data.
    average_cost = average_cost_table(tables.cost_results)
    # Keep comparable generation cost separate from Linear's penalized objective.
    ok = tables.cost_results.success
    average_cost.generation_cost_avg = [any(ok) ? mean(tables.cost_results.generation_cost[ok]) : missing]
    average_cost.penalty_cost_avg = [any(ok) ? mean(tables.cost_results.penalty_cost[ok]) : missing]
    CSV.write(joinpath(method_dir, "average_cost_results.csv"), average_cost)

    successful = count(identity, tables.cost_results.success)
    requested = nrow(tables.cost_results)
    println("$(basename(method_dir)): $successful/$requested successful runs saved.")
    if successful < requested
        @warn "$(basename(method_dir)) averages use $successful successful runs. Check cost_results.csv for failed runs."
    end

    return merge(tables, (
        average_bus = average_bus,
        average_gen = average_gen,
        average_cost = average_cost,
        output_dir = abspath(method_dir),
    ))
end
