# leanbolt Reference: Request Mapping, Routing, Limits & Proofs

## Exploring the Inventory Demo

[Demo/Main.lean](../Demo/Main.lean) stores items in memory behind a `Std.Mutex`. A SQLite-backed variant using [leanquill](https://github.com/conao3/lean-leanquill) lives in [examples/sqlite-inventory](../examples/sqlite-inventory) (set `LEANBOLT_DB_PATH` to persist to a file instead of `:memory:`).

The server binds to `127.0.0.1` (default port `8000`; pass a port `0-65535` as the first argument, `0` for an ephemeral port, or `--help`). It prints the port alone on stdout and the URL on stderr.

```sh
curl -i --json '{"name":"green tea"}' http://127.0.0.1:8000/items
curl http://127.0.0.1:8000/items/1
curl 'http://127.0.0.1:8000/items?q=tea'
curl http://127.0.0.1:8000/openapi.json
curl -i --json '{"name":"","quantity":0}' http://127.0.0.1:8000/items  # 422 with both violations
```

Pages at `/docs` (Swagger UI), `/redoc` (ReDoc), and `/scalar` (Scalar) render `/openapi.json`.

## Request Mapping

After applying any shared state argument passed to `routes%`, `leanbolt` maps remaining explicit, non-dependent parameters in order:

1. Explicit wrapper (`Path`, `Query`, `Header`, `Body`, or `BearerToken`).
2. Parameter whose name matches `{placeholder}` in the route template -> `Path`.
3. Scalar, `Option` of scalar, or `List` of scalars -> `Query` using the Lean argument name.
4. `leandantic` model -> JSON `Body` (at most one per handler; `GET` and `DELETE` reject bodies at compile time).

| Wrapper | Source and behavior |
|---|---|
| `Path "id" Nat` | Required non-empty segment matching `{id}`, percent-decoded once; NUL (`%00`) returns `400`. |
| `Query "q" (Option String)` | Optional query parameter (`none` when missing, `some ""` for `?q=`; non-string `?n=` returns `422`). |
| `Query "tag" (List String)` | Repeated query keys; invalid item at index `i` reports `["query", "tag", i]`. |
| `Header "X-Active" Bool` | Case-insensitive header lookup; OpenAPI and `422` use declared name. |
| `Header "Accept" (List String)` | Repeated lines and comma-separated values. |
| `BearerToken` | Single `Authorization: Bearer` header; missing/malformed returns `401` before reading other inputs. |
| `Body Item` | Required UTF-8 JSON body (`Content-Type: application/json`, up to `App.maxBodyBytes`) for any `Leandantic.DefaultCodec`. |

Scalars support `String`, `Nat`, `Int`, and `Bool` (`"true"`/`"false"`, canonical base-10 integers up to 4,096 digits).

### Return Types & `ApiM` Errors

- Any `Leandantic.DefaultCodec` returns JSON (`200`, or chosen `201`/`202`); `Unit` returns `204`; `WithHeaders α` attaches extra headers.
- `ApiM` (`ExceptT ApiError IO`) supports `.badRequest` (`400`), `.unauthorized` (`401` + `WWW-Authenticate: Bearer`), `.forbidden` (`403`), `.notFound` (`404`), `.conflict` (`409`), `.tooManyRequests` (`429` + optional `Retry-After`), and `.custom status detail headers`.
- All request validation errors across path, query, header, and body return together in one `422` `detail` array.
- Response encoding is checked via strict decoding unless Lean has a `Codec.LawfulStrict` proof. Uncaught `IO` exceptions and invalid responses return `500` and invoke `App.onError`.

### Authentication

Take `token : BearerToken` to require bearer auth and emit a `bearerAuth` security scheme in OpenAPI:

```lean4
@[get "/me"]
def whoami (token : BearerToken) : ApiM String := do
  if token.val != "secret" then throw (.unauthorized "Unknown token")
  return "alice"
```

## Routing, OpenAPI & Docs Pages

- Register endpoints explicitly with `routes% [f, g]` or `routes% store [f, g]` (shared state as first parameter), or with plain `get`/`post`/`put`/`patch`/`delete` functions.
- Attributes: `@[get "/path"]`, `@[post "/path"]`, `@[put "/path"]`, `@[patch "/path"]`, `@[delete "/path"]` with optional `200`/`201`/`202`/`204`.
- `App.compile` validates routes, sorts literal paths ahead of captures of equal length, reserves `openapiPath` (default `some "/openapi.json"`) and `docs` pages (default `[.swagger, .redoc, .scalar]`), and returns `Except String CompiledApp`. Use `.openapi` and `.handle` for in-memory tests.
- `HEAD` runs matching `GET` routes without body; `OPTIONS` returns `204` with `Allow`. Configure CORS and TLS at a reverse proxy.

## Operational Limits

- `App.listenWith` / `App.serveWith` accept `ServerConfig` (`SocketAddress`, `maxConnections`, `headerTimeout`, `generateDate`).
- Request bodies buffer in linear time up to `App.maxBodyBytes` (default 1 MiB; larger returns `413`).
- `Std.Http` needs system `tzdata` for the `Date` header (or set `generateDate := false`).
- `Body` routes require a single `Content-Type: application/json` (optional `charset=utf-8`); otherwise `415`.
- Generated `/openapi.json` inlines schemas without `$ref`.

## Proof Scope & Verification

- `Leanbolt/Router.lean`: `prioritize_perm` (route sorting preserves all entries) and `fixed_first` (literal paths ahead of captures of equal length).
- `Leanbolt/BodyLimit.lean`: `fits_iff` and `split_limit` for byte-limit checks in `Leanbolt/Server.lean` and `CompiledApp.handle` (mutation-audited with `leanassay` via `make audit`).
- `leankeel.toml` and `scripts/Audit.lean` verify all `Leanbolt` declarations depend only on `propext`, `Classical.choice`, and `Quot.sound`.
- `scripts/check_http.py` validates `/openapi.json` with `openapi-spec-validator` and live requests/responses with `jsonschema`; `scripts/check_readme.sh` compiles the README's `toml` and `lean` blocks in a fresh Lake package.
