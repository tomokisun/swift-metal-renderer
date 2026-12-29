#!/bin/bash
# Check the combined source and the two-kernel app variant against both SDKs.
set -euo pipefail
dir="$(cd "$(dirname "$0")/.." && pwd)"
cd "$dir"
mkdir -p .build/shader-check
for sdk in macosx iphoneos; do
    xcrun --sdk "$sdk" metal -std=metal4.0 -Wall -Wextra -Werror -c App/Argent.metal -o ".build/shader-check/app-$sdk.air"
    for split in 0 1; do
      for mode in native photons spectrum; do
        output=".build/shader-check/renderer-$sdk-$split-$mode"
        echo "#define FULL_GLASS $split" > "$output.metal"
        extra=""
        if [[ "$mode" != native ]]; then
            echo "#define LIGHT_PATHS 1" >> "$output.metal"
            extra="Photons"
        fi
        if [[ "$mode" == spectrum ]]; then echo "#define SPECTRAL_GLASS 1" >> "$output.metal"; fi
        for part in Interface Stochastic Pour Organic Surfaces Illumination Diffusion Optics $extra Objective Vapor Integrate Track Capture Develop; do
            printf '\n#line 1 "%s.metal"\n' "$part" >> "$output.metal"
            cat "Sources/Argent/Shaders/$part.metal" >> "$output.metal"
        done
        xcrun --sdk "$sdk" metal -std=metal4.0 -Wall -Wextra -Werror -c "$output.metal" -o "$output.air"
      done
    done
    echo "$sdk shaders passed"
done
