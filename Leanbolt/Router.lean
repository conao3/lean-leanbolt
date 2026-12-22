import Leanbolt.BodyLimit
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
      unless validName name do throw "Invalid path parameter"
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

private def checkRoute (r : Route) : Except String Entry := do
  unless [.get, .post, .put, .patch, .delete].contains r.method do throw "Unsupported method"
  unless [Std.Http.Status.ok, .created, .accepted].contains r.status do
    throw "Expected a JSON success status (200, 201 or 202)"
  if r.template == "/openapi.json" then throw "Reserved path"
  let segments ← parseTemplate r.template
  let captures := captureNames segments
  let mut keys := []
  for p in r.params do
    let key := (p.source, p.name)
    if keys.contains key then throw s!"Duplicate {p.source.key} {p.name}"
    keys := key :: keys
    match p.source with
    | .body =>
      if r.method == .get || r.method == .delete then throw "Unexpected body"
    | .header =>
      if (Std.Http.Header.Name.ofString? p.name).map (·.value) != some p.name ||
          ["content-type", "authorization", "accept"].contains p.name then
        throw s!"Invalid or reserved header {p.name}"
    | .query => unless validName p.name do throw "Invalid query name"
    | .path => unless captures.contains p.name do throw s!"Unknown path parameter {p.name}"
  unless captures.eraseDups == captures do throw "Repeated placeholder"
  for name in captures do
    unless keys.contains (.path, name) do throw s!"Missing Path argument for {name}"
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
  openapi : Json

def App.compile (app : App) : Except String CompiledApp := do
  let mut entries := []
  for r in app.routes do
    let e ← (checkRoute r).mapError fun msg => s!"{r.method} {r.template}: {msg}"
    for other in entries do checkPair e other
    entries := e :: entries
  return ⟨prioritize entries, OpenAPI.document app⟩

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

private def decodeQuery (uri : Std.Http.RequestTarget) : Option Pairs :=
  uri.query.toArray.toList.mapM fun (k, v) => do
    return (← k.decode, ← v.elim (some "") (·.decode))

def tooLarge : Reply := .error .payloadTooLarge "Request body too large"

private def wrongMethod (methods : List Std.Http.Method) : Reply :=
  { Reply.error .methodNotAllowed "Method not allowed" with allow := methods }

def CompiledApp.handle (app : CompiledApp) (request : Std.Http.Request.Head)
    (bytes : ByteArray := .empty) : IO Reply := do
  if exceedsLimit maxBodyBytes 0 bytes.size then return tooLarge
  let badURI := Reply.error .badRequest "Invalid request target"
  unless request.uri.path.absolute do return badURI
  let some path := request.uri.path.segments.toList.mapM (·.decode) | return badURI
  let some query := decodeQuery request.uri | return badURI
  if path == ["openapi.json"] then
    if request.method != .get then return wrongMethod [.get]
    return { status := .ok, json := app.openapi }
  for entry in app.entries do
    if let some bindings := bindPath entry.segments path then
      let group := app.entries.filter (·.segments == entry.segments)
      let some target := group.find? (·.route.method == request.method)
        | return wrongMethod (group.map (·.route.method))
      let headers := request.headers.toList.map fun (k, v) => (k.value, toString v)
      if target.route.params.any (·.source == .body) then
        let types := headers.filterMap fun (k, v) => if k == "content-type" then some v else none
        let media := types.map fun s => (s.takeWhile (· != ';')).trimAscii.toString.toLower
        unless media == ["application/json"] do
          return .error .unsupportedMediaType "Expected application/json"
      let some body := String.fromUTF8? bytes | return .error .badRequest "Invalid UTF-8"
      return ← target.route.run ⟨bindings, query, headers, body⟩
  return .error .notFound "Not found"

end Leanbolt
