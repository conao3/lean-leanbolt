#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/lean-leanbolt"
cp -R Leanbolt Leanbolt.lean lean-toolchain lakefile.toml lake-manifest.json "$work/lean-leanbolt/"
mkdir "$work/consumer"
cp lean-toolchain "$work/consumer/"
{
  echo 'name = "consumer"'
  sed -n '/^```toml$/,/^```$/p' README.md | sed '1d;$d'
} > "$work/consumer/lakefile.toml"
sed -n '/^```lean$/,/^```$/p' README.md | sed '1d;$d' > "$work/consumer/Main.lean"
cd "$work/consumer"
lake update
lake build --wfail Leanbolt
lake env lean -DwarningAsError=true -o Main.olean Main.lean
cat > Consumer.lean <<'EOF'
import Main
open Leanbolt

def imported : App := { routes := routes% [lookupItem, create] }

#eval show IO Unit from do
  let api ← IO.ofExcept imported.compile
  let result ← api.handle { method := .get, version := .v11, uri := .originForm! "/items/1" }
  let expected ← IO.ofExcept (Lean.Json.parse r#"{"name":"tea","quantity":1}"#)
  unless result.status == .ok && result.json == expected do
    throw (IO.userError "Imported route failed")
EOF
LEAN_PATH=. lake env lean -DwarningAsError=true Consumer.lean
