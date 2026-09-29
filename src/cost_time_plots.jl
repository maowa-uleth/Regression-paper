# using CSV
# using DataFrames
# using Statistics
# using Plots

# # --------------------------------------------------
# # Settings: list your cases in the desired order.
# # --------------------------------------------------
# cases = ["case5", "case9", "case14", "case18","case30","case30Q","case118","case_ACTIVSg200", "case_ACTIVSg500"]  # Edit your case list.

# data_dir = "data"
# output_dir = joinpath(data_dir, "cost_time_plots")
# mkpath(output_dir)

# methods = ["AC", "DC", "Quadratic", "Regression"]
# prefixes = ["ac", "dc", "quadratic", "regression"]

# colors = [:black, :royalblue, :darkorange, :seagreen]
# markers = [:circle, :square, :diamond, :utriangle]


# # --------------------------------------------------
# # Read one case's comparison CSV.
# # --------------------------------------------------
# function read_comparison(file, prefixes)
#     isfile(file) || error("CSV file not found: $file")

#     # Remove ** if these formatting characters exist in the file.
#     text = replace(read(file, String), "**" => "")
#     df = CSV.read(IOBuffer(text), DataFrame)

#     rename!(df, strip.(names(df)))

#     required = [:run_id]

#     for prefix in prefixes
#         append!(required, [
#             Symbol(prefix, "_cost"),
#             Symbol(prefix, "_solver_time_seconds"),
#             Symbol(prefix, "_success"),
#         ])
#     end

#     for column in required
#         column in propertynames(df) ||
#             error("Missing column $column in $file")
#     end

#     any(ismissing, df.run_id) &&
#         error("Missing run IDs in $file")

#     length(unique(df.run_id)) == nrow(df) ||
#         error("Duplicate run IDs in $file")

#     # Use the same successful runs for all four methods.
#     valid = [
#         all(
#             lowercase(strip(string(row[Symbol(prefix, "_success")]))) == "true"
#             for prefix in prefixes
#         ) &&
#         all(
#             begin
#                 cost = row[Symbol(prefix, "_cost")]
#                 seconds = row[Symbol(prefix, "_solver_time_seconds")]

#                 cost isa Real && isfinite(cost) &&
#                 seconds isa Real && isfinite(seconds) && seconds >= 0
#             end
#             for prefix in prefixes
#         )
#         for row in eachrow(df)
#     ]

#     excluded = nrow(df) - count(valid)

#     if excluded > 0
#         @warn "$file: excluded $excluded failed or invalid runs."
#     end

#     df = df[valid, :]

#     nrow(df) > 0 ||
#         error("No common successful runs available in $file")

#     return df
# end


# # --------------------------------------------------
# # Calculate average cost and solver time for each case.
# # --------------------------------------------------
# average_costs = zeros(length(cases), length(methods))
# average_times = zeros(length(cases), length(methods))

# summary = DataFrame(
#     case_name = String[],
#     method = String[],
#     average_cost = Float64[],
#     average_solver_time_seconds = Float64[],
#     runs_used = Int[],
# )

# for (i, case_name) in enumerate(cases)

#     file = joinpath(
#         data_dir,
#         case_name,
#         "cost_comparison.csv",
#     )

#     df = read_comparison(file, prefixes)

#     for (j, prefix) in enumerate(prefixes)
#         cost_column = Symbol(prefix, "_cost")
#         time_column = Symbol(prefix, "_solver_time_seconds")

#         average_costs[i, j] = mean(Float64.(df[!, cost_column]))
#         average_times[i, j] = mean(Float64.(df[!, time_column]))

#         push!(summary, (
#             case_name,
#             methods[j],
#             average_costs[i, j],
#             average_times[i, j],
#             nrow(df),
#         ))
#     end
# end


# # --------------------------------------------------
# # Plot one metric across cases.
# # --------------------------------------------------
# function plot_across_cases(
#     cases,
#     values;
#     methods,
#     colors,
#     markers,
#     title_text,
#     ylabel_text,
#     output_name,
#     output_dir,
# )
#     x = collect(eachindex(cases))

#     fig = plot(
#         title = title_text,
#         xlabel = "Test case",
#         ylabel = ylabel_text,
#         xticks = (x, cases),
#         xlims = (0.5, length(cases) + 0.5),
#         xrotation = 30,

#         legend = :topleft,
#         legendfontsize = 8,
#         titlefontsize = 11,
#         guidefontsize = 9,
#         tickfontsize = 8,

#         size = (750, 480),
#         left_margin = 10 * Plots.mm,
#         right_margin = 5 * Plots.mm,
#         bottom_margin = 10 * Plots.mm,
#         top_margin = 5 * Plots.mm,

#         grid = true,
#         gridalpha = 0.25,
#         framestyle = :box,
#         dpi = 150,
#     )

#     for (j, method) in enumerate(methods)
#         plot!(
#             fig,
#             x,
#             values[:, j];
#             label = method,
#             color = colors[j],
#             marker = markers[j],
#             markersize = 5,
#             linewidth = 2,
#         )
#     end

