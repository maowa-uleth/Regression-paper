# import PowerModels
# using Ipopt
# using JuMP
# using DataFrames
# using CSV

# """
# Solve the supplied reference-based Linear OPF formulation for one demand scenario.

# This file contains its complete model formulation. Each call deep-copies
# base_data, scales its original pd and qd once, and returns bus/generator
# values, branch flows, objective, solver time, and solve status.
# Units: vm and pg are per unit; va is in radians.
# """
# function run_linear_opf(
#     base_data::AbstractDict;
#     reference,
#     reference_angle_mode::Symbol = :voltage_difference,
#     penalty_weight::Real = 1.0,
#     demand_multiplier::Real = 1.0,
#     run_id::Integer = 1,
#     silent::Bool = true,
# )
#     reference_angle_mode in (:voltage_difference, :angle_difference) ||
#         error("reference_angle_mode must be :voltage_difference or :angle_difference")
#     isfinite(penalty_weight) && penalty_weight >= 0 ||
#         error("penalty_weight must be finite and nonnegative")
#     multiplier = Float64(demand_multiplier)
#     if !isfinite(multiplier) || multiplier < 0.0
#         throw(ArgumentError("demand_multiplier must be finite and nonnegative."))
#     end

#     data = deepcopy(base_data)
#     PowerModels.standardize_cost_terms!(data, order = 2)
#     PowerModels.calc_thermal_limits!(data)
#     for load in values(data["load"])
#         load["pd"] *= multiplier
#         load["qd"] *= multiplier
#     end
#     ref = PowerModels.build_ref(data)[:it][:pm][:nw][0]
#     bus_ids = sort(collect(keys(ref[:bus])))
#     gen_ids = sort(collect(keys(ref[:gen])))


#     for g in gen_ids
#         gen = ref[:gen][g]
#         if gen["model"] != 2 || length(gen["cost"]) != 3
#             error("Generator $g must have a quadratic polynomial cost model.")
#         end
#     end

#     model = JuMP.Model(Ipopt.Optimizer)
#     if silent
#         JuMP.set_silent(model)
#     end

#     @variable(model, va[i in bus_ids], start = 0.0)
#     @variable(model,
#         ref[:bus][i]["vmin"] <= vm[i in bus_ids] <= ref[:bus][i]["vmax"],
#         start = 1.0
#     )
#     @variable(model,
#         ref[:gen][g]["pmin"] <= pg[g in gen_ids] <= ref[:gen][g]["pmax"]
#     )
#     @variable(model,
#         ref[:gen][g]["qmin"] <= qg[g in gen_ids] <= ref[:gen][g]["qmax"]
#     )
#     @variable(model,
#         -ref[:branch][l]["rate_a"] <= p[(l, i, j) in ref[:arcs]] <=
#         ref[:branch][l]["rate_a"]
#     )
#     @variable(model,
#         -ref[:branch][l]["rate_a"] <= q[(l, i, j) in ref[:arcs]] <=
#         ref[:branch][l]["rate_a"]
#     )

#     # Nonnegative slacks and their penalty are retained from your source.
#     @variable(model, z[a in ref[:arcs]] >= 0)

#     for i in keys(ref[:ref_buses])
#         @constraint(model, va[i] == 0)
#     end

#     for i in bus_ids
#         pd = sum((ref[:load][l]["pd"] for l in ref[:bus_loads][i]); init = 0.0)
#         qd = sum((ref[:load][l]["qd"] for l in ref[:bus_loads][i]); init = 0.0)
#         gs = sum((ref[:shunt][s]["gs"] for s in ref[:bus_shunts][i]); init = 0.0)
#         bs = sum((ref[:shunt][s]["bs"] for s in ref[:bus_shunts][i]); init = 0.0)
#         @constraint(model,
#             sum(p[a] for a in ref[:bus_arcs][i]) ==
#             sum(pg[g] for g in ref[:bus_gens][i]) - pd - gs * vm[i]^2
#         )
#         @constraint(model,
#             sum(q[a] for a in ref[:bus_arcs][i]) ==
#             sum(qg[g] for g in ref[:bus_gens][i]) - qd + bs * vm[i]^2
#         )
#     end

