//! aqi-check: validate EPA AirData "daily AQI by county" files before they reach PostgreSQL.
//!
//! Reads one or more `daily_aqi_by_county_YYYY.zip` (or the extracted `.csv`) files,
//! writes clean, normalized rows to stdout and rejected rows to `--rejects`.
//! A summary per file goes to stderr. Nothing partial should ever be piped to psql:
//! the loader writes stdout to a temp file and only loads it when this exits 0.

use chrono::{Datelike, NaiveDate};
use csv::{ReaderBuilder, StringRecord, Writer};
use std::{
    collections::HashMap,
    fmt,
    fs::File,
    io::{self, BufReader, Read, Write},
    path::{Path, PathBuf},
    process::ExitCode,
};

/// EPA's exact header. If EPA changes it, we stop instead of guessing (schema drift).
pub const SOURCE_HEADER: [&str; 10] = [
    "State Name",
    "county Name",
    "State Code",
    "County Code",
    "Date",
    "AQI",
    "Category",
    "Defining Parameter",
    "Defining Site",
    "Number of Sites Reporting",
];

pub const CLEAN_HEADER: [&str; 10] = [
    "geoid",
    "obs_date",
    "aqi",
    "category",
    "defining_parameter",
    "defining_site",
    "sites_reporting",
    "state_name",
    "county_name",
    "source_file",
];

const PARAMETERS: [&str; 6] = ["Ozone", "PM2.5", "PM10", "NO2", "CO", "SO2"];

/// Every way a row can fail. Short labels keep the rejects file easy to GROUP BY in SQL.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Reason {
    Width,
    NonUsGeography,
    StateCode,
    CountyCode,
    Date,
    WrongYear,
    Aqi,
    Category,
    CategoryMismatch,
    Parameter,
    Site,
    SitesReporting,
    Duplicate,
    ConflictingDuplicate,
}

impl Reason {
    pub fn label(self) -> &'static str {
        match self {
            Reason::Width => "width",
            Reason::NonUsGeography => "non_us_geography",
            Reason::StateCode => "state_code",
            Reason::CountyCode => "county_code",
            Reason::Date => "date",
            Reason::WrongYear => "wrong_year",
            Reason::Aqi => "aqi",
            Reason::Category => "category",
            Reason::CategoryMismatch => "category_mismatch",
            Reason::Parameter => "defining_parameter",
            Reason::Site => "defining_site",
            Reason::SitesReporting => "sites_reporting",
            Reason::Duplicate => "duplicate",
            Reason::ConflictingDuplicate => "conflicting_duplicate",
        }
    }
}

/// AQI category from the published breakpoints. Values above 500 are still "Hazardous";
/// wildfire smoke really does push some counties past the top of the scale.
pub fn category_for(aqi: u16) -> &'static str {
    match aqi {
        0..=50 => "Good",
        51..=100 => "Moderate",
        101..=150 => "Unhealthy for Sensitive Groups",
        151..=200 => "Unhealthy",
        201..=300 => "Very Unhealthy",
        _ => "Hazardous",
    }
}

fn digits(s: &str, n: usize) -> bool {
    s.len() == n && s.bytes().all(|b| b.is_ascii_digit())
}

/// A validated row. Its `&'a str` fields borrow text from the `StringRecord` it was parsed
/// from, so validating copies nothing. The borrow checker guarantees we finish with the row
/// before that record is overwritten by the next `read_record`.
#[derive(Debug)]
pub struct Row<'a> {
    pub geoid: String,
    pub date: NaiveDate,
    pub aqi: u16,
    pub category: &'a str,
    pub parameter: &'a str,
    pub site: &'a str,
    pub sites: u16,
    pub state_name: &'a str,
    pub county_name: &'a str,
}

