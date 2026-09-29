using CSV
using DataFrames
using Statistics

# --------------------------------------------------
# Settings
# --------------------------------------------------
case = "case_ACTIVSg500"
data_dir = joinpath("data", case)
# comparison_dir = joinpath(data_dir, "OPF_comparison")

methods = ["DC", "Quadratic", "Regression"]

vm_column = :vm_avg
va_column = :va_avg
pg_column = :pg_avg
cost_column = :cost_avg

zero_tolerance = 1e-10


# --------------------------------------------------
# Read a CSV and validate required columns.
# --------------------------------------------------
function read_results_csv(file, required_columns)
    isfile(file) || error("CSV file not found: $file")

    df = CSV.read(file, DataFrame)

    for column in required_columns
        column in propertynames(df) ||
            error("Column $column is missing from $file")
    end

    nrow(df) > 0 || error("No results found in $file")

    return df
end


# --------------------------------------------------
# Validate numeric values.
# --------------------------------------------------
function check_numeric_values(df, columns, file)
    for column in columns
        all(x -> x isa Real && isfinite(x), df[!, column]) ||
            error("Column $column contains missing or invalid values in $file")
    end
end


# --------------------------------------------------
# Validate bus or generator IDs.
# --------------------------------------------------
function check_result_ids(df, column, file)
    any(ismissing, df[!, column]) &&
        error("Missing $column values in $file")

    length(unique(df[!, column])) == nrow(df) ||
        error("Duplicate $column values in $file")
end


# --------------------------------------------------
# Read average bus results.
# --------------------------------------------------
function read_average_bus(file; vm_column, va_column)
    df = read_results_csv(file, [:bus_id, vm_column, va_column])

    check_result_ids(df, :bus_id, file)
    check_numeric_values(df, [vm_column, va_column], file)

    return DataFrame(
        bus_id = df.bus_id,
        vm = Float64.(df[!, vm_column]),
        va = Float64.(df[!, va_column]),
    )
end


# --------------------------------------------------
# Read average generator results.
# --------------------------------------------------
function read_average_gen(file; pg_column)
    df = read_results_csv(file, [:gen_id, pg_column])

    check_result_ids(df, :gen_id, file)
    check_numeric_values(df, [pg_column], file)

    return DataFrame(
        gen_id = df.gen_id,
        pg = Float64.(df[!, pg_column]),
    )
end


# --------------------------------------------------
# Obtain one average cost for a method.
#
# First choice: average_cost_results.csv
# Otherwise: average successful costs in cost_results.csv.
# --------------------------------------------------
function read_average_cost(method_dir; cost_column = :cost_avg)
    average_file = joinpath(method_dir, "average_cost_results.csv")

    if isfile(average_file)
        df = read_results_csv(average_file, [cost_column])

        nrow(df) == 1 ||
            error("$average_file must contain exactly one average-cost row.")

        check_numeric_values(df, [cost_column], average_file)

        return Float64(df[1, cost_column])
    end

    # Earlier output files may contain only per-run costs.
    cost_file = joinpath(method_dir, "cost_results.csv")
    df = read_results_csv(cost_file, [:success])

    saved_cost_column = if :cost in propertynames(df)
        :cost
    elseif :objective in propertynames(df)
        :objective
    else
        error("Neither cost nor objective is present in $cost_file")
    end

    successful = df[[s === true for s in df.success], :]

    nrow(successful) > 0 ||
        error("No successful costs available in $cost_file")

    check_numeric_values(successful, [saved_cost_column], cost_file)

    return mean(Float64.(successful[!, saved_cost_column]))
end


# --------------------------------------------------
# Mean relative absolute error:
#
#       1       |AC[i] - method[i]|
#       - * Σ   -------------------
#       n             |AC[i]|
#
# n counts usable AC denominators.
# --------------------------------------------------
function relative_error(ac_values, method_values; zero_tol = 1e-10)
    length(ac_values) == length(method_values) ||
        error("AC and method vectors have different lengths.")

    valid = abs.(ac_values) .> zero_tol

    n_used = count(valid)
    n_excluded = length(ac_values) - n_used

    if n_used == 0
        return missing, n_used, n_excluded
    end

    individual_errors =
        abs.(ac_values[valid] .- method_values[valid]) ./
        abs.(ac_values[valid])

    return mean(individual_errors), n_used, n_excluded
end


# --------------------------------------------------
# Read AC reference averages.
# --------------------------------------------------
ac_dir = joinpath(data_dir, "AC")

ac_bus = read_average_bus(
    joinpath(ac_dir, "average_bus_results.csv");
    vm_column = vm_column,
    va_column = va_column,
)