#     for (l, branch) in ref[:branch]
#         f_bus, t_bus = branch["f_bus"], branch["t_bus"]
#         f_idx, t_idx = (l, f_bus, t_bus), (l, t_bus, f_bus)
#         p_fr, q_fr = p[f_idx], q[f_idx]
#         p_to, q_to = p[t_idx], q[t_idx]
#         va_fr, va_to = va[f_bus], va[t_bus]
#         vm_fr, vm_to = vm[f_bus], vm[t_bus]

#         g, b = PowerModels.calc_branch_y(branch)
#         tr, ti = PowerModels.calc_branch_t(branch)
#         ttm = tr^2 + ti^2
#         g_fr, b_fr = branch["g_fr"], branch["b_fr"]
#         g_to, b_to = branch["g_to"], branch["b_to"]

#         # The reference is fixed across demand runs; branch orientation must match.
#         key = reference.use_branch_index ? l : string(f_bus, "_", t_bus)
#         # Original behavior: missing reference branches are skipped.
#         if !haskey(reference.rows, key)
#             branch_id = string(f_bus, "_", t_bus)
#             println("Branch $branch_id not found in CSV, skipping.")
#             continue
#         end
#         branch_row = reference.rows[key]
#         if reference_angle_mode == :angle_difference
#             for c in (:va_fr, :va_to)
#                 hasproperty(branch_row, c) || error("Reference CSV needs $c or its theta alias in radians")
#                 v = getproperty(branch_row, c)
#                 v isa Real && isfinite(v) || error("Invalid reference angle $c for branch $l")
#             end
#         end
#         # warm-start reference point
#         # ============================================================
#         # Default preserves the supplied magnitude-difference reference.
#         # Opt in to :angle_difference to use va_fr - va_to (radians) from CSV.
#         delta_fr_0 = reference_angle_mode == :voltage_difference ?
#             branch_row.volatge_magnitude_from - branch_row.volatge_magnitude_to :
#             branch_row.va_fr - branch_row.va_to
#         delta_to_0 = -delta_fr_0
#         v_0 = branch_row.volatge_magnitude_from * branch_row.volatge_magnitude_to
#         delta_fr= va_fr - va_to
#         delta_to= va_to - va_fr
#         vm_fr_sq = vm_fr^2
#         vm_to_sq = vm_to^2
#         # ============================================================
#         # Taylor coefficients around delta_fr0
#         # sin(delta_fr) ≈ s0_fr + s1_fr * delta_fr
#         # cos(delta_fr) ≈ c0_fr + c1_fr * delta_fr
#         # ============================================================
#         s0_fr = sin(delta_fr_0) - delta_fr_0 * cos(delta_fr_0)
#         s1_fr = cos(delta_fr_0)
#         c0_fr = cos(delta_fr_0) + delta_fr_0 * sin(delta_fr_0)
#         c1_fr = -sin(delta_fr_0)
#         # ============================================================
#         # Taylor coefficients around delta_to0
#         # sin(delta_to) ≈ s0_to + s1_to * delta_to
#         # cos(delta_to) ≈ c0_to + c1_to * delta_to
#         # ============================================================
#         s0_to = sin(delta_to_0) - delta_to_0 * cos(delta_to_0)
#         s1_to = cos(delta_to_0)
#         c0_to = cos(delta_to_0) + delta_to_0 * sin(delta_to_0)
#         c1_to = -sin(delta_to_0)
#         # ---- p_fr
#         A_pfr = (g + g_fr) / ttm
#         B_pfr = (-g*tr + b*ti) / ttm
#         C_pfr = (-b*tr - g*ti) / ttm
#         # ---- q_fr
#         A_qfr = -(b + b_fr) / ttm
#         B_qfr = -(-b*tr - g*ti) / ttm
#         C_qfr = (-g*tr + b*ti) / ttm
#         # ---- p_to
#         A_pto = (g + g_to)
#         B_pto = (-g*tr - b*ti) / ttm
#         C_pto = (-b*tr + g*ti) / ttm
#         # ---- q_to
#         A_qto = -(b + b_to)
#         B_qto = -(-b*tr + g*ti) / ttm
#         C_qto = (-g*tr - b*ti) / ttm
#         # ---- p_fr
#         alpha_pfr = B_pfr * c0_fr + C_pfr * s0_fr
#         beta_pfr  = B_pfr * c1_fr + C_pfr * s1_fr
#         K_pfr     = alpha_pfr + beta_pfr * delta_fr_0
#         v_ft_pfr = K_pfr*((branch_row.volatge_magnitude_from - branch_row.volatge_magnitude_to)/(branch_row.volatge_magnitude_from+branch_row.volatge_magnitude_to))*(vm_fr_sq-vm_to_sq)-(K_pfr/2)*((branch_row.volatge_magnitude_from-branch_row.volatge_magnitude_to)^2)
#         # ---- q_fr
#         alpha_qfr = B_qfr * c0_fr + C_qfr * s0_fr
#         beta_qfr  = B_qfr * c1_fr + C_qfr * s1_fr
#         K_qfr     = alpha_qfr + beta_qfr * delta_fr_0
#         v_ft_qfr = K_qfr*((branch_row.volatge_magnitude_from - branch_row.volatge_magnitude_to)/(branch_row.volatge_magnitude_from+branch_row.volatge_magnitude_to))*(vm_fr_sq-vm_to_sq)-(K_qfr/2)*((branch_row.volatge_magnitude_from-branch_row.volatge_magnitude_to)^2)
#         # ---- p_to
#         alpha_pto = B_pto * c0_to + C_pto * s0_to
#         beta_pto  = B_pto * c1_to + C_pto * s1_to
#         K_pto     = alpha_pto + beta_pto * delta_to_0
#         v_ft_pto = K_pto*((branch_row.volatge_magnitude_to - branch_row.volatge_magnitude_from)/(branch_row.volatge_magnitude_to+branch_row.volatge_magnitude_from))*(vm_to_sq-vm_fr_sq)-(K_pto/2)*((branch_row.volatge_magnitude_to-branch_row.volatge_magnitude_from)^2)
#         # ---- q_to
#         alpha_qto = B_qto * c0_to + C_qto * s0_to
#         beta_qto  = B_qto * c1_to + C_qto * s1_to
#         K_qto     = alpha_qto + beta_qto * delta_to_0
#         v_ft_qto = K_qto*((branch_row.volatge_magnitude_to - branch_row.volatge_magnitude_from)/(branch_row.volatge_magnitude_to+branch_row.volatge_magnitude_from))*(vm_to_sq-vm_fr_sq)-(K_qto/2)*((branch_row.volatge_magnitude_to-branch_row.volatge_magnitude_from)^2)
#         @constraint(model,
#             p_fr ==
#             (A_pfr + K_pfr/2) * vm_fr_sq +
#             (K_pfr/2) * vm_to_sq -
#             v_ft_pfr +
#             beta_pfr * v_0 * delta_fr -
#             beta_pfr * delta_fr_0 * v_0
#         )
#         @constraint(model, (v_ft_pfr+z[f_idx])>=0)    
#         @constraint(model,
#             q_fr ==
#             (A_qfr + K_qfr/2) * vm_fr_sq +
#             (K_qfr/2) * vm_to_sq -
#             v_ft_qfr +
#             beta_qfr * v_0 * delta_fr -
#             beta_qfr * delta_fr_0 * v_0
#         )
#         @constraint(model,
#             p_to ==
#             (A_pto + K_pto/2) * vm_to_sq +
#             (K_pto/2) * vm_fr_sq -
#             v_ft_pto +
#             beta_pto * v_0 * delta_to -
#             beta_pto * delta_to_0 * v_0
#         )
#         @constraint(model, (v_ft_pto+z[t_idx])>=0)  
#         @constraint(model,
#             q_to ==
#             (A_qto + K_qto/2) * vm_to_sq +
#             (K_qto/2) * vm_fr_sq -
#             v_ft_qto +
#             beta_qto * v_0 * delta_to -
#             beta_qto * delta_to_0 * v_0
#         )
#         @constraint(model, va_fr - va_to <= branch["angmax"])
#         @constraint(model, va_fr - va_to >= branch["angmin"])
#         @constraint(model, p_fr^2 + q_fr^2 <= branch["rate_a"]^2)
#         @constraint(model, p_to^2 + q_to^2 <= branch["rate_a"]^2)
#     end