/// Field-level checks only. Duplicate detection needs memory across rows, so it lives in `check`.
pub fn validate(rec: &StringRecord, year: Option<i32>) -> Result<Row<'_>, Reason> {
    if rec.len() != SOURCE_HEADER.len() {
        return Err(Reason::Width);
    }
    let (state, county) = (&rec[2], &rec[3]);
    // EPA files include Mexican border monitors as state "80" ("Country Of Mexico");
    // Canadian sites use "CC". Neither has a U.S. county to join to.
    if state == "80" || state == "CC" {
        return Err(Reason::NonUsGeography);
    }
    if !digits(state, 2) {
        return Err(Reason::StateCode);
    }
    if !digits(county, 3) {
        return Err(Reason::CountyCode);
    }
    if rec[4].len() != 10 {
        return Err(Reason::Date);
    }
    let date = NaiveDate::parse_from_str(&rec[4], "%Y-%m-%d").map_err(|_| Reason::Date)?;
    if year.is_some_and(|y| y != date.year()) {
        return Err(Reason::WrongYear);
    }
    if rec[5].is_empty() || !rec[5].bytes().all(|b| b.is_ascii_digit()) {
        return Err(Reason::Aqi);
    }
    // No upper bound on purpose: AQI is extrapolated past 500, and the Mono Lake shoreline
    // (Mono County, CA) records PM10 dust storms above AQI 7,000. Those are real readings,
    // so the warehouse flags them as "beyond the index" instead of rejecting them here.
    let aqi: u16 = rec[5].parse().map_err(|_| Reason::Aqi)?;
    let category = &rec[6];
    if !matches!(
        category,
        "Good"
            | "Moderate"
            | "Unhealthy for Sensitive Groups"
            | "Unhealthy"
            | "Very Unhealthy"
            | "Hazardous"
    ) {
        return Err(Reason::Category);
    }
    if category != category_for(aqi) {
        return Err(Reason::CategoryMismatch);
    }
    let parameter = &rec[7];
    if !PARAMETERS.contains(&parameter) {
        return Err(Reason::Parameter);
    }
    // Site ids look like 26-163-0033 (state-county-site).
    let site = &rec[8];
    let mut parts = site.split('-');
    let well_formed = matches!(
        (parts.next(), parts.next(), parts.next(), parts.next()),
        (Some(s), Some(c), Some(n), None) if digits(s, 2) && digits(c, 3) && digits(n, 4)
    );
    if !well_formed {
        return Err(Reason::Site);
    }
    let sites: u16 = rec[9].parse().map_err(|_| Reason::SitesReporting)?;
    if sites == 0 {
        return Err(Reason::SitesReporting);
    }
    Ok(Row {
        geoid: format!("{state}{county}"),
        date,
        aqi,
        category,
        parameter,
        site,
        sites,
        state_name: &rec[0],
        county_name: &rec[1],
    })
}

#[derive(Debug, Default, PartialEq, Eq)]
pub struct Summary {
    pub read: usize,
    pub accepted: usize,
    pub rejected: HashMap<&'static str, usize>,
}

impl Summary {
    pub fn rejected_total(&self) -> usize {
        self.rejected.values().sum()
    }
}

impl fmt::Display for Summary {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(
            f,
            "read={} accepted={} rejected={}",
            self.read,
            self.accepted,
            self.rejected_total()
        )?;
        let mut reasons: Vec<_> = self.rejected.iter().collect();
        reasons.sort();
        for (reason, n) in reasons {
            write!(f, " {reason}={n}")?;
        }
        Ok(())
    }
}

#[derive(Debug)]
pub enum Error {
    Io(io::Error),
    Csv(csv::Error),
    Zip(zip::result::ZipError),
    Header(Vec<String>),
    Input(String),
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Error::Io(e) => write!(f, "{e}"),
            Error::Csv(e) => write!(f, "{e}"),
            Error::Zip(e) => write!(f, "{e}"),
            Error::Header(h) => write!(
                f,
                "unexpected header {h:?}; EPA may have changed the format"
            ),
            Error::Input(s) => write!(f, "{s}"),
        }
    }
}

// These `From` impls are what let `?` convert library errors into ours as they propagate up.
impl From<io::Error> for Error {
    fn from(e: io::Error) -> Self {
        Error::Io(e)
    }
}
impl From<csv::Error> for Error {
    fn from(e: csv::Error) -> Self {
        Error::Csv(e)
    }
}
impl From<zip::result::ZipError> for Error {
    fn from(e: zip::result::ZipError) -> Self {
        Error::Zip(e)
    }
}

