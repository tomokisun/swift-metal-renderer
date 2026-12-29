#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
bin="${RENDER_BIN:-.build/release/render}"
folder="${1:-.build/previews}"
mkdir -p "$folder"
"$bin" alpine --samples 256 --size 1920x1080 --output "$folder"
"$bin" cumulus --samples 96 --size 1600x900 --output "$folder"
"$bin" lagoon --samples 192 --size 1600x900 --time 1.5 --output "$folder"
"$bin" meadow --samples 128 --size 1600x900 --time 1.25 --output "$folder"
"$bin" gravel --lens 50 --focus 1.27 --f-stop 4 --samples 384 --size 1600x900 --output "$folder"
"$bin" armillary --samples 512 --depth 8 --size 1600x900 --time 0.45 --output "$folder"
"$bin" impact --time 1.67 --samples 256 --size 1600x900 --output "$folder"
"$bin" cumulus --scatter single --size 960x540 --output "$folder/single"
"$bin" cumulus --scatter neural --size 960x540 --output "$folder/neural"
"$bin" --skin --samples 384 --no-denoise --fov 6 --target -0.029,0,0.031 --size 1200x675 --output "$folder"
for angle in 0 180; do
    "$bin" impact --time 1.33 --lens 85 --f-stop 2.8 --fps 24 --shutter-angle "$angle" --grain 0 \
        --samples 192 --intervals 24 --size 1120x630 --output "$folder/shutter-$angle"
done
