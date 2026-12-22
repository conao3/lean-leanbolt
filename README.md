# leanbolt

Build JSON APIs in Lean 4. Put the HTTP method and path above a function,
then choose which functions to serve with `routes%`. The same
[leandantic](https://github.com/conao3/lean-leandantic) codecs validate
requests and supply the schemas in the OpenAPI 3.1 document.

## Run the inventory example

Use Lean 4.35.0 with Lake and a C compiler, or enter the development shell
with `nix develop`. From this directory, run `lake exe leanbolt-demo`.
The server prints its port and listens on 127.0.0.1. Pass a port number as the
first argument to override the default of 8000. The example keeps items in
memory until you stop it.

```sh
curl -i --json '{"name":"green tea"}' http://127.0.0.1:8000/items
curl http://127.0.0.1:8000/items/1
curl 'http://127.0.0.1:8000/items?q=tea'
curl http://127.0.0.1:8000/openapi.json
```

The first request returns HTTP 201 and `{"id":1,"name":"green tea","quantity":1}`.
Try an empty name and a quantity of zero to see both errors in one response.

```sh
curl -i --json '{"name":"","quantity":0}' http://127.0.0.1:8000/items
```

## Write a handler

In a sibling Lake project, set `lean-toolchain` to `leanprover/lean4:v4.35.0`
and add this dependency to `lakefile.toml`.

```toml
[[require]]
name = "leanbolt"
path = "../lean-leanbolt"
```

Save this as `Main.lean`. Run `lake update`, `lake build Leanbolt`, then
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

This example echoes validated input and serves a fixed item. You can call
`lookupItem 1` directly in Lean.

## Share state and select routes

In the demo’s [Main.lean](Main.lean), each handler takes a store as its first argument.
`routes% store [create, findItem, listItems]` passes that value to each
function. A read-only app can use `routes% store [findItem, listItems]`.
Importing a module never adds routes to an app.

Use `routes% [handler]` for functions without a store. You can concatenate
route lists with `++` to combine groups with different dependencies.
The ordinary functions `get`, `post`, `put`, `patch`, and `delete` also return
routes. Use them with explicit input wrappers to choose a path at runtime.

## How arguments map to requests

After applying the store, `routes%` examines the remaining arguments.

- A parameter with the same name as a placeholder is a path parameter.
  For example, `(id : Nat)` matches `/items/{id}`.
- Scalars, optional scalars, and lists of scalars are query parameters.
  For example, `(q : Option String)` reads `?q=tea`.
- A leandantic model is the JSON body. Each handler accepts at most one body.
- An explicit wrapper takes precedence. Use `(keyword : Query "q" String)`
  to keep the public key `q` when renaming the Lean argument. Read the value
  with `keyword.val`. Renaming an inferred query argument changes the API.

Use concrete, explicitly typed arguments. Use the following wrappers to
specify a source or wire name directly.

| Argument | Source and behavior |
|---|---|
| `Path "id" Nat` | Required segment named `{id}`. Path segments are decoded once. |
| `Query "q" (Option String)` | Missing gives `none`. An empty value gives `some ""`. |
| `Query "tag" (List String)` | Repeated keys in order. Missing gives `[]`. |
| `Header "X-Active" Bool` | Case-insensitive header name. Accepts `true` or `false`. |
| `Body Item` | One UTF-8 JSON body with Content-Type `application/json`, up to 1 MiB. |

Path, query, and header scalars support `String`, `Nat`, `Int`, and `Bool`.
Use `Option` for optional query and header fields. Duplicate scalar parameters
are rejected. Unknown query keys are ignored.

Return `IO α` or `ApiM α` for a type with a `Leandantic.DefaultCodec`.
`ApiM` also supports `throw` with `.badRequest`, `.forbidden`, `.notFound`,
or `.conflict`. Success defaults to 200. POST can also return 201 or 202.
The handler runs only after every input passes validation.

- A 422 response contains a `detail` array. Each entry has `loc`, `code`, and
  `msg`. For example, `["body","quantity"]` identifies the quantity field.
  Malformed JSON and duplicate object keys also produce 422.
- Other application errors use a string `detail`. Oversized bodies return
  413 and unsupported media types return 415. IO failures and invalid model
  output return 500.
- Body and response codecs use strict decoding. Declare `extra := .forbid`
  to reject unknown model fields. JSON Schema describes structural constraints.
  Cross-field checks and distinctions such as integer tokens versus `1.0`
  still require runtime validation.

## Routes and tests

Use `@[get "/path"]`, `@[post "/path"]`, `@[put "/path"]`, `@[patch "/path"]`,
or `@[delete "/path"]`. POST, PUT, and PATCH accept a body.
`routes%` checks for missing path arguments during compilation.
Use whole segments for placeholders. Fixed paths take priority. At startup,
`app.compile` checks parameter names, conflicting paths, and duplicate inputs.
It reserves `/openapi.json`. A compiled app exposes `.openapi` and `.handle`
for tests that run without a socket. See [TestMain.lean](TestMain.lean).

The server uses Lean's `Std.Http` stack. It buffers JSON bodies and runs
handlers on the server's worker threads. Keep blocking work short. Use a
reverse proxy for TLS and public traffic.

```sh
lake build --wfail
lake test
python3 scripts/check_http.py
```

The Python test uses `jsonschema` and `openapi-spec-validator`, both included
in the Nix shell. It starts the compiled example on a free loopback port,
checks the served OpenAPI document, and validates HTTP requests and responses
against it. It also compares the document with
[scripts/inventory.openapi.json](scripts/inventory.openapi.json) so that a
change to a public name shows up in the tests.

Run `bash scripts/check_readme.sh` to compile the handler example in a fresh Lake
project and register its routes from another module.

## License

[Apache-2.0](LICENSE)