/// What we remember about a key we've already accepted: enough to tell an exact repeat
/// from a conflicting one without keeping whole rows around.
pub type Seen = HashMap<(String, NaiveDate), (u16, String)>;

/// Validate one CSV stream. `seen` is borrowed mutably for the whole call so duplicates are
/// caught across every file in a run, not just within one.
pub fn check<R: Read, W: Write, B: Write>(
    input: R,
    year: Option<i32>,
    seen: &mut Seen,
    good: &mut Writer<W>,
    bad: &mut Writer<B>,
    source: &str,
) -> Result<Summary, Error> {
    let mut reader = ReaderBuilder::new().flexible(true).from_reader(input);
    let header = reader.headers()?;
    if !header.iter().eq(SOURCE_HEADER) {
        return Err(Error::Header(header.iter().map(str::to_owned).collect()));
    }
    let mut summary = Summary::default();
    let mut rec = StringRecord::new();
    let mut line = 1;
    // Reusing one StringRecord avoids an allocation per row on multi-million-row files.
    while reader.read_record(&mut rec)? {
        line += 1;
        summary.read += 1;
        let outcome = validate(&rec, year).and_then(|row| {
            let key = (row.geoid.clone(), row.date);
            match seen.get(&key) {
                Some((aqi, param)) if *aqi == row.aqi && param == row.parameter => {
                    Err(Reason::Duplicate)
                }
                Some(_) => Err(Reason::ConflictingDuplicate),
                None => {
                    seen.insert(key, (row.aqi, row.parameter.to_owned()));
                    Ok(row)
                }
            }
        });
        match outcome {
            Ok(row) => {
                summary.accepted += 1;
                good.write_record([
                    row.geoid.as_str(),
                    &row.date.to_string(),
                    &row.aqi.to_string(),
                    row.category,
                    row.parameter,
                    row.site,
                    &row.sites.to_string(),
                    row.state_name,
                    row.county_name,
                    source,
                ])?;
            }
            Err(reason) => {
                *summary.rejected.entry(reason.label()).or_default() += 1;
                // Re-encode the original fields as one CSV cell so commas survive.
                let mut fields = Writer::from_writer(Vec::new());
                fields.write_record(&rec)?;
                let encoded = fields.into_inner().map_err(|e| e.into_error())?;
                let encoded = String::from_utf8_lossy(&encoded);
                bad.write_record([
                    source,
                    &line.to_string(),
                    reason.label(),
                    encoded.trim_end(),
                ])?;
            }
        }
    }
    Ok(summary)
}

/// `daily_aqi_by_county_2024.zip` -> Some(2024). Used to catch rows filed in the wrong year.
pub fn year_from_name(path: &Path) -> Option<i32> {
    let stem = path.file_stem()?.to_str()?;
    stem.rsplit('_').next()?.parse().ok()
}

/// Open a .zip (first .csv inside) or a plain .csv and hand its bytes to `f`.
/// The zip entry reader borrows from `archive`, so the archive has to stay alive while
/// `f` runs. Keeping both inside this function makes that lifetime obvious to the compiler.
fn with_input<T>(
    path: &Path,
    f: impl FnOnce(&mut dyn Read) -> Result<T, Error>,
) -> Result<T, Error> {
    let mut file = BufReader::new(File::open(path)?);
    if path
        .extension()
        .is_some_and(|e| e.eq_ignore_ascii_case("zip"))
    {
        let mut archive = zip::ZipArchive::new(file)?;
        let name = archive
            .file_names()
            .filter_map(Result::ok)
            .find(|n| n.to_ascii_lowercase().ends_with(".csv"))
            .map(|n| n.into_owned())
            .ok_or_else(|| Error::Input(format!("{}: no .csv inside", path.display())))?;
        let mut entry = archive.by_name(&name)?;
        f(&mut entry)
    } else {
        f(&mut file)
    }
}

struct Args {
    rejects: PathBuf,
    max_reject_ratio: f64,
    files: Vec<PathBuf>,
}

const USAGE: &str =
    "usage: aqi-check [--rejects rejects.csv] [--max-reject-ratio 0.01] FILE.zip|FILE.csv...";

