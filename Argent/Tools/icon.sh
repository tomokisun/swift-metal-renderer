#!/bin/bash
# Rendered from the app's original aperture geometry. FFmpeg only converts
# the native opaque image into the RGB sizes used by Xcode's asset catalog.
set -euo pipefail
runner="${ARGENT:-.build/release/argent}"
dir=App/Assets.xcassets/AppIcon.appiconset
mkdir -p "$dir" .build/icons
"$runner" emblem --width 1536 --height 1536 --spp 512 --iris 0.49 --ev 1.11 --out .build/icons/badge.png
for n in 16 32 64 128 256 512 1024; do
    ffmpeg -v error -y -i .build/icons/badge.png -frames:v 1 -vf "scale=$n:$n:flags=lanczos,format=rgb24" "$dir/Icon-$n.png"
done