#     @expression(model, generation_cost,
#         sum(
#             ref[:gen][g]["cost"][1] * pg[g]^2 +
#             ref[:gen][g]["cost"][2] * pg[g] + ref[:gen][g]["cost"][3]
#             for g in gen_ids
#         )
#     )
#     @expression(model, penalty_cost, penalty_weight * sum(z[a] for a in ref[:arcs]))
#     @objective(model, Min, generation_cost + penalty_cost)
#     JuMP.optimize!(model)
#     status = JuMP.termination_status(model)
#     primal_status = JuMP.primal_status(model)
#     solver_time_sec = JuMP.solve_time(model)
#     success = JuMP.is_solved_and_feasible(
#         model; allow_local = true, allow_almost = false
#     )

#     bus_results = DataFrame(
#         run_id = Int[], demand_multiplier = Float64[],
#         bus_id = Int[], vm = Float64[], va = Float64[]
#     )
#     gen_results = DataFrame(
#         run_id = Int[], demand_multiplier = Float64[],
#         gen_id = Int[], bus_id = Int[], pg = Float64[], qg = Float64[]
#     )
#     branch_results = DataFrame(
#         run_id = Int[], demand_multiplier = Float64[],
#         branch_index = Int[], branch_id = String[],
#         from_bus = Int[], to_bus = Int[],
#         vm_fr = Float64[], vm_to = Float64[], va_fr = Float64[], va_to = Float64[],
#         p_fr = Float64[], q_fr = Float64[], p_to = Float64[], q_to = Float64[]
#     )