fn parse_args() -> Result<Args, Error> {
    let mut rejects = PathBuf::from("rejects.csv");
    let mut max_reject_ratio = 0.01;
    let mut files = Vec::new();
    let mut it = std::env::args().skip(1);
    while let Some(arg) = it.next() {
        match arg.as_str() {
            "--rejects" => {
                rejects = it
                    .next()
                    .ok_or_else(|| Error::Input("--rejects needs a path".into()))?
                    .into()
            }
            "--max-reject-ratio" => {
                max_reject_ratio = it
                    .next()
                    .and_then(|v| v.parse().ok())
                    .ok_or_else(|| Error::Input("--max-reject-ratio needs a number".into()))?
            }
            "-h" | "--help" => return Err(Error::Input(USAGE.into())),
            _ => files.push(arg.into()),
        }
    }
    if files.is_empty() {
        return Err(Error::Input(format!("no input files\n{USAGE}")));
    }
    Ok(Args {
        rejects,
        max_reject_ratio,
        files,
    })
}

fn run() -> Result<bool, Error> {
    let args = parse_args()?;
    let mut good = Writer::from_writer(io::BufWriter::new(io::stdout().lock()));
    let mut bad = Writer::from_path(&args.rejects)?;
    good.write_record(CLEAN_HEADER)?;
    bad.write_record(["source_file", "line", "reason", "record"])?;
    let mut seen = Seen::new();
    let mut ok = true;
    for path in &args.files {
        let name = path
            .file_name()
            .and_then(|n| n.to_str())
            .unwrap_or("?")
            .to_owned();
        let year = year_from_name(path);
        let summary = with_input(path, |input| {
            check(input, year, &mut seen, &mut good, &mut bad, &name)
        })?;
        let ratio = summary.rejected_total() as f64 / summary.read.max(1) as f64;
        eprintln!("{name}: {summary}");
        if summary.read == 0 || ratio > args.max_reject_ratio {
            eprintln!(
                "{name}: empty file or reject ratio {ratio:.4} above {}",
                args.max_reject_ratio
            );
            ok = false;
        }
    }
    good.flush()?;
    bad.flush()?;
    Ok(ok)
}

