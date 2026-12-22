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
  let invalid : List (List Route) := [
    [get "relative" staticValue], [get "/openapi.json" staticValue],
    [get "/{bad" staticValue], [get "/{x}" staticValue], [get "/{x}" echo],
    [get "/{s}/{s}" echo], [get "/" payload], [get "/" staticValue, get "/" staticValue],
    [get "/{s}" echo, put "/{id}" (fun (_ : Path "id" Nat) => staticValue)],
    [get "/{s}/info" echo, get "/books/{s}" echo],
    [post "/" (fun (_ : Body Payload) => payload)],
    [post "/" payload (status := .noContent)],
    [get "/" (fun (_ _ : Query "x" Nat) => staticValue)],
    [get "/" (fun (_ : Header "X" String) (_ : Header "x" String) => staticValue)]
  ]
  for routes in invalid do
    requireOk (App.compile { routes }).toOption.isNone s!"Accepted invalid routes {routes.map (·.template)}"
  IO.println s!"Rejected {invalid.length} invalid route sets"

def update (calls : IO.Ref Nat) (id : Path "id" Nat) (q : Query "limit" Int)
    (active : Header "X-Active" Bool) (body : Body Payload) : IO String := do
  calls.modify (· + 1)
  return s!"{id.val}/{q.val}/{active.val}/{body.val.title.val}"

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
    post "/period" (fun (p : Body Period) => (pure p.val : IO Period))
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
  IO.println "Typed handlers, routing, validation and response checks passed"

namespace Invalid

@[get "/entries/{id}"]
def renamed (itemId : Nat) : IO Nat := pure itemId

@[post "/entries"]
def duplicate (a b : Payload) : IO String := pure (a.title.val ++ b.title.val)

@[get "/entries"]
def bodyOnGet (a : Payload) : IO Payload := pure a

example : True := by
  fail_if_success let _ : List Route := routes% [renamed]
  fail_if_success let _ : List Route := routes% [duplicate]
  fail_if_success let _ : List Route := routes% [bodyOnGet]
  fail_if_success let _ : List Route := routes% [staticValue]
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
  checkHandlers
  checkDecorators