#     if success
#         for i in bus_ids
#             push!(bus_results, (
#                 run_id, multiplier, i, JuMP.value(vm[i]), JuMP.value(va[i])
#             ))
#         end
#         for g in gen_ids
#             push!(gen_results, (
#                 run_id, multiplier, g, ref[:gen][g]["gen_bus"],
#                 JuMP.value(pg[g]), JuMP.value(qg[g])
#             ))
#         end
#         for l in sort(collect(keys(ref[:branch])))
#             branch = ref[:branch][l]
#             f_bus, t_bus = branch["f_bus"], branch["t_bus"]
#             f_idx, t_idx = (l, f_bus, t_bus), (l, t_bus, f_bus)
#             push!(branch_results, (
#                 run_id, multiplier, l, string(f_bus, "_", t_bus), f_bus, t_bus,
#                 JuMP.value(vm[f_bus]), JuMP.value(vm[t_bus]),
#                 JuMP.value(va[f_bus]), JuMP.value(va[t_bus]),
#                 JuMP.value(p[f_idx]), JuMP.value(q[f_idx]),
#                 JuMP.value(p[t_idx]), JuMP.value(q[t_idx]),
#             ))
#         end
#     end

#     return (
#         success = success,
#         status = string(status),
#         primal_status = string(primal_status),
#         objective = success ? JuMP.objective_value(model) : missing,
#         generation_cost = success ? JuMP.value(generation_cost) : missing,
#         penalty_cost = success ? JuMP.value(penalty_cost) : missing,
#         reference_angle_mode = string(reference_angle_mode),
#         penalty_weight = Float64(penalty_weight),
#         solver_time_seconds = solver_time_sec,
#         baseMVA = Float64(data["baseMVA"]),
#         bus_results = bus_results,
#         gen_results = gen_results,
#         branch_results = branch_results,
#     )
# end


# # Read the reference CSV using the same lookup behavior as your original code.
# # Duplicate branch IDs are allowed: the last matching row is retained.
# function load_linear_reference(file::AbstractString)
#     isfile(file) || error("Linear reference CSV not found: $file")

#     df = CSV.read(file, DataFrame)

#     # Accept your original voltage-column spelling and alternative names.
#     for (target, alternatives) in (
#         :volatge_magnitude_from => (:vm_fr, :voltage_magnitude_from),
#         :volatge_magnitude_to   => (:vm_to, :voltage_magnitude_to),
#     )
#         if !(target in propertynames(df))
#             found = findfirst(
#                 column -> column in propertynames(df),
#                 alternatives,
#             )

#             isnothing(found) &&
#                 error("Missing voltage column $target in $file")

#             rename!(df, alternatives[found] => target)
#         end
#     end