ac_gen = read_average_gen(
    joinpath(ac_dir, "average_gen_results.csv");
    pg_column = pg_column,
)

ac_cost = read_average_cost(
    ac_dir;
    cost_column = cost_column,
)


# --------------------------------------------------
# Four separate output tables.
# --------------------------------------------------
vm_errors = DataFrame(
    method = String[],
    vm_error = Union{Missing, Float64}[],
    vm_error_percent = Union{Missing, Float64}[],
    buses_used = Int[],
    buses_excluded = Int[],
)

va_errors = DataFrame(
    method = String[],
    va_error = Union{Missing, Float64}[],
    va_error_percent = Union{Missing, Float64}[],
    buses_used = Int[],
    buses_excluded = Int[],
)

pg_errors = DataFrame(
    method = String[],
    pg_error = Union{Missing, Float64}[],
    pg_error_percent = Union{Missing, Float64}[],
    generators_used = Int[],
    generators_excluded = Int[],
)

cost_errors = DataFrame(
    method = String[],
    ac_average_cost = Float64[],
    method_average_cost = Float64[],
    cost_error = Union{Missing, Float64}[],
    cost_error_percent = Union{Missing, Float64}[],
)


# --------------------------------------------------
# Compare each method's averages with AC averages.
# --------------------------------------------------
for method in methods

    method_dir = joinpath(data_dir, method)

    other_bus = read_average_bus(
        joinpath(method_dir, "average_bus_results.csv");
        vm_column = vm_column,
        va_column = va_column,
    )

    other_gen = read_average_gen(
        joinpath(method_dir, "average_gen_results.csv");
        pg_column = pg_column,
    )

    other_cost = read_average_cost(
        method_dir;
        cost_column = cost_column,
    )

    # Match buses by ID.
    matched_bus = innerjoin(
        select(ac_bus, :bus_id, :vm => :vm_ac, :va => :va_ac),
        select(other_bus, :bus_id, :vm => :vm_method, :va => :va_method);
        on = :bus_id,
        validate = (true, true),
    )

    if nrow(matched_bus) != nrow(ac_bus) ||
       nrow(matched_bus) != nrow(other_bus)
        error("Bus IDs do not match between AC and $method.")
    end

    # Match generators by ID.
    matched_gen = innerjoin(
        select(ac_gen, :gen_id, :pg => :pg_ac),
        select(other_gen, :gen_id, :pg => :pg_method);
        on = :gen_id,
        validate = (true, true),
    )

    if nrow(matched_gen) != nrow(ac_gen) ||
       nrow(matched_gen) != nrow(other_gen)
        error("Generator IDs do not match between AC and $method.")
    end

    # Voltage magnitude error.
    vm_error, vm_used, vm_excluded = relative_error(
        matched_bus.vm_ac,
        matched_bus.vm_method;
        zero_tol = zero_tolerance,
    )

    # Angle error uses abs(va_ac) in the denominator.
    va_error, va_used, va_excluded = relative_error(
        matched_bus.va_ac,
        matched_bus.va_method;
        zero_tol = zero_tolerance,
    )

    # Active generation error.
    pg_error, pg_used, pg_excluded = relative_error(
        matched_gen.pg_ac,
        matched_gen.pg_method;
        zero_tol = zero_tolerance,
    )

    # Compare average costs directly.
    # Do not divide again by the number of scenarios.
    cost_error = if abs(ac_cost) <= zero_tolerance
        missing
    else
        abs(ac_cost - other_cost) / abs(ac_cost)
    end

    push!(vm_errors, (
        method, vm_error, 100 * vm_error,
        vm_used, vm_excluded,
    ))

    push!(va_errors, (
        method, va_error, 100 * va_error,
        va_used, va_excluded,
    ))

    push!(pg_errors, (
        method, pg_error, 100 * pg_error,
        pg_used, pg_excluded,
    ))

    push!(cost_errors, (
        method, ac_cost, other_cost,
        cost_error, 100 * cost_error,
    ))
end


# --------------------------------------------------
# Save four separate tables in data/<case>/.
# --------------------------------------------------
mkpath(data_dir)

for (filename, table) in [
    ("vm_errors.csv", vm_errors),
    ("va_errors.csv", va_errors),
    ("pg_errors.csv", pg_errors),
    ("cost_errors.csv", cost_errors),
]
    output_file = joinpath(data_dir, filename)
    CSV.write(output_file, table)
    println("Saved: ", output_file)
end

# Optional display:
# display(vm_errors)
# display(va_errors)
# display(pg_errors)
# display(cost_errors)