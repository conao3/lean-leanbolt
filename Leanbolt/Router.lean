import Leanbolt.BodyLimit
import Leanbolt.Handler
import Leanbolt.OpenAPI

namespace Leanbolt
open Lean

private inductive Segment where
  | literal (text : String)
  | capture (name : String)
  deriving BEq

private def validName (s : String) : Bool :=
  !s.isEmpty && s.toList.all fun c => c.isAlphanum || "-._~".toList.contains c

private def parseTemplate (path : String) : Except String (List Segment) := do
  if path == "/" then return []
  unless path.startsWith "/" do throw "Expected an absolute path"
  ((path.drop 1).toString.splitOn "/").mapM fun part => do
    if part.startsWith "{" && part.endsWith "}" then
      let name := ((part.drop 1).dropEnd 1).toString
      unless validName name do throw s!"Invalid path parameter '{name}'"
      return .capture name
    unless validName part && part != "." && part != ".." do throw s!"Invalid segment '{part}'"
    return .literal part

private def captureNames (segments : List Segment) : List String :=
  segments.filterMap fun
    | .capture n => some n
    | _ => none

def templateParameters (path : String) : Except String (List String) :=
  captureNames <$> parseTemplate path

private structure Entry where
  segments : List Segment
  route : Route

/-- A built-in `GET` page. It answers every method on its path ahead of user routes. -/
private structure Page where
  segments : List Segment
  reply : Reply

private def staticPath (path : String) : Except String (List Segment) := do
  let segments ← parseTemplate path
  if let name :: _ := captureNames segments then
    throw s!"Placeholder '{name}' is not allowed in a static path"
  return segments

private def builtinPages (app : App) : Except String (List Page) := do
  let some specPath := app.openapiPath
    | unless app.docs.isEmpty do throw "docs requires openapiPath (set 'docs := []' to disable both)"
      return []
  let specSegments ← (staticPath specPath).mapError fun msg => s!"openapiPath '{specPath}': {msg}"
  let mut pages : List Page := [⟨specSegments, { status := .ok, json := OpenAPI.document app }⟩]
  for d in app.docs do
    let segments ← (staticPath d.path).mapError fun msg => s!"docs '{d.path}': {msg}"
    if segments == specSegments then throw s!"docs '{d.path}': Path already used by openapiPath"
    if pages.any (·.segments == segments) then throw s!"docs '{d.path}': Duplicate docs path"
    pages := pages ++ [⟨segments, { status := .ok, html := some (d.ui.render app.title specPath) }⟩]
  return pages

private def checkRoute (pages : List Page) (r : Route) : Except String Entry := do
  unless [.get, .post, .put, .patch, .delete].contains r.method do
    throw s!"Unsupported method '{r.method}' (expected GET, POST, PUT, PATCH or DELETE)"
  unless [Std.Http.Status.ok, .created, .accepted, .noContent].contains r.status do
    throw s!"Unsupported success status {r.status.toCode} (expected 200, 201, 202 or 204)"
  if r.status == .noContent && r.output.isSome then
    throw "Status 204 requires a handler that returns Unit"
  if r.status != .noContent && r.output.isNone then
    throw s!"A handler that returns Unit requires status 204, got {r.status.toCode}"
  let segments ← parseTemplate r.template
  if pages.any (·.segments == segments) then throw s!"Reserved path '{r.template}'"
  let captures := captureNames segments
  let mut keys := []
  for p in r.params do
    let norm := if p.source == .header then p.name.toLower else p.name
    let key := (p.source, norm)
    if keys.contains key then
      if p.source == .body then throw "Duplicate body parameter"
      else throw s!"Duplicate {p.source.key} parameter '{p.name}'"
    keys := key :: keys
    match p.source with
    | .body =>
      if r.method == .get || r.method == .delete then
        throw s!"{r.method} routes cannot accept a request body"
    | .header =>
      if (Std.Http.Header.Name.ofString? norm).map (·.value) != some norm then
        throw s!"Invalid header name '{p.name}'"
      if norm == "content-type" then
        throw s!"Reserved header '{p.name}' cannot be extracted"
    | .bearer => pure ()
    | .query =>
      unless validName p.name do throw s!"Invalid query parameter name '{p.name}'"
    | .path =>
      unless captures.contains p.name do throw s!"Unknown path parameter '{p.name}'"
  let mut seenCaptures : List String := []
  for name in captures do
    if seenCaptures.contains name then throw s!"Repeated path placeholder '{name}'"
    seenCaptures := name :: seenCaptures
  for name in captures do
    unless keys.contains (.path, name) do throw s!"Missing Path argument for '{name}'"
  return ⟨segments, r⟩

