import PowerModels
using Ipopt
using JuMP
using DataFrames

"""
    run_dc_opf(base_data; demand_multiplier=1.0, run_id=1, silent=true)

Solve one DC-OPF using the user's supplied formulation and a fresh data copy.
The multiplier has exactly the same meaning as in run_ac_opf.

Preserves the supplied branch relation:
    g, b = PowerModels.calc_branch_y(branch)
    p_fr = -b * (va_fr - va_to), p_to = -p_fr.
As in the supplied code, transformer tap/shift terms are not included in this
relation. HVDC terminal bounds, loss equations, and usage costs are retained.
Bus shunt conductance is included at vm = 1.0. Reactive power is not modeled.

The returned tables have the same columns as run_ac_opf. For DC, vm is saved
as the assumed 1.0 p.u. at every bus; it is not an optimization variable.
Branch results are also returned for per-run CSV export. Ipopt is retained.

The original DC teaching example credits Line Roald and Carleton Coffrin.
"""
function run_dc_opf(
    base_data::AbstractDict;
    demand_multiplier::Real = 1.0,
    run_id::Integer = 1,
    silent::Bool = true,
)
    multiplier = Float64(demand_multiplier)
    if !isfinite(multiplier) || multiplier < 0.0
        throw(ArgumentError("demand_multiplier must be finite and nonnegative."))
    end

    data = deepcopy(base_data)
    PowerModels.standardize_cost_terms!(data, order = 2)
    PowerModels.calc_thermal_limits!(data)

    # Start from the original demands, exactly as in run_ac_opf.
    # qd is scaled for consistency of input data, but DC does not use it.
    for load in values(data["load"])
        load["pd"] *= multiplier
        load["qd"] *= multiplier
    end

    ref = PowerModels.build_ref(data)[:it][:pm][:nw][0]
    bus_ids = sort(collect(keys(ref[:bus])))
    gen_ids = sort(collect(keys(ref[:gen])))

    for g in gen_ids
        gen = ref[:gen][g]
        if gen["model"] != 2 || length(gen["cost"]) != 3
            error("Generator $g must have a quadratic polynomial cost model.")
        end
    end

    for (l, dcline) in ref[:dcline]
        if dcline["model"] != 2 || length(dcline["cost"]) != 3
            error("HVDC line $l must have a quadratic polynomial cost model.")
        end
    end

    model = JuMP.Model(Ipopt.Optimizer)
    if silent
        JuMP.set_silent(model)
    end

    @variable(model, va[i in bus_ids], start = 0.0)
    @variable(model,
        ref[:gen][g]["pmin"] <= pg[g in gen_ids] <= ref[:gen][g]["pmax"]
    )
    @variable(model,
        -ref[:branch][l]["rate_a"] <= p[(l, i, j) in ref[:arcs_from]] <=
        ref[:branch][l]["rate_a"]
    )

    # One flow variable per branch; reverse flow is its negative.
    p_expr = Dict([
        ((l, i, j), 1.0 * p[(l, i, j)]) for (l, i, j) in ref[:arcs_from]
    ])
    merge!(p_expr, Dict([
        ((l, j, i), -1.0 * p[(l, i, j)]) for (l, i, j) in ref[:arcs_from]
    ]))

    # HVDC flows can differ at the two terminals due to losses.
    @variable(model, p_dc[a in ref[:arcs_dc]])
    for (l, dcline) in ref[:dcline]
        f_idx = (l, dcline["f_bus"], dcline["t_bus"])
        t_idx = (l, dcline["t_bus"], dcline["f_bus"])
        JuMP.set_lower_bound(p_dc[f_idx], dcline["pminf"])
        JuMP.set_upper_bound(p_dc[f_idx], dcline["pmaxf"])
        JuMP.set_lower_bound(p_dc[t_idx], dcline["pmint"])
        JuMP.set_upper_bound(p_dc[t_idx], dcline["pmaxt"])
    end
    from_idx = Dict(arc[1] => arc for arc in ref[:arcs_from_dc])

    # Same reference buses and zero angle convention as the AC function.
    for i in keys(ref[:ref_buses])
        @constraint(model, va[i] == 0)
    end

    for i in bus_ids
        pd = sum((ref[:load][l]["pd"] for l in ref[:bus_loads][i]); init = 0.0)
        gs = sum((ref[:shunt][s]["gs"] for s in ref[:bus_shunts][i]); init = 0.0)

        # Shunt consumption is gs * vm^2 = gs with the DC assumption vm = 1.
        @constraint(model,
            sum(p_expr[a] for a in ref[:bus_arcs][i]) +
            sum(p_dc[a] for a in ref[:bus_arcs_dc][i]) ==
            sum(pg[g] for g in ref[:bus_gens][i]) - pd - gs
        )
    end

    for (l, branch) in ref[:branch]
        f_bus = branch["f_bus"]
        t_bus = branch["t_bus"]
        f_idx = (l, f_bus, t_bus)

        # Preserve the exact DC branch equation in the supplied code.
        g, b = PowerModels.calc_branch_y(branch)
        @constraint(model, p[f_idx] == -b * (va[f_bus] - va[t_bus]))

        # Flow limits are already enforced by the bounds on p.
        @constraint(model, va[f_bus] - va[t_bus] <= branch["angmax"])
        @constraint(model, va[f_bus] - va[t_bus] >= branch["angmin"])
    end

    for (l, dcline) in ref[:dcline]
        f_idx = (l, dcline["f_bus"], dcline["t_bus"])
        t_idx = (l, dcline["t_bus"], dcline["f_bus"])
        @constraint(model,
            (1 - dcline["loss1"]) * p_dc[f_idx] +
            (p_dc[t_idx] - dcline["loss0"]) == 0
        )
    end

    @objective(model, Min,
        sum(
            ref[:gen][g]["cost"][1] * pg[g]^2 +
            ref[:gen][g]["cost"][2] * pg[g] +
            ref[:gen][g]["cost"][3]
            for g in gen_ids
        ) +
        sum(
            dcline["cost"][1] * p_dc[from_idx[l]]^2 +
            dcline["cost"][2] * p_dc[from_idx[l]] + dcline["cost"][3]
            for (l, dcline) in ref[:dcline]
        )
    )

    JuMP.optimize!(model)
    status = JuMP.termination_status(model)
    primal_status = JuMP.primal_status(model)
    solver_time_sec = JuMP.solve_time(model)
    success = JuMP.is_solved_and_feasible(
        model; allow_local = true, allow_almost = false
    )

    # branch_index uniquely identifies parallel lines sharing the same buses.
    branch_results = DataFrame(
        run_id = Int[], demand_multiplier = Float64[],
        branch_index = Int[], branch_id = String[],
        from_bus = Int[], to_bus = Int[],
        va_fr = Float64[], va_to = Float64[], angle_diff = Float64[],
        p_fr = Float64[], p_to = Float64[],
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
                run_id, multiplier, i, 1.0, JuMP.value(va[i])
            ))
        end
        for g in gen_ids
            push!(gen_results, (
                run_id, multiplier, g, ref[:gen][g]["gen_bus"], JuMP.value(pg[g])
            ))
        end
        for l in sort(collect(keys(ref[:branch])))
            branch = ref[:branch][l]
            f_bus, t_bus = branch["f_bus"], branch["t_bus"]
            va_fr, va_to = JuMP.value(va[f_bus]), JuMP.value(va[t_bus])
            push!(branch_results, (
                run_id, multiplier, l, string(f_bus, "_", t_bus),
                f_bus, t_bus, va_fr, va_to, va_fr - va_to,
                JuMP.value(p_expr[(l, f_bus, t_bus)]),
                JuMP.value(p_expr[(l, t_bus, f_bus)]),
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
        branch_results = branch_results,
    )
end

