# leanbolt development

Keep the Lean version in `lean-toolchain`, `audit/lean-toolchain`,
`examples/sqlite-inventory/lean-toolchain` and the Nix
shell in sync (`make check-toolchain` verifies `lean --version` against
`lean-toolchain`). The public library imports only Lean, `Std.Http` and
`leandantic`. Keep sibling libraries such as `leanpact`, `leancent` and
`leanquill`, as well as the demos, tests, Python validators and `leanassay`,
out of its dependencies.
When updating `leandantic`, update Lake, the audit manifest and the flake input
together. The Nix build checks the revision and builds from a local copy.

## Repository layout

- `Leanbolt.lean` and `Leanbolt/` (`BodyLimit.lean`, `Docs.lean`,
  `Handler.lean`, `OpenAPI.lean`, `Router.lean`, `Server.lean`,
  `Decorators.lean`): public library modules. `App` and `Route` live in
  `Leanbolt/Handler.lean`.
- `Demo/Main.lean`: runnable inventory demo executable (`leanbolt-demo`).
- `LeanboltTest.lean`: test driver (`leanbolt-test`) for unit, in-memory handler
  and live socket tests.
- `audit/`: separate Lake package running `leanassay` mutation checks against
  `Leanbolt.exceedsLimit`.
- `examples/sqlite-inventory/`: standalone Lake package implementing the same
  Inventory API contract backed by `leanquill` (`LeanquillSqlite`) instead of
  the in-memory `Std.Mutex (Array Item)`. Keeps `leanquill` isolated from the
  public `Leanbolt` package.
- `scripts/`: `Audit.lean` (transitive axiom audit), `check_http.py` (live HTTP
  and OpenAPI 3.1 contract checks against `scripts/inventory.openapi.json`;
  accepts `LEANBOLT_DEMO` to test `examples/sqlite-inventory`),
  and `check_readme.sh` (extracts the single `toml` and single `lean` fenced
  code blocks from `README.md` into an isolated consumer Lake project).

## Checks

- Run `nix fmt` after editing the flake. Run `nix develop -c make check` before
  committing. CI and the Lefthook pre-commit command use the same target.
  Install Lefthook locally only if compatible with the active hooks.
- Run `nix build` to build and test the demo in isolation. Run `nix run . -- 0`
  for an ephemeral loopback port (`leanbolt-demo --help` prints usage). The
  first stdout line on normal startup is the listening port number. The URL for
  people goes to stderr.
- Run `nix develop -c make audit` separately after editing functions or proofs.
  Keep the audit package independent of the ordinary test build.
- Run `nix develop -c make check-sqlite` separately after editing the library,
  `scripts/check_http.py`, `scripts/inventory.openapi.json` or
  `examples/sqlite-inventory`. It builds the example and runs the HTTP and
  OpenAPI contract checks against it. CI runs it too.
- For a release, set `version` in `lakefile.toml` and `rev` in the `README.md`
  `toml` block together, then tag that commit `v<version>`. `make check-version`,
  part of `make check`, compares the two, and also the tag name in CI runs for
  `v*` tags.
- If a workflow changes, regenerate and verify its lock with
  `gh actions-lock --no-interactive` and `gh actions-lock --verify`.
- `Leanbolt/Docs.lean` pins each docs CDN file by exact version and SRI hash.
  When changing one, update both, then open `/docs`, `/redoc` and `/scalar` of
  the live demo in a browser. `make check` does not load the CDN files.
- Review intentional OpenAPI changes against the HTTP cases before updating
  `scripts/inventory.openapi.json`. Keep exactly one `toml` and one `lean`
  fenced code block in `README.md` so `scripts/check_readme.sh` compiles the
  documented consumer setup.

## Guarantees and boundaries

- In `Leanbolt/Router.lean`, the sort used by `App.compile` preserves all
  entries and places fully literal paths before paths with captures of the
  same length. Parsing, conflict rejection, binding, method fallback across
  matching templates and dispatch are tested in `LeanboltTest.lean`.
- `Leanbolt/BodyLimit.lean` proves the remaining-capacity rule and invariance
  under chunk splitting for natural byte counts. Both the stream reader and
  the in-memory handler use `exceedsLimit` with `App.maxBodyBytes`. The proofs assume accurate byte
  counts. They do not cover transport behavior or JSON parsing.
- `CompiledApp.dispatch` decides `401`, `404`, `405` and `415` from the request
  head. Keep body reads behind its `withBody` result.
- `Respond` skips response validation only through a `Codec.LawfulStrict`
  instance. The `#guard` checks in `LeanboltTest.lean` pin which types skip it.
- `leankeel.toml` applies six checks to the library, demo and tests.
  `scripts/Audit.lean` checks transitive axiom dependencies by library module.
  `audit/Audit/BodyLimit.lean` targets the executable byte-count decision.
  The router sorts entries containing functions and has no generated mutation
  inputs. Its ordering and permutation proofs are checked during the build.
- Test macros across module boundaries. Verify HTTP status codes, validation
  locations and generated schemas against the live demo. Keep route registration
  explicit in `routes%`.
