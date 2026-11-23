#!/bin/bash
# Verifies a signed Neovim against SPEC.md BUND-2:
#   (a) it is signed with the hardened runtime;
#   (b) LuaJIT is on and actually compiles code;
#   (c) a tree-sitter parser compiled on this machine, and not signed with any
#       Developer ID, loads with vim.treesitter.language.add() and parses.
#
# Usage: scripts/verify-bundled-nvim.sh [nvim directory]
#   The directory defaults to the one inside the debug build of the app.
#   Needs `make fetch-fixtures` to have been run.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NVIM_DIR="${1:-$ROOT/DerivedData/Build/Products/Debug/NeoMac.app/Contents/Resources/nvim}"
NVIM="$NVIM_DIR/bin/nvim"
GRAMMAR="$ROOT/Vendor/fixtures/tree-sitter-json"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

[ -x "$NVIM" ] || fail "no Neovim at $NVIM"
[ -f "$GRAMMAR/src/parser.c" ] || fail "run 'make fetch-fixtures' first"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# (a) The hardened runtime.
SIGNATURE="$(codesign -dv "$NVIM" 2>&1)"
echo "$SIGNATURE" | grep -Eq "flags=0x[0-9a-f]+\(.*runtime.*\)" \
  || fail "Neovim is not signed with the hardened runtime"
echo "ok: hardened runtime ($(echo "$SIGNATURE" | grep -o 'flags=[^ ]*'))"

# (b) LuaJIT. jit.status() alone says only that the compiler is switched on; the loop
# and the trace count show it can also allocate and run compiled code.
cat > "$WORK/jit.lua" <<'LUA'
local traces = 0
jit.attach(function(what) if what == "stop" then traces = traces + 1 end end, "trace")
local sum = 0
for i = 1, 2000000 do sum = sum + i % 7 end
io.stdout:write(tostring(jit.status()), " ", traces)
LUA
JIT="$("$NVIM" --headless --clean -n -l "$WORK/jit.lua" 2>&1)" || fail "LuaJIT check crashed: $JIT"
STATUS="${JIT%% *}"
TRACES="${JIT##* }"
[ "$STATUS" = "true" ] || fail "jit.status() is $STATUS"
[ "$TRACES" -gt 0 ] 2>/dev/null || fail "LuaJIT compiled no traces ($JIT)"
echo "ok: jit.status() is true and $TRACES traces were compiled"

# (c) A parser compiled here.
cc -arch arm64 -shared -fPIC -O1 -I "$GRAMMAR/src" -o "$WORK/json.so" "$GRAMMAR/src/parser.c"
PARSER_SIGNATURE="$(codesign -dv "$WORK/json.so" 2>&1 || true)"
if echo "$PARSER_SIGNATURE" | grep -q "Authority=Developer ID"; then
  fail "the test parser is signed with a Developer ID; the check would prove nothing"
fi
if echo "$PARSER_SIGNATURE" | grep -Eq "TeamIdentifier=[A-Z0-9]{10}"; then
  fail "the test parser has a team identifier; the check would prove nothing"
fi

cat > "$WORK/parser.lua" <<'LUA'
local path = assert(os.getenv("NEOMAC_TEST_PARSER"))
local ok, err = pcall(vim.treesitter.language.add, "json", { path = path })
if not ok then
  io.stderr:write("language.add failed: ", tostring(err), "\n")
  os.exit(1)
end
local parser = vim.treesitter.get_string_parser('{"a": 1}', "json")
local root = parser:parse()[1]:root()
io.stdout:write(root:type())
os.exit(root:type() == "document" and 0 or 1)
LUA
ROOT_TYPE="$(NEOMAC_TEST_PARSER="$WORK/json.so" "$NVIM" --headless --clean -n -l "$WORK/parser.lua" 2>&1)" \
  || fail "the locally compiled parser did not load: $ROOT_TYPE"
[ "$ROOT_TYPE" = "document" ] || fail "unexpected parse result: $ROOT_TYPE"
echo "ok: a locally compiled, unsigned tree-sitter parser loads and parses"
echo "PASS: $NVIM"
