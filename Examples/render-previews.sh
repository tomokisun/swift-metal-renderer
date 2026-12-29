#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product render
bin="$(swift build -c release --show-bin-path)/render"
destination="${1:-Previews}"
mkdir -p "$destination"
"$bin" alpine    --size 1920x1080 --samples 256 --output "$destination"
"$bin" cumulus   --size 1600x900  --samples 96  --output "$destination"
"$bin" lagoon    --size 1600x900  --samples 192 --output "$destination"
"$bin" armillary --size 1600x900  --samples 512 --time 0.4 --depth 9 --focus 6.75 --aperture 0.038 --output "$destination"
"$bin" gravel    --size 1600x900  --samples 384 --aperture 0.022 --focus 1.32 --output "$destination"
"$bin" meadow    --size 1600x900  --samples 128 --output "$destination"
"$bin" impact    --size 1600x900  --samples 256 --time 1.60 --focus 12.1 --aperture 0.11 --output "$destination"
for mode in single neural; do
    "$bin" cumulus --size 1000x562 --scatter "$mode" --output "$destination/$mode"
done
