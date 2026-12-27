setwd("/app")
source("R/db.R")
source("app.R")
stopifnot(!q("SELECT has_table_privilege(current_user,'core.fact_daily_aqi','INSERT') AS can_write")$can_write)
shiny::testServer(server, {
  session$setInputs(states=c("CA","OR"),year="2025",metric="days_usg_plus",min_cov=.5,county="06037",county_year="2025")
  stopifnot(nrow(daily())>300, sum(!is.na(map_data()$value))>500)
  session$setInputs(map_state="CA",nat_year="2025",dark=TRUE)
  for (key in c("map_rows","days","compare_rows","national_rows","annual_rows","coverage_rows","comparison","map","map_note","county_boxes","daily","calendar","history","national","worst_days","by_year","fresh_boxes","batches","rejects","coverage")) {
    message(key)
    stopifnot(!is.null(output[[key]]))
  }
  if (length(hms_days)) {
    session$setInputs(hms_day=hms_days[1],hms_state="*")
    for (key in c("hms_map","hms_layers","hms_compare","hms_summary","hms_rows")) stopifnot(!is.null(output[[key]]))
    stopifnot(!anyDuplicated(smoke()$geoid),all(smoke()$fraction>=0 & smoke()$fraction<=1))
    session$setInputs(hms_state="CA")
    stopifnot(all(smoke()$stusps=="CA"))
  }
  session$setInputs(metric="median_aqi",map_shape_click=list(id="06037"))
  stopifnot(!is.null(output$clicked))
})
