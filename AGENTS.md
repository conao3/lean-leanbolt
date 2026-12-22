# leanbolt development

Keep the Lean version in `lean-toolchain`, the audit toolchain and the Nix
shell in sync. The public library imports Lean, Std.Http and leandantic.
Keep the demo, tests, Python validators and leanassay out of its dependencies.
When updating leandantic, update Lake, the audit manifest and the flake input
together. The Nix build checks the revision and builds from a local copy.

## Checks

- Run `nix fmt` after editing the flake. Run `nix develop -c make check` before
  committing. CI and the Lefthook pre-commit command use the same target.
  Install Lefthook locally only if compatible with the active hooks.
- Run `nix build` to build and test the demo in isolation. Run `nix run . -- 0`
  for an ephemeral loopback port. The first line is the port number.
- Run `nix develop -c make audit` separately after editing functions or proofs.
  Keep the audit package independent of the ordinary test build.
- If a workflow changes, regenerate and verify its lock with
  `gh actions-lock --no-interactive` and `gh actions-lock --verify`.
- Review intentional OpenAPI changes against the HTTP cases before updating
  `scripts/inventory.openapi.json`. Compile the README example as a separate
  Lake package via `make check`.

## Guarantees and boundaries

- In `Leanbolt/Router.lean`, the sort used by `App.compile` preserves all
  entries and places fully literal paths before paths with captures of the
  same length. Parsing, conflict rejection, binding and dispatch are tested
  separately in `TestMain.lean`.
- `Leanbolt/BodyLimit.lean` proves the remaining-capacity rule and invariance
  under chunk splitting for natural byte counts. Both the stream reader and
  the in-memory handler use that function. The proofs assume accurate byte
  counts. They do not cover transport behavior or JSON parsing.
- `leankeel.toml` applies six checks to the library, demo and tests.
  `scripts/Audit.lean` checks transitive axiom dependencies by library module.
  `audit/Audit/BodyLimit.lean` targets the executable byte-count decision.
  The router sorts entries containing functions and has no generated mutation
  inputs. Its ordering and permutation proofs are checked during the build.
- Test macros across module boundaries. Verify HTTP status codes, validation
  locations and generated schemas against the live demo. Keep route registration
  explicit in `routes%`.