private def specificity (segments : List Segment) : Nat :=
  segments.countP fun | .literal _ => true | _ => false

private def prioritize (entries : List Entry) : List Entry :=
  entries.mergeSort fun a b => specificity a.segments >= specificity b.segments

private theorem prioritize_perm (entries : List Entry) :
    (prioritize entries).Perm entries :=
  List.mergeSort_perm _ _

private theorem fixed_first (entries : List Entry) :
    (prioritize entries).Pairwise fun a b =>
      a.segments.length = b.segments.length →
      (∀ n, Segment.capture n ∉ b.segments) →
      (∀ n, Segment.capture n ∉ a.segments) := by
  have sorted : (prioritize entries).Pairwise fun a b =>
      specificity a.segments ≥ specificity b.segments := by
    unfold prioritize
    apply List.Pairwise.imp (fun h => of_decide_eq_true h)
    apply List.pairwise_mergeSort
    · intro a b c
      simp only [decide_eq_true_eq]
      omega
    · intro a b
      simp only [Bool.or_eq_true, decide_eq_true_eq]
      omega
  refine sorted.imp ?_
  intro a b order len fixed n mem
  have full : specificity b.segments = b.segments.length := by
    apply List.countP_eq_length.mpr
    intro seg h
    cases seg with
    | literal _ => rfl
    | capture name => exact (fixed name h).elim
  have upper : specificity a.segments ≤ a.segments.length := List.countP_le_length
  have eq : specificity a.segments = a.segments.length := by omega
  exact Bool.false_ne_true (List.countP_eq_length.mp eq _ mem)

private def checkPair (a b : Entry) : Except String Unit := do
  if a.segments.length != b.segments.length then return
  let mut more := false
  let mut less := false
  for x in a.segments, y in b.segments do
    match x, y with
    | .literal s, .literal t => if s != t then return
    | .literal _, .capture _ => more := true
    | .capture _, .literal _ => less := true
    | _, _ => pure ()
  if more != less then return
  if a.segments == b.segments && a.route.method != b.route.method then return
  throw s!"Conflicting routes {a.route.method} {a.route.template} and {b.route.method} {b.route.template}"

structure CompiledApp where
  private mk ::
  private entries : List Entry
  private pages : List Page
  maxBodyBytes : Nat
  onError : IO.Error → IO Unit
  openapi : Json

def App.compile (app : App) : Except String CompiledApp := do
  let pages ← builtinPages app
  let mut ids := []
  for id in app.routes.filterMap (·.operationId) do
    if id.isEmpty then throw "operationId must not be empty"
    if ids.contains id then throw s!"Duplicate operationId '{id}'"
    ids := id :: ids
  let mut entries := []
  for r in app.routes do
    let e ← (checkRoute pages r).mapError fun msg => s!"{r.method} {r.template}: {msg}"
    for other in entries do checkPair e other
    entries := e :: entries
  return ⟨prioritize entries, pages, app.maxBodyBytes, app.onError, OpenAPI.document app⟩

private def bindPath (segments : List Segment) (path : List String) : Option Pairs := do
  guard (segments.length == path.length)
  let mut bindings := []
  for part in segments, s in path do
    match part with
    | .literal t => guard (s == t)
    | .capture n =>
      guard (!s.isEmpty)
      bindings := (n, s) :: bindings
  return bindings

private def hasNul (s : String) : Bool :=
  s.contains (Char.ofNat 0)

private def decodeSegment (seg : Std.Http.URI.EncodedSegment) : Option String := do
  let s ← seg.decode
  guard (!hasNul s)
  return s

private def decodeQuery (uri : Std.Http.RequestTarget) : Option Pairs :=
  uri.query.toArray.toList.mapM fun (k, v) => do
    let key ← k.decode
    let val ← v.elim (some "") (·.decode)
    guard (!hasNul key && !hasNul val)
    return (key, val)

