import Leanbolt.Handler

namespace Leanbolt
open Lean

structure App where
  title : String := "leanbolt"
  version : String := "0.1.0"
  routes : List Route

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

private def parameter (p : Parameter) : Json :=
  json% {"name": $(p.name), "in": $(p.source.key), "required": $(p.required), "schema": $(p.schema)}

private def operation (r : Route) : Json := Id.run do
  let params := (r.params.filter (·.source != .body)).map parameter
  let mut fields := [("parameters", Json.arr params.toArray)]
  if let some body := r.params.find? (·.source == .body) then
    let request := json% {"required": true, "content": {"application/json": {"schema": $(body.schema)}}}
    fields := ("requestBody", request) :: fields
  let responses := Json.mkObj [
    (toString r.status.toCode, response "Success" r.output),
    ("422", response "Request validation failed" validationError),
    ("default", response "Error" errorSchema)]
  return Json.mkObj (("responses", responses) :: fields)

def document (app : App) : Json :=
  let paths := (app.routes.map (·.template)).eraseDups.map fun path =>
    let routes := app.routes.filter (·.template == path)
    (path, Json.mkObj (routes.map fun r => ((toString r.method).toLower, operation r)))
  json% {"openapi": "3.1.0", "info": {"title": $(app.title), "version": $(app.version)},
    "paths": $(Json.mkObj paths)}

end OpenAPI
end Leanbolt
