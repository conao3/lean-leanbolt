import Leandantic
import Std.Http
import Leanbolt.Docs

namespace Leanbolt
open Lean
open Leandantic (Codec DefaultCodec Validated ErrorDetail)

structure Path (name : String) (α : Type) where
  val : α

structure Query (name : String) (α : Type) where
  val : α

structure Header (name : String) (α : Type) where
  val : α

structure Body (α : Type) where
  val : α

/-- An extracted `Authorization: Bearer` credential. The handler decides whether it is valid. -/
structure BearerToken where
  val : String

abbrev Pairs := List (String × String)

inductive ApiError where
  | badRequest (detail : String)
  | unauthorized (detail : String)
  | forbidden (detail : String)
  | notFound (detail : String)
  | conflict (detail : String)
  | tooManyRequests (detail : String) (retryAfter : Option Nat := none)
  /-- Any `4xx` or `5xx` status. Another status is reported as an internal error. -/
  | custom (status : Std.Http.Status) (detail : String) (headers : Pairs := [])

abbrev ApiM := ExceptT ApiError IO

structure Reply where
  status : Std.Http.Status
  json : Json := .null
  allow : List Std.Http.Method := []
  /-- When set, the server sends this page instead of `json`. -/
  html : Option String := none
  headers : Pairs := []

def Reply.error (status : Std.Http.Status) (detail : String) : Reply :=
  { status, json := Json.mkObj [("detail", .str detail)] }

def ApiError.reply : ApiError → Reply
  | .badRequest d => .error .badRequest d
  | .unauthorized d =>
    { Reply.error .unauthorized d with headers := [("WWW-Authenticate", "Bearer")] }
  | .forbidden d => .error .forbidden d
  | .notFound d => .error .notFound d
  | .conflict d => .error .conflict d
  | .tooManyRequests d retryAfter =>
    { Reply.error .tooManyRequests d with
      headers := retryAfter.toList.map fun seconds => ("Retry-After", toString seconds) }
  | .custom status d headers => { Reply.error status d with headers }

/-- Default request body limit of an `App`, in bytes. -/
def defaultMaxBodyBytes : Nat := 1024 * 1024

structure Inputs where
  path : Pairs
  query : Pairs
  headers : Pairs
  body : String
  maxBodyBytes : Nat := defaultMaxBodyBytes

inductive Source where
  | path | query | header | body | bearer
  deriving BEq

def Source.key : Source → String
  | .path => "path"
  | .query => "query"
  | .header => "header"
  | .body => "body"
  | .bearer => "bearer"

structure Parameter where
  source : Source
  name : String
  schema : Json
  required : Bool := true
  /-- Whether the parameter collects several values into a list. -/
  repeated : Bool := false

class Extract (α : Type) where
  param : Parameter
  read : Inputs → Validated α

class ParamCodec (α : Type) where
  codec : Codec α

instance : ParamCodec String := ⟨.string⟩

private def canonicalNat (s : String) : Bool :=
  s == "0" || (!s.isEmpty && !s.startsWith "0" && s.toList.all (·.isDigit))

private def canonicalInt (s : String) : Bool :=
  if s.startsWith "-" then s != "-0" && canonicalNat (s.drop 1).toString else canonicalNat s

/-- Restrict string input to the canonical decimal form before the usual decoding. -/
private def canonical (c : Codec α) (accepts : String → Bool) (code : Leandantic.ErrorCode) :
    Codec α where
  decode p j := match j with
    | .str s =>
      if accepts s then c.decode p j
      else .fail p code "Input should be an integer in canonical decimal form" j
    | j => c.decode p j
  decodeStrict := c.decodeStrict
  encode := c.encode
  jsonSchema := c.jsonSchema

instance : ParamCodec Nat := ⟨canonical .nat canonicalNat .natParsing⟩
instance : ParamCodec Int := ⟨canonical .int canonicalInt (.custom "int_parsing")⟩
instance : ParamCodec Bool := ⟨.bool⟩

