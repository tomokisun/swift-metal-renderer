#!/bin/bash
# Optional comparison harness. The viewer and libraries never link this static library.
set -euo pipefail
cd "$(dirname "$0")/../.."
export CARGO_TARGET_DIR="$PWD/.build/rapier" IPHONEOS_DEPLOYMENT_TARGET=27.0
rustup target add --toolchain stable aarch64-apple-ios
RUSTC="$(rustup which --toolchain stable rustc)" rustup run stable cargo build \
    --release --locked --lib --target aarch64-apple-ios --manifest-path Benchmarks/Rapier/Cargo.toml
xcodegen generate --spec Benchmarks/Device/project.yml
xcodebuild -project Benchmarks/Device/RidgelineLab.xcodeproj -scheme RidgelineLab \
    -configuration Release -destination 'generic/platform=iOS' \
    -derivedDataPath .build/phone-lab "$@" build