private def validJsonContentType (headers : Pairs) : Bool :=
  match headers.filterMap fun (k, v) => if k == "content-type" then some v else none with
  | [raw] =>
    match raw.splitOn ";" with
    | [] => false
    | media :: params =>
      media.trimAscii.toString.toLower == "application/json" &&
      params.all fun param =>
        match param.trimAscii.toString.splitOn "=" with
        | [] => true
        | k :: vs =>
          if k.trimAscii.toString.toLower != "charset" then true
          else match vs with
            | [] => false
            | _ =>
              let v := (String.intercalate "=" vs).trimAscii.toString
              let v :=
                if v.length ≥ 2 && v.startsWith "\"" && v.endsWith "\"" then
                  ((v.drop 1).dropEnd 1).toString
                else v
              v.trimAscii.toString.toLower == "utf-8"
  | _ => false

def tooLarge : Reply := .error .payloadTooLarge "Request body too large"

/-- Methods for an `Allow` header. `GET` implies `HEAD`, and every path answers `OPTIONS`. -/
private def allowed (methods : List Std.Http.Method) : List Std.Http.Method :=
  methods ++ (if methods.contains .get then [.head] else []) ++ [.options]

private def otherMethod (request : Std.Http.Method) (methods : List Std.Http.Method) : Reply :=
  if request == .options then { status := .noContent, allow := allowed methods }
  else { Reply.error .methodNotAllowed "Method not allowed" with allow := allowed methods }

/-- What remains after routing on the request head. -/
inductive Dispatch where
  /-- The answer does not depend on the body. -/
  | reply (action : IO Reply)
  /-- The answer needs the complete body. -/
  | withBody (action : ByteArray → IO Reply)

private def CompiledApp.invoke (app : CompiledApp) (route : Route) (inputs : Inputs) : IO Reply := do
  try route.run inputs
  catch e =>
    try app.onError e catch _ => pure ()
    return .error .internalServerError "Internal server error"

/-- Route a request by its head, so `404`, `405`, `401` and `415` need no body. -/
def CompiledApp.dispatch (app : CompiledApp) (request : Std.Http.Request.Head) : Dispatch := Id.run do
  let answer := fun reply => Dispatch.reply (pure reply)
  if request.method == .options && request.uri matches .asteriskForm then
    let methods := app.entries.map (·.route.method)
    return answer (otherMethod .options (if app.pages.isEmpty then methods else .get :: methods).eraseDups)
  let badURI := answer (.error .badRequest "Invalid request target")
  unless request.uri.path.absolute do return badURI
  let some path := request.uri.path.segments.toList.mapM decodeSegment | return badURI
  let some query := decodeQuery request.uri | return badURI
  let method := if request.method == .head then .get else request.method
  if let some page := app.pages.find? fun p => (bindPath p.segments path).isSome then
    return answer (if method == .get then page.reply else otherMethod method [.get])
  let mut methods : List Std.Http.Method := []
  for entry in app.entries do
    if let some bindings := bindPath entry.segments path then
      let route := entry.route
      if route.method == method then
        let headers := request.headers.toList.map fun (k, v) => (k.value, toString v)
        if route.params.any (·.source == .bearer) && (bearerToken? headers).isNone then
          return answer (ApiError.unauthorized "Bearer token required").reply
        let inputs : Inputs := ⟨bindings, query, headers, "", app.maxBodyBytes⟩
        unless route.params.any (·.source == .body) do return .reply (app.invoke route inputs)
        unless validJsonContentType headers do
          return answer (.error .unsupportedMediaType "Expected application/json")
        return .withBody fun bytes => do
          let some body := String.fromUTF8? bytes | return .error .badRequest "Invalid UTF-8"
          app.invoke route { inputs with body }
      unless methods.contains route.method do methods := methods ++ [route.method]
  if methods.isEmpty then return answer (.error .notFound "Not found")
  return answer (otherMethod method methods)

/-- Answer a request in memory. Routes without a `Body` ignore `bytes`. -/
def CompiledApp.handle (app : CompiledApp) (request : Std.Http.Request.Head)
    (bytes : ByteArray := .empty) : IO Reply :=
  match app.dispatch request with
  | .reply action => action
  | .withBody action =>
    if exceedsLimit app.maxBodyBytes 0 bytes.size then return tooLarge else action bytes

end Leanbolt
