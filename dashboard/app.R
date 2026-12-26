# OpenAir Atlas: county air quality from EPA AirData, served from the PostGIS warehouse.
library(shiny)
library(bslib)
library(leaflet)
library(ggplot2)

counties <- load_counties()
# Draw state outlines from the same Census vintage as the county polygons.
outlines <- sf::st_read(atlas_con(), query =
  "SELECT stusps, ST_UnaryUnion(ST_Collect(geom)) AS geom
   FROM mart.county GROUP BY stusps", quiet = TRUE)
years <- available_years()
last_date <- freshness()$data_through
default_year <- if (format(last_date,"%m-%d") != "12-31" && length(years)>1) years[2] else years[1]

metrics <- c(
  "Days with AQI above 100" = "days_usg_plus",
  "Jun–Sep PM2.5 days above 100" = "smoke_season_pm25_days",
  "Median daily AQI" = "median_aqi",
  "90th percentile AQI" = "p90_aqi",
  "Worst day (max AQI)" = "max_aqi",
  "Days reported / coverage" = "completeness"
)
aqi_scale_metrics <- c("median_aqi", "p90_aqi", "max_aqi")

county_choices <- function() {
  have <- q("SELECT DISTINCT c.geoid, c.label FROM mart.county c
             JOIN mart.county_year y USING (geoid) ORDER BY c.label")
  setNames(have$geoid, have$label)
}

ui <- page_navbar(
  id = "navbar",
  title = "OpenAir Atlas",
  theme = bs_theme(version = 5, preset = "flatly"),
  fillable = TRUE,
  header = tags$style(HTML("
    #map { background: #e5eff3; }
    #map .legend { padding:12px 15px; line-height:1.55; border-radius:8px; }
    .navbar-brand { font-weight:700; letter-spacing:-.03em; }
    .card-header { font-weight:600; }
    .selectize-control { margin-bottom:12px; }
  ")),
  nav_panel(
    "Map",
    layout_sidebar(
      sidebar = sidebar(
        width = 300,
        selectInput("year", "Year", years, selected=default_year),
        selectInput("metric", "Measure", metrics),
        sliderInput("min_cov", "Hide counties reporting fewer than this share of days",
                    min = 0, max = 1, value = 0.5, step = 0.05),
        uiOutput("map_note"),
        helpText(paste("Latest observation:", last_date, "· recent reporting may be incomplete.")),
        hr(),
        uiOutput("clicked")
      ),
      card(full_screen = TRUE, card_header("County air quality · EPA AirData"), leafletOutput("map", height = "100%"))
    )
  ),
  nav_panel(
    "County",
    layout_sidebar(
      sidebar = sidebar(
        width = 300,
        selectizeInput("county", "County", choices = NULL),
        selectInput("county_year", "Year", years, selected=default_year),
        downloadButton("download", "Download daily CSV")
      ),
      uiOutput("county_boxes"),
      layout_columns(
        col_widths = c(7, 5),
        card(card_header("Daily AQI"), plotOutput("daily", height = 300)),
        card(card_header("Calendar"), plotOutput("calendar", height = 300))
      ),
      card(card_header("Every year on record"), tableOutput("history"))
    )
  ),
  nav_panel("Compare",
    card(card_header("Share of reporting county-days above AQI 100"),
         selectizeInput("states","States or territories", sort(unique(counties$stusps)),
                        selected=c("CA","OR","WA"), multiple=TRUE, options=list(maxItems=6)),
         p("Each reporting county-day counts once. This is not population weighted. Only full calendar years are plotted."),
         plotOutput("comparison",height=350),
         downloadButton("compare_csv","Download comparison"))),
  nav_panel(
    "National",
    card(
      card_header("Counties above AQI 100 each day, by the pollutant that set the AQI"),
      plotOutput("national", height = 320)
    ),
    layout_columns(
      col_widths = c(6, 6),
      card(card_header("Worst days nationwide"), tableOutput("worst_days")),
      card(card_header("County-days above 100 by year"), plotOutput("by_year", height = 300))
    )
  ),
  nav_panel(
    "Data quality",
    uiOutput("fresh_boxes"),
    layout_columns(
      col_widths = c(7, 5),
      card(card_header("Current load per EPA file"), tableOutput("batches")),
      card(card_header("Rejected rows by reason"), tableOutput("rejects"))
    ),
    card(card_header("Coverage: share of days each county reported"), plotOutput("coverage", height = 260))
  ),
  nav_spacer(),
  nav_item(tags$a("EPA AirData", href = "https://aqs.epa.gov/aqsweb/airdata/download_files.html", target = "_blank"))
)

server <- function(input, output, session) {
  choices <- county_choices()
  default_county <- if ("26163" %in% choices) "26163" else unname(choices[1])
  updateSelectizeInput(session, "county", choices = choices, selected = default_county, server = TRUE)

  # ---------------------------------------------------------------- map
  map_data <- reactive({
    y <- county_year(as.integer(input$year))
    m <- merge(counties, y, by = "geoid", all.x = TRUE)
    m$value <- m[[input$metric]]
    m$value[is.na(m$completeness) | m$completeness < input$min_cov] <- NA
    m
  })

  palette <- reactive({
    if (input$metric %in% aqi_scale_metrics) {
      colorBin(unname(aqi_colors), domain = c(0, 1e5), bins = aqi_breaks, right = TRUE, na.color = "#d9d9d9")
    } else if (input$metric == "completeness") {
      colorNumeric("Blues", domain = c(0, 1), na.color = "#d9d9d9")
    } else {
      # Fixed bins so colors mean the same thing from year to year.
      colorBin("YlOrRd", domain = c(0, 366), bins = c(0, 1, 5, 10, 20, 40, 80, 366),
               na.color = "#d9d9d9", right = FALSE)
    }
  })

  output$map <- renderLeaflet({
    leaflet(options = leafletOptions(minZoom = 2, maxZoom = 11, zoomSnap = 0.1, preferCanvas = TRUE)) |>
      addControl("Source: EPA AirData · U.S. Census Bureau, 2020", position = "bottomleft") |>
      fitBounds(-126, 24, -66, 50)
  })

  observe({
    m <- map_data()
    pal <- palette()
    label <- sprintf("<b>%s</b><br/>%s: %s<br/>Days reported: %s",
                     m$label, names(metrics)[metrics == input$metric],
                     ifelse(is.na(m$value), "no data / low coverage", format(round(m$value, 2))),
                     ifelse(is.na(m$days_reported), 0, m$days_reported))
    leafletProxy("map", data = m) |>
      clearShapes() |>
      removeControl("scale") |>
      addPolygons(layerId = ~geoid, fillColor = ~pal(value), fillOpacity = 0.95,
                  color = "#ffffff", weight = 0.55, label = lapply(label, HTML),
                  highlightOptions = highlightOptions(weight = 2, color = "#333", bringToFront = TRUE)) |>
      addPolygons(data = outlines, fill = FALSE, color = "#536779", weight = 0.9,
                  opacity = 0.85, options = pathOptions(interactive = FALSE)) |>
      addLegend("bottomright", layerId = "scale", pal = pal, values = ~value, title = names(metrics)[metrics == input$metric],
                na.label = "Missing / low coverage", opacity = 0.9)
  })

  output$map_note <- renderUI({
    m <- map_data()
    shown <- sum(!is.na(m$value))
    helpText(sprintf("%d of %d counties shown. Gray means no data or below the coverage cutoff. June–September PM2.5 counts do not identify wildfire causes.",
                     shown, nrow(m)))
  })

  observeEvent(input$map_shape_click, {
    id <- input$map_shape_click$id
    req(id %in% choices)
    updateSelectizeInput(session, "county", choices = choices, selected = id, server = TRUE)
    updateSelectInput(session, "county_year", selected = input$year)
  })

  output$clicked <- renderUI({
    id <- input$map_shape_click$id
    if (is.null(id)) return(helpText("Click a county for details."))
    r <- map_data()[map_data()$geoid == id, ]
    if (is.na(r$days_reported)) return(tagList(strong(r$label), p("No AQI reported this year.")))
    tagList(
      strong(r$label),
      tags$ul(
        tags$li(sprintf("Median AQI %.0f, worst day %d", r$median_aqi, r$max_aqi)),
        tags$li(sprintf("%d days above 100 (%d Jun–Sep PM2.5)", r$days_usg_plus, r$smoke_season_pm25_days)),
        tags$li(sprintf("%d of %d days reported", r$days_reported, r$days_in_period))
      ),
      actionLink("goto_county", "Open county detail \u2192")
    )
  })
  observeEvent(input$goto_county, nav_select("navbar", "County", session))

  # ---------------------------------------------------------------- county
  daily <- reactive({
    req(input$county)
    d <- county_daily(input$county, input$county_year)
    if (nrow(d)) d$category <- factor(d$category, levels = aqi_labels)
    d
  })
  history <- reactive({ req(input$county); county_history(input$county) })

  output$county_boxes <- renderUI({
    h <- history()
    r <- h[h$year == as.integer(input$county_year), ]
    if (!nrow(r)) return(p("No data for this county and year."))
    layout_columns(
      value_box("Median AQI", sprintf("%.0f", r$median_aqi)),
      value_box("Days above 100", r$days_usg_plus),
      value_box("Worst day", r$max_aqi),
      value_box("Coverage", sprintf("%.0f%%", 100 * r$completeness),
                p(sprintf("%d days through %s", r$days_reported, r$data_through)))
    )
  })

  output$daily <- renderPlot({
    d <- daily()
    validate(need(nrow(d) > 0, "No readings."))
    ggplot(d, aes(obs_date, aqi, fill = category)) +
      geom_col(width = 1) +
      geom_hline(yintercept = 100, linetype = "dashed", linewidth = 0.3) +
      scale_fill_manual(values = aqi_colors, drop = FALSE) +
      labs(x = NULL, y = "AQI", fill = NULL) +
      theme_minimal(base_size = 13) + theme(legend.position = "bottom")
  })

  output$calendar <- renderPlot({
    d <- daily()
    validate(need(nrow(d) > 0, "No readings."))
    d$month <- factor(month.abb[as.integer(format(d$obs_date, "%m"))], levels = month.abb)
    d$dow <- factor(weekdays(d$obs_date, abbreviate = TRUE),
                    levels = rev(c("Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun")))
    first <- as.Date(format(d$obs_date, "%Y-%m-01"))
    d$week <- as.integer(format(d$obs_date, "%U")) - as.integer(format(first, "%U"))
    ggplot(d, aes(week, dow, fill = category)) +
      geom_tile(color = "white") +
      facet_wrap(~month, nrow = 3) +
      scale_fill_manual(values = aqi_colors, drop = FALSE, guide = "none") +
      labs(x = NULL, y = NULL) +
      theme_minimal(base_size = 10) +
      theme(axis.text.x = element_blank(), panel.grid = element_blank())
  })

  output$history <- renderTable({
    h <- history()
    data.frame(Year = h$year, `Days reported` = h$days_reported,
               Coverage = sprintf("%.0f%%", 100 * h$completeness),
               `Median AQI` = h$median_aqi, `Worst day` = h$max_aqi,
               `Days > 100` = h$days_usg_plus, `Jun–Sep PM2.5 > 100` = h$smoke_season_pm25_days,
               `Ozone-driven days` = h$days_ozone_defining, check.names = FALSE)
  }, digits = 0)

  output$download <- downloadHandler(
    filename = function() sprintf("aqi_%s_%s.csv", input$county, input$county_year),
    content = function(file) utils::write.csv(daily(), file, row.names = FALSE)
  )

  # ---------------------------------------------------------------- national
  states <- reactive({
    req(input$states)
    subset(num(q("SELECT stusps, year, sum(days_reported) AS observations,
                    sum(days_usg_plus) AS high_days,
                    100.0*sum(days_usg_plus)/sum(days_reported) AS pct
                 FROM mart.county_year JOIN mart.county USING (geoid)
                 WHERE data_through = make_date(year,12,31)
                 GROUP BY stusps,year ORDER BY year")), stusps %in% input$states)
  })
  output$comparison <- renderPlot({
    validate(need(nrow(states()),"No full-year records for this selection."))
    ggplot(states(),aes(year,pct,color=stusps)) + geom_line(linewidth=1) + geom_point() +
      scale_x_continuous(breaks = sort(unique(states()$year)), guide = guide_axis(check.overlap = TRUE)) +
      scale_color_hue(l = 45, c = 85) +
      labs(x=NULL,y="Percent of reported county-days",color=NULL) +
      theme_minimal(base_size=13) + theme(legend.position="top")
  })
  output$compare_csv <- downloadHandler("state-comparison.csv", function(file)
    write.csv(states(), file, row.names=FALSE))
  nat <- reactive(national_day())

  output$national <- renderPlot({
    n <- nat()
    long <- rbind(
      data.frame(obs_date = n$obs_date, counties = n$counties_usg_plus_pm25, pollutant = "PM2.5"),
      data.frame(obs_date = n$obs_date, counties = n$counties_usg_plus_ozone, pollutant = "Ozone"),
      data.frame(obs_date = n$obs_date,
                 counties = n$counties_usg_plus - n$counties_usg_plus_pm25 - n$counties_usg_plus_ozone,
                 pollutant = "Other")
    )
    ggplot(long, aes(obs_date, counties, fill = pollutant)) +
      geom_col(width = 1) +
      scale_fill_manual(values = c(PM2.5 = "#b2182b", Ozone = "#2166ac", Other = "#999999")) +
      labs(x = NULL, y = "Counties above 100", fill = NULL) +
      theme_minimal(base_size = 13) + theme(legend.position = "top")
  })

  output$worst_days <- renderTable({
    n <- nat()
    top <- head(n[order(-n$counties_usg_plus), ], 12)
    data.frame(Date = format(top$obs_date), `Counties > 100` = top$counties_usg_plus,
               `Counties > 150` = top$counties_unhealthy_plus,
               `Worst county` = top$worst_county, `Its AQI` = top$worst_aqi, check.names = FALSE)
  })

  output$by_year <- renderPlot({
    n <- nat()
    n$year <- as.integer(format(n$obs_date, "%Y"))
    a <- aggregate(cbind(PM2.5 = counties_usg_plus_pm25, Ozone = counties_usg_plus_ozone) ~ year, n, sum)
    long <- rbind(data.frame(year = a$year, days = a$PM2.5, pollutant = "PM2.5"),
                  data.frame(year = a$year, days = a$Ozone, pollutant = "Ozone"))
    ggplot(long, aes(factor(year), days, fill = pollutant)) +
      geom_col() +
      scale_fill_manual(values = c(PM2.5 = "#b2182b", Ozone = "#2166ac")) +
      labs(x = NULL, y = "County-days above 100", fill = NULL,
           caption = "The latest year is partial; see Data quality for the cutoff.") +
      theme_minimal(base_size = 13) + theme(legend.position = "top")
  })

  # ---------------------------------------------------------------- data quality
  output$fresh_boxes <- renderUI({
    f <- freshness()
    layout_columns(
      value_box("Data through", format(f$data_through)),
      value_box("Last load", format(f$last_load, "%Y-%m-%d %H:%M")),
      value_box("Daily county rows", format(f$fact_rows, big.mark = ",")),
      value_box("Counties with any monitor", sprintf("%s of %s", f$counties_with_data, f$counties_total))
    )
  })
  output$batches <- renderTable({
    b <- load_batches()
    b$finished_at <- format(b$finished_at, "%Y-%m-%d %H:%M")
    b
  }, digits = 0)
  output$rejects <- renderTable(reject_reasons(), digits = 0)
  output$coverage <- renderPlot({
    y <- county_year(as.integer(input$year))
    ggplot(y, aes(completeness)) +
      geom_histogram(binwidth = 0.05, boundary = 0, fill = "#2c3e50") +
      geom_vline(xintercept = input$min_cov, linetype = "dashed", color = "#e74c3c") +
      scale_x_continuous(labels = scales::percent) +
      labs(x = sprintf("Share of %s days with an AQI value (dashed line: map cutoff)", input$year),
           y = "Counties") +
      theme_minimal(base_size = 13)
  })
}

shinyApp(ui, server)
