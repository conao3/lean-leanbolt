#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/lean-leanbolt"
cp -R Leanbolt Leanbolt.lean lean-toolchain lakefile.toml lake-manifest.json "$work/lean-leanbolt/"
mkdir "$work/consumer"
cp lean-toolchain "$work/consumer/"
python3 - README.md "$work/consumer/lakefile.toml" "$work/consumer/Main.lean" <<'PY'
from pathlib import Path
import re
import sys

readme_path, toml_out, lean_out = map(Path, sys.argv[1:4])
blocks = {"toml": [], "lean": []}
open_fence = re.compile(r"^```([A-Za-z0-9_-]*)[ \t]*$")
close_fence = re.compile(r"^```[ \t]*$")

current_lang = None
current_lines = []
for lineno, line in enumerate(readme_path.read_text().splitlines(), 1):
    if current_lang is None:
        m = open_fence.match(line)
        if m:
            current_lang = m.group(1)
            current_lines = []
    elif close_fence.match(line):
        if current_lang in blocks:
            blocks[current_lang].append("\n".join(current_lines).strip("\n"))
        current_lang = None
        current_lines = []
    else:
        current_lines.append(line)

if current_lang is not None:
    raise SystemExit(f"Unclosed '{current_lang}' code fence in {readme_path}")

for lang in ("toml", "lean"):
    found = blocks[lang]
    if len(found) != 1:
        raise SystemExit(f"Expected exactly 1 ```{lang} block in {readme_path}, found {len(found)}")
    if not found[0].strip():
        raise SystemExit(f"Extracted ```{lang} block in {readme_path} is empty")

toml_src = blocks["toml"][0]
rewritten = re.sub(
    r'git\s*=\s*"https://github\.com/conao3/lean-leanbolt"\nrev\s*=\s*"[^"]+"',
    'path = "../lean-leanbolt"',
    toml_src,
)
if rewritten == toml_src and 'path = "../lean-leanbolt"' not in toml_src:
    raise SystemExit("Expected leanbolt git/rev or local path require in README toml block")

toml_out.write_text('name = "consumer"\n' + rewritten + "\n")
lean_out.write_text(blocks["lean"][0] + "\n")
PY
cd "$work/consumer"
lake update
lake build --wfail Leanbolt
lake env lean -DwarningAsError=true -o Main.olean Main.lean
cat > Consumer.lean <<'EOF2'
import Main
open Leanbolt

def imported : App := { routes := routes% [lookupItem, create] }

#eval show IO Unit from do
  let api ← IO.ofExcept imported.compile
  let result ← api.handle { method := .get, version := .v11, uri := .originForm! "/items/1" }
  let expected ← IO.ofExcept (Lean.Json.parse r#"{"name":"tea","quantity":1}"#)
  unless result.status == .ok && result.json == expected do
    throw (IO.userError "Imported GET route failed")
  let missing ← api.handle { method := .get, version := .v11, uri := .originForm! "/items/2" }
  unless missing.status == .notFound do
    throw (IO.userError "Imported 404 route failed")
  let created ← api.handle {
    method := .post
    version := .v11
    uri := .originForm! "/items"
    headers := Std.Http.Headers.empty.insert! "Content-Type" "application/json"
  } r#"{"name":"matcha","quantity":2}"#.toUTF8
  let expectedCreated ← IO.ofExcept (Lean.Json.parse r#"{"name":"matcha","quantity":2}"#)
  unless created.status == .created && created.json == expectedCreated do
    throw (IO.userError "Imported POST route failed")
EOF2
LEAN_PATH=. lake env lean -DwarningAsError=true Consumer.lean