#     :branch_id in propertynames(df) ||
#         error("Missing branch_id column in $file")

#     any(ismissing, df.branch_id) &&
#         error("Missing branch IDs in $file")

#     # Remove surrounding spaces from branch IDs.
#     df.branch_id = strip.(string.(df.branch_id))

#     # Accept theta_from/theta_to as reference-angle aliases.
#     # Values must already be in radians if angle-reference mode is used.
#     for (target, source) in (
#         :va_fr => :theta_from,
#         :va_to => :theta_to,
#     )
#         if !(target in propertynames(df)) &&
#            source in propertynames(df)
#             df[!, target] = copy(df[!, source])
#         end
#     end

#     # Match the original lookup: use branch_id, even if branch_index exists.
#     # Assignment replaces an earlier row when the same branch_id repeats.
#     rows = Dict{String, NamedTuple}()

#     for row in eachrow(df)
#         rows[row.branch_id] = NamedTuple(row)
#     end

#     duplicates = nrow(df) - length(rows)

#     if duplicates > 0
#         println(
#             "Reference CSV contains $duplicates duplicate branch rows. ",
#             "Keeping the last row for each branch_id, as in the original code.",
#         )
#     end

#     return (
#         rows = rows,
#         use_branch_index = false,
#         source = abspath(file),
#     )
# end

import PowerModels
using Ipopt
using JuMP
using DataFrames
using CSV

