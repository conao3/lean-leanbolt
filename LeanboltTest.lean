import Leanbolt

open Leanbolt
open scoped Leandantic.Syntax

model Payload (extra := .forbid) where
  title : String (minLength := 1)
  count : Nat (ge := 1)

model Period where
  start : Nat
  finish : Nat
  where "order" at finish : (fun p => p.start < p.finish) => "Finish must follow start"

def requireOk (condition : Bool) (label : String) : IO Unit :=
  unless condition do throw (IO.userError label)

def staticValue : IO String := pure "static"
def echo (s : Path "s" String) : IO String := pure s.val
def payload (x : Body Payload) : IO Payload := pure x.val

def checkRoutes : IO Unit := do
  let invalid : List (List Route × String) := [
    ([get "relative" staticValue], "Expected an absolute path"),
    ([get "/openapi.json" staticValue], "Reserved path '/openapi.json'"),
    ([get "/{bad" staticValue], "Invalid segment '{bad'"),
    ([get "/{}" staticValue], "Invalid path parameter ''"),
    ([get "/{a b}" staticValue], "Invalid path parameter 'a b'"),
    ([get "/.." staticValue], "Invalid segment '..'"),
    ([get "/{x}" staticValue], "Missing Path argument for 'x'"),
    ([get "/{x}" echo], "Unknown path parameter 's'"),
    ([get "/{s}/{s}" echo], "Repeated path placeholder 's'"),
    ([get "/" payload], "GET routes cannot accept a request body"),
    ([delete "/" payload], "DELETE routes cannot accept a request body"),
    ([get "/" staticValue, get "/" staticValue], "Conflicting routes GET / and GET /"),
    ([get "/{s}" echo, put "/{id}" (fun (_ : Path "id" Nat) => staticValue)], "Conflicting routes"),
    ([get "/{s}/info" echo, get "/books/{s}" echo], "Conflicting routes"),
    ([post "/" (fun (_ : Body Payload) => payload)], "Duplicate body parameter"),
    ([post "/" payload (status := .noContent)], "Status 204 requires a handler that returns Unit"),
    ([get "/" staticValue (status := .partialContent)], "Unsupported success status 206"),
    ([get "/" (pure () : IO Unit) (status := .ok)],
      "A handler that returns Unit requires status 204, got 200"),
    ([{ get "/" staticValue with operationId := some "a" },
      { get "/x" staticValue with operationId := some "a" }], "Duplicate operationId 'a'"),
    ([{ get "/" staticValue with operationId := some "" }], "operationId must not be empty"),
    ([get "/" (fun (_ _ : Query "x" Nat) => staticValue)], "Duplicate query parameter 'x'"),
    ([get "/" (fun (_ : Header "X" String) (_ : Header "x" String) => staticValue)],
      "Duplicate header parameter 'x'"),
    ([get "/" (fun (_ : Header "Content-Type" String) => staticValue)],
      "Reserved header 'Content-Type' cannot be extracted"),
    ([get "/" (fun (_ _ : BearerToken) => staticValue)], "Duplicate bearer parameter"),
    ([get "/" (fun (_ : Header "Bad Header" String) => staticValue)], "Invalid header name"),
    ([get "/" (fun (_ : Query "bad name" String) => staticValue)],
      "Invalid query parameter name 'bad name'"),
    ([{ (get "/" staticValue) with method := .head }], "Unsupported method 'HEAD'")
  ]
  for (routes, expected) in invalid do
    match App.compile { routes } with
    | .ok _ =>
      throw (IO.userError s!"Accepted invalid routes {routes.map (·.template)} (expected '{expected}')")
    | .error msg =>
      requireOk (msg.contains expected)
        s!"Unexpected compile error '{msg}' (expected substring '{expected}')"
  let rootApp ← IO.ofExcept (App.compile { routes := [get "/" staticValue] })
  let rootReply ← rootApp.handle { method := .get, version := .v11, uri := .originForm! "/" }
  requireOk (rootReply.status == .ok && rootReply.json == .str "static") "Root route '/' failed"
  IO.println s!"Rejected {invalid.length} invalid route sets with verified diagnostics"

/-- `Allow` for a path that only answers `GET`. -/
def pageMethods : List Std.Http.Method := [.get, .head, .options]

def isPage (reply : Reply) (needles : List String) : Bool :=
  reply.status == .ok && reply.html.any fun html => needles.all fun s => html.contains s

