import Leanbolt.Router

namespace Leanbolt
open Std.Async

private def concatChunks (chunks : Array ByteArray) (total : Nat) : ByteArray := Id.run do
  if h : chunks.size = 1 then return chunks[0]
  let mut out := ByteArray.emptyWithCapacity total
  for chunk in chunks do
    out := out ++ chunk
  return out

private def receive (limit : Nat) (stream : Std.Http.Body.Stream) : ContextAsync (Option ByteArray) := do
  let mut chunks : Array ByteArray := #[]
  let mut total : Nat := 0
  for chunk in stream do
    if exceedsLimit limit total chunk.data.size then return none
    chunks := chunks.push chunk.data
    total := total + chunk.data.size
  return some (concatChunks chunks total)

/-- Listening address and every `Std.Http.Config` setting, such as timeouts and connection
limits. `App.serveWith` derives `maxChunkSize` and `maxBodySize` from `App.maxBodyBytes`. -/
structure ServerConfig extends Std.Http.Config where
  address : Std.Net.SocketAddress := .v4 ⟨.ofParts 127 0 0 1, 8000⟩

/-- The margin lets the app answer slightly oversized bodies with a JSON `413`.
`Std.Http` counts chunked framing lines toward `maxBodySize`, so leave extra room for them. -/
private def ServerConfig.forApp (config : ServerConfig) (maxBodyBytes : Nat) : Std.Http.Config :=
  { config.toConfig with
    maxChunkSize := maxBodyBytes + 64 * 1024
    maxBodySize := maxBodyBytes + 128 * 1024 }

instance : Std.Http.Server.Handler CompiledApp where
  ResponseBody := Std.Http.Body.Full
  onRequest app req := do
    let reply ← match app.dispatch req.line with
      | .reply action => action
      | .withBody action =>
        match ← receive app.maxBodyBytes req.body with
        | none => pure tooLarge
        | some bytes => action bytes
    let mut response := Std.Http.Response.withStatus reply.status
    unless reply.allow.isEmpty do
      response := response.header! "Allow" (String.intercalate ", " (reply.allow.map toString))
    for (name, value) in reply.headers do
      response := (response.header? name value).getD response
    if reply.status == .noContent then return ← response.fromBytes .empty
    match reply.html with
    | some html => response.html html
    | none => response.json (Leandantic.JsonOutput.render reply.json)

def App.serveWith (app : App) (config : ServerConfig) : IO Std.Http.Server := do
  let compiled ← IO.ofExcept app.compile
  Async.block (Std.Http.Server.serve config.address compiled (config.forApp app.maxBodyBytes))

def App.listenWith (app : App) (config : ServerConfig) : IO Unit := do
  let server ← app.serveWith config
  Async.block server.waitShutdown

def App.serve (app : App) (port : UInt16 := 8000)
    (host : Std.Net.IPv4Addr := .ofParts 127 0 0 1) : IO Std.Http.Server :=
  app.serveWith { address := .v4 ⟨host, port⟩ }

def App.listen (app : App) (port : UInt16 := 8000)
    (host : Std.Net.IPv4Addr := .ofParts 127 0 0 1) : IO Unit :=
  app.listenWith { address := .v4 ⟨host, port⟩ }

end Leanbolt
