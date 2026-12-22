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
    ([post "/" payload (status := .noContent)], "Unsupported success status 204"),
    ([get "/" (fun (_ _ : Query "x" Nat) => staticValue)], "Duplicate query parameter 'x'"),
    ([get "/" (fun (_ : Header "X" String) (_ : Header "x" String) => staticValue)],
      "Duplicate header parameter 'x'"),
    ([get "/" (fun (_ : Header "Authorization" String) => staticValue)],
      "Reserved header 'authorization' cannot be extracted"),
    ([{ (get "/" staticValue) with params := [⟨.header, "Authorization", .null, true⟩] }],
      "Reserved header 'Authorization' cannot be extracted"),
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
    for m in [Std.Http.Method.post, .put, .delete, .head] do
      let r ← request app m url
      requireOk (r.status == .methodNotAllowed && r.allow == [.get] && r.html.isNone)
        s!"{m} {url} expected 405 Allow: GET"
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
  requireOk ((← request moved .post "/spec.json").allow == [.get]) "POST /spec.json expected Allow: GET"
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
  let app ← IO.ofExcept (App.compile { routes := [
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
      delFixed.allow.contains .put && delFixed.allow.contains .get && delFixed.allow.length == 2)
    s!"Expected Allow with PUT and GET, got {delFixed.allow}"

  -- /openapi.json method handling
  let getSpec ← app.handle { method := .get, version := .v11, uri := .originForm! "/openapi.json" }
  requireOk (getSpec.status == .ok) "GET /openapi.json failed"
  let postSpec ← app.handle { method := .post, version := .v11, uri := .originForm! "/openapi.json" }
  requireOk (postSpec.status == .methodNotAllowed && postSpec.allow == [.get])
    "POST /openapi.json expected 405 Allow: GET"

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

  -- All 4 ApiError variants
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
    s!"/scalars?n={overDigits}&i=0&b=true",
    s!"/scalars?n=0&i=-{overDigits}&b=true"
  ] do
    let r ← app.handle { method := .get, version := .v11, uri := .originForm! url }
    requireOk (r.status == .unprocessableEntity) s!"Expected 422 for scalar boundary {url}, got {r.status}"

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
  requireOk (blocked.status == .methodNotAllowed && blocked.allow == [.get])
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

def main : IO Unit := do
  checkRoutes
  checkDocs
  checkHandlers
  checkDecorators
