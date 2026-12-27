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

# Native controls keep selection and keyboard behavior consistent across views.
pick <- function(id, label, choices, selected = NULL)
  selectInput(id, label, choices, selected = selected, selectize = FALSE, width = "100%")
states_list <- sort(unique(counties$stusps))
sheet <- function(title, ...) tags$section(class = "sheet", h2(title), ...)
grid <- function(...) div(class = "grid2", ...)
results <- function(id, title) div(class = "scroll", role = "region", tabindex = "0",
                                  `aria-label` = title, tableOutput(id))
values <- function(title, ...) tags$details(tags$summary(title), ...)
view <- function(id, title, ...) tags$section(id = id, class = "view",
  hidden = if (id != "overview") "hidden", h1(tabindex = "-1", title), ...)
hms_days <- smoke_dates()
tabs <- c(Map="overview", Smoke="smoke", County="local", Compare="compare", National="nation", "Data quality"="quality")
ui <- bootstrapPage(
  theme = bs_theme(version = 5),
  tags$head(tags$title("OpenAir Atlas | US air quality"),
            tags$link(rel="stylesheet", href="atlas.css"), tags$script(src="atlas.js", defer=NA)),
  tags$a(class="skip", href="#content", "Skip to content"),
  tags$header(div(class="wrap bar",
    div(class="brand", HTML('<svg aria-hidden="true" width="36" height="36" viewBox="0 0 36 36" fill="none" stroke="currentColor" stroke-width="3" stroke-linecap="round"><path d="M3 12h15a5 5 0 1 0-5-5M3 19h25a5 5 0 1 0-5-5M3 26h14a4 4 0 1 1-4 4"/></svg>'), "OpenAir Atlas"),
    tags$nav(`aria-label`="Dashboard", lapply(seq_along(tabs), function(i)
      tags$a(href=paste0("#",tabs[i]), names(tabs)[i]))),
    tags$button(id="mode", type="button", `aria-pressed`="false","Dark mode"))),
  tags$main(id="content", tabindex="-1", class="wrap",
    view("overview", "County air quality",
      div(class="split",
        tags$aside(class="sheet", h2("Map filters"),
          pick("year","Reporting year",years,default_year),
          pick("metric","Measure",metrics),
          pick("min_cov","Minimum coverage",setNames(seq(0,1,.05), paste0(seq(0,100,5),"%")), .5),
          div(role="status",uiOutput("map_note")),
          div(class="selection",role="status",uiOutput("clicked"))),
        div(class="sheet geo",
            leafletOutput("map", height="62vh"),
            div(class="credit","EPA AirData · US Census Bureau, 2020"))),
      values("Read map values by state",pick("map_state","State or territory",states_list,"CA"),
             results("map_rows","County readings"))),
    view("local","County record",
      div(class="controls",pick("county","County",county_choices()),
          pick("county_year","Year",years,default_year),downloadButton("download","Daily CSV",icon=NULL)),
      uiOutput("county_boxes"),
      grid(sheet("Daily AQI",plotOutput("daily",height=320)),
           sheet("Calendar",plotOutput("calendar",height=320))),
      p("AQI categories in both charts: green 0–50, yellow 51–100, orange 101–150, red 151–200, purple 201–300 and maroon above 300. Blank dates have no reading."),
      values("Daily readings for both charts",results("days","Daily AQI and category")),
      sheet("Every year on record",results("history","Annual county statistics"))),
    view("compare","Air quality across states",
      sheet("Share of reported county-days above AQI 100",
        values("Choose up to six states or territories",
          checkboxGroupInput("states","States and territories",states_list,selected=c("CA","OR","WA"),inline=TRUE,width="100%")),
        p("Each reporting county-day counts once. Only complete calendar years are included."),
        plotOutput("comparison",height=415),
        downloadButton("compare_csv","Download comparison",icon=NULL)),
      values("Read comparison values",results("compare_rows","Annual shares by state"))),
    view("nation","National trends",
      sheet("Counties above AQI 100 by defining pollutant",plotOutput("national",height=320)),
      values("Read daily and annual totals",pick("nat_year","Daily results for",years,default_year),
        results("national_rows","National daily counts"),results("annual_rows","National annual totals")),
      grid(sheet("Worst days nationwide",results("worst_days","Highest daily counts")),
           sheet("County-days above 100 by year",plotOutput("by_year",height=300)))),
    view("smoke","Smoke and air quality",
      if (!length(hms_days)) p("No NOAA archive loaded. Run ./fetch-smoke and ./load-smoke, then restart the dashboard.") else tagList(
        div(class="controls",
            pick("hms_day","NOAA archive date",hms_days,if ("2023-06-29" %in% hms_days) "2023-06-29" else hms_days[1]),
            pick("hms_state","Reporting area",c("All states and territories"="*",states_list)),
            tags$button(type="button",class="btn",id="hms_play",`aria-pressed`="false","Play daily maps"),
            downloadButton("hms_csv","County CSV",icon=NULL)),
        div(role="status",uiOutput("hms_summary")),
        div(class="sheet geo",leafletOutput("hms_map",height="53vh"),
          div(class="credit",textOutput("hms_layers"),"Purple shading shows NOAA smoke plumes. Dots mark reporting counties above AQI 100, placed inside county boundaries, not at monitor locations.")),
        uiOutput("hms_context"),
        sheet("How common was AQI above 100?",results("hms_compare","Rates by mapped smoke overlap"),
          p("Overlap means a plume covered some of the county that day. A satellite can see smoke aloft. No mapped plume does not rule out smoke. These groups can also differ in weather, monitoring and other pollution sources."),
          p("NOAA archive dates are paired with EPA local reporting dates. This comparison cannot establish a source or personal exposure."),
          tags$a(href="https://ospo.noaa.gov/products/land/hms.html","NOAA Hazard Mapping System")),
        values("Read county AQI, defining pollutant and mapped area", results("hms_rows","County readings and smoke coverage")))),
    view("quality","Data quality",
      uiOutput("fresh_boxes"),
      sheet("Current load per EPA file",results("batches","EPA file loads")),
      sheet("Rejected rows by reason",results("rejects","Rejected rows")),
      sheet("Reporting coverage",plotOutput("coverage",height=280),
        values("Read coverage distribution",results("coverage_rows","Coverage by interval")))),
    tags$footer(paste("Observations through",last_date,"· Recent reporting may be incomplete."),
      tags$a(href="https://aqs.epa.gov/aqsweb/airdata/download_files.html","EPA AirData")))
)

