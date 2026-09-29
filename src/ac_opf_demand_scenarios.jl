using PowerModels
using Ipopt
using JuMP
using CSV
using DataFrames
using Statistics

# This is the supplied single-period (T = 1) AC-OPF formulation.
# Every demand scenario is an independent optimization problem.
# Units: vm and pg are per unit; va is in radians.
# Convert pg to MW by multiplying it by the case's baseMVA.

"""
    run_ac_opf(base_data; demand_multiplier=1.0, run_id=1, silent=true)

Solve one AC-OPF scenario using a fresh copy of parsed PowerModels data.
All loads' pd and qd are multiplied by the same demand_multiplier.
The input base_data is never modified, so scaling cannot compound across runs.

Returns bus_results (va, vm), gen_results (pg), status, objective, and solver
time. Unsuccessful solves return empty result tables and a missing objective.
"""
function run_ac_opf(
    base_data::AbstractDict;
    demand_multiplier::Real = 1.0,
    run_id::Integer = 1,
    silent::Bool = true,
)
    multiplier = Float64(demand_multiplier)
    if !isfinite(multiplier) || multiplier < 0.0
        throw(ArgumentError("demand_multiplier must be finite and nonnegative."))
    end

    # Work on a separate copy for this scenario.
    data = deepcopy(base_data)
    PowerModels.standardize_cost_terms!(data, order = 2)
    PowerModels.calc_thermal_limits!(data)

    # Scale demands before building the model reference.
    # Scaling pd and qd together preserves each load's power factor.
    for load in values(data["load"])
        load["pd"] *= multiplier
        load["qd"] *= multiplier
    end

    ref = PowerModels.build_ref(data)[:it][:pm][:nw][0]
    bus_ids = sort(collect(keys(ref[:bus])))
    gen_ids = sort(collect(keys(ref[:gen])))

    # The supplied objective assumes quadratic polynomial generation costs.
    for g in gen_ids
        gen = ref[:gen][g]
        if gen["model"] != 2 || length(gen["cost"]) != 3
            error("Generator $g must have a quadratic polynomial cost model.")
        end
    end

    model = JuMP.Model(Ipopt.Optimizer)
    if silent
        JuMP.set_silent(model)
    end

    # T = 1, so the variables only need bus/generator/arc indices.
    @variable(model, va[i in bus_ids], start = 0.0)
    @variable(model,
        ref[:bus][i]["vmin"] <= vm[i in bus_ids] <= ref[:bus][i]["vmax"],
        start = 1.0
    )
    @variable(model,
        ref[:gen][g]["pmin"] <= pg[g in gen_ids] <= ref[:gen][g]["pmax"]
    )
    @variable(model,
        ref[:gen][g]["qmin"] <= qg[g in gen_ids] <= ref[:gen][g]["qmax"]
    )
    @variable(model,
        -ref[:branch][l]["rate_a"] <= p[(l, i, j) in ref[:arcs]] <=
        ref[:branch][l]["rate_a"]
    )
    @variable(model,
        -ref[:branch][l]["rate_a"] <= q[(l, i, j) in ref[:arcs]] <=
        ref[:branch][l]["rate_a"]
    )

    # Use the same reference angle in every scenario.
    for i in keys(ref[:ref_buses])
        @constraint(model, va[i] == 0)
    end

    # Active and reactive power balance at each bus.
    for i in bus_ids
        # init = 0.0 also handles buses with no loads or shunts.
        pd = sum((ref[:load][l]["pd"] for l in ref[:bus_loads][i]); init = 0.0)
        qd = sum((ref[:load][l]["qd"] for l in ref[:bus_loads][i]); init = 0.0)
        gs = sum((ref[:shunt][s]["gs"] for s in ref[:bus_shunts][i]); init = 0.0)
        bs = sum((ref[:shunt][s]["bs"] for s in ref[:bus_shunts][i]); init = 0.0)

        @constraint(model,
            sum(p[a] for a in ref[:bus_arcs][i]) ==
            sum(pg[g] for g in ref[:bus_gens][i]) - pd - gs * vm[i]^2
        )
        @constraint(model,
            sum(q[a] for a in ref[:bus_arcs][i]) ==
            sum(qg[g] for g in ref[:bus_gens][i]) - qd + bs * vm[i]^2
        )
    end

    # Branch equations, angle limits, and thermal limits from the supplied code.
    for (l, branch) in ref[:branch]
        f_bus = branch["f_bus"]
        t_bus = branch["t_bus"]
        f_idx = (l, f_bus, t_bus)
        t_idx = (l, t_bus, f_bus)

        p_fr, q_fr = p[f_idx], q[f_idx]
        p_to, q_to = p[t_idx], q[t_idx]
        va_fr, va_to = va[f_bus], va[t_bus]
        vm_fr, vm_to = vm[f_bus], vm[t_bus]

        g, b = PowerModels.calc_branch_y(branch)
        tr, ti = PowerModels.calc_branch_t(branch)
        ttm = tr^2 + ti^2
        g_fr, b_fr = branch["g_fr"], branch["b_fr"]
        g_to, b_to = branch["g_to"], branch["b_to"]

        @constraint(model,
            p_fr == (g + g_fr) / ttm * vm_fr^2 +
            (-g * tr + b * ti) / ttm * vm_fr * vm_to * cos(va_fr - va_to) +
            (-b * tr - g * ti) / ttm * vm_fr * vm_to * sin(va_fr - va_to)
        )
        @constraint(model,
            q_fr == -(b + b_fr) / ttm * vm_fr^2 -
            (-b * tr - g * ti) / ttm * vm_fr * vm_to * cos(va_fr - va_to) +
            (-g * tr + b * ti) / ttm * vm_fr * vm_to * sin(va_fr - va_to)
        )
        @constraint(model,
            p_to == (g + g_to) * vm_to^2 +
            (-g * tr - b * ti) / ttm * vm_to * vm_fr * cos(va_to - va_fr) +
            (-b * tr + g * ti) / ttm * vm_to * vm_fr * sin(va_to - va_fr)
        )
        @constraint(model,
            q_to == -(b + b_to) * vm_to^2 -
            (-b * tr + g * ti) / ttm * vm_to * vm_fr * cos(va_to - va_fr) +
            (-g * tr - b * ti) / ttm * vm_to * vm_fr * sin(va_to - va_fr)
        )

        @constraint(model, va_fr - va_to <= branch["angmax"])
        @constraint(model, va_fr - va_to >= branch["angmin"])
        @constraint(model, p_fr^2 + q_fr^2 <= branch["rate_a"]^2)
        @constraint(model, p_to^2 + q_to^2 <= branch["rate_a"]^2)
    end

    @objective(model, Min,
        sum(
            ref[:gen][g]["cost"][1] * pg[g]^2 +
            ref[:gen][g]["cost"][2] * pg[g] +
            ref[:gen][g]["cost"][3]
            for g in gen_ids
        )
    )

    JuMP.optimize!(model)
    status = JuMP.termination_status(model)
    primal_status = JuMP.primal_status(model)
    solver_time_sec = JuMP.solve_time(model)

    # Accept locally solved AC-OPF points only when a feasible solution exists.
    success = JuMP.is_solved_and_feasible(
        model; allow_local = true, allow_almost = false
    )

    bus_results = DataFrame(
        run_id = Int[], demand_multiplier = Float64[],
        bus_id = Int[], vm = Float64[], va = Float64[]
    )
    gen_results = DataFrame(
        run_id = Int[], demand_multiplier = Float64[],
        gen_id = Int[], bus_id = Int[], pg = Float64[]
    )

    if success
        for i in bus_ids
            push!(bus_results, (
                run_id, multiplier, i, JuMP.value(vm[i]), JuMP.value(va[i])
            ))
        end
        for g in gen_ids
            push!(gen_results, (
                run_id, multiplier, g, ref[:gen][g]["gen_bus"], JuMP.value(pg[g])
            ))
        end
    end

    return (
        success = success,
        status = string(status),
        primal_status = string(primal_status),
        objective = success ? JuMP.objective_value(model) : missing,
        solver_time_seconds = solver_time_sec,
        baseMVA = Float64(data["baseMVA"]),
        bus_results = bus_results,
        gen_results = gen_results,
    )
