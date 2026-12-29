#!/bin/bash
# Fixed comparison set. Intended for a different directory from image references.
set -euo pipefail
runner="${ARGENT:-.build/release/argent}"
target="${1:?Choose an output directory}"
mkdir -p "$target"
expose() {
  name="$1"
  shift
  file="$target/$name.png"
  if test ! -f "$file"; then
    "$runner" "$@" --width 1080 --height 810 --spp 576 --pilot 40 --depth 18 --out "$file"
  fi
}
expose camera01 body --light window --focal 37 --stop 7.1 --eye 96,149,246 --aim 0,36,23 --focus 239
expose camera02 rangefinder --light window --eye -118,113,270 --focal 45 --stop 11
expose camera03 body --light studio --eye 58,163,289 --focal 52 --focus 275 --roll 2
expose camera04 rangefinder --light cool --eye -70,166,330 --focal 54 --focus 330 --ev 0.72
expose camera05 desk --eye 108,136,369 --aim 2,34,28 --focal 51 --focus 366 --light window --roll -3
expose camera06 rangefinder --eye -117,137,329 --focal 55 --focus 314 --stop 6.3 --light dusk --ev 1.4
expose camera07 body --eye 2,104,306 --aim 1,39,18 --focal 48 --focus 273 --stop 13 --light window
expose camera08 body --eye 122,144,264 --focal 46 --stop 6.3 --focus 262 --light studio --roll -5 --ev 0.53
expose camera09 body --eye -31,268,191 --focal 51 --stop 13 --focus 273 --light cool --ev 0.6
expose camera10 desk --eye -154,247,413 --focal 59 --stop 8 --focus 435 --light window --roll 2
expose camera11 rangefinder --eye -134,86,257 --focal 48 --focus 248 --stop 9 --light warm --ev 0.45
expose camera12 body --eye -22,137,345 --focal 55 --focus 298 --light studio --roll -6 --ev 0.42
expose camera13 rangefinder --eye -81,252,237 --focal 53 --stop 10 --focus 288 --light window --roll 9
expose camera14 body --eye 88,189,245 --focal 43 --focus 262 --light warm --ev 0.49
expose camera15 body --eye 196,80,332 --focal 65 --aim 0,38,12 --focus 349 --light cool --ev 0.74
expose camera16 body --eye 41,83,264 --focal 41 --focus 228 --stop 9 --light window --roll 3
expose coffee01 porcelain --eye 62,285,337 --focal 51 --focus 402 --stop 8
expose coffee02 crema --light window --eye 54,296,133 --focal 56 --focus 264 --roll -12
expose coffee03 coffee --eye 128,295,287 --focal 54 --focus 372 --stop 6.3 --pour 5.2,0.338,0.024,0.31
expose coffee04 coffee --light cool --eye -195,276,234 --aim 1,40,4 --focal 49 --focus 382 --ev 0.7 --pour 8.92,0.39,0.0273,0.46
expose coffee05 crema --eye 10,311,3 --focal 51 --focus 248 --stop 10 --light warm --pour 4.85,0.32,0.024,0.48
expose coffee06 coffee --eye 66,393,105 --focal 52 --focus 340 --stop 11 --espresso --ev 0.63
expose coffee07 porcelain --eye 121,278,315 --focal 55 --focus 383 --light studio --ev 0.69 --pour 7.21,0.375,0.027,0.60
expose coffee08 coffee --eye -58,374,136 --focal 55 --focus 342 --stop 9 --roll 12 --pour 6.5,0.315,0.025,0.38
expose coffee09 crema --eye 3,328,52 --focus 270 --focal 52 --stop 6 --roll 16 --light cool --ev 0.84 --pour 5.1,0.41,0.0265,0.36
expose coffee10 porcelain --eye 125,288,363 --focal 49 --focus 413 --stop 6.3 --espresso --roll -7
expose coffee11 coffee --eye 109,383,38 --focal 51 --focus 337 --stop 8 --roll 17 --light warm --pour 9.72,0.341,0.023,0.54
expose coffee12 crema --eye -61,300,165 --focal 54 --focus 289 --light studio --ev 0.78 --stop 11 --pour 6.48,0.42,0.025,0.6
expose coffee13 coffee --eye 54,228,359 --focal 50 --focus 362 --aim 2,38,3 --roll -3 --light window
expose coffee14 crema --eye -77,360,55 --focal 58 --focus 301 --stop 9 --roll 56 --light window --pour 5.98,0.347,0.028,0.36
expose coffee15 porcelain --eye 157,293,209 --focal 48 --focus 349 --roll 4 --light warm --ev 0.52
expose coffee16 coffee --eye 28,413,220 --focal 62 --focus 414 --stop 6.3 --light cool --ev 0.65 --pour 8.42,0.39,0.025,0.56
