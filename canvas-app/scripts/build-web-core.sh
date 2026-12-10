#!/usr/bin/env bash
# Builds the Rust core for the browser: web/src/core/ (wasm + JS glue, gitignored).
# Needs: rustup target wasm32-unknown-unknown, cargo install wasm-bindgen-cli --version 0.2.130
set -euo pipefail
cd "$(dirname "$0")/.."
cargo build -p canvas_core_wasm --release --target wasm32-unknown-unknown
wasm-bindgen --target web --out-dir web/src/core \
  target/wasm32-unknown-unknown/release/canvas_core_wasm.wasm
ls -lh web/src/core/*.wasm
