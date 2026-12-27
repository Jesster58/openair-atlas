# Database access. Shiny sources every file in R/ before app.R, so these helpers are
# available to the UI and server. All access is through the read-only atlas_reader role.

aqi_breaks <- c(0, 50, 100, 150, 200, 300, Inf)
aqi_labels <- c("Good", "Moderate", "Unhealthy for Sensitive Groups",
                "Unhealthy", "Very Unhealthy", "Hazardous")
aqi_colors <- c("#00E400", "#FFFF00", "#FF7E00", "#FF0000", "#8F3F97", "#7E0023")
names(aqi_colors) <- aqi_labels

atlas_connect <- function() {
  pw_file <- Sys.getenv("ATLAS_PASSWORD_FILE")
  password <- if (nzchar(pw_file)) trimws(readLines(pw_file, warn = FALSE)[1]) else Sys.getenv("PGPASSWORD")
  DBI::dbConnect(
    RPostgres::Postgres(),
    host = Sys.getenv("PGHOST", "localhost"),
    dbname = Sys.getenv("PGDATABASE", "atlas"),
    user = Sys.getenv("PGUSER", "atlas_reader"),
    password = password,
    application_name = "openair-dashboard"
  )
}

# One shared connection for this R process, reopened if PostgreSQL restarted.
.atlas <- new.env()
atlas_con <- function() {
  con <- .atlas$con
  if (is.null(con) || !DBI::dbIsValid(con) ||
      inherits(try(DBI::dbGetQuery(con, "SELECT 1"), silent = TRUE), "try-error")) {
    .atlas$con <- atlas_connect()
  }
  .atlas$con
}

q <- function(sql, params = NULL) {
  DBI::dbGetQuery(atlas_con(), sql, params = params)
}

# Values arrive as integer64/numeric depending on the column; plots want plain numbers.
num <- function(df) {
  for (n in names(df)) if (inherits(df[[n]], "integer64")) df[[n]] <- as.numeric(df[[n]])
  df
}

load_counties <- function() {
  sf::st_read(atlas_con(), query = "
    SELECT geoid, label, stusps, state_name, land_sq_km, geom FROM mart.county ORDER BY geoid",
    quiet = TRUE)
}

available_years <- function() {
  rev(q("SELECT DISTINCT year FROM mart.county_year ORDER BY year")$year)
}

county_year <- function(year) {
  num(q("SELECT * FROM mart.county_year WHERE year = $1", list(year)))
}

county_history <- function(geoid) {
  num(q("SELECT year, data_through, days_reported, completeness, median_aqi, p90_aqi, max_aqi,
                days_usg_plus, days_unhealthy_plus, days_pm25_defining, days_ozone_defining,
                smoke_season_pm25_days
         FROM mart.county_year WHERE geoid = $1 ORDER BY year", list(geoid)))
}

county_daily <- function(geoid, year) {
  # Range predicate (not extract(year ...)) so PostgreSQL prunes to one partition.
  num(q("SELECT f.obs_date, f.aqi, c.name AS category, p.code AS parameter,
                f.defining_site, f.sites_reporting
         FROM core.fact_daily_aqi f
         JOIN core.dim_category c USING (category_id)
         JOIN core.dim_parameter p USING (parameter_id)
         WHERE f.geoid = $1 AND f.obs_date >= make_date($2, 1, 1)
           AND f.obs_date < make_date($2 + 1, 1, 1)
         ORDER BY f.obs_date", list(geoid, as.integer(year))))
}

national_day <- function() {
  num(q("SELECT n.*, c.label AS worst_county FROM mart.national_day n
         LEFT JOIN mart.county c ON c.geoid = n.worst_geoid ORDER BY obs_date"))
}

freshness <- function() num(q("TABLE mart.freshness"))

load_batches <- function() {
  num(q("SELECT DISTINCT ON (b.source_file) b.source_file, b.batch_id, b.finished_at, b.rows_read,
                b.rows_inserted, b.rows_updated, b.rows_deleted, b.rows_unchanged, b.rows_rejected
         FROM etl.load_batch b JOIN etl.source_file s ON s.batch_id = b.batch_id
         ORDER BY b.source_file, b.batch_id DESC"))
}

reject_reasons <- function() {
  num(q("SELECT r.reason, count(*) AS rows, string_agg(DISTINCT b.data_year::text, ', ') AS years
         FROM etl.reject r
         JOIN etl.source_file s ON s.batch_id = r.batch_id
         JOIN etl.load_batch b ON b.batch_id = r.batch_id
         GROUP BY r.reason ORDER BY rows DESC"))
}

# Smoke is optional. A deployment with only EPA files still starts normally.
smoke_dates <- function() {
  if (!q("SELECT to_regclass('mart.smoke_coverage') IS NOT NULL AS loaded")$loaded)
    return(character())
  as.character(q("SELECT day FROM core.hms_day ORDER BY day")$day)
}

smoke_readings <- function(day) {
  q("SELECT c.label, c.stusps, s.geoid, s.fraction, f.aqi, p.code AS pollutant,
            ST_X(ST_PointOnSurface(c.geom)) AS lon, ST_Y(ST_PointOnSurface(c.geom)) AS lat
     FROM mart.smoke_coverage s JOIN mart.county c USING(geoid)
     JOIN core.fact_daily_aqi f ON f.geoid=s.geoid AND f.obs_date=s.day
     JOIN core.dim_parameter p USING(parameter_id)
     WHERE s.day=$1::date AND f.obs_date=$1::date ORDER BY f.aqi DESC,c.label",list(day))
}

smoke_shapes <- function(day) {
  statement <- DBI::sqlInterpolate(atlas_con(),
    "SELECT density,geom FROM core.hms_plume WHERE day=?day::date
     ORDER BY CASE density WHEN 'Light' THEN 1 WHEN 'Medium' THEN 2 ELSE 3 END",
    day=day)
  sf::st_read(atlas_con(),query=as.character(statement),quiet=TRUE)
}
