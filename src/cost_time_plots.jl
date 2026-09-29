using CSV
using DataFrames
using Statistics
using Plots

# --------------------------------------------------
# Settings: list your cases in the desired order.
# --------------------------------------------------
cases = ["case5", "case9", "case14", "case18","case30","case30Q","case118","case_ACTIVSg200", "case_ACTIVSg500"]  # Edit your case list.

data_dir = "data"
output_dir = joinpath(data_dir, "cost_time_plots")
mkpath(output_dir)

methods = ["AC", "DC", "Quadratic", "Regression"]
prefixes = ["ac", "dc", "quadratic", "regression"]

colors = [:black, :royalblue, :darkorange, :seagreen]
markers = [:circle, :square, :diamond, :utriangle]


# --------------------------------------------------
# Read one case's comparison CSV.
# --------------------------------------------------
function read_comparison(file, prefixes)
    isfile(file) || error("CSV file not found: $file")

    # Remove ** if these formatting characters exist in the file.
    text = replace(read(file, String), "**" => "")
    df = CSV.read(IOBuffer(text), DataFrame)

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

    # Use the same successful runs for all four methods.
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
# Calculate average cost and solver time for each case.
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

    file = joinpath(
        data_dir,
        case_name,
        "cost_comparison.csv",
    )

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
# Plot one metric across cases.
# --------------------------------------------------
function plot_across_cases(
    cases,
    values;
    methods,
    colors,
    markers,
    title_text,
    ylabel_text,
    output_name,
    output_dir,
)
    x = collect(eachindex(cases))

    fig = plot(
        title = title_text,
        xlabel = "Test case",
        ylabel = ylabel_text,
        xticks = (x, cases),
        xlims = (0.5, length(cases) + 0.5),
        xrotation = 30,

        legend = :topleft,
        legendfontsize = 8,
        titlefontsize = 11,
        guidefontsize = 9,
        tickfontsize = 8,

        size = (750, 480),
        left_margin = 10 * Plots.mm,
        right_margin = 5 * Plots.mm,
        bottom_margin = 10 * Plots.mm,
        top_margin = 5 * Plots.mm,

        grid = true,
        gridalpha = 0.25,
        framestyle = :box,
        dpi = 150,
    )

    for (j, method) in enumerate(methods)
        plot!(
            fig,
            x,
            values[:, j];
            label = method,
            color = colors[j],
            marker = markers[j],
            markersize = 5,
            linewidth = 2,
        )
    end

    display(fig)

    for extension in ("png", "pdf")
        file = joinpath(output_dir, output_name * "." * extension)
        savefig(fig, file)
        println("Saved: ", file)
    end

    return fig
end


# --------------------------------------------------
# Plot 1: average cost across cases.
# --------------------------------------------------
cost_plot = plot_across_cases(
    cases,
    average_costs;
    methods = methods,
    colors = colors,
    markers = markers,
    title_text = "Average generation cost",
    ylabel_text = "Average objective cost",
    output_name = "average_cost_comparison",
    output_dir = output_dir,
)


# --------------------------------------------------
# Plot 2: average solver time across cases.
# --------------------------------------------------
time_plot = plot_across_cases(
    cases,
    average_times;
    methods = methods,
    colors = colors,
    markers = markers,
    title_text = "Average solver time",
    ylabel_text = "Average solver time (seconds)",
    output_name = "average_solver_time_comparison",
    output_dir = output_dir,
)


# Save the values used in both plots.
CSV.write(
    joinpath(output_dir, "cost_time_summary.csv"),
    summary,
)