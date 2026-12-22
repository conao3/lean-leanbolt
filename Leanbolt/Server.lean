import Leanbolt.Router

namespace Leanbolt
open Std.Async

private def receive (stream : Std.Http.Body.Stream) : ContextAsync (Option ByteArray) := do
  let mut bytes := ByteArray.empty
  for chunk in stream do
    if exceedsLimit maxBodyBytes bytes.size chunk.data.size then return none
    bytes := bytes ++ chunk.data
  return some bytes

instance : Std.Http.Server.Handler CompiledApp where
  ResponseBody := Std.Http.Body.Full
  onRequest app req := do
    let reply ← match ← receive req.body with
      | none => pure tooLarge
      | some bytes => app.handle req.line bytes
    let mut response := Std.Http.Response.withStatus reply.status
    unless reply.allow.isEmpty do
      response := response.header! "Allow" (String.intercalate ", " (reply.allow.map toString))
    response.json (Leandantic.JsonOutput.render reply.json)

def App.serve (app : App) (port : UInt16 := 8000)
    (host : Std.Net.IPv4Addr := .ofParts 127 0 0 1) : IO Std.Http.Server := do
  let compiled ← IO.ofExcept app.compile
  Async.block (Std.Http.Server.serve (.v4 ⟨host, port⟩) compiled)

def App.listen (app : App) (port : UInt16 := 8000)
    (host : Std.Net.IPv4Addr := .ofParts 127 0 0 1) : IO Unit := do
  let server ← app.serve port host
  Async.block server.waitShutdown

end Leanbolt