"""
Solve the reference-based Linear OPF formulation for one demand scenario.

Each call deep-copies base_data, scales pd and qd, and returns
bus/generator values, branch flows, objective, solver time, and status.

Units: vm and pg are per unit; va is in radians.
"""
function run_linear_opf(
    base_data::AbstractDict;
    reference,
    reference_angle_mode::Symbol = :voltage_difference,
    penalty_weight::Real = 1.0,
    demand_multiplier::Real = 1.0,
    run_id::Integer = 1,
    silent::Bool = true,
)
    reference_angle_mode in (:voltage_difference, :angle_difference) ||
        error("reference_angle_mode must be :voltage_difference or :angle_difference")

    isfinite(penalty_weight) && penalty_weight >= 0 ||
        error("penalty_weight must be finite and nonnegative")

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

    # Decision variables
    @variable(model, va[i in bus_ids], start = 0.0)

    @variable(
        model,
        ref[:bus][i]["vmin"] <= vm[i in bus_ids] <= ref[:bus][i]["vmax"],
        start = 1.0
    )

    @variable(
        model,
        ref[:gen][g]["pmin"] <= pg[g in gen_ids] <= ref[:gen][g]["pmax"]
    )

    @variable(
        model,
        ref[:gen][g]["qmin"] <= qg[g in gen_ids] <= ref[:gen][g]["qmax"]
    )

    @variable(
        model,
        -ref[:branch][l]["rate_a"] <= p[(l, i, j) in ref[:arcs]] <=
        ref[:branch][l]["rate_a"]
    )

    @variable(
        model,
        -ref[:branch][l]["rate_a"] <= q[(l, i, j) in ref[:arcs]] <=
        ref[:branch][l]["rate_a"]
    )

    # Nonnegative slacks
    @variable(model, z[a in ref[:arcs]] >= 0)

    # Reference-bus angles
    for i in keys(ref[:ref_buses])
        @constraint(model, va[i] == 0)
    end

    # Bus power balance
    for i in bus_ids
        pd = sum(
            (ref[:load][l]["pd"] for l in ref[:bus_loads][i]);
            init = 0.0
        )

        qd = sum(
            (ref[:load][l]["qd"] for l in ref[:bus_loads][i]);
            init = 0.0
        )

        gs = sum(
            (ref[:shunt][s]["gs"] for s in ref[:bus_shunts][i]);
            init = 0.0
        )

        bs = sum(
            (ref[:shunt][s]["bs"] for s in ref[:bus_shunts][i]);
            init = 0.0
        )

        @constraint(
            model,
            sum(p[a] for a in ref[:bus_arcs][i]) ==
            sum(pg[g] for g in ref[:bus_gens][i]) - pd - gs * vm[i]^2
        )

        @constraint(
            model,
            sum(q[a] for a in ref[:bus_arcs][i]) ==
            sum(qg[g] for g in ref[:bus_gens][i]) - qd + bs * vm[i]^2
        )
    end

    # Branch constraints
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

        # The reference is fixed across demand runs.
        # Branch orientation must match the reference CSV.
        key = reference.use_branch_index ? l : string(f_bus, "_", t_bus)

        if !haskey(reference.rows, key)
            branch_id = string(f_bus, "_", t_bus)
            println("Branch $branch_id not found in CSV, skipping.")
            continue
        end

        branch_row = reference.rows[key]

        if reference_angle_mode == :angle_difference
            for c in (:va_from, :va_to)
                hasproperty(branch_row, c) ||
                    error("Reference CSV needs $c in radians")

                v = getproperty(branch_row, c)

                v isa Real && isfinite(v) ||
                    error("Invalid reference angle $c for branch $l")
            end
        end

        # Reference point using the updated CSV column names.
        # Default uses the magnitude difference.
        # :angle_difference uses va_from - va_to in radians.
        delta_fr_0 = reference_angle_mode == :voltage_difference ?
            branch_row.vm_from - branch_row.vm_to :
            branch_row.va_from - branch_row.va_to

        delta_to_0 = -delta_fr_0

        v_0 = branch_row.vm_from * branch_row.vm_to

        delta_fr = va_fr - va_to
        delta_to = va_to - va_fr

        vm_fr_sq = vm_fr^2
        vm_to_sq = vm_to^2

        # Taylor coefficients for the from direction
        s0_fr = sin(delta_fr_0) - delta_fr_0 * cos(delta_fr_0)
        s1_fr = cos(delta_fr_0)

        c0_fr = cos(delta_fr_0) + delta_fr_0 * sin(delta_fr_0)
        c1_fr = -sin(delta_fr_0)

        # Taylor coefficients for the to direction
        s0_to = sin(delta_to_0) - delta_to_0 * cos(delta_to_0)
        s1_to = cos(delta_to_0)

        c0_to = cos(delta_to_0) + delta_to_0 * sin(delta_to_0)
        c1_to = -sin(delta_to_0)

        # Active power, from direction
        A_pfr = (g + g_fr) / ttm
        B_pfr = (-g * tr + b * ti) / ttm
        C_pfr = (-b * tr - g * ti) / ttm

        # Reactive power, from direction
        A_qfr = -(b + b_fr) / ttm
        B_qfr = -(-b * tr - g * ti) / ttm
        C_qfr = (-g * tr + b * ti) / ttm

        # Active power, to direction
        A_pto = g + g_to
        B_pto = (-g * tr - b * ti) / ttm
        C_pto = (-b * tr + g * ti) / ttm

        # Reactive power, to direction
        A_qto = -(b + b_to)
        B_qto = -(-b * tr + g * ti) / ttm
        C_qto = (-g * tr - b * ti) / ttm

        # Active power coefficients, from direction
        alpha_pfr = B_pfr * c0_fr + C_pfr * s0_fr
        beta_pfr = B_pfr * c1_fr + C_pfr * s1_fr
        K_pfr = alpha_pfr + beta_pfr * delta_fr_0

        v_ft_pfr =
            K_pfr *
            (
                (branch_row.vm_from - branch_row.vm_to) /
                (branch_row.vm_from + branch_row.vm_to)
            ) *
            (vm_fr_sq - vm_to_sq) -
            (K_pfr / 2) *
            (branch_row.vm_from - branch_row.vm_to)^2

        # Reactive power coefficients, from direction
        alpha_qfr = B_qfr * c0_fr + C_qfr * s0_fr
        beta_qfr = B_qfr * c1_fr + C_qfr * s1_fr
        K_qfr = alpha_qfr + beta_qfr * delta_fr_0

        v_ft_qfr =
            K_qfr *
            (
                (branch_row.vm_from - branch_row.vm_to) /
                (branch_row.vm_from + branch_row.vm_to)
            ) *
            (vm_fr_sq - vm_to_sq) -
            (K_qfr / 2) *
            (branch_row.vm_from - branch_row.vm_to)^2

        # Active power coefficients, to direction
        alpha_pto = B_pto * c0_to + C_pto * s0_to
        beta_pto = B_pto * c1_to + C_pto * s1_to
        K_pto = alpha_pto + beta_pto * delta_to_0

        v_ft_pto =
            K_pto *
            (
                (branch_row.vm_to - branch_row.vm_from) /
                (branch_row.vm_to + branch_row.vm_from)
            ) *
            (vm_to_sq - vm_fr_sq) -
            (K_pto / 2) *
            (branch_row.vm_to - branch_row.vm_from)^2

        # Reactive power coefficients, to direction
        alpha_qto = B_qto * c0_to + C_qto * s0_to
        beta_qto = B_qto * c1_to + C_qto * s1_to
        K_qto = alpha_qto + beta_qto * delta_to_0

        v_ft_qto =
            K_qto *
            (
                (branch_row.vm_to - branch_row.vm_from) /
                (branch_row.vm_to + branch_row.vm_from)
            ) *
            (vm_to_sq - vm_fr_sq) -
            (K_qto / 2) *
            (branch_row.vm_to - branch_row.vm_from)^2

        @constraint(
            model,
            p_fr ==
            (A_pfr + K_pfr / 2) * vm_fr_sq +
            (K_pfr / 2) * vm_to_sq -
            v_ft_pfr +
            beta_pfr * v_0 * delta_fr -
            beta_pfr * delta_fr_0 * v_0
        )

        @constraint(model, v_ft_pfr + z[f_idx] >= 0)

        @constraint(
            model,
            q_fr ==
            (A_qfr + K_qfr / 2) * vm_fr_sq +
            (K_qfr / 2) * vm_to_sq -
            v_ft_qfr +
            beta_qfr * v_0 * delta_fr -
            beta_qfr * delta_fr_0 * v_0
        )

        @constraint(
            model,
            p_to ==
            (A_pto + K_pto / 2) * vm_to_sq +
            (K_pto / 2) * vm_fr_sq -
            v_ft_pto +
            beta_pto * v_0 * delta_to -
            beta_pto * delta_to_0 * v_0
        )

        @constraint(model, v_ft_pto + z[t_idx] >= 0)

        @constraint(
            model,
            q_to ==
            (A_qto + K_qto / 2) * vm_to_sq +
            (K_qto / 2) * vm_fr_sq -
            v_ft_qto +
            beta_qto * v_0 * delta_to -
            beta_qto * delta_to_0 * v_0
        )

        @constraint(model, va_fr - va_to <= branch["angmax"])
        @constraint(model, va_fr - va_to >= branch["angmin"])

        @constraint(model, p_fr^2 + q_fr^2 <= branch["rate_a"]^2)
        @constraint(model, p_to^2 + q_to^2 <= branch["rate_a"]^2)
    end

    # Objective
    @expression(
        model,
        generation_cost,
        sum(
            ref[:gen][g]["cost"][1] * pg[g]^2 +
            ref[:gen][g]["cost"][2] * pg[g] +
            ref[:gen][g]["cost"][3]
            for g in gen_ids
        )
    )

    @expression(
        model,
        penalty_cost,
        penalty_weight * sum(z[a] for a in ref[:arcs])
    )

    @objective(model, Min, generation_cost + penalty_cost)

    # Solve
    JuMP.optimize!(model)

    status = JuMP.termination_status(model)
    primal_status = JuMP.primal_status(model)
    solver_time_sec = JuMP.solve_time(model)

    success = JuMP.is_solved_and_feasible(
        model;
        allow_local = true,
        allow_almost = false
    )

    # Result tables
    bus_results = DataFrame(
        run_id = Int[],
        demand_multiplier = Float64[],
        bus_id = Int[],
        vm = Float64[],
        va = Float64[]
    )

    gen_results = DataFrame(
        run_id = Int[],
        demand_multiplier = Float64[],
        gen_id = Int[],
        bus_id = Int[],
        pg = Float64[],
        qg = Float64[]
    )

    branch_results = DataFrame(
        run_id = Int[],
        demand_multiplier = Float64[],
        branch_index = Int[],
        branch_id = String[],
        Bus_from = Int[],
        Bus_to = Int[],
        vm_from = Float64[],
        vm_to = Float64[],
        va_from = Float64[],
        va_to = Float64[],
        p_fr = Float64[],
        q_fr = Float64[],
        p_to = Float64[],
        q_to = Float64[]
    )

    if success
        for i in bus_ids
            push!(
                bus_results,
                (
                    run_id,
                    multiplier,
                    i,
                    JuMP.value(vm[i]),
                    JuMP.value(va[i])
                )
            )
        end

        for g in gen_ids
            push!(
                gen_results,
                (
                    run_id,
                    multiplier,
                    g,
                    ref[:gen][g]["gen_bus"],
                    JuMP.value(pg[g]),
                    JuMP.value(qg[g])
                )
            )
        end

        for l in sort(collect(keys(ref[:branch])))
            branch = ref[:branch][l]

            f_bus, t_bus = branch["f_bus"], branch["t_bus"]
            f_idx, t_idx = (l, f_bus, t_bus), (l, t_bus, f_bus)

            push!(
                branch_results,
                (
                    run_id,
                    multiplier,
                    l,
                    string(f_bus, "_", t_bus),
                    f_bus,
                    t_bus,
                    JuMP.value(vm[f_bus]),
                    JuMP.value(vm[t_bus]),
                    JuMP.value(va[f_bus]),
                    JuMP.value(va[t_bus]),
                    JuMP.value(p[f_idx]),
                    JuMP.value(q[f_idx]),
                    JuMP.value(p[t_idx]),
                    JuMP.value(q[t_idx])
                )
            )
        end
    end

    return (
        success = success,
        status = string(status),
        primal_status = string(primal_status),
        objective = success ? JuMP.objective_value(model) : missing,
        generation_cost = success ? JuMP.value(generation_cost) : missing,
        penalty_cost = success ? JuMP.value(penalty_cost) : missing,
        reference_angle_mode = string(reference_angle_mode),
        penalty_weight = Float64(penalty_weight),
        solver_time_seconds = solver_time_sec,
        baseMVA = Float64(data["baseMVA"]),
        bus_results = bus_results,
        gen_results = gen_results,
        branch_results = branch_results,
    )
