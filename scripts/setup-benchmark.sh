#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
sh scripts/setup-pob.sh
checkout=.cache/pob-0.6.0
if [ ! -e "$checkout" ]; then
  git clone --depth 1 --branch v0.6.0 https://github.com/PathOfBuildingCommunity/PathOfBuilding-PoE2.git "$checkout"
fi
expected=$(bun -p "(await Bun.file('benchmarks/early-maps/reference.json').json()).pobRevision")
test "$(git -C "$checkout" rev-parse HEAD)" = "$expected" || {
  echo "Archived PoB checkout does not match the reference revision in benchmarks/early-maps/reference.json" >&2
  exit 1
}
bun src/benchmark-source.js
