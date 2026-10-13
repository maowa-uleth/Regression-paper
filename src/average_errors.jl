using CSV
using DataFrames
using Statistics

"""
Average the successful objective values; this prepares the average cost input.
Scenario metadata lets the error report flag averages based on different runs.
"""
function average_cost_table(cost_results::AbstractDataFrame)
    required = [:run_id, :demand_multiplier, :success, :cost, :baseMVA]
    all(c -> c in propertynames(cost_results), required) ||
        throw(ArgumentError("cost_results.csv is missing required columns."))
    successful = cost_results[[s === true for s in cost_results.success], :]
    sort!(successful, :run_id)
    nrow(unique(successful, :run_id)) == nrow(successful) ||
        throw(ArgumentError("Duplicate successful run IDs in cost_results.csv."))
    all(x -> x isa Real && isfinite(x), successful.cost) ||
        throw(ArgumentError("A successful run has a missing or nonfinite cost."))

    n = nrow(successful)
    bases = unique(cost_results.baseMVA)
    length(bases) == 1 || throw(ArgumentError("Expected one baseMVA in cost_results.csv."))
    return DataFrame(
        cost_avg = [n == 0 ? missing : mean(successful.cost)],
        n_successful_runs = [n],
        successful_run_ids = [join(string.(successful.run_id), ",")],
        successful_demand_multipliers = [join(repr.(Float64.(successful.demand_multiplier)), ",")],
        baseMVA = [first(bases)],
    )
end

"""
    save_average_costs(data_root)

For results produced by the earlier scripts, make average_cost_results.csv in
each method folder. This only averages saved costs; it does not run any OPF or
calculate per-run errors. New OPF batches already save these average files.
"""
function save_average_costs(data_root::AbstractString)
    for method in ("AC", "DC", "Quadratic", "Regression")
        folder = joinpath(data_root, method)
        costs = CSV.read(joinpath(folder, "cost_results.csv"), DataFrame)
        CSV.write(joinpath(folder, "average_cost_results.csv"), average_cost_table(costs))
    end
    return nothing
end

# Scalar error of already-averaged quantities. Zero denominators stay missing.
function _average_relative_error(ac, estimate; denominator, zero_tol)
    absolute_error = Union{Missing, Float64}[]
    relative_error = Union{Missing, Float64}[]
    excluded_reason = String[]
    for (a, b) in zip(ac, estimate)
        if !(a isa Real && b isa Real && isfinite(a) && isfinite(b))
            push!(absolute_error, missing)
            push!(relative_error, missing)
            push!(excluded_reason, "missing_or_nonfinite_value")
        else
            difference = abs(Float64(a) - Float64(b))
            push!(absolute_error, difference)
            if abs(a) <= zero_tol
                push!(relative_error, missing)
                push!(excluded_reason, "zero_or_near_zero_ac_average")
            else
                divisor = denominator == :absolute ? abs(Float64(a)) : Float64(a)
                push!(relative_error, difference / divisor)
                push!(excluded_reason, "")
            end
        end
    end
    valid = collect(skipmissing(relative_error))
    return (
        error = isempty(valid) ? missing : mean(valid),
        absolute_error = absolute_error,
        relative_error = relative_error,
        excluded_reason = excluded_reason,
        n_total = length(relative_error),
        n_used = length(valid),
        n_zero_ac = count(==("zero_or_near_zero_ac_average"), excluded_reason),
        n_invalid = count(==("missing_or_nonfinite_value"), excluded_reason),
    )
end

# Join by IDs, never by CSV row position. Missing/duplicate IDs are errors.
function _join_average_values(ac, other, ids, quantities)
    a = select(ac, ids, [column => Symbol(quantity, "_ac") for (column, quantity) in quantities]...)
    b = select(other, ids, [column => Symbol(quantity, "_method") for (column, quantity) in quantities]...)
    joined = innerjoin(a, b; on = ids, validate = (true, true))
    # An entirely empty table means that method has no successful averaged data.
    if nrow(a) > 0 && nrow(b) > 0 && !(nrow(joined) == nrow(a) == nrow(b))
        throw(ArgumentError("AC and method average files have different bus/generator IDs."))
    end
    sort!(joined, ids)
    return joined
end

function _read_average_outputs(data_root, method)
    folder = joinpath(data_root, method)
    cost_path = joinpath(folder, "average_cost_results.csv")
    isfile(cost_path) || throw(ArgumentError(
        "Missing $cost_path. For earlier results, first call save_average_costs(data_root)."
    ))
    bus = CSV.read(joinpath(folder, "average_bus_results.csv"), DataFrame)
    gen = CSV.read(joinpath(folder, "average_gen_results.csv"), DataFrame)
    cost = CSV.read(cost_path, DataFrame)
    nrow(cost) == 1 || throw(ArgumentError("$cost_path must contain exactly one average-cost row."))
    row = first(eachrow(cost))
    for table in (bus, gen)
        all(==(row.n_successful_runs), table.n_successful_runs) ||
            throw(ArgumentError("$method average files have inconsistent successful-run counts."))
    end
    return (bus = bus, gen = gen, cost = row)
end

