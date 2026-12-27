use super::*;
use std::fmt::Write;

const HEADER: &str = "geoid,obs_date,aqi,category,defining_parameter,defining_site,sites_reporting,state_name,county_name,source_file\n";

fn row(csv: &mut String, county: &str, date: &str, aqi: i32, parameter: &str) {
    let category = if aqi > 100 {
        "Unhealthy for Sensitive Groups"
    } else {
        "Moderate"
    };
    writeln!(
        csv,
        "{county},{date},{aqi},{category},{parameter},01-001-0001,1,Example,Example,sample.zip"
    )
    .unwrap();
}

#[tokio::test]
async fn round_trip_replacement_and_rolling_windows() -> Result<()> {
    let dir = tempfile::tempdir()?;
    let root = dir.path().join("parquet");
    let out = dir.path().join("out");
    let csv = dir.path().join("clean.csv");
    let input = csv.to_str().unwrap();
    let dest = root.join("year=2025");
    let ids = vec!["01001".to_string(), "01003".to_string()];
    let mut s = HEADER.to_string();
    // The two eligible windows tie. The first day has an extra reporting county.
    for day in 1..=8 {
        row(
            &mut s,
            "01001",
            &format!("2025-01-{day:02}"),
            if day == 4 { 101 } else { 100 },
            "PM2.5",
        );
    }
    row(&mut s, "01003", "2025-01-01", 101, "Ozone");
    row(&mut s, "01003", "2025-01-08", 101, "Ozone");
    row(&mut s, "99999", "2025-01-04", 120, "PM2.5");
    fs::write(&csv, &s)?;
    partition(input, ids.clone(), &dest).await?;
    // A second year with seven records but a missing calendar day cannot qualify.
    let mut gap = HEADER.to_string();
    for day in [1, 2, 3, 4, 5, 6, 8] {
        row(
            &mut gap,
            "01001",
            &format!("2026-01-{day:02}"),
            100,
            "Ozone",
        );
    }
    fs::write(&csv, &gap)?;
    partition(input, ids.clone(), &root.join("year=2026")).await?;
    let hms = dir.path().join("hms.csv");
    fs::write(
        &hms,
        "day,geoid,fraction\n2025-01-01,01001,0\n2025-01-01,01003,0.75\n",
    )?;
    report(root.to_str().unwrap(), &out).await?;
    assert_eq!(
        fs::read_to_string(out.join("smoke.csv"))?,
        "obs_date,coverage,reporting,high,pm25,ozone\n2025-01-01,Mapped,1,1,0,1\n2025-01-01,None mapped,1,0,0,0\n"
    );
    fs::remove_file(hms)?;
    assert_eq!(
        fs::read_to_string(out.join("annual.csv"))?,
        "year,through,counties,observations,high,pm25,ozone\n2025,2025-01-08,2,10,3,1,2\n2026,2026-01-08,1,7,0,0,0\n"
    );
    assert_eq!(
        fs::read_to_string(out.join("windows.csv"))?,
        "year,start_date,end_date,observations,high\n2025,2025-01-01,2025-01-07,8,2\n"
    );

    let original = fs::read(dest.join("observations.parquet"))?;
    for bad in [
        HEADER.to_owned(),
        format!("{HEADER}01001,invalid,95,Moderate,Ozone,a,1,x,y,z\n"),
    ] {
        fs::write(&csv, bad)?;
        assert!(partition(input, ids.clone(), &dest).await.is_err());
        assert_eq!(fs::read(dest.join("observations.parquet"))?, original);
    }
    // A corrected snapshot replaces its partition, including withdrawn records.
    let mut replacement = HEADER.to_string();
    row(&mut replacement, "01001", "2025-01-04", 100, "PM2.5");
    fs::write(&csv, replacement)?;
    partition(input, ids, &dest).await?;
    report(root.to_str().unwrap(), &out).await?;
    assert!(fs::read_to_string(out.join("annual.csv"))?.contains("2025,2025-01-04,1,1,0,0,0"));
    assert_eq!(
        fs::read_to_string(out.join("windows.csv"))?.lines().count(),
        1
    );
    assert!(!out.join("smoke.csv").exists());
    Ok(())
}
