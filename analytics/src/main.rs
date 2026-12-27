//! Embedded, local-file analytics. No database credentials or external SQL process.
use anyhow::{Context, Result, bail, ensure};
use datafusion::{
    arrow::{
        array::StringArray,
        csv,
        datatypes::{DataType, Field, Schema},
        record_batch::RecordBatch,
    },
    parquet::{arrow::ArrowWriter, basic::Compression, file::properties::WriterProperties},
    prelude::*,
};
use futures::TryStreamExt;
use std::{
    env,
    fs::{self, File},
    io::{Cursor, Read},
    path::Path,
    sync::Arc,
};
use tempfile::NamedTempFile;

// The DBF is the attribute table inside the same Census shapefile used by PostGIS.
// Only county identifiers are needed to reproduce the warehouse geography.
fn county_ids(path: &str) -> Result<Vec<String>> {
    let mut zip = zip::ZipArchive::new(File::open(path)?)?;
    let mut bytes = Vec::new();
    zip.by_name("cb_2020_us_county_20m.dbf")?
        .read_to_end(&mut bytes)?;
    let mut reader = dbase::Reader::new(Cursor::new(bytes))?;
    let mut ids = Vec::new();
    for row in reader.iter_records() {
        match row?.get("GEOID") {
            Some(dbase::FieldValue::Character(Some(id)))
                if id.len() == 5 && id.bytes().all(|b| b.is_ascii_digit()) =>
            {
                ids.push(id.clone())
            }
            _ => bail!("invalid GEOID in Census attributes"),
        }
    }
    ensure!(!ids.is_empty(), "empty Census table");
    Ok(ids)
}

fn session() -> SessionContext {
    SessionContext::new_with_config(SessionConfig::new().with_target_partitions(4))
}

async fn partition(input: &str, ids: Vec<String>, dest: &Path) -> Result<()> {
    use DataType::*;
    // Match aqi-check's clean schema explicitly. Inferring numbers would lose leading zeros.
    let schema = Schema::new(
        [
            ("geoid", Utf8),
            ("obs_date", Date32),
            ("aqi", Int32),
            ("category", Utf8),
            ("defining_parameter", Utf8),
            ("defining_site", Utf8),
            ("sites_reporting", Int32),
            ("state_name", Utf8),
            ("county_name", Utf8),
            ("source_file", Utf8),
        ]
        .map(|(name, ty)| Field::new(name, ty, false))
        .to_vec(),
    );
    let ctx = session();
    ctx.register_csv("validated", input, CsvReadOptions::new().schema(&schema))
        .await?;
    let counties = RecordBatch::try_from_iter([(
        "geoid",
        Arc::new(StringArray::from(ids)) as datafusion::arrow::array::ArrayRef,
    )])?;
    ctx.register_batch("counties", counties)?;
    let frame = ctx
        .sql("SELECT v.* FROM validated v LEFT SEMI JOIN counties c ON v.geoid = c.geoid")
        .await?;
    let mut stream = frame.execute_stream().await?;
    let props = WriterProperties::builder()
        .set_compression(Compression::ZSTD(Default::default()))
        .set_max_row_group_row_count(Some(65536))
        .build();
    // Write in the destination directory so rename is atomic. An interrupted build
    // leaves the previous partition readable, never a file with a missing footer.
    fs::create_dir_all(dest)?;
    let mut file = NamedTempFile::new_in(dest)?;
    let mut writer = ArrowWriter::try_new(file.as_file_mut(), stream.schema(), Some(props))?;
    let mut rows = 0;
    while let Some(batch) = stream.try_next().await? {
        rows += batch.num_rows();
        writer.write(&batch)?;
    }
    ensure!(rows > 0, "refusing empty county partition");
    writer.close()?;
    file.persist(dest.join("observations.parquet"))?;
    eprintln!("{}: {rows} county-days", dest.display());
    Ok(())
}

async fn report(root: &str, out: &Path) -> Result<()> {
    let ctx = session();
    let options =
        ParquetReadOptions::default().table_partition_cols(vec![("year".into(), DataType::Int32)]);
    ctx.register_parquet("observations", root, options).await?;
    fs::create_dir_all(out)?;
    let mut queries = vec![
        ("annual.csv", include_str!("annual.sql")),
        ("windows.csv", include_str!("windows.sql")),
    ];
    // The optional PostGIS export sits beside the lake, outside its partition tree.
    let coverage = Path::new(root).with_file_name("hms.csv");
    if coverage.try_exists()? {
        let schema = Schema::new(vec![
            Field::new("day", DataType::Date32, false),
            Field::new("geoid", DataType::Utf8, false),
            Field::new("fraction", DataType::Float64, false),
        ]);
        ctx.register_csv(
            "hms",
            coverage.to_str().context("invalid HMS path")?,
            CsvReadOptions::new().schema(&schema),
        )
        .await?;
        queries.push(("smoke.csv", include_str!("smoke.sql")));
    } else if out.join("smoke.csv").try_exists()? {
        fs::remove_file(out.join("smoke.csv"))?;
    }
    for (name, sql) in queries {
        // Only aggregates cross the boundary into R.
        let frame = ctx.sql(sql).await?;
        let schema = frame.schema().as_arrow().clone();
        let batches = frame.collect().await?;
        let mut file = NamedTempFile::new_in(out)?;
        let mut writer = csv::Writer::new(file.as_file_mut());
        // Emit headers even when no year has seven consecutive days.
        writer.write(&RecordBatch::new_empty(Arc::new(schema)))?;
        for batch in batches {
            writer.write(&batch)?;
        }
        drop(writer);
        file.persist(out.join(name))?;
    }
    Ok(())
}

#[tokio::main(worker_threads = 4)]
async fn main() -> Result<()> {
    let args: Vec<_> = env::args().skip(1).collect();
    match args.as_slice() {
        [cmd, input, census, dest] if cmd == "partition" => {
            partition(input, county_ids(census)?, Path::new(dest))
                .await
                .context("building annual Parquet")
        }
        [cmd, root, out] if cmd == "report" => report(root, Path::new(out))
            .await
            .context("querying Parquet"),
        _ => bail!("expected partition CLEAN.csv CENSUS.zip DIRECTORY or report LAKE OUTPUT"),
    }
}

#[cfg(test)]
mod tests;