end

"""
Read the reference CSV.

Column names:
branch_id, Bus_from, Bus_to, vm_from, vm_to, va_from, va_to

Earlier voltage and angle column names are accepted as aliases.
For duplicate branch_id values, the last row is retained.
"""
function load_linear_reference(file::AbstractString)
    isfile(file) || error("Linear reference CSV not found: $file")

    df = CSV.read(file, DataFrame)

    # Normalize voltage columns to vm_from and vm_to.
    for (target, alternatives) in (
        :vm_from => (
            :volatge_magnitude_from,
            :vm_fr,
            :voltage_magnitude_from,
        ),
        :vm_to => (
            :volatge_magnitude_to,
            :voltage_magnitude_to,
        ),
    )
        if !(target in propertynames(df))
            found = findfirst(
                column -> column in propertynames(df),
                alternatives
            )

            isnothing(found) &&
                error("Missing voltage column $target in $file")

            rename!(df, alternatives[found] => target)
        end
    end

    :branch_id in propertynames(df) ||
        error("Missing branch_id column in $file")

    any(ismissing, df.branch_id) &&
        error("Missing branch IDs in $file")

    # Remove surrounding spaces from branch IDs.
    df.branch_id = strip.(string.(df.branch_id))

    # Normalize angle columns to va_from and va_to.
    # Angles must be in radians when angle-reference mode is used.
    for (target, alternatives) in (
        :va_from => (:va_fr, :theta_from),
        :va_to => (:theta_to,),
    )
        if !(target in propertynames(df))
            found = findfirst(
                column -> column in propertynames(df),
                alternatives
            )

            if !isnothing(found)
                df[!, target] = copy(df[!, alternatives[found]])
            end
        end
    end

    # Use branch_id for lookup, even if branch_index exists.
    rows = Dict{String, NamedTuple}()

    for row in eachrow(df)
        rows[row.branch_id] = NamedTuple(row)
    end

    duplicates = nrow(df) - length(rows)

    if duplicates > 0
        println(
            "Reference CSV contains $duplicates duplicate branch rows. ",
            "Keeping the last row for each branch_id, as in the original code."
        )
    end

    return (
        rows = rows,
        use_branch_index = false,
        source = abspath(file),
    )
end