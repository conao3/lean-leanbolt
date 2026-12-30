<p align="center"><img src="docs/assets/banner.png" alt="leanbolt: Typed HTTP handlers and OpenAPI for Lean 4" width="880"></p>
<p align="center"><strong>Typed HTTP handlers and OpenAPI for Lean 4</strong></p>
<p align="center"><a href="https://github.com/conao3/lean-leanbolt/releases/latest"><img src="https://img.shields.io/github/v/release/conao3/lean-leanbolt" alt="Latest release"></a> <a href="https://github.com/conao3/lean-leanbolt/actions/workflows/ci.yml"><img src="https://github.com/conao3/lean-leanbolt/actions/workflows/ci.yml/badge.svg?branch=master" alt="CI"></a> <a href="LICENSE"><img src="https://img.shields.io/github/license/conao3/lean-leanbolt" alt="License: Apache-2.0"></a> <a href="lean-toolchain"><img src="https://img.shields.io/badge/Lean-v4.37.1-blue" alt="Lean v4.37.1"></a> <a href="https://github.com/conao3/lean-leanbolt/stargazers"><img src="https://img.shields.io/github/stars/conao3/lean-leanbolt?style=flat" alt="GitHub stars"></a></p>
<p align="center"><a href="#quick-start">Quick start</a> | <a href="#build-your-first-api">First API</a> | <a href="#key-capabilities">Capabilities</a> | <a href="#documentation">Docs</a> | <a href="#development">Development</a> | <a href="#name">Name</a> | <a href="#license">License</a></p>
<h1>leanbolt</h1>

Hand-written JSON decoders, response encoders, and OpenAPI specs drift apart as HTTP services grow. `leanbolt` is built on `Std.Http` and [leandantic](https://github.com/conao3/lean-leandantic) to derive routing, strict request validation, response encoding, and an OpenAPI 3.1.0 specification from one typed Lean 4 function.

## Quick start

Launch the built-in inventory API with Swagger UI (`/docs`), ReDoc (`/redoc`), Scalar (`/scalar`), and `/openapi.json`:

```sh
nix run github:conao3/lean-leanbolt
```

Open http://127.0.0.1:8000/docs, or send a request (`curl -i --json '{"name":"","quantity":0}' http://127.0.0.1:8000/items` returns HTTP `422` listing both violations together).

**Before:** manual decoding hides later errors and leaves OpenAPI in a separate file.

```lean4
def createItem (body : String) : IO (Status × Json) := do
  let fail := fun msg => (Status.unprocessableEntity, Json.mkObj [("detail", .str msg)])
  let .ok json := Json.parse body | return fail "Malformed JSON"
  let .ok name := json.getObjValAs? String "name" | return fail "name must be a string"
  if name.isEmpty then return fail "name must not be empty"
  let .ok quantity := json.getObjValAs? Nat "quantity" | return fail "quantity must be a natural number"
  if quantity == 0 then return fail "quantity must be at least 1"
  return (.created, Json.mkObj [("name", .str name), ("quantity", toJson quantity)])
```

**After:** types carry the validation rules, routing, JSON codecs, and OpenAPI schema.

```lean4
model Item where
  name : String (minLength := 1)
  quantity : Nat (ge := 1)

@[post "/items" 201]
def createItem (item : Item) : IO Item := pure item
```

## Build your first API

Set `lean-toolchain` to `leanprover/lean4:v4.37.1` and add `leanbolt` to `lakefile.toml`:

```toml
[[require]]
name = "leanbolt"
git = "https://github.com/conao3/lean-leanbolt"
rev = "v0.1.0"
```

Save as `Main.lean` and run `lake update && lake build Leanbolt && lake env lean --run Main.lean`:

```lean
import Leanbolt
open Leanbolt
open scoped Leandantic.Syntax

model Item (strict := true, extra := .forbid) where
  name : String (minLength := 1)
  quantity : Nat (ge := 1) := 1

@[post "/items" 201]
def create (item : Item) : IO Item :=
  pure item

@[get "/items/{id}"]
def lookupItem (id : Nat) : ApiM Item := do
  if id != 1 then throw (.notFound "Item not found")
  return { name := ⟨"tea", by decide⟩ }

def app : App := {
  title := "Items"
  routes := routes% [create, lookupItem]
}

def main : IO Unit := app.listen 8000
```

## Key capabilities

- **Compile-time route & parameter binding**: `@[get|post|put|patch|delete]` + `routes%` infer `Path`, `Query`, `Header`, `BearerToken`, and `Body` inputs and reject invalid templates, duplicate bodies, or bodies on `GET`/`DELETE` at compile time.
- **Accumulated `422` diagnostics**: Validates path, query, header, and JSON body together before running the handler, returning all violations in one structured `detail` array.
- **Built-in OpenAPI 3.1.0 & docs UI**: Serves `/openapi.json` alongside Swagger UI, ReDoc, and Scalar (customizable or removable via `App.docs` and `App.openapiPath`).
- **Proved router & body limits**: `Leanbolt/Router.lean` proves literal-over-capture priority (`prioritize_perm`, `fixed_first`), and `Leanbolt/BodyLimit.lean` proves streaming byte-limit checks (`fits_iff`, `split_limit`).

## Documentation

- [Reference guide](docs/reference.md): Request wrappers, `ApiM` errors, `BearerToken` auth, routing/OpenAPI options, operational limits, and proof scope.
- [In-memory demo](Demo/Main.lean), [SQLite + leanquill example](examples/sqlite-inventory), and [in-memory tests](LeanboltTest.lean).

## Development

```sh
nix develop -c make check         # format, build, leankeel, tests, axiom audit, HTTP/OpenAPI & README checks
nix build                         # isolated build of leanbolt-demo + lake test
nix develop -c make audit         # leanassay mutation audit on BodyLimit
nix develop -c make check-sqlite  # build and test examples/sqlite-inventory
```

## Name

`leanbolt` combines **Lean** with **bolt**, reflecting fast HTTP request handling in Lean 4 that bolts routing, strict validation, JSON encoding, and OpenAPI 3.1.0 generation onto a single typed handler function. `leanbolt` is an independent library unaffiliated with the OpenAPI Initiative, SmartBear (Swagger), or the Lean FRO.

## License

[Apache-2.0](LICENSE)
