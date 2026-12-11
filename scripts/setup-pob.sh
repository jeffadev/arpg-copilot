#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
git submodule update --init --depth 1 -- vendor/pob

# Headless PoB loads lua-utf8, the same native module as upstream's test image.
root=$(pwd)
mkdir -p .cache/lua
export LUA_CPATH="$root/.cache/lua/?.so;${LUA_CPATH:-;}"
if luajit -e 'require("lua-utf8")' 2>/dev/null; then
  exit 0
fi
command -v luajit >/dev/null || { echo "Install LuaJIT before running setup:pob." >&2; exit 1; }
pkg-config --exists luajit || { echo "Install pkg-config and the LuaJIT development headers." >&2; exit 1; }
work=$(mktemp -d "$root/.cache/utf8.XXXXXX")
trap 'rm -rf "$work"' EXIT
source_url=https://raw.githubusercontent.com/starwing/luautf8/1bb70d45208d4033dcc75efee968be70534dd3ab
for file in lutf8lib.c unidata.h; do
  curl --fail --silent --show-error --location --retry 2 "$source_url/$file" -o "$work/$file"
done
case "$(uname -s)" in
  Darwin) link_flags="-bundle -undefined dynamic_lookup" ;;
  *) link_flags="-shared" ;;
esac
# pkg-config and link_flags supply individual compiler arguments.
"${CC:-cc}" -O2 -fPIC $link_flags $(pkg-config --cflags luajit) "$work/lutf8lib.c" -o "$work/lua-utf8.so"
mv "$work/lua-utf8.so" .cache/lua/
luajit -e 'require("lua-utf8")'