fn main() -> ExitCode {
    match run() {
        Ok(true) => ExitCode::SUCCESS,
        Ok(false) => ExitCode::from(2),
        Err(e) => {
            eprintln!("aqi-check: {e}");
            ExitCode::FAILURE
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const HEAD: &str = "State Name,county Name,State Code,County Code,Date,AQI,Category,Defining Parameter,Defining Site,Number of Sites Reporting\n";
    const GOOD: &str = "Michigan,Wayne,26,163,2024-07-04,62,Moderate,PM2.5,26-163-0033,6\n";

    fn run_rows(rows: &str, year: Option<i32>) -> (Summary, String, String) {
        let mut good = Writer::from_writer(Vec::new());
        let mut bad = Writer::from_writer(Vec::new());
        let mut seen = Seen::new();
        let s = check(
            format!("{HEAD}{rows}").as_bytes(),
            year,
            &mut seen,
            &mut good,
            &mut bad,
            "t.csv",
        )
        .unwrap();
        let g = String::from_utf8(good.into_inner().unwrap()).unwrap();
        let b = String::from_utf8(bad.into_inner().unwrap()).unwrap();
        (s, g, b)
    }

    #[test]
    fn accepts_and_normalizes() {
        let (s, good, bad) = run_rows(GOOD, Some(2024));
        assert_eq!((s.read, s.accepted, s.rejected_total()), (1, 1, 0));
        assert_eq!(
            good,
            "26163,2024-07-04,62,Moderate,PM2.5,26-163-0033,6,Michigan,Wayne,t.csv\n"
        );
        assert!(bad.is_empty());
    }

    #[test]
    fn empty_file_has_no_rows_and_bad_header_is_fatal() {
        let (s, ..) = run_rows("", None);
        assert_eq!(s.read, 0);
        let mut seen = Seen::new();
        let mut w = Writer::from_writer(Vec::new());
        let mut b = Writer::from_writer(Vec::new());
        for input in ["", "state,county,aqi\n"] {
            assert!(matches!(
                check(input.as_bytes(), None, &mut seen, &mut w, &mut b, "x"),
                Err(Error::Header(_))
            ));
        }
    }

    #[test]
    fn duplicates_exact_and_conflicting() {
        let conflicting = GOOD.replace(",62,", ",63,");
        let (s, _, bad) = run_rows(&format!("{GOOD}{GOOD}{conflicting}"), None);
        assert_eq!(s.accepted, 1);
        assert_eq!(s.rejected["duplicate"], 1);
        assert_eq!(s.rejected["conflicting_duplicate"], 1);
        assert!(bad.contains("t.csv,3,duplicate,"));
        assert!(bad.contains("t.csv,4,conflicting_duplicate,"));
    }

    #[test]
    fn rejects_each_invalid_field() {
        let cases = [
            (
                "Michigan,Wayne,26,163,2024-07-04,62,Moderate,PM2.5,26-163-0033",
                "width",
            ),
            (
                "Country Of Mexico,BAJA CALIFORNIA NORTE,80,002,2024-07-04,62,Moderate,PM2.5,80-002-0001,1",
                "non_us_geography",
            ),
            (
                "Michigan,Wayne,2X,163,2024-07-04,62,Moderate,PM2.5,26-163-0033,6",
                "state_code",
            ),
            (
                "Michigan,Wayne,26,16,2024-07-04,62,Moderate,PM2.5,26-163-0033,6",
                "county_code",
            ),
            (
                "Michigan,Wayne,26,163,2024-02-30,62,Moderate,PM2.5,26-163-0033,6",
                "date",
            ),
            (
                "Michigan,Wayne,26,163,2023-07-04,62,Moderate,PM2.5,26-163-0033,6",
                "wrong_year",
            ),
            (
                "Michigan,Wayne,26,163,2024-07-04,70000,Hazardous,PM2.5,26-163-0033,6",
                "aqi",
            ),
            (
                "Michigan,Wayne,26,163,2024-07-04,-1,Moderate,PM2.5,26-163-0033,6",
                "aqi",
            ),
            (
                "Michigan,Wayne,26,163,2024-07-04,,Moderate,PM2.5,26-163-0033,6",
                "aqi",
            ),
            (
                "Michigan,Wayne,26,163,2024-07-04,62,Smoky,PM2.5,26-163-0033,6",
                "category",
            ),
            (
                "Michigan,Wayne,26,163,2024-07-04,62,Good,PM2.5,26-163-0033,6",
                "category_mismatch",
            ),
            (
                "Michigan,Wayne,26,163,2024-07-04,62,Moderate,Pollen,26-163-0033,6",
                "defining_parameter",
            ),
            (
                "Michigan,Wayne,26,163,2024-07-04,62,Moderate,PM2.5,26-163,6",
                "defining_site",
            ),
            (
                "Michigan,Wayne,26,163,2024-07-04,62,Moderate,PM2.5,26-163-0033-1,6",
                "defining_site",
            ),
            (
                "Michigan,Wayne,26,163,2024-07-04,62,Moderate,PM2.5,26-163-0033,0",
                "sites_reporting",
            ),
        ];
        for (row, reason) in cases {
            let (s, good, _) = run_rows(&format!("{row}\n"), Some(2024));
            assert_eq!(s.rejected.get(reason), Some(&1), "{row}");
            assert!(good.is_empty(), "{row}");
        }
    }

    #[test]
    fn category_breakpoints() {
        for (aqi, cat) in [
            (0, "Good"),
            (50, "Good"),
            (51, "Moderate"),
            (101, "Unhealthy for Sensitive Groups"),
            (151, "Unhealthy"),
            (201, "Very Unhealthy"),
            (301, "Hazardous"),
            (750, "Hazardous"),
        ] {
            assert_eq!(category_for(aqi), cat);
        }
    }

    #[test]
    fn year_comes_from_epa_file_name() {
        assert_eq!(
            year_from_name(Path::new("raw/daily_aqi_by_county_2024.zip")),
            Some(2024)
        );
        assert_eq!(year_from_name(Path::new("sample.csv")), None);
    }
}
