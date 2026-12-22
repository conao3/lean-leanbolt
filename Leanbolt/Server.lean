import Leanbolt.Router

namespace Leanbolt
open Std.Async

private def concatChunks (chunks : Array ByteArray) (total : Nat) : ByteArray := Id.run do
  if h : chunks.size = 1 then return chunks[0]
  let mut out := ByteArray.emptyWithCapacity total
  for chunk in chunks do
    out := out ++ chunk
  return out

private def receive (stream : Std.Http.Body.Stream) : ContextAsync (Option ByteArray) := do
  let mut chunks : Array ByteArray := #[]
  let mut total : Nat := 0
  for chunk in stream do
    if exceedsLimit maxBodyBytes total chunk.data.size then return none
    chunks := chunks.push chunk.data
    total := total + chunk.data.size
  return some (concatChunks chunks total)

private def serverConfig : Std.Http.Config where
  maxChunkSize := maxBodyBytes + 64 * 1024
  maxBodySize := maxBodyBytes + 64 * 1024

instance : Std.Http.Server.Handler CompiledApp where
  ResponseBody := Std.Http.Body.Full
  onRequest app req := do
    let reply ← match ← receive req.body with
      | none => pure tooLarge
      | some bytes => app.handle req.line bytes
    let mut response := Std.Http.Response.withStatus reply.status
    unless reply.allow.isEmpty do
      response := response.header! "Allow" (String.intercalate ", " (reply.allow.map toString))
    match reply.html with
    | some html => response.html html
    | none => response.json (Leandantic.JsonOutput.render reply.json)

def App.serve (app : App) (port : UInt16 := 8000)
    (host : Std.Net.IPv4Addr := .ofParts 127 0 0 1) : IO Std.Http.Server := do
  let compiled ← IO.ofExcept app.compile
  Async.block (Std.Http.Server.serve (.v4 ⟨host, port⟩) compiled serverConfig)

def App.listen (app : App) (port : UInt16 := 8000)
    (host : Std.Net.IPv4Addr := .ofParts 127 0 0 1) : IO Unit := do
  let server ← app.serve port host
  Async.block server.waitShutdown

end Leanbolt
