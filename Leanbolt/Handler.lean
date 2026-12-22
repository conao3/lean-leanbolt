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

inductive ApiError where
  | badRequest (detail : String)
  | notFound (detail : String)
  | conflict (detail : String)
  | forbidden (detail : String)

abbrev ApiM := ExceptT ApiError IO

structure Reply where
  status : Std.Http.Status
  json : Json := .null
  allow : List Std.Http.Method := []
  /-- When set, the server sends this page instead of `json`. -/
  html : Option String := none

def Reply.error (status : Std.Http.Status) (detail : String) : Reply :=
  { status, json := Json.mkObj [("detail", .str detail)] }

def ApiError.reply : ApiError → Reply
  | .badRequest d => .error .badRequest d
  | .notFound d => .error .notFound d
  | .conflict d => .error .conflict d
  | .forbidden d => .error .forbidden d

abbrev Pairs := List (String × String)

structure Inputs where
  path : Pairs
  query : Pairs
  headers : Pairs
  body : String

inductive Source where
  | path | query | header | body
  deriving BEq

def Source.key : Source → String
  | .path => "path"
  | .query => "query"
  | .header => "header"
  | .body => "body"

structure Parameter where
  source : Source
  name : String
  schema : Json
  required : Bool := true

class Extract (α : Type) where
  param : Parameter
  read : Inputs → Validated α

class ParamCodec (α : Type) where
  codec : Codec α

instance : ParamCodec String := ⟨.string⟩
instance : ParamCodec Nat := ⟨.nat⟩
instance : ParamCodec Int := ⟨.int⟩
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

instance [c : ParamCodec α] : Extract (Path name α) where
  param := ⟨.path, name, c.codec.jsonSchema, true⟩
  read i := (scalar #[.key "path", .key name] (values i.path name)).map Path.mk

instance [c : Field α] : Extract (Query name α) where
  param := ⟨.query, name, c.schema, c.required⟩
  read i := (c.read #[.key "query", .key name] (values i.query name)).map Query.mk

instance [c : ParamCodec α] : Extract (Query name (List α)) where
  param := ⟨.query, name, Leandantic.JsonSchema.array c.codec.jsonSchema, false⟩
  read i :=
    let items := (values i.query name).toArray.map Json.str
    ((Codec.list c.codec).decode #[.key "query", .key name] (.arr items)).map Query.mk

instance [c : Field α] : Extract (Header name α) where
  param := ⟨.header, name.toLower, c.schema, c.required⟩
  read i := (c.read #[.key "header", .key name] (values i.headers name.toLower)).map Header.mk

def maxBodyBytes : Nat := 1024 * 1024

instance [c : DefaultCodec α] : Extract (Body α) where
  param := ⟨.body, "", c.codec.jsonSchema, true⟩
  read i :=
    let options : Leandantic.JsonInputOptions :=
      { rejectDuplicateKeys := true, limits := { maxBytes := maxBodyBytes } }
    match options.parse i.body with
    | .error e => .err #[{ e with loc := #[.key "body"] ++ e.loc }]
    | .ok j => (c.codec.decodeStrict #[.key "body"] j).map Body.mk

class Handler (h : Type) where
  params : List Parameter
  output : Json
  prepare : Inputs → Validated (h → ApiM Json)

private def encode [c : DefaultCodec α] (value : α) : ApiM Json := do
  let json := c.codec.encode value
  match c.codec.decodeStrict #[] json with
  | .ok _ => return json
  | .err _ => throwThe IO.Error (.userError "Invalid response")

instance [c : DefaultCodec α] : Handler (IO α) where
  params := []
  output := c.codec.jsonSchema
  prepare _ := .ok fun action => do encode (← action)

instance [c : DefaultCodec α] : Handler (ApiM α) where
  params := []
  output := c.codec.jsonSchema
  prepare _ := .ok fun action => action >>= encode

instance [a : Extract α] [b : Handler β] : Handler (α → β) where
  params := a.param :: b.params
  output := b.output
  prepare i := Validated.map2 (fun x run f => run (f x)) (a.read i) (b.prepare i)

structure Route where
  method : Std.Http.Method
  template : String
  params : List Parameter
  output : Json
  status : Std.Http.Status
  run : Inputs → IO Reply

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
      try
        match ← (invoke handler).run with
        | .ok json => return { status, json }
        | .error e => return e.reply
      catch _ => return .error .internalServerError "Internal server error"

def get (path : String) (handler : h) [Handler h] : Route := route .get path handler .ok
def post (path : String) (handler : h) [Handler h] (status : Std.Http.Status := .ok) : Route :=
  route .post path handler status
def put (path : String) (handler : h) [Handler h] : Route := route .put path handler .ok
def patch (path : String) (handler : h) [Handler h] : Route := route .patch path handler .ok
def delete (path : String) (handler : h) [Handler h] : Route := route .delete path handler .ok

structure App where
  title : String := "leanbolt"
  version : String := "0.1.0"
  openapiPath : Option String := some "/openapi.json"
  docs : List Docs := [.swagger, .redoc, .scalar]
  routes : List Route

end Leanbolt