#     display(fig)

#     for extension in ("png", "pdf")
#         file = joinpath(output_dir, output_name * "." * extension)
#         savefig(fig, file)
#         println("Saved: ", file)
#     end

#     return fig
# end


# # --------------------------------------------------
# # Plot 1: average cost across cases.
# # --------------------------------------------------
# cost_plot = plot_across_cases(
#     cases,
#     average_costs;
#     methods = methods,
#     colors = colors,
#     markers = markers,
#     title_text = "Average generation cost",
#     ylabel_text = "Average objective cost",
#     output_name = "average_cost_comparison",
#     output_dir = output_dir,
# )


# # --------------------------------------------------
# # Plot 2: average solver time across cases.
# # --------------------------------------------------
# time_plot = plot_across_cases(
#     cases,
#     average_times;
#     methods = methods,
#     colors = colors,
#     markers = markers,
#     title_text = "Average solver time",
#     ylabel_text = "Average solver time (seconds)",
#     output_name = "average_solver_time_comparison",
#     output_dir = output_dir,
# )


# # Save the values used in both plots.
# CSV.write(
#     joinpath(output_dir, "cost_time_summary.csv"),
#     summary,
# )

using CSV
using DataFrames
using Statistics
using Plots

# --------------------------------------------------
# Settings
# --------------------------------------------------
cases = [
    "case5",
    "case9",
    "case14",
    "case18",
    "case30",
    "case30Q",
    "case118",
    "case_ACTIVSg200",
    "case_ACTIVSg500",
]

data_dir = "data"
output_dir = joinpath(data_dir, "cost_time_plots")
mkpath(output_dir)

methods = ["AC", "DC", "Quadratic", "Regression"]
prefixes = ["ac", "dc", "quadratic", "regression"]

colors = [:black, :royalblue, :darkorange, :seagreen]
markers = [:circle, :square, :diamond, :utriangle]


# --------------------------------------------------
# Read and validate one case's comparison CSV.
# Expected location: data/<case>/cost_comparison.csv
# --------------------------------------------------
function read_comparison(file, prefixes)
    isfile(file) || error("CSV file not found: $file")

    # Remove Markdown formatting if ** appears in the actual CSV.
    cleaned_text = replace(read(file, String), "**" => "")
    df = CSV.read(IOBuffer(cleaned_text), DataFrame)

    # Remove leading/trailing spaces from column names.
    rename!(df, strip.(names(df)))

    required = [:run_id]

    for prefix in prefixes
        append!(required, [
            Symbol(prefix, "_cost"),
            Symbol(prefix, "_solver_time_seconds"),
            Symbol(prefix, "_success"),
        ])
    end

    for column in required
        column in propertynames(df) ||
            error("Missing column $column in $file")
    end

    any(ismissing, df.run_id) &&
        error("Missing run IDs in $file")

    length(unique(df.run_id)) == nrow(df) ||
        error("Duplicate run IDs in $file")

    # Retain only runs where all four methods succeeded and have
    # valid costs and solver times. This keeps comparisons paired.
    valid = [
        all(
            lowercase(strip(string(row[Symbol(prefix, "_success")]))) == "true"
            for prefix in prefixes
        ) &&
        all(
            begin
                cost = row[Symbol(prefix, "_cost")]
                seconds = row[Symbol(prefix, "_solver_time_seconds")]

                cost isa Real && isfinite(cost) &&
                seconds isa Real && isfinite(seconds) && seconds >= 0
            end
            for prefix in prefixes
        )
        for row in eachrow(df)
    ]

    excluded = nrow(df) - count(valid)

    if excluded > 0
        @warn "$file: excluded $excluded failed or invalid runs."
    end

    df = df[valid, :]

    nrow(df) > 0 ||
        error("No common successful runs available in $file")

    return df
end


# --------------------------------------------------
# Calculate average cost and solver time.
# Rows correspond to cases; columns correspond to methods.
# --------------------------------------------------
average_costs = zeros(length(cases), length(methods))
average_times = zeros(length(cases), length(methods))

summary = DataFrame(
    case_name = String[],
    method = String[],
    average_cost = Float64[],
    average_solver_time_seconds = Float64[],
    runs_used = Int[],
)

for (i, case_name) in enumerate(cases)

    file = joinpath(data_dir, case_name, "cost_comparison.csv")
    df = read_comparison(file, prefixes)

    for (j, prefix) in enumerate(prefixes)
        cost_column = Symbol(prefix, "_cost")
        time_column = Symbol(prefix, "_solver_time_seconds")

        average_costs[i, j] = mean(Float64.(df[!, cost_column]))
        average_times[i, j] = mean(Float64.(df[!, time_column]))

        push!(summary, (
            case_name,
            methods[j],
            average_costs[i, j],
            average_times[i, j],
            nrow(df),
        ))
    end
end


