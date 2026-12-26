import Leanbolt.Handler

namespace Leanbolt
open Lean

namespace OpenAPI

private def validationError : Json := json% {
  "type": "object", "required": ["detail"],
  "properties": {"detail": {"type": "array", "items": {
    "type": "object", "required": ["loc", "code", "msg"],
    "properties": {
      "loc": {"type": "array", "items": {"type": ["string", "integer"]}},
      "code": {"type": "string"}, "msg": {"type": "string"}
    }
  }}}
}

private def errorSchema : Json := json% {
  "type": "object", "required": ["detail"], "properties": {"detail": {"type": "string"}}
}

private def response (description : String) (schema : Json) : Json :=
  json% {"description": $description, "content": {"application/json": {"schema": $schema}}}

/-- OpenAPI ignores header parameters with these names, so they are left out. -/
private def ignoredHeaders : List String := ["accept", "authorization", "content-type"]

private def isListed (p : Parameter) : Bool :=
  match p.source with
  | .path | .query => true
  | .header => !ignoredHeaders.contains p.name.toLower
  | .body | .bearer => false

private def parameter (p : Parameter) : Json :=
  let style := match p.repeated, p.source with
    | true, .query => [("style", Json.str "form"), ("explode", Json.bool true)]
    | true, .header => [("style", Json.str "simple"), ("explode", Json.bool false)]
    | _, _ => []
  Json.mkObj ([("name", Json.str p.name), ("in", .str p.source.key), ("required", .bool p.required),
    ("schema", p.schema)] ++ style)

private def identifier (s : String) : String :=
  s.map fun c => if c.isAlphanum then c else '_'

/-- `GET /items/{id}` becomes `get_items_by_id`. -/
private def baseId (r : Route) : String :=
  let parts := ((r.template.splitOn "/").filter (!·.isEmpty)).map fun part =>
    if part.startsWith "{" then "by_" ++ identifier ((part.drop 1).dropEnd 1).toString
    else identifier part
  String.intercalate "_" ((toString r.method).toLower :: if parts.isEmpty then ["root"] else parts)

/-- Append the first free suffix. One of `used.length + 1` candidates is always free. -/
private def freshId (used : List String) (base : String) : String :=
  if !used.contains base then base else
  let candidates := base :: (List.range used.length).map fun i => s!"{base}_{i + 2}"
  (candidates.find? (!used.contains ·)).getD base

/-- Pair every route with a distinct ID. Explicit IDs take priority over derived ones. -/
private def withIds (routes : List Route) : List (Route × String) := Id.run do
  let mut used := routes.filterMap (·.operationId)
  let mut out := []
  for r in routes do
    let id ← match r.operationId with
      | some id => pure id
      | none =>
        let id := freshId used (baseId r)
        used := id :: used
        pure id
    out := (r, id) :: out
  return out.reverse

private def operation (r : Route) (id : String) : Json := Id.run do
  let mut fields := [("operationId", Json.str id)]
  if let some summary := r.summary then fields := ("summary", .str summary) :: fields
  if let some description := r.description then fields := ("description", .str description) :: fields
  unless r.tags.isEmpty do fields := ("tags", toJson r.tags) :: fields
  let params := (r.params.filter isListed).map parameter
  unless params.isEmpty do fields := ("parameters", .arr params.toArray) :: fields
  if let some body := r.params.find? (·.source == .body) then
    let request := json% {"required": true, "content": {"application/json": {"schema": $(body.schema)}}}
    fields := ("requestBody", request) :: fields
  let success := match r.output with
    | some schema => response "Success" schema
    | none => json% {"description": "Success"}
  let mut responses := [(toString r.status.toCode, success), ("default", response "Error" errorSchema)]
  if r.params.any (·.source == .bearer) then
    fields := ("security", json% [{"bearerAuth": []}]) :: fields
    responses := ("401", response "Bearer token required" errorSchema) :: responses
  if r.params.any (·.source != .bearer) then
    responses := ("422", response "Request validation failed" validationError) :: responses
  return Json.mkObj (("responses", Json.mkObj responses) :: fields)

def document (app : App) : Json :=
  let routes := withIds app.routes
  let paths := (app.routes.map (·.template)).eraseDups.map fun path =>
    let here := routes.filter (·.1.template == path)
    (path, Json.mkObj (here.map fun (r, id) => ((toString r.method).toLower, operation r id)))
  let base := [("openapi", Json.str "3.1.0"),
    ("info", json% {"title": $(app.title), "version": $(app.version)}),
    ("paths", Json.mkObj paths)]
  let secured := app.routes.any fun r => r.params.any (·.source == .bearer)
  let components := json% {"securitySchemes": {"bearerAuth": {"type": "http", "scheme": "bearer"}}}
  Json.mkObj (if secured then ("components", components) :: base else base)

end OpenAPI
end Leanbolt
