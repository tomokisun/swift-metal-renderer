#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

for variant in diffuse glass metal outdoor; do
    echo "Rendering $variant"
    LIGHTBENCH_VARIANT="$variant" PYTHONDONTWRITEBYTECODE=1 python3 Benchmarks/LightBox/compare.py "$@"
done
python3 Benchmarks/LightBox/summarize.py
