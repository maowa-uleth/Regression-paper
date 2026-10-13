# Compare saved average OPF results against the AC baseline.
# This script reads existing CSVs; it does not solve OPF problems.
# vm/va errors are calculated over buses; pg errors are over generators.
# Each output CSV contains one row per method: DC, Quadratic, Regression, Linear.
# Use averages based on the same scenarios, units, and angle reference.

# CSV reads/writes files, DataFrames manages tables, Statistics supplies mean.
using CSV
using DataFrames
using Statistics

# --------------------------------------------------
# Settings
# --------------------------------------------------
# Select the network whose saved results you want to compare.
case = "case_ACTIVSg200"
# Paths are relative to Julia's current working directory (pwd()).
# Expected method folders: data/<case>/AC, DC, Quadratic, Regression, Linear.
data_dir = joinpath("data", case)
# If your method folders are inside OPF_comparison, instead set:
# data_dir = joinpath("data", case, "OPF_comparison")
# The output error CSVs will also be written into data_dir.

methods = ["DC", "Quadratic", "Regression", "Linear"]

# Names of the columns containing already-averaged values in your CSVs.
vm_column = :vm_avg
va_column = :va_avg
pg_column = :pg_avg
# cost_avg includes the Linear slack penalty, matching its saved objective.
cost_column = :cost_avg

# Exclude entries with abs(AC average) <= this threshold from both sums
# and from n. This includes zero reference angles and zero generation.
zero_tolerance = 1e-10

# --------------------------------------------------
# Read a CSV and validate required columns.
# --------------------------------------------------
function read_results_csv(file, required_columns)
    isfile(file) || error("CSV file not found: $file")

    df = CSV.read(file, DataFrame)

    # Stop with a clear message if a required CSV column is absent.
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
    # Reject missing values, text, NaN, and Inf before doing arithmetic.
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

    # IDs must be unique so joins cannot duplicate buses or generators.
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

    # Rename the selected columns to vm and va for the later calculations.
    # Float64 conversion ensures the values are numeric floating-point arrays.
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

    # Compare generators by gen_id, not bus_id: one bus can have several.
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

    # Prefer the single mean cost already saved for this method.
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

    # Support the two cost column names used by earlier export scripts.
    saved_cost_column = if :cost in propertynames(df)
        :cost
    elseif :objective in propertynames(df)
        :objective
    else
        error("Neither cost nor objective is present in $cost_file")
    end

    # Average only rows explicitly marked successful; failed runs are omitted.
    successful = df[[s === true for s in df.success], :]

    nrow(successful) > 0 ||
        error("No successful costs available in $cost_file")

    check_numeric_values(successful, [saved_cost_column], cost_file)

    # Form the mean cost first. Later we compare this scalar with AC
    # rather than averaging the individual per-run cost errors.
    return mean(Float64.(successful[!, saved_cost_column]))
end

# --------------------------------------------------
# Requested ratio-of-sums error for vm, va, and pg:
#
#             sum(abs(AC[i] - method[i]))
# error = -----------------------------------
#             n * sum(abs(AC[i]))
#
# Both sums use entries where abs(AC[i]) > zero_tol.
# n counts those entries. Inputs are the saved average values.
# This deliberately retains the additional division by n.
# --------------------------------------------------
function relative_error(ac_values, method_values; zero_tol = 1e-10)
    length(ac_values) == length(method_values) ||
        error("AC and method vectors have different lengths.")

    # A Boolean mask selects the same entries from AC and the other method.
    # Dotted operations apply element by element to Julia arrays.
    # For this ratio of sums, individual zeros would not themselves cause
    # division by zero; excluding them preserves your chosen usable-entry rule.
    valid = abs.(ac_values) .> zero_tol
    # n is the retained bus/generator count, not the number of demand runs.
    n_used = count(valid)
    n_excluded = length(ac_values) - n_used

    # No usable reference values means the relative error is undefined.
    # Return missing instead of reporting zero error.
    if n_used == 0
        return missing, n_used, n_excluded
    end

    # Sum absolute differences of the saved average values.
    # Keep angle signs before subtraction: -0.1 versus +0.1 differs by 0.2.
    numerator = sum(abs.(ac_values[valid] .- method_values[valid]))
    # Sum AC magnitudes so negative angles cannot cancel positive angles.
    denominator = sum(abs.(ac_values[valid]))
    # Apply exactly your formula: (sum absolute differences / sum AC
    # magnitudes) / n. This is a ratio of sums with an additional 1/n;
    # it is different from the mean of individual relative errors.
    error_value = numerator / denominator / n_used

    # Return the error fraction and the counts saved in the output CSV.
    return error_value, n_used, n_excluded
