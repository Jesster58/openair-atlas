setwd("/app")
source("R/db.R")
source("app.R")
stopifnot(!q("SELECT has_table_privilege(current_user,'core.fact_daily_aqi','INSERT') AS can_write")$can_write)
shiny::testServer(server, {
  session$setInputs(states=c("CA","OR"),year="2025",metric="days_usg_plus",min_cov=.5,county="06037",county_year="2025")
  stopifnot(nrow(daily())>300, sum(!is.na(map_data()$value))>500)
  for (key in c("comparison","map","map_note","county_boxes","daily","calendar","history","national","worst_days","by_year","fresh_boxes","batches","rejects","coverage")) {
    message(key)
    stopifnot(!is.null(output[[key]]))
  }
  session$setInputs(metric="median_aqi",map_shape_click=list(id="06037"))
  stopifnot(!is.null(output$clicked))
})
