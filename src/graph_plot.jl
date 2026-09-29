# Install once if needed:
# using Pkg
# Pkg.add(["CSV", "DataFrames", "Plots"])

using CSV
using DataFrames
using Plots

# --------------------------------------------------
# Settings
# --------------------------------------------------
cases = ["case5", "case9", "case14", "case18","case30","case30Q","case118","case_ACTIVSg200", "case_ACTIVSg500"]  # Edit your case list.
methods = ["DC", "Quadratic", "Regression"]

data_dir = "data"
output_dir = joinpath(data_dir, "error_plots")
mkpath(output_dir)

# Set true to make small and large errors easier to compare.
# Logarithmic axes require strictly positive values.
use_log_scale = false

colors = [:royalblue, :darkorange, :seagreen]
markers = [:circle, :square, :diamond]


# --------------------------------------------------
# Read error percentages for each case and method.
# Missing files or undefined errors leave gaps.
# --------------------------------------------------
function read_error_values(cases, methods, data_dir, filename, column)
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

        names = strip.(String.(df.method))

        for (j, method) in enumerate(methods)
            rows = findall(==(method), names)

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

            # Already a percentage: do not multiply by 100 again.
            values[i, j] = Float64(value)
        end
    end

    return values
end


# --------------------------------------------------
# Plot one error type and save PNG and PDF copies.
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
    if !any(isfinite, values)
        @warn "No valid data available for $title_text"
        return nothing
    end

    if log_scale && any(x -> isfinite(x) && x <= 0, values)
        error("Zero errors cannot be plotted on a log axis. Set use_log_scale = false.")
    end

    x = collect(eachindex(cases))

    # fig = plot(
    #     title = title_text,
    #     xlabel = "Test case",
    #     ylabel = ylabel_text,
    #     xticks = (x, cases),
    #     xlims = (0.5, length(cases) + 0.5),
    #     xrotation = 30,
    #     yscale = log_scale ? :log10 : :identity,
    #     legend = :outertopright,
    #     grid = true,
    #     gridalpha = 0.25,
    #     framestyle = :box,
    #     size = (950, 550),
    #     dpi = 300,
    # )
    fig = plot(
    title = title_text,
    xlabel = "Test case",
    ylabel = ylabel_text,
    xticks = (x, cases),
    xlims = (0.5, length(cases) + 0.5),
    xrotation = 30,
    yscale = log_scale ? :log10 : :identity,

    legend = :topright,
    legendfontsize = 8,
    titlefontsize = 11,
    guidefontsize = 9,
    tickfontsize = 8,

    size = (700, 450),
    left_margin = 8 * Plots.mm,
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
            markersize = 6,
            linewidth = 2,
        )
    end

    if !log_scale
        ymax = maximum(filter(isfinite, vec(values)))
        plot!(fig; ylims = (0, ymax > 0 ? 1.1 * ymax : 1.0))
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
# Voltage magnitude error graph
# --------------------------------------------------
vm_values = read_error_values(
    cases, methods, data_dir,
    "vm_errors.csv", :vm_error_percent,
)

vm_plot = plot_error_comparison(
    cases, methods, vm_values;
    title_text = "Voltage magnitude error relative to AC",
    ylabel_text = "Mean relative voltage magnitude error (%)",
    output_name = "vm_error_comparison",
    output_dir = output_dir,
    colors = colors,
    markers = markers,
    log_scale = use_log_scale,
)


# --------------------------------------------------
# Voltage angle error graph
# --------------------------------------------------
va_values = read_error_values(
    cases, methods, data_dir,
    "va_errors.csv", :va_error_percent,
)

va_plot = plot_error_comparison(
    cases, methods, va_values;
    title_text = "Voltage angle error relative to AC",
    ylabel_text = "Mean relative voltage angle error (%)",
    output_name = "va_error_comparison",
    output_dir = output_dir,
    colors = colors,
    markers = markers,
    log_scale = use_log_scale,
)

# --------------------------------------------------
# Active generation error graph
# --------------------------------------------------
pg_values = read_error_values(
    cases, methods, data_dir,
    "pg_errors.csv", :pg_error_percent,
)

pg_plot = plot_error_comparison(
    cases, methods, pg_values;
    title_text = "Active generation error relative to AC",
    ylabel_text = "Mean relative active generation error (%)",
    output_name = "pg_error_comparison",
    output_dir = output_dir,
    colors = colors,
    markers = markers,
    log_scale = use_log_scale,
)