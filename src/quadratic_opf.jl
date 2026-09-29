import PowerModels
using Ipopt
using JuMP
using DataFrames

"""
Solve the supplied quadratic-loss OPF formulation for one demand scenario.

This file contains its complete model formulation. Each call deep-copies
base_data, scales its original pd and qd once, and returns bus/generator
values, branch flows, objective, solver time, and solve status.
Units: vm and pg are per unit; va is in radians.
"""
function run_quadratic_opf(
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

    model = JuMP.Model(Ipopt.Optimizer)
    if silent
        JuMP.set_silent(model)
    end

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

    for i in keys(ref[:ref_buses])
        @constraint(model, va[i] == 0)
    end

    for i in bus_ids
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

    for (l, branch) in ref[:branch]
        f_bus, t_bus = branch["f_bus"], branch["t_bus"]
        f_idx, t_idx = (l, f_bus, t_bus), (l, t_bus, f_bus)
        p_fr, q_fr = p[f_idx], q[f_idx]
        p_to, q_to = p[t_idx], q[t_idx]
        va_fr, va_to = va[f_bus], va[t_bus]
        vm_fr, vm_to = vm[f_bus], vm[t_bus]

        g, b = PowerModels.calc_branch_y(branch)
        tr, ti = PowerModels.calc_branch_t(branch)
        ttm = tr^2 + ti^2
        g_fr, b_fr = branch["g_fr"], branch["b_fr"]
        g_to, b_to = branch["g_to"], branch["b_to"]

        # The coefficient definitions and branch equations are copied from
        # the supplied quadratic model, with only whitespace changes.
        A_pfr = (g + g_fr) / ttm
        B_pfr = (-g*tr + b*ti) / ttm
        C_pfr = (-b*tr - g*ti) / ttm
        A_qfr = -(b + b_fr) / ttm
        B_qfr = -(-b*tr - g*ti) / ttm
        C_qfr = (-g*tr + b*ti) / ttm
        A_pto = (g + g_to)
        B_pto = (-g*tr - b*ti) / ttm
        C_pto = (-b*tr + g*ti) / ttm
        A_qto = -(b + b_to)
        B_qto = -(-b*tr + g*ti) / ttm
        C_qto = (-g*tr - b*ti) / ttm

        @constraint(model,
            p_fr ==
            (2*A_pfr + B_pfr)/2 * vm_fr^2 +
            B_pfr/2 * vm_to^2 +
            C_pfr * (va_fr - va_to) -
            B_pfr * ( (va_fr - va_to)^2/2 + (vm_fr - vm_to)^2/2 )
        )
        @constraint(model,
            q_fr ==
            (2*A_qfr + B_qfr)/2 * vm_fr^2 +
            B_qfr/2 * vm_to^2 +
            C_qfr * (va_fr - va_to) -
            B_qfr * ( (va_fr - va_to)^2/2 + (vm_fr - vm_to)^2/2 )
        )
        @constraint(model,
            p_to ==
            (2*A_pto + B_pto)/2 * vm_to^2 +
            B_pto/2 * vm_fr^2 +
            C_pto * (va_to - va_fr) -
            B_pto * ( (va_to - va_fr)^2/2 + (vm_to - vm_fr)^2/2 )
        )
        @constraint(model,
            q_to ==
            (2*A_qto + B_qto)/2 * vm_to^2 +
            B_qto/2 * vm_fr^2 +
            C_qto * (va_to - va_fr) -
            B_qto * ( (va_to - va_fr)^2/2 + (vm_to - vm_fr)^2/2 )
        )

        @constraint(model, va_fr - va_to <= branch["angmax"])
        @constraint(model, va_fr - va_to >= branch["angmin"])
        @constraint(model, p_fr^2 + q_fr^2 <= branch["rate_a"]^2)
        @constraint(model, p_to^2 + q_to^2 <= branch["rate_a"]^2)
    end

    @objective(model, Min,
        sum(
            ref[:gen][g]["cost"][1] * pg[g]^2 +
            ref[:gen][g]["cost"][2] * pg[g] + ref[:gen][g]["cost"][3]
            for g in gen_ids
        )
    )
    JuMP.optimize!(model)
    status = JuMP.termination_status(model)
    primal_status = JuMP.primal_status(model)
    solver_time_sec = JuMP.solve_time(model)
    success = JuMP.is_solved_and_feasible(
        model; allow_local = true, allow_almost = false
    )

    bus_results = DataFrame(
        run_id = Int[], demand_multiplier = Float64[],
        bus_id = Int[], vm = Float64[], va = Float64[]
    )
    gen_results = DataFrame(
        run_id = Int[], demand_multiplier = Float64[],
        gen_id = Int[], bus_id = Int[], pg = Float64[], qg = Float64[]
    )
    branch_results = DataFrame(
        run_id = Int[], demand_multiplier = Float64[],
        branch_index = Int[], branch_id = String[],
        from_bus = Int[], to_bus = Int[],
        vm_fr = Float64[], vm_to = Float64[], va_fr = Float64[], va_to = Float64[],
        p_fr = Float64[], q_fr = Float64[], p_to = Float64[], q_to = Float64[]
    )

    if success
        for i in bus_ids
            push!(bus_results, (
                run_id, multiplier, i, JuMP.value(vm[i]), JuMP.value(va[i])
            ))
        end
        for g in gen_ids
            push!(gen_results, (
                run_id, multiplier, g, ref[:gen][g]["gen_bus"],
                JuMP.value(pg[g]), JuMP.value(qg[g])
            ))
        end
        for l in sort(collect(keys(ref[:branch])))
            branch = ref[:branch][l]
            f_bus, t_bus = branch["f_bus"], branch["t_bus"]
            f_idx, t_idx = (l, f_bus, t_bus), (l, t_bus, f_bus)
            push!(branch_results, (
                run_id, multiplier, l, string(f_bus, "_", t_bus), f_bus, t_bus,
                JuMP.value(vm[f_bus]), JuMP.value(vm[t_bus]),
                JuMP.value(va[f_bus]), JuMP.value(va[t_bus]),
                JuMP.value(p[f_idx]), JuMP.value(q[f_idx]),
                JuMP.value(p[t_idx]), JuMP.value(q[t_idx]),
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

