using CSV
using DataFrames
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

methods = ["DC", "Quadratic", "Regression", "Linear"]

data_dir = "data"
output_dir = joinpath(data_dir, "error_plots")
mkpath(output_dir)

# Set true for logarithmic y-axes.
# Zero errors are omitted on log axes and reported in a warning.
# use_log_scale = false
use_log_scale = true

colors = [:royalblue, :darkorange, :seagreen, :purple]
markers = [:circle, :square, :diamond, :star5]


# --------------------------------------------------
# Read saved error percentages for each case.
# Missing files, missing methods, and undefined errors
# are represented by NaN, leaving gaps in the plots.
# --------------------------------------------------
function read_error_values(
    cases, methods, data_dir, filename, column,
)
    values = fill(NaN, length(cases), length(methods))

    for (i, case_name) in enumerate(cases)
        file = joinpath(data_dir, case_name, filename)

        if !isfile(file)
            @warn "File not found; skipping: $file"
            continue
        end

        df = CSV.read(file, DataFrame)

        for required in (:method, column)
            required in propertynames(df) ||
                error("Column $required is missing from $file")
        end

        any(ismissing, df.method) &&
            error("Missing method names in $file")

        method_names = strip.(string.(df.method))

        for (j, method) in enumerate(methods)
            rows = findall(==(method), method_names)

            if isempty(rows)
                @warn "$method is missing from $file"
                continue
            elseif length(rows) > 1
                error("Duplicate rows for $method in $file")
            end

            value = df[only(rows), column]

            if ismissing(value)
                @warn "$method has an undefined error in $file"
                continue
            end

            value isa Real && isfinite(value) && value >= 0 ||
                error("Invalid error value for $method in $file: $value")

            # CSV values are already percentages.
            values[i, j] = Float64(value)
        end
    end

    return values
end


# --------------------------------------------------
# Plot one error quantity and save PNG/PDF copies.
# --------------------------------------------------
function plot_error_comparison(
    cases, methods, values;
    title_text,
    ylabel_text,
    output_name,
    output_dir,
    colors,
    markers,
    log_scale = false,
)
    # Copy the values so log-axis handling does not modify the input.
    plot_values = copy(values)

    if log_scale
        for (j, method) in enumerate(methods)
            zero_rows = findall(
                v -> isfinite(v) && v == 0,
                plot_values[:, j],
            )

            if !isempty(zero_rows)
                affected_cases = join(cases[zero_rows], ", ")
                @warn "$title_text: omitting zero errors for $method in $affected_cases on the log axis."

                # A zero cannot appear on a logarithmic axis.
                # Leave a gap instead of replacing it with a small number.
                plot_values[zero_rows, j] .= NaN
            end
        end
    end

    if !any(isfinite, plot_values)
        @warn "No plottable data available for $title_text"
        return nothing
    end

    x = collect(eachindex(cases))

    # Shorter labels help avoid clipping.
    # Original case names remain unchanged for file lookup.
    case_labels = replace.(cases, "case_ACTIVSg" => "ACTIVSg")

    fig = plot(
        title = title_text,
        xlabel = "Test case",
        ylabel = ylabel_text,
        xticks = (x, case_labels),
        xlims = (0.5, length(cases) + 0.5),
        xrotation = 40,
        yscale = log_scale ? :log10 : :identity,

        # Keep the legend outside the plotting area.
        legend = :outertopright,
        legendfontsize = 9,
        titlefontsize = 12,
        guidefontsize = 10,
        tickfontsize = 9,

        size = (1050, 550),
        left_margin = 10 * Plots.mm,
        right_margin = 8 * Plots.mm,
        bottom_margin = 15 * Plots.mm,
        top_margin = 6 * Plots.mm,

        grid = true,
        gridalpha = 0.25,
        minorgrid = log_scale,
        minorgridalpha = 0.12,
        framestyle = :box,
        dpi = 300,
    )

    for (j, method) in enumerate(methods)
        plot!(
            fig,
            x,
            plot_values[:, j];
            label = method,
            color = colors[j],
            marker = markers[j],
            markersize = 6,
            linewidth = 2,
        )
    end

    # Include zero on a linear axis and leave space above the data.
    if !log_scale
        ymax = maximum(filter(isfinite, vec(plot_values)))
        plot!(fig; ylims = (0, ymax > 0 ? 1.1 * ymax : 1.0))
    end

    display(fig)

    # Distinguish logarithmic exports from linear-axis exports.
    suffix = log_scale ? "_log" : ""

    for extension in ("png", "pdf")
        file = joinpath(
            output_dir,
            output_name * suffix * "_v4" * "." * extension,
        )

        savefig(fig, file)
        println("Saved: ", file)
    end

    return fig
end


# --------------------------------------------------
# Voltage magnitude errors
# --------------------------------------------------
vm_values = read_error_values(
    cases, methods, data_dir,
    "vm_errors.csv", :vm_error_percent,
)

vm_plot = plot_error_comparison(
    cases, methods, vm_values;
    title_text = "Voltage magnitude error relative to AC",
    ylabel_text = "Voltage magnitude error (%)",
    output_name = "vm_error_comparison",
    output_dir = output_dir,
    colors = colors,
    markers = markers,
    log_scale = use_log_scale,
)


# --------------------------------------------------
# Voltage angle errors
# --------------------------------------------------
va_values = read_error_values(
    cases, methods, data_dir,
    "va_errors.csv", :va_error_percent,
)

va_plot = plot_error_comparison(
    cases, methods, va_values;
    title_text = "Voltage angle error relative to AC",
    ylabel_text = "Voltage angle error (%)",
    output_name = "va_error_comparison",
    output_dir = output_dir,
    colors = colors,
    markers = markers,
    log_scale = use_log_scale,
)


# --------------------------------------------------
# Active generation errors
# --------------------------------------------------
pg_values = read_error_values(
    cases, methods, data_dir,
    "pg_errors.csv", :pg_error_percent,
)

pg_plot = plot_error_comparison(
    cases, methods, pg_values;
    title_text = "Active generation error relative to AC",
    ylabel_text = "Active generation error (%)",
    output_name = "pg_error_comparison",
    output_dir = output_dir,
    colors = colors,
    markers = markers,
    log_scale = use_log_scale,
)