end

# --------------------------------------------------
# Read AC reference averages.
# --------------------------------------------------
# Read the baseline once, then reuse it for all four comparisons.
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
# Union{Missing, Float64} allows an undefined error to be stored as missing.
# An error fraction of 0.02 becomes 2.0 in the percentage column.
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

    # CSV row order may differ. Join on bus_id so the same bus is compared.
    # Rename value columns to distinguish the AC and method averages.
    # validate=(true, true) requires unique keys on both sides.
    matched_bus = innerjoin(
        select(ac_bus, :bus_id, :vm => :vm_ac, :va => :va_ac),
        select(other_bus, :bus_id, :vm => :vm_method, :va => :va_method);
        on = :bus_id,
        validate = (true, true),
    )

    # An inner join retains only matching IDs. Check the row counts to
    # prevent silently calculating errors over an incomplete set of buses.
    if nrow(matched_bus) != nrow(ac_bus) ||
       nrow(matched_bus) != nrow(other_bus)
        error("Bus IDs do not match between AC and $method.")
    end

    # Apply the same matching procedure to generator IDs.
    matched_gen = innerjoin(
        select(ac_gen, :gen_id, :pg => :pg_ac),
        select(other_gen, :gen_id, :pg => :pg_method);
        on = :gen_id,
        validate = (true, true),
    )

    # Require the full generator set to match as well.
    if nrow(matched_gen) != nrow(ac_gen) ||
       nrow(matched_gen) != nrow(other_gen)
        error("Generator IDs do not match between AC and $method.")
    end

    # Voltage magnitude: use the shared ratio-of-sums function over buses.
    vm_error, vm_used, vm_excluded = relative_error(
        matched_bus.vm_ac,
        matched_bus.vm_method;
        zero_tol = zero_tolerance,
    )

    # Voltage angle: sum absolute AC angles in the denominator,
    # then divide by the number of retained buses.
    va_error, va_used, va_excluded = relative_error(
        matched_bus.va_ac,
        matched_bus.va_method;
        zero_tol = zero_tolerance,
    )

    # Active generation: use the same formula over retained generators.
    pg_error, pg_used, pg_excluded = relative_error(
        matched_gen.pg_ac,
        matched_gen.pg_method;
        zero_tol = zero_tolerance,
    )

    # Cost is a single average per method, so its comparison has n = 1.
    # A zero AC average cost leaves this relative error undefined.
    # Do not divide again by the number of scenarios.
    cost_error = if abs(ac_cost) <= zero_tolerance
        missing
    else
        abs(ac_cost - other_cost) / abs(ac_cost)
    end

    # Append one result row to each table. Multiplication by 100 converts
    # fractions to percentages and preserves missing values.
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
# Create the output directory if needed; existing directories are accepted.
mkpath(data_dir)

for (filename, table) in [
    ("vm_errors.csv", vm_errors),
    ("va_errors.csv", va_errors),
    ("pg_errors.csv", pg_errors),
    ("cost_errors.csv", cost_errors),
]
    output_file = joinpath(data_dir, filename)
    # Re-running the script replaces the CSV with the same filename.
    CSV.write(output_file, table)
    println("Saved: ", output_file)
end

# Optional display:
# display(vm_errors)
# display(va_errors)
# display(pg_errors)
# display(cost_errors)
