# Sourced from the project root by lake and render. A small host can run
# a matching release built on another machine without installing Rust.
prepare_engine() {
    if command -v cargo >/dev/null; then
        checker=ingest/target/release/aqi-check
        engine=analytics/target/release/atlas-analytics
        if [[ ${1:-} != --offline ]]; then
            cargo build -q --release --locked --manifest-path ingest/Cargo.toml
        fi
        cargo build -q --release --locked --manifest-path analytics/Cargo.toml "$@"
    else
        checker=deploy/bin/aqi-check
        engine=deploy/bin/atlas-analytics
        if ! sha256sum --check --strict --quiet deploy/bin/SHA256SUMS; then
            echo 'Install Cargo or refresh the report binaries as described in deploy/README.md.' >&2
            exit 1
        fi
    fi
}
