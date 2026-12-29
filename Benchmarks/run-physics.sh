#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

export CARGO_TARGET_DIR="$PWD/.build/rapier"
swift build -c release --product DynamicsBench
cargo build --release --locked --manifest-path Benchmarks/Rapier/Cargo.toml
output="$PWD/.build/physics-comparison"
mkdir -p "$output"
bin="$(swift build -c release --show-bin-path)"
python3 Benchmarks/compare-physics.py "$bin/DynamicsBench" "$CARGO_TARGET_DIR/release/rapier-reference" "$output"
cat "$output/swift.txt" "$output/rapier.txt"
