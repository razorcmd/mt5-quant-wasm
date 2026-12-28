# MT5 Quant Wasm

Browser-based quantitative research workspace using a small Rust core compiled to WebAssembly. This repository scaffold is for analysis and demo evaluation; it does not connect to a broker or place orders.

## Workspace

- GitHub Codespaces is the primary development environment.
- Google Colab/Jupyter can be used optionally for historical data exploration.
- The Codespaces post-create step installs `wasm-pack` and research packages into the remote container's `.venv`.
- The browser dashboard consumes a WebAssembly module built from `engine-wasm`.
- MT5 connectivity is intentionally not implemented in this initial scaffold.

See [Project plan and acceptance metrics](docs/planning.md), [architecture and validation](docs/architecture.md), and [operations](docs/operations.md).

## Build and test

```sh
cargo test --manifest-path engine-wasm/Cargo.toml
cargo build --manifest-path engine-wasm/Cargo.toml --release --target wasm32-unknown-unknown
cp engine-wasm/target/wasm32-unknown-unknown/release/engine_wasm.wasm web-dashboard/quant_engine.wasm
```

Serve `web-dashboard/` over HTTP (not `file://`) to enable the calculator.
Codespaces can expose a local static server through its forwarded port. The
dashboard currently accepts assumptions manually; it does not ingest price data
or expose the Kalman filter yet.

**Validation status:** the Wasm target build and browser ABI have not been
validated because installing `wasm32-unknown-unknown` in the current environment
was denied. Native Rust tests do not verify a Wasm build.

## Important

No win rate, return, or profit is guaranteed. A win-rate target above 97% is a
hypothesis to test, not a result this software can promise. Historical tests
must account for spread, commission, slippage, and out-of-sample data. The
dashboard reports elementary statistics only and is not trading advice.

The private GitHub repository `razorcmd/mt5-quant-wasm` exists but is empty;
uploading the scaffold was blocked in this session. This session did not create
a Codespace; checking existing Codespaces returned HTTP 403. These files are a
staging archive, not an active cloud workspace.