private def scalar [c : ParamCodec α] (loc : Leandantic.Path) (values : List String) :
    Validated α :=
  match values with
  | [] => .fail loc .missing "Field required"
  | [s] => c.codec.decode loc (.str s)
  | _ => .fail loc (.custom "duplicate") "Expected a single value"

class Field (α : Type) where
  schema : Json
  required : Bool
  read : Leandantic.Path → List String → Validated α

instance [c : ParamCodec α] : Field α :=
  ⟨c.codec.jsonSchema, true, scalar⟩

instance [c : ParamCodec α] : Field (Option α) where
  schema := c.codec.jsonSchema
  required := false
  read loc values := if values.isEmpty then .ok none else (scalar loc values).map some

private def values (pairs : Pairs) (name : String) :=
  pairs.filterMap fun (k, v) => if k == name then some v else none

private def listParameter (source : Source) (name : String) (c : Codec α) : Parameter :=
  { source, name, schema := Leandantic.JsonSchema.array c.jsonSchema, required := false,
    repeated := true }

private def decodeList (c : Codec α) (loc : Leandantic.Path) (items : List String) :
    Validated (List α) :=
  (Codec.list c).decode loc (.arr (items.toArray.map Json.str))

instance [c : ParamCodec α] : Extract (Path name α) where
  param := { source := .path, name, schema := c.codec.jsonSchema }
  read i := (scalar #[.key "path", .key name] (values i.path name)).map Path.mk

instance [c : Field α] : Extract (Query name α) where
  param := { source := .query, name, schema := c.schema, required := c.required }
  read i := (c.read #[.key "query", .key name] (values i.query name)).map Query.mk

instance [c : ParamCodec α] : Extract (Query name (List α)) where
  param := listParameter .query name c.codec
  read i := (decodeList c.codec #[.key "query", .key name] (values i.query name)).map Query.mk

instance [c : Field α] : Extract (Header name α) where
  param := { source := .header, name, schema := c.schema, required := c.required }
  read i := (c.read #[.key "header", .key name] (values i.headers name.toLower)).map Header.mk

/-- Repeated header lines and comma-separated elements form one list. Empty elements are skipped. -/
instance [c : ParamCodec α] : Extract (Header name (List α)) where
  param := listParameter .header name c.codec
  read i :=
    let items := (values i.headers name.toLower).flatMap fun line =>
      ((line.splitOn ",").map (·.trimAscii.toString)).filter (!·.isEmpty)
    (decodeList c.codec #[.key "header", .key name] items).map Header.mk

private def isToken68 (s : String) : Bool :=
  let body := s.dropEndWhile (· == '=')
  !body.isEmpty && body.toString.toList.all fun c => c.isAlphanum || "-._~+/".toList.contains c

/-- The token of a single well-formed `Authorization: Bearer` header. -/
def bearerToken? (headers : Pairs) : Option String := do
  let [raw] := values headers "authorization" | none
  let scheme := (raw.takeWhile (· != ' ')).toString
  guard (scheme.toLower == "bearer")
  let token := (raw.drop scheme.length).trimAscii.toString
  guard (isToken68 token)
  return token

/-- `CompiledApp` answers `401` before reading other inputs when the token is absent. -/
instance : Extract BearerToken where
  param := { source := .bearer, name := "Authorization", schema := .null }
  read i := match bearerToken? i.headers with
    | some token => .ok ⟨token⟩
    | none => .fail #[.key "header", .key "Authorization"] .missing "Bearer token required"

instance [c : DefaultCodec α] : Extract (Body α) where
  param := { source := .body, name := "", schema := c.codec.jsonSchema }
  read i :=
    let options : Leandantic.JsonInputOptions :=
      { rejectDuplicateKeys := true, limits := { maxBytes := i.maxBodyBytes } }
    match options.parse i.body with
    | .error e => .err #[{ e with loc := #[.key "body"] ++ e.loc }]
    | .ok j => (c.codec.decodeStrict #[.key "body"] j).map Body.mk

/-! ## Responses

A codec with a strict round-trip proof always produces JSON that passes strict decoding, so
those responses skip the runtime check. These instances expose the proofs of `leandantic`
through `DefaultCodec`. -/

section Lawful
open Leandantic.Codec (LawfulStrict NonNull)

instance : LawfulStrict (DefaultCodec.codec (α := String)) := inferInstanceAs (LawfulStrict .string)
instance : LawfulStrict (DefaultCodec.codec (α := Nat)) := inferInstanceAs (LawfulStrict .nat)
instance : LawfulStrict (DefaultCodec.codec (α := Int)) := inferInstanceAs (LawfulStrict .int)
instance : LawfulStrict (DefaultCodec.codec (α := Bool)) := inferInstanceAs (LawfulStrict .bool)
instance : NonNull (DefaultCodec.codec (α := String)) := inferInstanceAs (NonNull .string)
instance : NonNull (DefaultCodec.codec (α := Nat)) := inferInstanceAs (NonNull .nat)
instance : NonNull (DefaultCodec.codec (α := Int)) := inferInstanceAs (NonNull .int)
instance : NonNull (DefaultCodec.codec (α := Bool)) := inferInstanceAs (NonNull .bool)

instance [c : DefaultCodec α] [LawfulStrict c.codec] :
    LawfulStrict (DefaultCodec.codec (α := List α)) :=
  inferInstanceAs (LawfulStrict (.list c.codec))
instance [c : DefaultCodec α] : NonNull (DefaultCodec.codec (α := List α)) :=
  inferInstanceAs (NonNull (.list c.codec))
instance [c : DefaultCodec α] [LawfulStrict c.codec] [NonNull c.codec] :
    LawfulStrict (DefaultCodec.codec (α := Option α)) :=
  inferInstanceAs (LawfulStrict (.option c.codec))
instance [Leandantic.Model α] [Leandantic.LawfulModel α] :
    LawfulStrict (DefaultCodec.codec (α := α)) :=
  inferInstanceAs (LawfulStrict (.model α))
instance [Leandantic.Model α] : NonNull (DefaultCodec.codec (α := α)) :=
  inferInstanceAs (NonNull (.model α))

end Lawful

structure Rendered where
  json : Json
  headers : Pairs := []

/-- A success value with extra response headers, such as `Location`. -/
structure WithHeaders (α : Type) where
  val : α
  headers : Pairs

class Respond (α : Type) where
  /-- Schema of the response body, or `none` for an empty `204` response. -/
  output : Option Json
  /-- Whether `render` decodes the encoded value again before returning it. -/
  revalidates : Bool
  render : α → Except String Rendered

instance : Respond Unit := ⟨none, false, fun _ => .ok { json := .null }⟩

instance (priority := low) [c : DefaultCodec α] : Respond α where
  output := some c.codec.jsonSchema
  revalidates := true
  render value :=
    let json := c.codec.encode value
    match c.codec.decodeStrict #[] json with
    | .ok _ => .ok { json }
    | .err errors =>
      .error s!"Invalid response: {(Json.arr (errors.map fun e => e.toJson)).compress}"

instance [c : DefaultCodec α] [Leandantic.Codec.LawfulStrict c.codec] : Respond α where
  output := some c.codec.jsonSchema
  revalidates := false
  render value := .ok { json := c.codec.encode value }

instance [r : Respond α] : Respond (WithHeaders α) where
  output := r.output
  revalidates := r.revalidates
  render value := do
    let payload ← r.render value.val
    return { payload with headers := payload.headers ++ value.headers }

class Handler (h : Type) where
  params : List Parameter
  output : Option Json
  prepare : Inputs → Validated (h → ApiM Rendered)

private def render [r : Respond α] (value : α) : ApiM Rendered :=
  match r.render value with
  | .ok payload => return payload
  | .error msg => throwThe IO.Error (.userError msg)

instance [r : Respond α] : Handler (IO α) where
  params := []
  output := r.output
  prepare _ := .ok fun action => do render (← action)

instance [r : Respond α] : Handler (ApiM α) where
  params := []
  output := r.output
  prepare _ := .ok fun action => action >>= render

instance [a : Extract α] [b : Handler β] : Handler (α → β) where
  params := a.param :: b.params
  output := b.output
  prepare i := Validated.map2 (fun x run f => run (f x)) (a.read i) (b.prepare i)

/-- `204` for handlers that return `Unit`, and `200` for all others. -/
def Handler.defaultStatus (h : Type) [c : Handler h] : Std.Http.Status :=
  if c.output.isNone then .noContent else .ok

structure Route where
  method : Std.Http.Method
  template : String
  params : List Parameter
  output : Option Json
  status : Std.Http.Status
  /-- Uncaught exceptions become `500` responses and are passed to `App.onError`. -/
  run : Inputs → IO Reply
  /-- OpenAPI `operationId`. The default is derived from the method and the template. -/
  operationId : Option String := none
  summary : Option String := none
  description : Option String := none
  tags : List String := []

private def framingHeaders : List String :=
  ["connection", "content-length", "content-type", "transfer-encoding"]

private def checkHeaders (headers : Pairs) : IO Unit :=
  for (name, value) in headers do
    if (Std.Http.Header.Name.ofString? name).isNone then
      throw (.userError s!"Invalid response header name {name.quote}")
    if (Std.Http.Header.Value.ofString? value).isNone then
      throw (.userError s!"Invalid value for response header '{name}'")
    if framingHeaders.contains name.toLower then
      throw (.userError s!"Response header '{name}' is set by the server")

private def route (method : Std.Http.Method) (template : String) (handler : h) [c : Handler h]
    (status : Std.Http.Status) : Route where
  method := method
  template := template
  params := c.params
  output := c.output
  status := status
  run i := do
    match c.prepare i with
    | .err errors =>
      let detail := Json.arr (errors.map fun e => e.toJson)
      return { status := .unprocessableEntity, json := Json.mkObj [("detail", detail)] }
    | .ok invoke =>
      let reply : Reply ← match ← (invoke handler).run with
        | .ok { json, headers } => pure { status, json, headers }
        | .error e =>
          let reply := e.reply
          unless reply.status.isError do
            throw (.userError s!"ApiError.custom expects a 4xx or 5xx status, got {reply.status.toCode}")
          pure reply
      checkHeaders reply.headers
      return reply

def get (path : String) (handler : h) [Handler h]
    (status : Std.Http.Status := Handler.defaultStatus h) : Route :=
  route .get path handler status
def post (path : String) (handler : h) [Handler h]
    (status : Std.Http.Status := Handler.defaultStatus h) : Route :=
  route .post path handler status
def put (path : String) (handler : h) [Handler h]
    (status : Std.Http.Status := Handler.defaultStatus h) : Route :=
  route .put path handler status
def patch (path : String) (handler : h) [Handler h]
    (status : Std.Http.Status := Handler.defaultStatus h) : Route :=
  route .patch path handler status
def delete (path : String) (handler : h) [Handler h]
    (status : Std.Http.Status := Handler.defaultStatus h) : Route :=
  route .delete path handler status

structure App where
  title : String := "leanbolt"
  version : String := "0.1.0"
  openapiPath : Option String := some "/openapi.json"
  docs : List Docs := [.swagger, .redoc, .scalar]
  routes : List Route
  /-- Largest accepted request body in bytes. Larger bodies return `413`. -/
  maxBodyBytes : Nat := defaultMaxBodyBytes
  /-- Receives the cause of every `500` response. The client never sees it. -/
  onError : IO.Error → IO Unit := fun e => IO.eprintln s!"leanbolt: {e}"

end Leanbolt
