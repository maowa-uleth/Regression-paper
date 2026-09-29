import PowerModels
using Ipopt
using JuMP
using DataFrames

using CSV

"""
Solve the supplied regression OPF with precomputed coefficients.
Load coefficients once using load_regression_coefficients(csv_path).
The supplied squared-voltage terms, objective, and thermal limits are retained.

This file contains its complete model formulation. Each call deep-copies
base_data, scales its original pd and qd once, and returns bus/generator
values, branch flows, objective, solver time, and solve status.
Units: vm and pg are per unit; va is in radians.
"""
function run_regression_opf(
    base_data::AbstractDict;
    coefficients,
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

    _validate_regression_coefficients(coefficients, ref)

    for g in gen_ids
        gen = ref[:gen][g]
        if gen["model"] != 2 || length(gen["cost"]) != 3
            error("Generator $g must have a quadratic polynomial cost model.")
        end
    end

    model = JuMP.Model(Ipopt.Optimizer)
    # Preserve the Ipopt settings from the supplied regression code.
    JuMP.set_optimizer_attribute(model, "max_iter", 20000)
    JuMP.set_optimizer_attribute(model, "tol", 1e-6)
    JuMP.set_optimizer_attribute(model, "acceptable_tol", 1e-5)
    JuMP.set_optimizer_attribute(model, "print_level", 5)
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

        branch_row = _regression_row(coefficients, l, branch)

        # All four regressions use the stored from/to orientation.
        # The to-side loss regressions also use va_fr - va_to, as supplied.
        p_fr_loss = branch_row.p_fr_vm_fr_sq*(vm_fr^2) + branch_row.p_fr_vm_to_sq*(vm_to^2) + branch_row.p_fr_va_diff*(va_fr-va_to)+ branch_row.p_fr_Intercept
        q_fr_loss = branch_row.q_fr_vm_fr_sq*(vm_fr^2) + branch_row.q_fr_vm_to_sq*(vm_to^2) + branch_row.q_fr_va_diff*(va_fr-va_to)+ branch_row.q_fr_Intercept
        p_to_loss = branch_row.p_to_vm_fr_sq*(vm_fr^2) + branch_row.p_to_vm_to_sq*(vm_to^2) + branch_row.p_to_va_diff*(va_fr-va_to)+ branch_row.p_to_Intercept
        q_to_loss = branch_row.q_to_vm_fr_sq*(vm_fr^2) + branch_row.q_to_vm_to_sq*(vm_to^2) + branch_row.q_to_va_diff*(va_fr-va_to)+ branch_row.q_to_Intercept

        # Preserve the four supplied regression branch equations exactly.
        @constraint(model, p_fr == (g+g_fr)/ttm*(vm_fr^2-vm_to^2)/2 + (-b*tr-g*ti)/ttm*(va_fr-va_to) + p_fr_loss)
        @constraint(model, q_fr == (-(b+b_fr)/ttm*(vm_fr^2-vm_to^2)/2 + (-g*tr+b*ti)/ttm*(va_fr-va_to) + q_fr_loss))
        @constraint(model, p_to == (g+g_to)/ttm*(vm_to^2-vm_fr^2)/2 + (-b*tr-g*ti)/ttm*(va_to-va_fr) + p_to_loss)
        @constraint(model, q_to == (-(b+b_to)/ttm*(vm_to^2-vm_fr^2)/2 + (-g*tr+b*ti)/ttm*(va_to-va_fr) + q_to_loss))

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

# Column names match the user's precomputed coefficient CSV exactly.
function _regression_columns()
    return (
        :p_fr_vm_fr_sq, :p_fr_vm_to_sq, :p_fr_va_diff, :p_fr_Intercept,
        :q_fr_vm_fr_sq, :q_fr_vm_to_sq, :q_fr_va_diff, :q_fr_Intercept,
        :p_to_vm_fr_sq, :p_to_vm_to_sq, :p_to_va_diff, :p_to_Intercept,
        :q_to_vm_fr_sq, :q_to_vm_to_sq, :q_to_va_diff, :q_to_Intercept,
    )
end

"""
    load_regression_coefficients(coefficient_file)

Read the precomputed CSV once. Require branch_id and the 16 coefficient columns
used by the supplied regression equations. Reject missing/nonfinite values and
duplicate lookup keys instead of silently overwriting a coefficient row.

By default, branch_id is the exact oriented fromBus_toBus string used in the
supplied code. If an optional branch_index column exists, use that unique
PowerModels branch index and also verify branch_id orientation. This supports
separate coefficients for parallel lines. Without branch_index, parallel lines
with the same branch_id share one coefficient row, as in the supplied code.
"""
function load_regression_coefficients(coefficient_file::AbstractString)
    isfile(coefficient_file) || throw(ArgumentError("Coefficient CSV not found: $coefficient_file"))
    table = CSV.read(coefficient_file, DataFrame)
    required = (:branch_id, _regression_columns()...)
    missing_columns = filter(column -> !(column in propertynames(table)), required)
    if !isempty(missing_columns)
        throw(ArgumentError("Coefficient CSV is missing columns: $missing_columns"))
    end
    if any(ismissing, table.branch_id)
        throw(ArgumentError("Coefficient CSV contains a missing branch_id."))
    end
    table.branch_id = strip.(string.(table.branch_id))
    if any(isempty, table.branch_id)
        throw(ArgumentError("Coefficient CSV contains an empty branch_id."))
    end

    for column in _regression_columns()
        if any(value -> !(value isa Real) || !isfinite(Float64(value)), table[!, column])
            throw(ArgumentError("Coefficient column $column must contain only finite numbers."))
        end
        table[!, column] = Float64.(table[!, column])
    end

    use_branch_index = :branch_index in propertynames(table)
    rows = use_branch_index ? Dict{Int, NamedTuple}() : Dict{String, NamedTuple}()
    for row in eachrow(table)
        if use_branch_index
            index = row.branch_index
            if !(index isa Real) || !isfinite(index) || !isinteger(index) || index <= 0
                throw(ArgumentError("branch_index must contain positive integer branch IDs."))
            end
            key = Int(index)
        else
            key = row.branch_id
        end
        if haskey(rows, key)
            throw(ArgumentError("Duplicate coefficient key $key. Use a unique branch_index column for separate parallel-line coefficients."))
        end
        rows[key] = NamedTuple(row)
    end
    return (rows = rows, use_branch_index = use_branch_index, source_file = abspath(coefficient_file))
end

function _regression_row(coefficients, branch_index, branch)
    branch_id = string(branch["f_bus"], "_", branch["t_bus"])
    key = coefficients.use_branch_index ? branch_index : branch_id
    if !haskey(coefficients.rows, key)
        throw(ArgumentError("Missing regression coefficients for branch $branch_index ($branch_id). Check the case and CSV; branch constraints cannot be skipped."))
    end
    row = coefficients.rows[key]
    if row.branch_id != branch_id
        throw(ArgumentError("Coefficient orientation mismatch for branch $branch_index: expected $branch_id, found $(row.branch_id)."))
    end
    return row
end

function _validate_regression_coefficients(coefficients, ref; warn_parallel = false)
    isnothing(coefficients) && throw(ArgumentError("Load the precomputed coefficient CSV before running regression OPF."))
    counts = Dict{String, Int}()
    for (l, branch) in ref[:branch]
        _regression_row(coefficients, l, branch)
        pair = string(branch["f_bus"], "_", branch["t_bus"])
        counts[pair] = get(counts, pair, 0) + 1
    end
    if warn_parallel && !coefficients.use_branch_index && any(count -> count > 1, values(counts))
        @warn "Some parallel lines share one fromBus_toBus coefficient row, matching your original lookup. Use branch_index if they need separate coefficients."
    end
    return nothing
end


# Retain the earlier function name for existing calls.
run_linear_opf(args...; kwargs...) = run_regression_opf(args...; kwargs...)
