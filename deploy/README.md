# Private hosting

Use a Linux host running Docker Compose, with 2 CPU cores, 4 GiB of free memory and 20 GiB of SSD space as a starting budget for a few viewers. This is an estimate. Initial Rust compilation, image pulls and annual refreshes are heavier than serving the dashboard. Keep the PostgreSQL volume on local storage. Schedule imports outside other heavy workloads.

Transfer the tracked source including Cargo.lock and executable bits. Do not transfer secrets, build artifacts, or live database files. On a fresh host in the project directory:

```bash
./fetch
./load
./compose up -d dashboard
./db -c 'TABLE mart.freshness'
./test
```

The loader can build Rust in Docker if Cargo is absent. Keep the host port on 127.0.0.1. From a client on your private network, replace HOST with the SSH alias and run `ssh -N -L 4839:127.0.0.1:3839 HOST`. Visit http://127.0.0.1:4839. No public DNS, port forwarding on the router or external database listener is required. Shiny itself has no user authentication. Only trusted local users should have shell access.

For reports, run `./fetch` and `./render` on a desktop with Cargo and either Docker or Podman. The embedded engine uses local files, so the dashboard host needs no additional services. Publish a reviewed static HTML export for a wider audience instead of exposing the interactive service. Back up the database using pg_dump before a refresh and retain the matching EPA snapshots if exact reproducibility is needed.

## Reports on a host without Cargo

On a trusted build machine with compatible CPU and system libraries, run these commands in the project root. Transfer the matching tracked source and the two release binaries with their checksum manifest over SSH. Keep the generated directory private and out of Git.

```bash
./lake
mkdir -p deploy/bin
install -m 755 ingest/target/release/aqi-check analytics/target/release/atlas-analytics deploy/bin/
sha256sum deploy/bin/{aqi-check,atlas-analytics} ingest/{Cargo.toml,Cargo.lock,src/main.rs} analytics/{Cargo.toml,Cargo.lock,src/main.rs,src/*.sql} > deploy/bin/SHA256SUMS
```

On the report host, run `./render` with local archives and Docker or Podman. It checks the manifest when Cargo is absent. Rebuild the bundle after changing the engine or validator. Use `./render --offline` to refresh from existing Parquet and the cached container image. Run `./reconcile` to compare with a running warehouse loaded from the same snapshots. Reports run on demand and create no listening port or scheduled task.