server <- function(input, output, session) {
  choices <- county_choices()
  default_county <- if ("26163" %in% choices) "26163" else unname(choices[1])
  updateSelectInput(session, "county", selected = default_county)

  dark <- reactive(isTRUE(input$dark))
  ink <- reactive(if (dark()) "#edf5ff" else "#14304a")
  paper <- reactive(if (dark()) "#142536" else "#ffffff")
  plot_theme <- function(base_size=13) {
    theme_minimal(base_size=base_size) +
      theme(text=element_text(color=ink()), axis.text=element_text(color=ink()),
        strip.text=element_text(color=ink()),panel.grid.minor=element_blank(),
        panel.grid.major=element_line(color=if (dark()) "#395064" else "#d7e2ec"),
        plot.background=element_rect(fill=paper(),color=NA))
  }
  # Compare only reporting counties for a date with an actual NOAA archive.
  smoke_day <- reactive({
    req(input$hms_day %in% hms_days)
    smoke_readings(input$hms_day)
  })
  smoke <- reactive({
    x <- smoke_day()
    req(input$hms_state)
    if (input$hms_state != "*") x <- x[x$stusps == input$hms_state,]
    x
  })
  output$hms_summary <- renderUI({
    x <- smoke()
    high <- x$aqi > 100
    pm <- high & x$pollutant=="PM2.5"
    if (!nrow(x)) return(p("No EPA observations for this selection."))
    tagList(h2(sprintf("%s · %d of %d reporting counties above AQI 100",input$hms_day,sum(high),nrow(x))),
      p(sprintf("PM2.5 set the index in %d of those counties. %d of these had mapped smoke. Ozone set the index in %d and other pollutants in %d.",
        sum(pm),sum(pm & x$fraction>0),sum(high & x$pollutant=="Ozone"),sum(high & !x$pollutant %in% c("PM2.5","Ozone")))))
  })
  output$hms_context <- renderUI({
    req(input$hms_day,input$hms_state)
    if (input$hms_day=="2023-06-29" && input$hms_state %in% c("*","PA"))
      p(tags$a("Pennsylvania DEP attributed its June 29 alert to Canadian wildfire smoke.",
        href="https://www.pa.gov/agencies/dep/newsroom/dep-declares-code-red-air-quality-action-day-for-fine-particulate-matter-for-june-29-2023-for-entire-state-of-pennsylvania"))
    else if (input$hms_day=="2025-08-01" && input$hms_state %in% c("*","IA"))
      p(tags$a("Iowa DNR reported smoke arriving from northwestern Canada on August 1.",
        href="https://www.iowadnr.gov/news-release/2025-08-01/wildfire-smoke-continues-impact-air-quality-across-iowa"))
  })
  output$hms_compare <- renderTable({
    x <- smoke()
    do.call(rbind,lapply(c(TRUE,FALSE),function(mapped) {
      d <- x[(x$fraction>0)==mapped,]
      high <- d$aqi>100
      data.frame(Group=if(mapped) "Mapped overlap" else "No mapped overlap",
                 Reporting=nrow(d),Above100=sum(high),Share=if(nrow(d)) sprintf("%.1f%%",100*mean(high)) else "No readings",
                 `PM2.5 > 100`=sum(high & d$pollutant=="PM2.5"),`Ozone > 100`=sum(high & d$pollutant=="Ozone"),check.names=FALSE)
    }))
  },digits=0)
  hms_table <- reactive({
    d <- smoke()
    data.frame(Date=rep(input$hms_day,nrow(d)),County=d$label,GEOID=d$geoid,AQI=d$aqi,
               Pollutant=d$pollutant,Plume=ifelse(d$fraction>0,"Mapped","None mapped"),
               AreaPercent=round(d$fraction*100,3))
  })
  output$hms_rows <- renderTable(hms_table(),digits=3)
  output$hms_csv <- downloadHandler(function() paste0("smoke-",input$hms_day,".csv"),
    function(file) write.csv(hms_table(),file,row.names=FALSE))

  output$hms_map <- renderLeaflet({
    req(length(hms_days)>0)
    leaflet(options=leafletOptions(preferCanvas=TRUE,scrollWheelZoom=FALSE,zoomSnap=.1,
      zoomAnimation=FALSE,fadeAnimation=FALSE,minZoom=2,maxZoom=10)) |>
      fitBounds(-126,24,-66,50)
  })
  # Preserve zoom while stepping through dates. Pause updates in hidden tabs.
  output$hms_layers <- renderText({
    d <- smoke()
    plumes <- smoke_shapes(input$hms_day)
    dots <- d[d$aqi>100,]
    colors <- c("PM2.5"="#ac3800","Ozone"="#006859","Other"="#233d72")
    shades <- c(Light="#e0d2ff",Medium="#b79bea",Heavy="#8462bd")
    m <- leafletProxy("hms_map") |> clearShapes() |> clearMarkers() |> clearControls() |>
      addPolygons(data=plumes,fillColor=unname(shades[plumes$density]),fillOpacity=.78,
                  stroke=FALSE,options=pathOptions(interactive=FALSE)) |>
      addPolygons(data=outlines,fill=FALSE,color=if(dark()) "#dee7f5" else "#304051",
                  weight=.9,options=pathOptions(interactive=FALSE)) |>
      addLegend("bottomright",colors=unname(c(shades,colors)),labels=names(c(shades,colors)),
                title="Plumes / AQI > 100",opacity=1)
    if (nrow(dots)) {
      key <- ifelse(dots$pollutant %in% names(colors),dots$pollutant,"Other")
      addCircleMarkers(m,lng=dots$lon,lat=dots$lat,radius=5,weight=1,color="white",
        fillOpacity=1,fillColor=unname(colors[key]),
        label=sprintf("%s · AQI %d · %s · %.1f%% mapped",dots$label,dots$aqi,dots$pollutant,100*dots$fraction))
    }
    sprintf("NOAA HMS · %s",input$hms_day)
  })

  # ---------------------------------------------------------------- map
  map_data <- reactive({
    y <- county_year(as.integer(input$year))
    m <- merge(counties, y, by = "geoid", all.x = TRUE)
    m$value <- m[[input$metric]]
    m$value[is.na(m$completeness) | m$completeness < as.numeric(input$min_cov)] <- NA
    m
  })

  palette <- reactive({
    missing <- if (dark()) "#374e63" else "#d3dce4"
    if (input$metric %in% aqi_scale_metrics) {
      colorBin(unname(aqi_colors), domain = c(0, 1e5), bins = aqi_breaks, right = TRUE, na.color = missing)
    } else if (input$metric == "completeness") {
      colorNumeric("Blues", domain = c(0, 1), na.color = missing)
    } else {
      # Fixed bins so colors mean the same thing from year to year.
      colorBin("YlOrRd", domain = c(0, 366), bins = c(0, 1, 5, 10, 20, 40, 80, 366),
               na.color = missing, right = FALSE)
    }
  })

  output$map <- renderLeaflet({
    leaflet(options = leafletOptions(minZoom = 2, maxZoom = 11, zoomSnap = 0.1, preferCanvas = TRUE, scrollWheelZoom = FALSE, zoomAnimation = FALSE, fadeAnimation = FALSE)) |>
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
                  color = if (dark()) "#192d40" else "#ffffff", weight = 0.55, label = lapply(label, HTML),
                  highlightOptions = highlightOptions(weight = 2, color = "#333", bringToFront = TRUE)) |>
      addPolygons(data = outlines, fill = FALSE, color = if (dark()) "#b8cfe3" else "#536779", weight = 0.9,
                  opacity = 0.85, options = pathOptions(interactive = FALSE)) |>
      addLegend("bottomright", layerId = "scale", pal = pal, values = ~value, title = names(metrics)[metrics == input$metric],
                na.label = "Missing / low coverage", opacity = 0.9)
  })

  output$map_note <- renderUI({
    m <- map_data()
    shown <- sum(!is.na(m$value))
    tagList(div(class="stat",strong(format(shown,big.mark=",")),paste("of",format(nrow(m),big.mark=","),"counties shown")),
            p("Gray indicates missing data or coverage below the cutoff."),
            if (input$metric=="smoke_season_pm25_days") p("PM2.5 counts cannot identify wildfire causes."))
  })

  observeEvent(input$map_shape_click, {
    id <- input$map_shape_click$id
    req(id %in% choices)
    updateSelectInput(session, "county", selected = id)
    updateSelectInput(session, "county_year", selected = input$year)
  })

  output$clicked <- renderUI({
    id <- input$map_shape_click$id
    if (is.null(id)) return(p("Select a county on the map or use the County view for detailed readings."))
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
  observeEvent(input$goto_county, session$sendCustomMessage("county", TRUE))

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
      geom_hline(color=ink(), yintercept = 100, linetype = "dashed", linewidth = 0.3) +
      scale_fill_manual(values = aqi_colors, drop = FALSE, guide="none") +
      labs(x = NULL, y = "AQI", fill = NULL) +
      plot_theme(base_size = 13) + theme(legend.position = "bottom")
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
      plot_theme(base_size = 10) +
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
    validate(need(length(input$states) %in% 1:6,"Choose one to six states or territories."))
    subset(num(q("SELECT stusps, year, sum(days_reported) AS observations,
                    sum(days_usg_plus) AS high_days,
                    100.0*sum(days_usg_plus)/sum(days_reported) AS pct
                 FROM mart.county_year JOIN mart.county USING (geoid)
                 WHERE data_through = make_date(year,12,31)
                 GROUP BY stusps,year ORDER BY year")), stusps %in% input$states)
  })
  output$comparison <- renderPlot({
    validate(need(nrow(states()),"No full-year records for this selection."))
    ggplot(states(),aes(year,pct,color=stusps,shape=stusps)) + geom_line(linewidth=1.2) + geom_point(size=3.5) +
      scale_x_continuous(breaks = sort(unique(states()$year)), guide = guide_axis(check.overlap = TRUE)) +
      scale_color_manual(values=if (dark()) c("#ffae71","#5bdfc4","#94b9ff","#fda4c5","#d6b3ff","#e7df7f") else
        c("#a5420a","#006957","#215ac0","#94316a","#6537a5","#645900")) +
      labs(x=NULL,y="Percent of reported county-days",color=NULL,shape=NULL) +
      plot_theme(base_size=13) + theme(legend.position="top")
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
      plot_theme(base_size = 13) + theme(legend.position = "top")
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
      plot_theme(base_size = 13) + theme(legend.position = "top")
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
  output$map_rows <- renderTable({
    m <- sf::st_drop_geometry(map_data())
    m <- m[m$stusps == input$map_state, ]
    data.frame(County=m$label, Value=m$value, Days=m$days_reported,
               Coverage=sprintf("%.1f%%",100*m$completeness) |> sub("NA%", "Missing", x=_))
  }, na="Missing or filtered", digits=3)
  output$days <- renderTable({
    d <- daily()
    data.frame(Date=format(d$obs_date),AQI=d$aqi,Category=d$category)
  },digits=0)
  output$compare_rows <- renderTable({
    d <- states()
    data.frame(State=d$stusps,Year=d$year,Reported=d$observations,Above100=d$high_days,Percent=round(d$pct,2))
  },digits=2)
  output$national_rows <- renderTable({
    n <- nat()
    n <- n[format(n$obs_date,"%Y")==input$nat_year,]
    data.frame(Date=format(n$obs_date),Total=n$counties_usg_plus,PM2.5=n$counties_usg_plus_pm25,
      Ozone=n$counties_usg_plus_ozone,Other=n$counties_usg_plus-n$counties_usg_plus_pm25-n$counties_usg_plus_ozone)
  },digits=0)
  output$annual_rows <- renderTable({
    n <- nat()
    aggregate(cbind(PM2.5=n$counties_usg_plus_pm25,Ozone=n$counties_usg_plus_ozone) ~ Year,
              transform(n,Year=format(obs_date,"%Y")),sum)
  },digits=0)
  output$coverage_rows <- renderTable({
    y <- county_year(as.integer(input$year))
    bins <- cut(y$completeness,seq(0,1,.05),include.lowest=TRUE)
    data.frame(Coverage=levels(bins),Counties=as.integer(table(bins)))
  },digits=0)
  output$coverage <- renderPlot({
    y <- county_year(as.integer(input$year))
    ggplot(y, aes(completeness)) +
      geom_histogram(breaks = seq(0,1,.05), fill = if (dark()) "#73daca" else "#135b68") +
      geom_vline(xintercept = as.numeric(input$min_cov), linetype = "dashed", color = if (dark()) "#ffc588" else "#9b2a00") +
      scale_x_continuous(labels = scales::percent) +
      labs(x = sprintf("Share of %s days with an AQI value (dashed line: map cutoff)", input$year),
           y = "Counties") +
      plot_theme(base_size = 13)
  })
}

shinyApp(ui, server)