"""
    compute_average_opf_errors(data_root; denominator=:absolute, zero_tol=1e-10)

Compare DC, Quadratic, and Regression with AC using ONLY average_bus_results.csv,
average_gen_results.csv, and average_cost_results.csv from each method folder.

For x = vm, va, pg, compute mean(abs(x_ac_avg - x_method_avg) / abs(x_ac_avg)).
The absolute denominator keeps relative errors nonnegative even for negative
angles. n is the number of usable buses or generators. The numerator uses the
original signed values; taking their magnitudes first would hide sign errors.
The optional denominator=:signed reproduces the earlier written formula.
For cost, compare the two average costs directly: n = 1, with no extra division
by the number of scenarios. An error of 0.02 is 2%; both forms are exported.

AC averages with abs(value) <= zero_tol are excluded because relative error is
undefined. Excluded counts and absolute differences are saved. If no usable
values exist, the error is missing. The saved angles must share a reference.

Save per-method results under <method>/Errors/ and a combined summary under
data_root/Errors/. These are errors of averages, not averages of per-run errors.
"""
function compute_average_opf_errors(
    data_root::AbstractString;
    denominator::Symbol = :absolute,
    zero_tol::Real = 1e-10,
)
    denominator in (:signed, :absolute) ||
        throw(ArgumentError("denominator must be :signed or :absolute."))
    isfinite(zero_tol) && zero_tol >= 0 ||
        throw(ArgumentError("zero_tol must be finite and nonnegative."))

    ac = _read_average_outputs(data_root, "AC")
    summary = DataFrame(
        method = String[], denominator = String[], zero_tolerance = Float64[],
        vm_error = Union{Missing, Float64}[], va_error = Union{Missing, Float64}[],
        pg_error = Union{Missing, Float64}[], cost_error = Union{Missing, Float64}[],
        vm_error_percent = Union{Missing, Float64}[], va_error_percent = Union{Missing, Float64}[],
        pg_error_percent = Union{Missing, Float64}[], cost_error_percent = Union{Missing, Float64}[],
        ac_successful_runs = Int[], method_successful_runs = Int[], same_scenarios = Bool[],
    )
    counts = DataFrame(
        method = String[], quantity = String[], n_total = Int[], n_used = Int[],
        n_zero_ac = Int[], n_invalid = Int[],
    )
    details = Dict{String, Any}()

    for method in ("DC", "Quadratic", "Regression")
        other = _read_average_outputs(data_root, method)
        ac.cost.baseMVA == other.cost.baseMVA ||
            throw(ArgumentError("$method and AC have different baseMVA values."))
        same_scenarios =
            isequal(ac.cost.successful_run_ids, other.cost.successful_run_ids) &&
            isequal(ac.cost.successful_demand_multipliers, other.cost.successful_demand_multipliers)
        if !same_scenarios
            @warn "$method and AC averages use different successful scenarios; see same_scenarios in the error summary."
        end

        buses = _join_average_values(
            ac.bus, other.bus, [:bus_id], [:vm_avg => :vm, :va_avg => :va],
        )
        generators = _join_average_values(
            ac.gen, other.gen, [:gen_id, :bus_id], [:pg_avg => :pg],
        )
        costs = DataFrame(cost_ac = [ac.cost.cost_avg], cost_method = [other.cost.cost_avg])

        errors = Dict{Symbol, Union{Missing, Float64}}()
        for (quantity, table) in ((:vm, buses), (:va, buses), (:pg, generators), (:cost, costs))
            metric = _average_relative_error(
                table[!, Symbol(quantity, "_ac")], table[!, Symbol(quantity, "_method")];
                denominator = denominator, zero_tol = zero_tol,
            )
            table[!, Symbol(quantity, "_absolute_error")] = metric.absolute_error
            table[!, Symbol(quantity, "_relative_error")] = metric.relative_error
            table[!, Symbol(quantity, "_excluded_reason")] = metric.excluded_reason
            errors[quantity] = metric.error
            push!(counts, (
                method, string(quantity), metric.n_total, metric.n_used,
                metric.n_zero_ac, metric.n_invalid,
            ))
        end
        push!(summary, (
            method, string(denominator), Float64(zero_tol),
            errors[:vm], errors[:va], errors[:pg], errors[:cost],
            100 * errors[:vm], 100 * errors[:va], 100 * errors[:pg], 100 * errors[:cost],
            ac.cost.n_successful_runs, other.cost.n_successful_runs, same_scenarios,
        ))

        folder = joinpath(data_root, method, "Errors")
        mkpath(folder)
        CSV.write(joinpath(folder, "average_bus_errors.csv"), buses)
        CSV.write(joinpath(folder, "average_gen_errors.csv"), generators)
        CSV.write(joinpath(folder, "average_cost_error.csv"), costs)
        CSV.write(joinpath(folder, "error_summary.csv"), summary[summary.method .== method, :])
        CSV.write(joinpath(folder, "error_counts.csv"), counts[counts.method .== method, :])
        details[method] = (bus = buses, gen = generators, cost = costs)
    end

    folder = joinpath(data_root, "Errors")
    mkpath(folder)
    CSV.write(joinpath(folder, "average_errors_vs_ac.csv"), summary)
    CSV.write(joinpath(folder, "average_error_counts.csv"), counts)
    return (summary = summary, counts = counts, details = details, output_dir = abspath(folder))
end
