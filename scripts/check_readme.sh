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
lake env lean -DwarningAsError=true Main.lean