def checkDocs : IO Unit := do
  let request := fun (app : CompiledApp) (m : Std.Http.Method) (url : String) =>
    app.handle { method := m, version := .v11, uri := .originForm! url }
  let expect404 := fun (app : CompiledApp) (urls : List String) =>
    for url in urls do
      requireOk ((← request app .get url).status == .notFound) s!"Expected 404 for {url}"

  let app ← IO.ofExcept (App.compile { title := "Inventory", routes := [get "/{s}" echo] })
  for (url, needles) in [
    ("/docs", ["swagger-ui-dist@5.36.0/swagger-ui-bundle.js", "url: \"/openapi.json\""]),
    ("/redoc", ["redoc@3.4.2/bundles/redoc.standalone.js", "spec-url=\"/openapi.json\""]),
    ("/scalar", ["@scalar/api-reference@1.89.0/", "url: \"/openapi.json\""])
  ] do
    requireOk (isPage (← request app .get url) ("<title>Inventory</title>" :: needles)) s!"GET {url}"
    for m in [Std.Http.Method.post, .put, .delete] do
      let r ← request app m url
      requireOk (r.status == .methodNotAllowed && r.allow == pageMethods && r.html.isNone)
        s!"{m} {url} expected 405 Allow: GET, HEAD, OPTIONS"
    requireOk (isPage (← request app .head url) needles) s!"HEAD {url}"
    let options ← request app .options url
    requireOk (options.status == .noContent && options.allow == pageMethods) s!"OPTIONS {url}"
  requireOk ((← request app .get "/other").json == .str "other") "Capture route beside docs failed"
  requireOk ((app.openapi.getObjVal? "paths").toOption.any fun paths =>
    !paths.compress.contains "docs") "Docs pages leaked into the OpenAPI document"

  let moved ← IO.ofExcept (App.compile {
    openapiPath := some "/spec.json"
    docs := [.scalar "/api-docs", .swagger "/", .custom "/custom" fun title url => s!"{title}|{url}"]
    title := "A&B"
    routes := [get "/docs" staticValue, post "/openapi.json" staticValue]
  })
  requireOk (isPage (← request moved .get "/api-docs") ["@scalar/", "\"/spec.json\""]) "Moved Scalar"
  requireOk (isPage (← request moved .get "/") ["swagger-ui", "\"/spec.json\""]) "Swagger UI at root"
  requireOk ((← request moved .get "/custom").html == some "A&B|/spec.json") "Custom renderer"
  requireOk ((← request moved .get "/spec.json").json == moved.openapi) "Moved OpenAPI document"
  requireOk ((← request moved .post "/spec.json").allow == pageMethods) "POST /spec.json Allow"
  requireOk ((← request moved .get "/docs").json == .str "static") "User route on a released docs path"
  requireOk ((← request moved .post "/openapi.json").json == .str "static") "Released OpenAPI path"
  expect404 moved ["/redoc", "/scalar"]

  let specOnly ← IO.ofExcept (App.compile { docs := [], routes := [] })
  requireOk ((← request specOnly .get "/openapi.json").json == specOnly.openapi) "Spec without docs"
  expect404 specOnly ["/docs", "/redoc", "/scalar"]
  let bare ← IO.ofExcept (App.compile { openapiPath := none, docs := [], routes := [] })
  expect404 bare ["/openapi.json", "/docs", "/redoc", "/scalar"]

  let hostile := "</script><script>&\"'\\"
  let escaped := "&lt;/script&gt;&lt;script&gt;&amp;&quot;&#39;\\"
  for ui in [DocsUI.swagger, .redoc, .scalar] do
    let html := ui.render hostile "/openapi.json"
    requireOk (html.contains s!"<title>{escaped}</title>" && !html.contains hostile) "Title escaping"
    let html := ui.render "x" hostile
    requireOk (!html.contains hostile && !html.contains "</script><script>&") "Spec URL escaping"
  requireOk ((DocsUI.redoc.render "x" hostile).contains s!"spec-url=\"{escaped}\"") "Attribute escaping"
  for ui in [DocsUI.swagger, .scalar] do
    requireOk ((ui.render "x" hostile).contains r#"url: "\u003c/script>\u003cscript>&\"'\\","#)
      "JavaScript string escaping"
  let xss ← IO.ofExcept (App.compile { title := "<script>&\"", routes := [] })
  for url in ["/docs", "/redoc", "/scalar"] do
    requireOk (isPage (← request xss .get url) ["<title>&lt;script&gt;&amp;&quot;</title>"])
      s!"Title escaping on {url}"

  let invalid : List (App × String) := [
    ({ routes := [get "/docs" staticValue] }, "GET /docs: Reserved path '/docs'"),
    ({ routes := [post "/redoc" staticValue] }, "POST /redoc: Reserved path '/redoc'"),
    ({ openapiPath := some "/spec.json", routes := [get "/spec.json" staticValue] },
      "Reserved path '/spec.json'"),
    ({ docs := [.swagger, .redoc "/docs"], routes := [] }, "docs '/docs': Duplicate docs path"),
    ({ docs := [.scalar "/openapi.json"], routes := [] }, "Path already used by openapiPath"),
    ({ docs := [.swagger "/docs/{id}"], routes := [] }, "Placeholder 'id' is not allowed"),
    ({ docs := [.swagger "docs"], routes := [] }, "docs 'docs': Expected an absolute path"),
    ({ docs := [.swagger "/a/../docs"], routes := [] }, "Invalid segment '..'"),
    ({ docs := [.swagger "/docs/"], routes := [] }, "Invalid segment ''"),
    ({ openapiPath := some "/{spec}", routes := [] }, "openapiPath '/{spec}': Placeholder 'spec'"),
    ({ openapiPath := some "/./spec", routes := [] }, "Invalid segment '.'"),
    ({ openapiPath := none, routes := [] }, "docs requires openapiPath")
  ]
  for (app, expected) in invalid do
    match app.compile with
    | .ok _ => throw (IO.userError s!"Accepted invalid docs settings (expected '{expected}')")
    | .error msg =>
      requireOk (msg.contains expected)
        s!"Unexpected docs error '{msg}' (expected substring '{expected}')"
  IO.println s!"Docs pages passed and {invalid.length} invalid docs settings were rejected"

def update (calls : IO.Ref Nat) (id : Path "id" Nat) (q : Query "limit" Int)
    (active : Header "X-Active" Bool) (body : Body Payload) : IO String := do
  calls.modify (· + 1)
  return s!"{id.val}/{q.val}/{active.val}/{body.val.title.val}"

def reportApiError (kind : Path "kind" String) : ApiM String := do
  match kind.val with
  | "bad" => throw (.badRequest "bad input")
  | "forbidden" => throw (.forbidden "denied")
  | "missing" => throw (.notFound "missing")
  | "conflict" => throw (.conflict "already exists")
  | other => return other

def inspectOptionals (q : Query "q" (Option String)) (n : Query "n" (Option Nat))
    (flag : Header "X-Flag" (Option Bool)) : IO String :=
  pure s!"{q.val}/{n.val}/{flag.val}"

def inspectIds (ids : Query "ids" (List Nat)) : IO (List Nat) :=
  pure ids.val

def inspectScalars (n : Query "n" Nat) (i : Query "i" Int) (b : Query "b" Bool) : IO String :=
  pure s!"{n.val}/{i.val}/{b.val}"

def checkHandlers : IO Unit := do
  let calls ← IO.mkRef 0
  let failures ← IO.mkRef (#[] : Array String)
  let app ← IO.ofExcept (App.compile { onError := fun e => failures.modify (·.push (toString e)), routes := [
    get "/echo/{s}" echo, get "/echo/fixed" staticValue,
    put "/items/{id}" (update calls),
    patch "/items/{id}" (fun (id : Path "id" Nat) => (pure id.val : IO Nat)),
    delete "/items/{id}" (fun (_ : Path "id" Nat) => staticValue),
    get "/search" (fun (q : Query "q" (List String)) => (pure q.val : IO (List String))),
    get "/error" (throw (IO.userError "private") : IO String),
    get "/invalid" (pure (⟨3, 2⟩ : Period) : IO Period),
    post "/period" (fun (p : Body Period) => (pure p.val : IO Period)),
    get "/api-error/{kind}" reportApiError,
    get "/optionals" inspectOptionals,
    get "/ids" inspectIds,
    get "/scalars" inspectScalars
  ] })
  let request := fun (m : Std.Http.Method) (url : String) (body : String) (active : String) =>
    app.handle {
      method := m
      version := .v11
      uri := .originForm! url
      headers := (Std.Http.Headers.empty.insert! "Content-Type" "Application/JSON; charset=utf-8").insert!
        "x-ACTIVE" active } body.toUTF8
  let bad ← request .put "/items/no?limit=x" r#"{"title":"","count":0}"# "maybe"
  requireOk (bad.status == .unprocessableEntity) "Expected 422"
  let details ← IO.ofExcept (bad.json.getObjValAs? (Array Lean.Json) "detail")
  let locs ← IO.ofExcept (details.mapM (·.getObjValAs? (List String) "loc"))
  requireOk (locs == #[["path", "id"], ["query", "limit"], ["header", "X-Active"],
      ["body", "title"], ["body", "count"]]) s!"Unexpected error locations {locs}"
  requireOk ((← calls.get) == 0) "Invalid input reached handler"
  let missingInputs ← app.handle {
    method := .put
    version := .v11
    uri := .originForm! "/items/7"
    headers := Std.Http.Headers.empty.insert! "Content-Type" "application/json"
  } r#"{"title":"tea","count":1}"#.toUTF8
  requireOk (missingInputs.status == .unprocessableEntity) "Missing required query/header expected 422"
  let missingDetails ← IO.ofExcept (missingInputs.json.getObjValAs? (Array Lean.Json) "detail")
  let missingLocs ← IO.ofExcept (missingDetails.mapM (·.getObjValAs? (List String) "loc"))
  requireOk (missingLocs == #[["query", "limit"], ["header", "X-Active"]])
    s!"Unexpected missing locations {missingLocs}"
  let ok ← request .put "/items/7?limit=-3" r#"{"title":"茶","count":2}"# "true"
  requireOk (ok.json == .str "7/-3/true/茶" && (← calls.get) == 1) "Expected one update"
  for (url, expected) in [("/echo/a%2Fb", "a/b"), ("/echo/%252F", "%2F"), ("/echo/fixed", "static")] do
    requireOk ((← request .get url "" "").json == .str expected) url
  let tags ← request .get "/search?q=a+b&q=%2B" "" ""
  requireOk (tags.json == Lean.toJson ["a b", "+"]) "Repeated query"
  let period ← request .post "/period" r#"{"start":5,"finish":3}"# ""
  requireOk (period.status == .unprocessableEntity && period.json.compress.contains "order") "Cross-field"
  for url in ["/error", "/invalid"] do
    let failure ← request .get url "" ""
    requireOk (failure.status == .internalServerError && !failure.json.compress.contains "private") url
  let causes ← failures.get
  requireOk (causes.size == 2 && causes[0]!.contains "private" && causes[1]!.contains "Invalid response"
    && causes[1]!.contains "order") s!"Unexpected onError calls {causes}"
  requireOk ((← request .patch "/items/3" "" "").json == Lean.toJson 3) "PATCH"
  requireOk ((← request .delete "/items/3" "" "").status == .ok) "DELETE"

  -- P-01 regression: specific template with non-matching method falls through to capture route
  let fallbackApp ← IO.ofExcept (App.compile {
    routes := [get "/echo/{s}" echo, put "/echo/fixed" staticValue]
  })
  let getFixed ← fallbackApp.handle { method := .get, version := .v11, uri := .originForm! "/echo/fixed" }
  requireOk (getFixed.status == .ok && getFixed.json == .str "fixed")
    s!"Expected GET /echo/fixed to fall back to capture route, got {getFixed.status}"
  let putFixed ← fallbackApp.handle { method := .put, version := .v11, uri := .originForm! "/echo/fixed" }
  requireOk (putFixed.status == .ok && putFixed.json == .str "static") "Expected PUT /echo/fixed 200"
  let delFixed ← fallbackApp.handle { method := .delete, version := .v11, uri := .originForm! "/echo/fixed" }
  requireOk (delFixed.status == .methodNotAllowed &&
      delFixed.allow == [.put, .get, .head, .options])
    s!"Expected Allow with PUT, GET, HEAD and OPTIONS, got {delFixed.allow}"

  -- /openapi.json method handling
  let getSpec ← app.handle { method := .get, version := .v11, uri := .originForm! "/openapi.json" }
  requireOk (getSpec.status == .ok) "GET /openapi.json failed"
  let postSpec ← app.handle { method := .post, version := .v11, uri := .originForm! "/openapi.json" }
  requireOk (postSpec.status == .methodNotAllowed && postSpec.allow == pageMethods)
    "POST /openapi.json expected 405"

  -- Trailing slash and empty segment -> 404
  for url in ["/items/", "//items", "/echo/fixed/", "//echo/fixed"] do
    let r ← app.handle { method := .get, version := .v11, uri := .originForm! url }
    requireOk (r.status == .notFound) s!"Expected 404 for {url}, got {r.status}"

  -- Percent-encoding (%ZZ rejected by URI parser, %FF and %00 rejected with 400)
  requireOk (Std.Http.RequestTarget.parse? "/echo/%ZZ").isNone "Expected %ZZ parse failure"
  let relReply ← app.handle {
    method := .get
    version := .v11
    uri := .asteriskForm
  }
  requireOk (relReply.status == .badRequest) "Relative request target expected 400"
  for url in ["/echo/%FF", "/echo/%00", "/echo/a%00b", "/search?q=%FF", "/search?q=a%00b", "/search?%00=a"] do
    let r ← app.handle { method := .get, version := .v11, uri := .originForm! url }
    requireOk (r.status == .badRequest) s!"Expected 400 for {url}, got {r.status}"

  -- ApiError variants with a fixed status
  for (kind, status, detail) in [
    ("bad", Std.Http.Status.badRequest, "bad input"),
    ("forbidden", .forbidden, "denied"),
    ("missing", .notFound, "missing"),
    ("conflict", .conflict, "already exists")
  ] do
    let r ← request .get s!"/api-error/{kind}" "" "true"
    requireOk (r.status == status && r.json == Lean.Json.mkObj [("detail", .str detail)])
      s!"Unexpected ApiError reply for {kind}: {r.status} {r.json.compress}"

  -- Option Header, ?q= -> some "", ?n= -> 422 on Option Nat, duplicate Header -> 422
  let optNone ← app.handle { method := .get, version := .v11, uri := .originForm! "/optionals" }
  requireOk (optNone.status == .ok && optNone.json == .str "none/none/none") "Optional defaults failed"
  let optEmptyStr ← app.handle {
    method := .get
    version := .v11
    uri := .originForm! "/optionals?q=&n=42"
    headers := Std.Http.Headers.empty.insert! "X-Flag" "false"
  }
  requireOk (optEmptyStr.status == .ok && optEmptyStr.json == .str "(some )/(some 42)/(some false)")
    s!"Optional values failed: {optEmptyStr.json.compress}"
  let optEmptyNat ← app.handle { method := .get, version := .v11, uri := .originForm! "/optionals?n=" }
  requireOk (optEmptyNat.status == .unprocessableEntity) "Empty Option Nat expected 422"
  let dupHeader ← app.handle {
    method := .get
    version := .v11
    uri := .originForm! "/optionals"
    headers := (Std.Http.Headers.empty.insert! "X-Flag" "true").insert! "x-flag" "false"
  }
  requireOk (dupHeader.status == .unprocessableEntity) "Duplicate header expected 422"

  -- Query List Nat element error index in loc: ["query", "ids", 0]
  let badIds ← app.handle { method := .get, version := .v11, uri := .originForm! "/ids?ids=bad" }
  requireOk (badIds.status == .unprocessableEntity) "Invalid List Nat element expected 422"
  let idDetails ← IO.ofExcept (badIds.json.getObjValAs? (Array Lean.Json) "detail")
  let firstLoc ← IO.ofExcept (idDetails[0]!.getObjValAs? (Array Lean.Json) "loc")
  requireOk (firstLoc == #[.str "query", .str "ids", .num 0])
    s!"Expected ['query', 'ids', 0], got {Lean.Json.arr firstLoc}"

  -- Content-Type missing, duplicate, non-UTF-8 charset -> 415; quoted UTF-8 charset -> 200
  let validPeriod := r#"{"start":1,"finish":2}"#.toUTF8
  let noCt ← app.handle { method := .post, version := .v11, uri := .originForm! "/period" } validPeriod
  requireOk (noCt.status == .unsupportedMediaType) "Missing Content-Type expected 415"
  let dupCt ← app.handle {
    method := .post
    version := .v11
    uri := .originForm! "/period"
    headers := (Std.Http.Headers.empty.insert! "Content-Type" "application/json").insert!
      "Content-Type" "application/json"
  } validPeriod
  requireOk (dupCt.status == .unsupportedMediaType) "Duplicate Content-Type expected 415"
  let latinCt ← app.handle {
    method := .post
    version := .v11
    uri := .originForm! "/period"
    headers := Std.Http.Headers.empty.insert! "Content-Type" "application/json; charset=iso-8859-1"
  } validPeriod
  requireOk (latinCt.status == .unsupportedMediaType) "charset=iso-8859-1 expected 415"
  let quotedUtf8 ← app.handle {
    method := .post
    version := .v11
    uri := .originForm! "/period"
    headers := Std.Http.Headers.empty.insert! "Content-Type" "application/json; charset=\"UTF-8\""
  } validPeriod
  requireOk (quotedUtf8.status == .ok) "Quoted UTF-8 charset expected 200"

  -- Bodyless route ignores non-UTF-8 payload bytes
  let nonUtf8OnGet ← app.handle
    { method := .get, version := .v11, uri := .originForm! "/echo/plain" }
    (ByteArray.mk #[0xff, 0xfe])
  requireOk (nonUtf8OnGet.status == .ok && nonUtf8OnGet.json == .str "plain")
    "Bodyless route rejected non-UTF-8 bytes"

  -- Scalar decoding boundaries: negative Nat, uppercase Bool, empty scalars, >4096 digits -> 422
  let overDigits := String.ofList (List.replicate 4097 '9')
  for url in [
    "/scalars?n=-1&i=0&b=true",
    "/scalars?n=0&i=0&b=TRUE",
    "/scalars?n=0&i=0&b=False",
    "/scalars?n=&i=&b=",
    "/scalars?n=007&i=0&b=true",
    "/scalars?n=1_000&i=0&b=true",
    "/scalars?n=%2B1&i=0&b=true",
    "/scalars?n=0&i=-0&b=true",
    "/scalars?n=0&i=-07&b=true",
    "/scalars?n=0&i=1_0&b=true",
    s!"/scalars?n={overDigits}&i=0&b=true",
    s!"/scalars?n=0&i=-{overDigits}&b=true"
  ] do
    let r ← app.handle { method := .get, version := .v11, uri := .originForm! url }
    requireOk (r.status == .unprocessableEntity) s!"Expected 422 for scalar boundary {url}, got {r.status}"

  let atLimit := String.ofList (List.replicate 4096 '9')
  for (url, expected) in [("/scalars?n=0&i=0&b=true", "0/0/true"), ("/scalars?n=10&i=-10&b=false", "10/-10/false"),
      (s!"/scalars?n={atLimit}&i=0&b=true", s!"{atLimit}/0/true"),
      (s!"/scalars?n=0&i=-{atLimit}&b=true", s!"0/-{atLimit}/true")] do
    let r ← app.handle { method := .get, version := .v11, uri := .originForm! url }
    requireOk (r.json == .str expected) s!"Expected canonical integers to decode for {url.take 40}"

  IO.println "Typed handlers, routing, validation and response checks passed"

namespace Invalid

@[get "/entries/{id}"]
def renamed (itemId : Nat) : IO Nat := pure itemId

@[post "/entries"]
def duplicate (a b : Payload) : IO String := pure (a.title.val ++ b.title.val)

@[get "/entries"]
def bodyOnGet (a : Payload) : IO Payload := pure a

@[get "/entries"]
def anonParam (_ : Nat) : IO Nat := pure 0

@[get "/entries"]
def depArg (n : Nat) (idx : Fin n) : IO Nat := pure idx.val

@[get "/entries"]
def depRet (n : Nat) : IO (Fin (n + 1)) := pure ⟨0, Nat.succ_pos n⟩

example : True := by
  fail_if_success let _ : List Route := routes% [renamed]
  fail_if_success let _ : List Route := routes% [duplicate]
  fail_if_success let _ : List Route := routes% [bodyOnGet]
  fail_if_success let _ : List Route := routes% [staticValue]
  fail_if_success let _ : List Route := routes% [anonParam]
  fail_if_success let _ : List Route := routes% [depArg]
  fail_if_success let _ : List Route := routes% [depRet]
  trivial

end Invalid

abbrev Store := IO.Ref (Option String)

def fetchEntry (store : Store) (id : Nat) : ApiM String := do
  if id != 1 then throw (.notFound "Entry not found")
  let some value ← store.get | throw (.notFound "Entry not found")
  return value

@[get "/entries/{id}"]
def readEntry (store : Store) (id : Nat) (verbose : Option String) : ApiM String := do
  let entry ← fetchEntry store id
  return s!"{id}/{entry}/{verbose.getD ""}"

@[get "/entries/{id}/tags"]
def entryTags (store : Store) (id : Nat) (q : Query "tag" (List String)) : ApiM (List String) := do
  let _ ← fetchEntry store id
  return q.val

@[post "/entries" 201]
def createEntry (store : Store) (payload : Payload) : IO Nat := do
  store.set (some payload.title.val)
  return 1

@[put "/entries/{id}"]
def replaceEntry (store : Store) (id : Nat) (reason : Query "reason" String)
    (payload : Payload) : ApiM String := do
  let _ ← fetchEntry store id
  store.set (some payload.title.val)
  return s!"{payload.title.val}/{reason.val}"

@[patch "/entries/{id}"]
def bumpEntry (store : Store) (id : Nat) (times : Nat) : ApiM String := do
  let entry ← fetchEntry store id
  let bumped := entry ++ String.ofList (List.replicate times '!')
  store.set (some bumped)
  return bumped

@[delete "/entries/{id}"]
def removeEntry (store : Store) (id : Nat) : ApiM String := do
  let entry ← fetchEntry store id
  store.set none
  return entry

@[get "/ping"]
def ping : IO String := pure "pong"

@[get "/mirror/{word}"]
def mirror (word : String) : IO String := pure (word ++ "!")

@[get "/kinds/{type}"]
def readKind («type» : String) («where» : Option String) : IO String :=
  pure s!"{«type»}:{«where».getD "all"}"

@[post "/aliases/{id}" 202]
def aliases (entry : Path "id" Nat) (tags : List String)
    (active : Header "X-Active" (Option Bool)) (data : Body (List Nat)) : IO String :=
  pure s!"{entry.val}/{tags}/{active.val.getD false}/{data.val}"

def decoratedApp (store : Store) : App := {
  title := "Ledger"
  routes := routes% store [readEntry, entryTags, createEntry, replaceEntry, bumpEntry, removeEntry] ++
    routes% [ping, mirror]
}

def listedApp (store : Store) : App := {
  title := "Ledger"
  routes := [
    get "/entries/{id}" (fun (p : Path "id" Nat) (v : Query "verbose" (Option String)) =>
      readEntry store p.val v.val),
    get "/entries/{id}/tags" (fun (p : Path "id" Nat) (q : Query "tag" (List String)) =>
      entryTags store p.val q),
    post "/entries" (fun (b : Body Payload) => createEntry store b.val) (status := .created),
    put "/entries/{id}" (fun (p : Path "id" Nat) (r : Query "reason" String) (b : Body Payload) =>
      replaceEntry store p.val r b.val),
    patch "/entries/{id}" (fun (p : Path "id" Nat) (t : Query "times" Nat) => bumpEntry store p.val t.val),
    delete "/entries/{id}" (fun (p : Path "id" Nat) => removeEntry store p.val),
    get "/ping" ping,
    get "/mirror/{word}" (fun (w : Path "word" String) => mirror w.val)
  ]
}

def readOnlyApp (store : Store) : App := {
  title := "Ledger"
  routes := routes% store [readEntry, entryTags] ++ routes% [ping, mirror]
}

def writeApp (store : Store) : App := {
  title := "Ledger"
  routes := routes% store [createEntry, replaceEntry, bumpEntry, removeEntry, readEntry]
}

def send (app : CompiledApp) (m : Std.Http.Method) (url : String) (body : String) : IO Reply :=
  app.handle {
    method := m
    version := .v11
    uri := .originForm! url
    headers := Std.Http.Headers.empty.insert! "Content-Type" "Application/JSON"
  } body.toUTF8

def checkDecorators : IO Unit := do
  let escaped ← IO.ofExcept (App.compile { routes := routes% [readKind] })
  let escapedReply ← send escaped .get "/kinds/book?where=shelf" ""
  requireOk (escapedReply.status == .ok && escapedReply.json == .str "book:shelf")
    s!"Escaped identifier route failed: {escapedReply.json.compress}"
  requireOk (!escaped.openapi.compress.contains "«") "OpenAPI leaked escaped guillemets"
  let mixed ← IO.ofExcept (App.compile { routes := routes% [aliases] })
  let response ← mixed.handle {
    method := .post
    version := .v11
    uri := .originForm! "/aliases/3?tags=a&tags=b"
    headers := (Std.Http.Headers.empty.insert! "Content-Type" "application/json").insert!
      "X-Active" "true" } "[4,5]".toUTF8
  requireOk (response.status == .accepted && response.json == .str "3/[a, b]/true/[4, 5]")
    s!"Explicit and inferred arguments failed: {response.json.compress}"
  let decoratedStore ← IO.mkRef none
  let listedStore ← IO.mkRef none
  let shared ← IO.mkRef none
  let decorated ← IO.ofExcept (App.compile (decoratedApp decoratedStore))
  let listed ← IO.ofExcept (App.compile (listedApp listedStore))
  let writer ← IO.ofExcept (App.compile (writeApp shared))
  let reader ← IO.ofExcept (App.compile (readOnlyApp shared))
  requireOk (decorated.openapi == listed.openapi) "OpenAPI documents differ between styles"
  let cases : List (Std.Http.Method × String × String) := [
    (.get, "/entries/1?verbose=hi", ""),
    (.post, "/entries", r#"{"title":"alpha","count":2}"#),
    (.get, "/entries/1", ""),
    (.get, "/entries/1/tags?tag=a&tag=b", ""),
    (.put, "/entries/1?reason=rename", r#"{"title":"beta","count":3}"#),
    (.patch, "/entries/1?times=2", ""),
    (.put, "/entries/one", r#"{"title":"","count":0}"#),
    (.delete, "/entries/1", ""),
    (.get, "/entries/1", ""),
    (.get, "/ping", ""),
    (.get, "/mirror/lean", "")
  ]
  for (m, url, body) in cases do
    let fromDecorated ← send decorated m url body
    let fromListed ← send listed m url body
    requireOk (fromDecorated.status == fromListed.status && fromDecorated.json == fromListed.json)
      s!"Responses differ for {m} {url}"
  let created ← send writer .post "/entries" r#"{"title":"alpha","count":2}"#
  requireOk (created.status == .created && created.json == Lean.toJson 1) "Expected 201 with the new id"
  let viewed ← send reader .get "/entries/1?verbose=via" ""
  requireOk (viewed.json == .str "1/alpha/via") "Shared handler read through the read-only app failed"
  let tagged ← send reader .get "/entries/1/tags?tag=x&tag=y" ""
  requireOk (tagged.json == Lean.toJson ["x", "y"]) "Explicit alias query failed"
  requireOk ((← send reader .get "/ping" "").json == .str "pong") "Dependency-free route failed"
  requireOk ((← send reader .get "/mirror/lean" "").json == .str "lean!") "Auto path binding failed"
  let missing ← send reader .post "/entries" r#"{"title":"gamma","count":1}"#
  requireOk (missing.status == .notFound) "Read-only app accepted a POST"
  let blocked ← send reader .put "/entries/1?reason=x" r#"{"title":"beta","count":3}"#
  requireOk (blocked.status == .methodNotAllowed && blocked.allow == pageMethods)
    "Read-only app accepted a PUT"
  let invalid ← send writer .put "/entries/one" r#"{"title":"","count":0}"#
  requireOk (invalid.status == .unprocessableEntity) "Expected an aggregated 422"
  let details ← IO.ofExcept (invalid.json.getObjValAs? (Array Lean.Json) "detail")
  let locs ← IO.ofExcept (details.mapM (·.getObjValAs? (List String) "loc"))
  requireOk (locs == #[["path", "id"], ["query", "reason"], ["body", "title"], ["body", "count"]])
    s!"Unexpected error locations {locs}"
  requireOk ((← send reader .get "/entries/1" "").json == .str "1/alpha/")
    "Invalid input changed the store"
  let replaced ← send writer .put "/entries/1?reason=rename" r#"{"title":"beta","count":3}"#
  requireOk (replaced.json == .str "beta/rename") "PUT through a decorator failed"
  let bumped ← send writer .patch "/entries/1?times=1" ""
  requireOk (bumped.json == .str "beta!") "PATCH through a decorator failed"
  requireOk ((← send reader .get "/entries/1" "").json == .str "1/beta!/")
    "Write app change was invisible to the read-only app"
  let removed ← send writer .delete "/entries/1" ""
  requireOk (removed.json == .str "beta!") "DELETE through a decorator failed"
  requireOk ((← send reader .get "/entries/1" "").status == .notFound) "Deleted entry still readable"
  IO.println "Decorator routing, OpenAPI parity and validation checks passed"

/-! ## Authentication, errors, response headers and metadata -/

example : Leandantic.Codec.LawfulStrict (Leandantic.DefaultCodec.codec (α := List Payload)) :=
  inferInstance
example : Leandantic.Codec.LawfulStrict (Leandantic.DefaultCodec.codec (α := Option Payload)) :=
  inferInstance

-- Proved codecs skip response validation. `Period` has a cross-field rule and keeps it.
#guard !Respond.revalidates String
#guard !Respond.revalidates (List (Option Payload))
#guard !Respond.revalidates (WithHeaders Payload)
#guard Respond.revalidates Period
#guard Respond.revalidates (List Period)

@[get "/me"]
def whoami (token : BearerToken) (limit : Option Nat) : ApiM String := do
  if token.val != "secret" then throw (.unauthorized "Unknown token")
  return s!"{token.val}/{limit}"

@[put "/uploads" 201]
def upload (_auth : BearerToken) (body : Payload) : IO (WithHeaders String) :=
  pure ⟨body.title.val, [("Location", "/uploads/1"), ("Set-Cookie", "a=1"), ("Set-Cookie", "b=2")]⟩

@[delete "/uploads"]
def clearUploads : IO Unit := pure ()

@[patch "/uploads" 202]
def touchUploads : ApiM Unit := pure ()

def inspectHeaders (auth : Header "Authorization" (Option String)) (accept : Header "Accept" (List String))
    (ids : Header "X-Ids" (List Nat)) : IO String :=
  pure s!"{auth.val}/{accept.val}/{ids.val}"

def failWith (kind : Path "kind" String) : ApiM String := do
  match kind.val with
  | "unauthorized" => throw (.unauthorized "sign in")
  | "slow" => throw (.tooManyRequests "slow down")
  | "later" => throw (.tooManyRequests "slow down" (retryAfter := some 30))
  | "gone" => throw (.custom .gone "gone" [("X-Reason", "expired")])
  | "success" => throw (.custom .ok "not an error")
  | _ => return "ok"

def badHeader (kind : Path "kind" String) : IO (WithHeaders String) :=
  pure ⟨"x", [match kind.val with
    | "name" => ("Bad Name", "x")
    | "value" => ("X-Note", "a\r\nSet-Cookie: x=1")
    | _ => ("Content-Length", "0")]⟩

def checkResponses : IO Unit := do
  let failures ← IO.mkRef (0 : Nat)
  let accepted ← IO.ofExcept (App.compile { routes := routes% [clearUploads] })
  requireOk ((← send accepted .delete "/uploads" "").status == .noContent) "Unit handler expected 204"
  match App.compile { routes := routes% [touchUploads] } with
  | .ok _ => throw (IO.userError "Accepted a Unit handler with status 202")
  | .error msg => requireOk (msg.contains "requires status 204, got 202") msg
  let app ← IO.ofExcept (App.compile {
    maxBodyBytes := 40
    onError := fun _ => do failures.modify (· + 1); throw (IO.userError "broken logger")
    routes := routes% [whoami, upload, clearUploads] ++ [
      get "/headers" inspectHeaders, get "/fail/{kind}" failWith, get "/bad-header/{kind}" badHeader]
  })
  let request := fun (m : Std.Http.Method) (url : String) (headers : Pairs) (body : String) =>
    app.handle {
      method := m
      version := .v11
      uri := .originForm! url
      headers := headers.foldl (fun hs (k, v) => hs.insert! k v) .empty } body.toUTF8
  let json := ("Content-Type", "application/json")
  let auth := ("Authorization", "bearer  secret")

  requireOk ((← request .get "/me?limit=3" [auth] "").json == .str "secret/(some 3)") "Bearer token"
  for headers in [[], [("Authorization", "Basic secret")], [("Authorization", "Bearer")],
      [("Authorization", "Bearer a b")], [auth, auth], [("Authorization", "Bearer ==")]] do
    let r ← request .get "/me?limit=bad" headers ""
    requireOk (r.status == .unauthorized && r.headers == [("WWW-Authenticate", "Bearer")])
      s!"Expected 401 for {headers}, got {r.status}"
  requireOk ((← request .get "/me?limit=bad" [auth] "").status == .unprocessableEntity) "Token then 422"
  requireOk ((← request .get "/me" [("Authorization", "Bearer other")] "").status == .unauthorized)
    "Handler rejection expected 401"

  let body := r#"{"title":"tea","count":1}"#
  let stored ← request .put "/uploads" [auth, json] body
  requireOk (stored.status == .created && stored.json == .str "tea" &&
    stored.headers == [("Location", "/uploads/1"), ("Set-Cookie", "a=1"), ("Set-Cookie", "b=2")])
    "Response headers"
  requireOk ((← request .put "/uploads" [json] body).status == .unauthorized) "401 before the body"
  let padded := fun (n : Nat) => body ++ String.ofList (List.replicate (n - body.length) ' ')
  requireOk ((← request .put "/uploads" [auth, json] (padded 40)).status == .created) "Body at the limit"
  requireOk ((← request .put "/uploads" [auth, json] (padded 41)).status == .payloadTooLarge) "Body limit"
  requireOk ((← request .put "/uploads" [auth] (padded 41)).status == .unsupportedMediaType)
    "415 before 413"
  requireOk ((← request .put "/nowhere" [json] (padded 41)).status == .notFound) "404 before 413"
  let large ← IO.ofExcept (App.compile { maxBodyBytes := 3 * 1024 * 1024, routes := [post "/" payload] })
  let big := body ++ String.ofList (List.replicate (2 * 1024 * 1024) ' ')
  requireOk ((← send large .post "/" big).status == .ok) "Raised body limit"

  let listed ← request .get "/headers"
    [("Accept", "text/html, application/json"), ("X-Ids", "1, 2,,"), ("x-ids", "3")] ""
  requireOk (listed.json == .str "none/[text/html, application/json]/[1, 2, 3]")
    s!"Header lists: {listed.json.compress}"
  let raw ← request .get "/headers" [("Authorization", "Basic x")] ""
  requireOk (raw.json == .str "(some (Basic x))/[]/[]") s!"Raw Authorization header: {raw.json.compress}"
  let badList ← request .get "/headers" [("X-Ids", "1,b")] ""
  requireOk (badList.status == .unprocessableEntity &&
    badList.json.compress.contains r#"["header","X-Ids",1]"#) "Header list location"

  for (kind, status, headers) in [
    ("unauthorized", Std.Http.Status.unauthorized, [("WWW-Authenticate", "Bearer")]),
    ("slow", .tooManyRequests, []),
    ("later", .tooManyRequests, [("Retry-After", "30")]),
    ("gone", .gone, [("X-Reason", "expired")])
  ] do
    let r ← request .get s!"/fail/{kind}" [] ""
    requireOk (r.status == status && r.headers == headers) s!"ApiError {kind}: {r.status}"
  requireOk ((← failures.get) == 0) "onError ran for expected errors"
  for url in ["/fail/success", "/bad-header/name", "/bad-header/value", "/bad-header/length"] do
    let r ← request .get url [] ""
    requireOk (r.status == .internalServerError && r.headers.isEmpty) s!"{url} expected 500"
  requireOk ((← failures.get) == 4) "onError expected once per 500"

  let head ← request .head "/me" [auth] ""
  requireOk (head.status == .ok && head.json == .str "secret/none") "HEAD runs the GET route"
  requireOk ((← request .head "/uploads" [] "").status == .methodNotAllowed) "HEAD without GET"
  let options ← request .options "/uploads" [] ""
  requireOk (options.status == .noContent && options.allow.contains .put && options.allow.contains .delete &&
    options.allow.contains .options && !options.allow.contains .head) s!"OPTIONS {options.allow}"
  requireOk ((← request .options "/nowhere" [] "").status == .notFound) "OPTIONS on an unknown path"
  let server ← app.handle { method := .options, version := .v11, uri := .asteriskForm }
  requireOk (server.status == .noContent && server.allow.eraseDups == server.allow &&
    [Std.Http.Method.get, .put, .delete, .head, .options].all server.allow.contains) "OPTIONS *"
  IO.println "Authentication, error, header and method checks passed"

def checkOpenAPI : IO Unit := do
  let app ← IO.ofExcept (App.compile { routes := [
    get "/" staticValue,
    { get "/a-b" staticValue with
      summary := some "Short", description := some "Long", tags := ["one", "two"] },
    get "/a/b" staticValue,
    { get "/named" staticValue with operationId := some "get_a_b_2" },
    get "/{s}/x" echo,
    get "/list" (fun (_ : Query "tag" (List Nat)) (_ : Header "X-Ids" (List Nat)) => staticValue),
    get "/flag" (fun (_ : Header "X-Active" Bool) (_ : Header "Accept" String) => staticValue)
  ] ++ routes% [whoami, clearUploads] })
  let operation := fun (path method : String) => IO.ofExcept do
    (← (← app.openapi.getObjVal? "paths").getObjVal? path).getObjVal? method
  let field := fun (path method key : String) => do
    return ((← operation path method).getObjVal? key).toOption
  for (path, id) in [("/", "get_root"), ("/a-b", "get_a_b"), ("/a/b", "get_a_b_3"),
      ("/named", "get_a_b_2"), ("/{s}/x", "get_by_s_x")] do
    requireOk ((← field path "get" "operationId") == some (.str id))
      s!"operationId of {path}: {← field path "get" "operationId"}"
  requireOk ((← field "/a-b" "get" "summary") == some (.str "Short") &&
    (← field "/a-b" "get" "description") == some (.str "Long") &&
    (← field "/a-b" "get" "tags") == some (Lean.toJson ["one", "two"])) "Route metadata"
  requireOk ((← field "/" "get" "parameters").isNone && (← field "/" "get" "tags").isNone &&
    !(← operation "/" "get").compress.contains "422") "Route without inputs"
  let lists := (← operation "/list" "get").compress
  requireOk (lists.contains r#""explode":true"# && lists.contains r#""style":"form""# &&
    lists.contains r#""explode":false"# && lists.contains r#""style":"simple""#) s!"List style {lists}"
  let flag := ((← field "/flag" "get" "parameters").getD .null).compress
  requireOk (flag.contains r#""name":"X-Active""# && !flag.contains "Accept") s!"Header names {flag}"
  let me := (← operation "/me" "get").compress
  requireOk (me.contains r#""security":[{"bearerAuth":[]}]"# && me.contains r#""401""# &&
    !me.contains "Authorization") s!"Bearer security {me}"
  requireOk (app.openapi.compress.contains r#""securitySchemes":{"bearerAuth""#) "Security scheme"
  let cleared := (← operation "/uploads" "delete").compress
  requireOk (cleared.contains r#""204":{"description":"Success"}"#) s!"204 response {cleared}"
  IO.println "OpenAPI metadata checks passed"

/-- Send raw bytes on one connection and return everything received until the server closes it. -/
def exchange (address : Std.Net.SocketAddress) (raw : String) : IO String :=
  Std.Async.Async.block do
    let client ← Std.Async.TCP.Socket.Client.mk
    client.connect address
    client.send raw.toUTF8
    let mut received := ByteArray.empty
    repeat
      let some chunk ← client.recv? 65536 | break
      received := received ++ chunk
    return String.fromUTF8! received

def checkServer : IO Unit := do
  let app : App := {
    maxBodyBytes := 64
    onError := fun _ => pure ()
    routes := routes% [upload, clearUploads, ping]
  }
  let run := fun (address : Std.Net.SocketAddress) => do
    -- `generateDate` needs time zone data, which the Nix build sandbox does not have.
    let server ← app.serveWith
      { address, maxConnections := 4, serverName := none, generateDate := false }
    let some bound := server.localAddr | throw (IO.userError "No local address")
    -- Three requests share the connection. The first two are answered without reading their bodies.
    let received ← exchange bound <| String.intercalate "\r\n" [
      "POST /nowhere HTTP/1.1", "Host: x", "Content-Length: 4", "", "lostDELETE /uploads HTTP/1.1",
      "Host: x", "Content-Length: 4", "", "lostPUT /uploads HTTP/1.1", "Host: x",
      "Authorization: Bearer t", "Content-Type: application/json", "Content-Length: 25",
      "Connection: close", "", r#"{"title":"tea","count":1}"#]
    Std.Async.Async.block server.shutdownAndWait
    let lower := received.toLower
    let statuses := (received.splitOn "HTTP/1.1 ").drop 1 |>.map fun part => (part.take 3).toString
    requireOk (statuses == ["404", "204", "201"]) s!"Statuses {statuses} in {received}"
    requireOk (received.endsWith "\"tea\"" && lower.contains "location: /uploads/1\r\n" &&
      lower.contains "set-cookie: a=1\r\n" && lower.contains "set-cookie: b=2\r\n" &&
      !lower.contains "\r\nserver:") s!"Headers in {received}"
    let deleted := ((received.splitOn "HTTP/1.1 204")[1]!.splitOn "HTTP/1.1")[0]!.toLower
    requireOk (!deleted.contains "content-" && deleted.endsWith "\r\n\r\n") s!"204 framing {deleted}"
  run (.v4 ⟨.ofParts 127 0 0 1, 0⟩)
  -- Some sandboxes provide no IPv6 loopback address.
  let v6 : Std.Net.SocketAddress := .v6 ⟨.ofParts 0 0 0 0 0 0 0 1, 0⟩
  let available ← try
      let socket ← Std.Async.TCP.Socket.Server.mk
      socket.bind v6
      pure true
    catch _ => pure false
  if available then run v6
  IO.println s!"Live server checks passed (IPv6: {if available then "tested" else "unavailable"})"

def main : IO Unit := do
  checkRoutes
  checkDocs
  checkHandlers
  checkDecorators
  checkResponses
  checkOpenAPI
  checkServer
