using CSV
using DataFrames
using Statistics

# --------------------------------------------------
# Settings: edit these paths and column names.
# --------------------------------------------------
case = "case14"
data_dir = joinpath("data", case)

ac_file = joinpath(data_dir,"OPF_comparison", "AC", "average_bus_results.csv")

method_files = [
    "DC" => joinpath(data_dir, "OPF_comparison", "DC", "average_bus_results.csv"),
    "Quadratic" => joinpath(data_dir, "OPF_comparison", "Quadratic", "average_bus_results.csv"),
    "Regression" => joinpath(data_dir, "OPF_comparison", "Regression", "average_bus_results.csv"),
]

# If your columns are named vm and va, change these to :vm and :va.
vm_column = :vm_avg
va_column = :va_avg

# Exclude zero or near-zero AC denominators.
zero_tolerance = 1e-10


# --------------------------------------------------
# Read and validate an average-results CSV.
# --------------------------------------------------
function read_average_bus(file; vm_column, va_column)
    isfile(file) || error("CSV file not found: $file")

    df = CSV.read(file, DataFrame)

    for column in (:bus_id, vm_column, va_column)
        column in propertynames(df) ||
            error("Column $column is missing from $file")
    end

    nrow(df) > 0 || error("No bus results found in $file")

    any(ismissing, df.bus_id) &&
        error("Missing bus IDs in $file")

    length(unique(df.bus_id)) == nrow(df) ||
        error("Duplicate bus IDs in $file")

    for column in (vm_column, va_column)
        all(x -> x isa Real && isfinite(x), df[!, column]) ||
            error("Column $column contains missing or invalid values in $file")
    end

    # Standardize names for the calculation.
    return DataFrame(
        bus_id = df.bus_id,
        vm = Float64.(df[!, vm_column]),
        va = Float64.(df[!, va_column]),
    )
end


# --------------------------------------------------
# Compute mean relative absolute error:
#
#       1       |AC[i] - method[i]|
#       - * Σ   -------------------
#       n             |AC[i]|
#
# n counts entries with a usable AC denominator.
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
ac = read_average_bus(
    ac_file;
    vm_column = vm_column,
    va_column = va_column,
)


# --------------------------------------------------
# Separate output tables.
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


# --------------------------------------------------
# Compare each method's averages with AC averages.
# --------------------------------------------------
for (method, file) in method_files

    other = read_average_bus(
        file;
        vm_column = vm_column,
        va_column = va_column,
    )

    # Match by bus ID, regardless of CSV row order.
    matched = innerjoin(
        select(ac, :bus_id, :vm => :vm_ac, :va => :va_ac),
        select(other, :bus_id, :vm => :vm_method, :va => :va_method);
        on = :bus_id,
        validate = (true, true),
    )

    if nrow(matched) != nrow(ac) || nrow(matched) != nrow(other)
        error("Bus IDs do not match between AC and $method.")
    end

    vm_error, vm_used, vm_excluded = relative_error(
        matched.vm_ac,
        matched.vm_method;
        zero_tol = zero_tolerance,
    )

    va_error, va_used, va_excluded = relative_error(
        matched.va_ac,
        matched.va_method;
        zero_tol = zero_tolerance,
    )

    push!(vm_errors, (
        method,
        vm_error,
        100 * vm_error,
        vm_used,
        vm_excluded,
    ))

    push!(va_errors, (
        method,
        va_error,
        100 * va_error,
        va_used,
        va_excluded,
    ))
end


# --------------------------------------------------
# Display and save both tables.
# --------------------------------------------------
# println("\nVoltage magnitude errors:")
# show(stdout, MIME"text/plain"(), vm_errors)
# println()

# println("\nVoltage angle errors:")
# show(stdout, MIME"text/plain"(), va_errors)
# println()

mkpath(data_dir)

vm_output = joinpath(data_dir, "vm_errors.csv")
va_output = joinpath(data_dir, "va_errors.csv")

CSV.write(vm_output, vm_errors)
CSV.write(va_output, va_errors)

println("\nSaved: ", vm_output)
println("Saved: ", va_output)