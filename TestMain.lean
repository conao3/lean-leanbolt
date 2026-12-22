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

def main : IO Unit := do
  checkRoutes
  checkHandlers