# --------------------------------------------------
# Validate values needed for the plots.
# --------------------------------------------------
ac_index = findfirst(==("AC"), methods)
isnothing(ac_index) && error("AC is missing from methods.")

ac_costs = average_costs[:, ac_index]

# Percentage differences require nonzero AC costs.
any(abs.(ac_costs) .<= 1e-10) &&
    error("An average AC cost is zero or near zero.")

# A log axis requires strictly positive solver times.
all(t -> isfinite(t) && t > 0, average_times) ||
    error("Average solver times must be positive for a logarithmic axis.")


# --------------------------------------------------
# Shared plot appearance
# --------------------------------------------------
x = collect(eachindex(cases))

# Shorten long labels without changing the input file paths.
case_labels = replace.(cases, "case_ACTIVSg" => "ACTIVSg")

common_settings = (
    xlabel = "Test case",
    xticks = (x, case_labels),
    xlims = (0.5, length(cases) + 0.5),
    xrotation = 40,

    legend = :topleft,
    legendfontsize = 8,
    titlefontsize = 11,
    guidefontsize = 9,
    tickfontsize = 8,

    size = (800, 500),
    left_margin = 10 * Plots.mm,
    right_margin = 5 * Plots.mm,
    bottom_margin = 15 * Plots.mm,
    top_margin = 5 * Plots.mm,

    grid = true,
    gridalpha = 0.25,
    framestyle = :box,
    dpi = 150,
)


# --------------------------------------------------
# Plot 1: cost differences relative to AC.
#
# Difference (%) = 100 * (method cost - AC cost) / abs(AC cost)
#
# Positive: method costs more than AC.
# Negative: method costs less than AC.
# Zero: same cost as AC.
# --------------------------------------------------
other_indices = [
    j for j in eachindex(methods) if j != ac_index
]

cost_differences = zeros(length(cases), length(other_indices))

for (k, j) in enumerate(other_indices)
    cost_differences[:, k] =
        100 .* (average_costs[:, j] .- ac_costs) ./ abs.(ac_costs)
end

cost_plot = plot(;
    common_settings...,
    title = "Average cost difference relative to AC",
    ylabel = "Cost difference from AC (%)",
)

# Place the three method bars side by side within each case.
number_of_methods = length(other_indices)
group_width = 0.75
bar_spacing = group_width / number_of_methods
bar_width = 0.9 * bar_spacing

for (k, j) in enumerate(other_indices)
    offset = (k - (number_of_methods + 1) / 2) * bar_spacing

    bar!(
        cost_plot,
        x .+ offset,
        cost_differences[:, k];
        label = methods[j],
        color = colors[j],
        bar_width = bar_width,
        fillrange = 0,
        linecolor = :white,
        linewidth = 0.5,
    )
end

# AC is represented by the zero-difference baseline.
hline!(
    cost_plot,
    [0.0];
    label = "AC baseline",
    color = :black,
    linestyle = :dash,
    linewidth = 1.5,
)

# Keep zero visible and provide space above/below the bars.
lower = min(0.0, minimum(cost_differences))
upper = max(0.0, maximum(cost_differences))
padding = upper > lower ? 0.15 * (upper - lower) : 0.1

plot!(
    cost_plot;
    ylims = (lower - padding, upper + padding),
)

display(cost_plot)


# --------------------------------------------------
# Plot 2: average solver time on a logarithmic y-axis.
# Values remain in seconds; only the axis spacing changes.
# --------------------------------------------------
time_plot = plot(;
    common_settings...,
    title = "Average solver time",
    ylabel = "Solver time (seconds, log scale)",
    yscale = :log10,
    minorgrid = true,
    minorgridalpha = 0.12,
)

for (j, method) in enumerate(methods)
    plot!(
        time_plot,
        x,
        average_times[:, j];
        label = method,
        color = colors[j],
        marker = markers[j],
        markersize = 5,
        linewidth = 2,
    )
end

display(time_plot)


# --------------------------------------------------
# Save both plots as PNG and PDF.
# --------------------------------------------------
for (name, figure) in [
    ("cost_difference_vs_ac", cost_plot),
    ("average_solver_time_log", time_plot),
]
    for extension in ("png", "pdf")
        file = joinpath(output_dir, name * "." * extension)
        savefig(figure, file)
        println("Saved: ", file)
    end
end


# --------------------------------------------------
# Save exact average costs and solver times.
# --------------------------------------------------
summary_file = joinpath(output_dir, "cost_time_summary.csv")
CSV.write(summary_file, summary)
println("Saved: ", summary_file)


# --------------------------------------------------
# Save the signed percentage cost differences.
# --------------------------------------------------
cost_difference_table = DataFrame(case_name = cases)

for (k, j) in enumerate(other_indices)
    column = Symbol(lowercase(methods[j]), "_cost_difference_percent")
    cost_difference_table[!, column] = cost_differences[:, k]
end

difference_file = joinpath(output_dir, "cost_difference_vs_ac.csv")
CSV.write(difference_file, cost_difference_table)
println("Saved: ", difference_file)