end

"""
    run_demand_scenarios(case_file; demand_multipliers, output_dir, silent=true)

Parse a case once, solve each demand scenario, save CSVs, and return all results
and averages as DataFrames. The default is 10 multipliers from 0.95 to 1.05.

Averages are per bus or per generator across successful scenarios only.
Each average row includes n_successful_runs so its denominator is explicit.
An all-failed batch returns/writes empty average tables and keeps its run log.

Output files in output_dir:
  run_01/bus_results.csv, run_01/gen_results.csv (and similarly for each run)
  all_bus_results.csv, all_gen_results.csv
  average_bus_results.csv, average_gen_results.csv, run_summary.csv

Files for the requested runs are overwritten if output_dir is reused.
"""
function run_demand_scenarios(
    case_file::AbstractString;
    demand_multipliers = collect(range(0.95, 1.05; length = 10)),
    output_dir = nothing,
    silent::Bool = true,
)
    multipliers = Float64.(collect(demand_multipliers))
    if isempty(multipliers) || !all(x -> isfinite(x) && x >= 0.0, multipliers)
        throw(ArgumentError("Provide a nonempty list of finite, nonnegative demand multipliers."))
    end

    case_name = splitext(basename(case_file))[1]
    outdir = isnothing(output_dir) ?
        joinpath("data", case_name, "AC", "demand_scenarios") : String(output_dir)
    mkpath(outdir)

    # Every call below gets the same original data as its starting point.
    base_data = PowerModels.parse_file(case_file)

    all_bus = DataFrame(
        run_id = Int[], demand_multiplier = Float64[],
        bus_id = Int[], vm = Float64[], va = Float64[]
    )
    all_gen = DataFrame(
        run_id = Int[], demand_multiplier = Float64[],
        gen_id = Int[], bus_id = Int[], pg = Float64[]
    )
    run_summary = DataFrame(
        run_id = Int[], demand_multiplier = Float64[],
        success = Bool[], status = String[], primal_status = String[],
        objective = Union{Missing, Float64}[],
        solver_time_seconds = Float64[], baseMVA = Float64[]
    )

    for (run_id, multiplier) in enumerate(multipliers)
        println("Run $run_id/$(length(multipliers)): demand multiplier = $multiplier")

        result = run_ac_opf(
            base_data;
            demand_multiplier = multiplier,
            run_id = run_id,
            silent = silent,
        )

        push!(run_summary, (
            run_id, multiplier, result.success, result.status,
            result.primal_status, result.objective,
            result.solver_time_seconds, result.baseMVA
        ))

        # Save each run immediately. Failed runs get header-only result CSVs,
        # so reusing this folder cannot leave old values for a failed run.
        run_dir = joinpath(outdir, "run_" * lpad(string(run_id), 2, '0'))
        mkpath(run_dir)
        CSV.write(joinpath(run_dir, "bus_results.csv"), result.bus_results)
        CSV.write(joinpath(run_dir, "gen_results.csv"), result.gen_results)
        CSV.write(joinpath(outdir, "run_summary.csv"), run_summary)

        if result.success
            append!(all_bus, result.bus_results)
            append!(all_gen, result.gen_results)
            println("  $(result.status); solver time = $(result.solver_time_seconds) s")
        else
            @warn "Run $run_id excluded from averages: $(result.status), $(result.primal_status)."
        end
    end

    # Explicit empty tables also cover the case where no scenario succeeds.
    average_bus = DataFrame(
        bus_id = Int[], vm_avg = Float64[], va_avg = Float64[],
        n_successful_runs = Int[]
    )
    average_gen = DataFrame(
        gen_id = Int[], bus_id = Int[], pg_avg = Float64[],
        n_successful_runs = Int[]
    )

    if nrow(all_bus) > 0
        # For bus i: vm_avg[i] = sum(vm[i, r] for successful r) / N_success.
        # The same calculation applies to va at each bus and pg at each generator.
        average_bus = combine(
            groupby(all_bus, :bus_id),
            :vm => mean => :vm_avg,
            :va => mean => :va_avg,
            nrow => :n_successful_runs,
        )
        average_gen = combine(
            groupby(all_gen, [:gen_id, :bus_id]),
            :pg => mean => :pg_avg,
            nrow => :n_successful_runs,
        )
        sort!(average_bus, :bus_id)
        sort!(average_gen, :gen_id)
    end

    CSV.write(joinpath(outdir, "all_bus_results.csv"), all_bus)
    CSV.write(joinpath(outdir, "all_gen_results.csv"), all_gen)
    CSV.write(joinpath(outdir, "average_bus_results.csv"), average_bus)
    CSV.write(joinpath(outdir, "average_gen_results.csv"), average_gen)

    n_success = count(identity, run_summary.success)
    println("Successful runs: $n_success/$(length(multipliers))")
    if n_success == 0
        @warn "No successful runs. Average tables are empty; inspect run_summary.csv."
    elseif n_success < length(multipliers)
        @warn "Averages use $n_success successful runs, not all $(length(multipliers)) requested runs."
    end
    println("Results saved in: ", abspath(outdir))

    return (
        all_bus = all_bus,
        all_gen = all_gen,
        average_bus = average_bus,
        average_gen = average_gen,
        run_summary = run_summary,
        baseMVA = Float64(base_data["baseMVA"]),
        output_dir = abspath(outdir),
    )
end

