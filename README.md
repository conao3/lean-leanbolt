<p align="center">
  <img src="docs/assets/banner.png" alt="leanbolt" width="880">
</p>

<h1 align="center">leanbolt</h1>

<p align="center"><strong>Typed HTTP handlers and OpenAPI for Lean 4</strong></p>

<p align="center">
  <a href="https://github.com/conao3/lean-leanbolt/actions/workflows/ci.yml"><img src="https://github.com/conao3/lean-leanbolt/actions/workflows/ci.yml/badge.svg?branch=master" alt="CI"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-Apache--2.0-blue" alt="Apache 2.0"></a>
  <a href="lean-toolchain"><img src="https://img.shields.io/badge/Lean-v4.35.0-blue" alt="Lean 4.35.0"></a>
</p>

<p align="center">
  <a href="#try-the-demo">Try the demo</a> |
  <a href="#build-your-first-api">Build your first API</a> |
  <a href="#request-mapping">Request mapping</a> |
  <a href="#routing-and-limits">Routing and limits</a> |
  <a href="#development">Development</a>
</p>

Hand-written JSON decoders, response encoders, and OpenAPI files drift apart as
HTTP services grow. `leanbolt` is a JSON HTTP API library for Lean 4 built on
`Std.Http` and [leandantic](https://github.com/conao3/lean-leandantic). You
annotate ordinary Lean functions with an HTTP method and path, then register the
functions you want to serve with `routes%`. The same `leandantic` models
validate incoming requests, check serialized responses, and generate the OpenAPI
3.1.0 document served at `/openapi.json`, with Swagger UI at `/docs`, ReDoc at
`/redoc`, and Scalar at `/scalar`.

## Try the demo

This repository includes a runnable inventory API in [Main.lean](Main.lean)
that stores items in memory behind a `Std.Mutex`. It is a full demo server,
separate from the minimal library setup shown in the next section. A SQLite-backed
variant of the exact same Inventory API using
[leanquill](https://github.com/conao3/lean-leanquill) lives in the standalone
example package [examples/sqlite-inventory](examples/sqlite-inventory) (set
`LEANBOLT_DB_PATH` to persist to a file instead of `:memory:`).

Run the demo directly with Nix (or `nix run .` from a local checkout).

```sh
nix run github:conao3/lean-leanbolt
```

With Lean 4.35.0, Lake, and a C compiler installed locally, run
`lake exe leanbolt-demo` instead. The server prints its listening port on the
first line and binds to `127.0.0.1`. Pass a port number in `0-65535` as the
first argument to override the default of `8000`, pass `0` to pick an ephemeral
port, or pass `--help` (`-h`) to print usage. State stays in memory until you
stop the process.

Send a few requests to create an item, read it back, filter by query string,
and fetch the generated OpenAPI document (`--json` requires curl 7.82 or newer).

```sh
curl -i --json '{"name":"green tea"}' http://127.0.0.1:8000/items
curl http://127.0.0.1:8000/items/1
curl 'http://127.0.0.1:8000/items?q=tea'
curl http://127.0.0.1:8000/openapi.json
```

On a fresh server, the `POST /items` call returns HTTP `201` with
`{"id":1,"name":"green tea","quantity":1}`, filling in the default quantity of
`1`. `GET /items/1` returns HTTP `200` with the same JSON object, and
`GET /items?q=tea` returns HTTP `200` with
`[{"id":1,"name":"green tea","quantity":1}]`. `GET /openapi.json` returns the
OpenAPI 3.1.0 specification matching
[scripts/inventory.openapi.json](scripts/inventory.openapi.json). Open http://127.0.0.1:8000/docs, http://127.0.0.1:8000/redoc, or
http://127.0.0.1:8000/scalar in a browser to read the same document as a web
page.

Next, send a request that violates two `leandantic` field constraints at once.

```sh
curl -i --json '{"name":"","quantity":0}' http://127.0.0.1:8000/items
```

This request returns HTTP `422` with a JSON `detail` array containing one entry
for each violation. Every entry has `loc`, `code`, and `msg` fields, so this
response reports both `["body","name"]` and `["body","quantity"]` together, and
the `create` handler never executes. Asking for a missing ID such as
`GET /items/999` returns HTTP `404` with `{"detail":"Item not found"}`, while a
non-numeric path segment such as `GET /items/abc` returns HTTP `422` with `loc`
set to `["path","id"]`.

## Build your first API

To use `leanbolt` in your own project, set your `lean-toolchain` file to
`leanprover/lean4:v4.35.0` and add the dependency below to `lakefile.toml`.

```toml
[[require]]
name = "leanbolt"
git = "https://github.com/conao3/lean-leanbolt"
rev = "v0.1.0"
```

Stop the inventory demo to free port `8000`. Save this minimal server as
`Main.lean`. Run `lake update`, `lake build Leanbolt`, and then
`lake env lean --run Main.lean`.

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

This server echoes the validated item on POST. It stores nothing. A GET for ID
`1` always returns the fixed item below.

- `model Item (strict := true, extra := .forbid)` comes from `leandantic` via
  `open scoped Leandantic.Syntax`. It defines a Lean structure whose `name`
  field has at least one character and whose `quantity` field is at least `1`
  with a default of `1`. The same declaration supplies strict JSON decoding,
  rejects unknown keys, and generates the JSON Schema for OpenAPI.
- `@[post "/items" 201]` marks `create` as a `POST` handler returning HTTP
  `201`. Because `Item` is a `leandantic` model, `routes%` decodes and
  validates the JSON request body before calling `create`.
- `@[get "/items/{id}"]` marks `lookupItem` as a `GET` handler. Because the
  parameter name `id` matches `{id}`, `routes%` extracts it as a `Nat` path
  parameter. Returning `ApiM Item` lets the function report HTTP `404` with
  `throw (.notFound "Item not found")` and otherwise return
  `{"name":"tea","quantity":1}`. Because both handlers remain plain Lean
  functions, you can also call `lookupItem 1` directly in Lean.
- `routes% [create, lookupItem]` builds the route list at compile time, and
  `app.listen 8000` compiles the app, listens on `127.0.0.1` port `8000`, and
  serves `/openapi.json`, `/docs`, `/redoc`, and `/scalar` automatically.

## Request mapping

After applying any shared state argument passed to `routes%`, `leanbolt` maps
the remaining explicit, non-dependent parameters to HTTP inputs in the
following order.

1. An explicit wrapper (`Path`, `Query`, `Header`, or `Body`) is used as
   written.
2. A parameter whose name matches a `{placeholder}` in the route template
   becomes a `Path` parameter.
3. A scalar, an `Option` of a scalar, or a `List` of scalars becomes a `Query`
   parameter using the Lean argument name as the query key.
4. A `leandantic` model becomes the JSON `Body`. Each handler accepts at most
   one body, and `GET` and `DELETE` reject bodies during compilation.

Escaped Lean identifiers such as `(«type» : String)` strip the guillemets when
matching `{type}` or naming a query key. Unnamed parameters such as `(_ : Nat)`
must either be named or wrapped explicitly in `Path`, `Query`, `Header`, or
`Body`. Renaming an inferred query parameter changes the public query string
key; use `(keyword : Query "q" String)` and read `keyword.val` when you want a
separate Lean variable name.

| Wrapper | Source and behavior |
|---|---|
| `Path "id" Nat` | Required non-empty segment matching `{id}`. Path segments are percent-decoded once. Decoded strings reject NUL bytes (`%00`) with HTTP `400`, while characters such as `/` (from `%2F`) or `..` remain possible; validate path strings before using them in filesystem paths or downstream URLs. |
| `Query "q" (Option String)` | Optional query parameter. Missing produces `none`, and an empty value such as `?q=` produces `some ""`. For non-string scalars such as `Option Nat`, `?n=` attempts to decode `""` and returns HTTP `422`. |
| `Query "tag" (List String)` | Repeated query keys in order. Missing produces `[]`, and an invalid item at index `i` reports `["query", "tag", i]` in `loc`. |
| `Header "X-Active" Bool` | Case-insensitive header lookup. Emits lowercase `"x-active"` in OpenAPI and preserves the declared `"X-Active"` name in HTTP `422` `loc` entries. |
| `Body Item` | Required UTF-8 JSON body with a single `Content-Type` of `application/json` (optional `charset=utf-8`), up to 1 MiB. Accepts any type with `Leandantic.DefaultCodec`, including collections such as `Body (List Nat)`. |

Path, query, and header scalars support `String`, `Nat`, `Int`, and `Bool`.
`Bool` accepts lowercase `"true"` or `"false"`, and `Nat` and `Int` accept
base-10 integer strings up to 4,096 digits. Use `Option` for optional query and
header parameters. Duplicate values for a scalar query or header parameter
return HTTP `422`, and unknown query keys are ignored.

Handlers return `IO α` or `ApiM α` for any type `α` with a
`Leandantic.DefaultCodec`. Supplying an unsupported input or return type fails
at compile time with `Cannot infer HTTP input` in `routes%` or a `failed to
synthesize` `Handler` instance error on plain route functions. `ApiM` is
`ExceptT ApiError IO` and lets you `throw` `.badRequest` (`400`), `.forbidden`
(`403`), `.notFound` (`404`), or `.conflict` (`409`), each returning a JSON
object with a string `detail` field. Success defaults to HTTP `200`, and `POST`
also accepts `201` or `202`.

All request inputs are validated before the handler runs, and all errors across
path, query, header, and body are returned together in one HTTP `422` response.
Malformed JSON, duplicate JSON object keys, JSON nesting beyond 128 levels, and
decimal exponents larger than 400 also return `422`. Before sending a response,
`leanbolt` encodes the returned value and checks it with strict decoding.
Uncaught `IO` exceptions and invalid response values return HTTP `500` with
`{"detail":"Internal server error"}` so internal error messages stay private.

## Routing and limits

### Explicit registration and shared state

Importing a module that contains decorated handlers never adds routes to an
app. Every endpoint must be listed explicitly in `routes%` or constructed as a
`Route` value.

To share state across handlers, make the state value the first parameter of
each function and pass it once to `routes%`, as [Main.lean](Main.lean) does
with `routes% store [create, findItem, listItems]`. This lets multiple apps
share handlers selectively, such as exposing a read-only server with
`routes% store [findItem, listItems]`. Concatenate route lists with `++` when
combining groups that take different state values or no state at all.

The plain functions `get`, `post`, `put`, `patch`, and `delete` also return
`Route` values and accept explicit `Path`, `Query`, `Header`, and `Body`
wrappers. Use them when route paths are built dynamically or when you prefer
plain values over attributes.

### API documentation pages

The `docs` field of `App` lists the documentation pages to serve, and
`openapiPath` sets where the OpenAPI document lives. The defaults are
`[.swagger, .redoc, .scalar]` and `some "/openapi.json"`.

| Setting | Result |
|---|---|
| `docs := [.scalar "/api-docs"]` | Only Scalar, at `/api-docs` |
| `docs := [.custom "/docs" render]` | Your own page, where `render : String → String → String` takes the title and the OpenAPI path and returns HTML |
| `docs := []` | `/openapi.json` without documentation pages |
| `openapiPath := some "/spec.json"` | The document at `/spec.json`, which every page then loads |
| `openapiPath := none` with `docs := []` | Neither the document nor any page |

The three built-in pages load their scripts from jsDelivr, so the browser needs
internet access. Versions are pinned with integrity hashes: Swagger UI 5.36.0,
ReDoc 3.4.2, and Scalar 1.89.0. ReDoc also loads its logo from `cdn.redoc.ly`.
Built-in pages escape the title and path. A custom renderer receives both
unescaped and must escape them itself.

### Validation, startup checks, and testing

Supported endpoint attributes are `@[get "/path"]`, `@[post "/path"]`,
`@[put "/path"]`, `@[patch "/path"]`, and `@[delete "/path"]`, with an optional
`200`, `201`, or `202` status on `post`. Each declaration accepts at most one
HTTP attribute. `routes%` checks missing or unexpected path arguments,
duplicate bodies, and bodies on `GET` or `DELETE` during compilation.

`App.compile` validates methods, status codes, path templates, duplicate
inputs, and conflicting routes, returning `Except String CompiledApp`. Both
`App.serve` and `App.listen` run `App.compile` before opening a socket and
throw an `IO` error if validation fails; call `app.compile` directly when you
want to inspect errors or test in memory. `App.compile` reserves
`openapiPath` and every `docs` path for all methods, so a user route on
`/docs` fails until you move or remove that page. These paths must be distinct
and cannot contain placeholders, and `docs` must be empty when `openapiPath` is
`none`. It also rejects invalid or reserved header names (`content-type`,
`authorization`, and `accept`), and sorts routes so literal paths take priority
over capture paths of the same length. Because `Header "Authorization"` is
reserved, handle authentication at a reverse proxy or use a custom application
header. Placeholders must span whole path segments, and literal segments cannot
be `.` or `..`.

At dispatch time, `leanbolt` returns consistent JSON errors for protocol and
routing failures:

- HTTP `400`: non-absolute request targets, invalid percent-encoding, decoded
  NUL bytes (`%00`) in path segments or query parameters, or invalid UTF-8
  bytes on routes that take a `Body` (routes without a `Body` do not decode
  request body bytes as UTF-8).
- HTTP `404`: unregistered paths, trailing slashes such as `/items/` when
  `/items` is registered, and empty path segments such as `//items`.
- HTTP `405`: when a path matches one or more templates for other HTTP methods
  (including non-`GET` requests to `/openapi.json` and the docs pages),
  `leanbolt` checks all matching templates from most specific to least specific
  before rejecting and includes an `Allow` header listing every supported method. `HEAD` and
  `OPTIONS` are not dispatched automatically and return `405` on matched paths
  or `404` otherwise.
- `/openapi.json` and the docs pages are matched before user routes, so
  `GET /openapi.json` or `GET /docs` (and `405` with `Allow: GET` for other
  methods) takes precedence over a single-segment capture route such as
  `/{slug}`.

On a compiled app, use `.openapi` and `.handle` to test routing, validation,
and JSON responses without opening a socket. See [TestMain.lean](TestMain.lean)
for examples covering both attributed handlers and plain route functions.

### Operational limits

- `App.listen` and `App.serve` run on Lean's `Std.Http` stack and default to
  `127.0.0.1` port `8000`.
- Request bodies are buffered in memory in linear time up to 1 MiB
  (`maxBodyBytes`). Payloads above 1 MiB return HTTP `413` with JSON
  `{"detail":"Request body too large"}`, and the underlying `Std.Http` server
  caps per-request body and chunk buffering right above that threshold.
- On routes expecting a `Body`, `Content-Type` must appear once with media type
  `application/json`; missing or duplicate `Content-Type` headers, other media
  types, or a `charset` parameter other than `utf-8` return HTTP `415`.
- Handlers execute on the `Std.Http` worker threads, so blocking operations
  should stay short.
- Place a reverse proxy in front of `leanbolt` for TLS termination and public
  internet traffic.
- Body and response codecs use strict decoding. Add `extra := .forbid` on
  models to reject unknown fields. OpenAPI JSON Schema captures structural
  rules, while cross-field checks such as `leandantic` `where` clauses and
  strict numeric checks such as distinguishing integers from `1.0` still rely
  on runtime validation.
- Cross-field `leandantic` `where` constraints are enforced on both requests
  (`422`) and responses (`500`), while `Body` arguments receive the model type
  itself rather than `T.Checked`.
- `HEAD` and `OPTIONS` requests return HTTP `405` and no CORS headers are
  emitted.
- Handlers must return a JSON-encodable value; `IO Unit` and HTTP `204`
  responses are not supported.
- Generated `/openapi.json` documents inline all schemas without `components`,
  `$ref`, or `operationId`.

## Development

Run the full check suite, the isolated Nix build, and the separate mutation
audit from the repository root.

```sh
nix develop -c make check
nix build
nix develop -c make audit
```

- `nix develop -c make check` verifies Git-tracked stack files and `lean
  --version` alignment with `lean-toolchain`, runs `treefmt --ci`, builds
  `Leanbolt`, `leanbolt-demo`, and
  `leanbolt_test` with warnings as errors, checks source rules with
  [leankeel.toml](leankeel.toml), runs `lake test`, audits library axioms with
  [scripts/Audit.lean](scripts/Audit.lean), runs the live HTTP and OpenAPI
  tests in [scripts/check_http.py](scripts/check_http.py), and compiles this
  README's example as a separate Lake package via
  [scripts/check_readme.sh](scripts/check_readme.sh).
- `nix build` builds `leanbolt-demo` and runs `lake test` in isolation using
  the pinned `leandantic` source from [flake.nix](flake.nix).
- `nix develop -c make audit` builds the standalone [audit](audit) package,
  which runs `leanassay` against `exceedsLimit` in
  [audit/Audit/BodyLimit.lean](audit/Audit/BodyLimit.lean).

### Proof scope and test coverage

- In [Leanbolt/Router.lean](Leanbolt/Router.lean), Lean checks that the route
  sort used by `App.compile` preserves every entry (`prioritize_perm`) and
  places fully literal paths ahead of paths with captures of the same length
  (`fixed_first`). Template parsing, conflict rejection, parameter binding,
  method fallback, and dispatch are tested in [TestMain.lean](TestMain.lean).
- In [Leanbolt/BodyLimit.lean](Leanbolt/BodyLimit.lean), Lean proves for
  natural byte counts that `exceedsLimit` returns `false` if and only if
  the chunk fits within the remaining capacity (`fits_iff`) and that splitting a chunk
  preserves the decision (`split_limit`). Both the stream reader in
  [Leanbolt/Server.lean](Leanbolt/Server.lean) and `CompiledApp.handle` in
  [Leanbolt/Router.lean](Leanbolt/Router.lean) call `exceedsLimit`. These
  proofs assume accurate byte counts and leave network transport and JSON
  parsing outside their scope.
- [leankeel.toml](leankeel.toml) denies `sorry`, custom or non-standard axioms,
  `unsafe`, `extern`, and `@[implemented_by]` across the library, demo, and
  tests. [scripts/Audit.lean](scripts/Audit.lean) checks that every declaration
  in `Leanbolt` depends only on `propext`, `Classical.choice`, and
  `Quot.sound`.
- [scripts/check_http.py](scripts/check_http.py) uses `jsonschema` and
  `openapi-spec-validator` from the Nix shell to launch `leanbolt-demo` on a
  free loopback port, verify `/openapi.json` against OpenAPI 3.1 and
  [scripts/inventory.openapi.json](scripts/inventory.openapi.json), and check
  live HTTP requests and responses against the generated schemas.
- Run `bash scripts/check_readme.sh` directly to check that the `toml` and
  `lean` code blocks above compile in a fresh Lake project and can be imported
  from another module.

## License

[Apache-2.0](LICENSE)
