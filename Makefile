.PHONY: check
check: check-stack check-toolchain check-version format-check keel test
	lake env lean -DwarningAsError=true scripts/Audit.lean
	python3 scripts/check_http.py
	bash scripts/check_readme.sh

.PHONY: build
build:
	lake build --wfail Leanbolt leanbolt-demo leanbolt-test

.PHONY: test
test:
	lake test

.PHONY: format-check
format-check:
	treefmt --ci

.PHONY: keel
keel: build
	leankeel --output text source check-source --config leankeel.toml --paths Leanbolt.lean Leanbolt Demo/Main.lean LeanboltTest.lean

.PHONY: audit
audit:
	lake -d audit build --wfail

.PHONY: check-sqlite
check-sqlite:
	lake -d examples/sqlite-inventory build --wfail
	LEANBOLT_DB_PATH= LEANBOLT_DEMO=examples/sqlite-inventory/.lake/build/bin/leanbolt-sqlite-demo \
		python3 scripts/check_http.py

.PHONY: check-version
check-version:
	version="$$(sed -n 's/^version = "\(.*\)"$$/\1/p' lakefile.toml)" && \
		readme="$$(grep -A 1 -Fx 'git = "https://github.com/conao3/lean-leanbolt"' README.md | sed -n 's/^rev = "\(.*\)"$$/\1/p')" && \
		test -n "$$version" && \
		test "$$readme" = "v$$version" && \
		{ test "$${GITHUB_REF_TYPE:-}" != tag || test "$$GITHUB_REF_NAME" = "v$$version"; }

.PHONY: check-toolchain
check-toolchain:
	expected="$$(sed 's|^leanprover/lean4:v||' lean-toolchain)" && \
		actual="$$(lean --version | sed -n 's/^Lean (version \([^,)]*\).*/\1/p' | head -n 1)" && \
		test "$$actual" = "$$expected"

.PHONY: check-stack
check-stack:
	git ls-files --error-unmatch AGENTS.md README.md LICENSE flake.nix flake.lock \
		lakefile.toml lake-manifest.json lean-toolchain leankeel.toml lefthook.yml \
		audit/lakefile.toml audit/lake-manifest.json audit/lean-toolchain \
		examples/sqlite-inventory/lakefile.toml examples/sqlite-inventory/lake-manifest.json \
		examples/sqlite-inventory/lean-toolchain examples/sqlite-inventory/Main.lean \
		.github/workflows/ci.yml .github/workflows/actions.lock >/dev/null
	cmp lean-toolchain audit/lean-toolchain
	cmp lean-toolchain examples/sqlite-inventory/lean-toolchain
