import Leanbolt

open Leanbolt
open scoped Leandantic.Syntax

model NewItem (strict := true, extra := .forbid) where
  name : String (minLength := 1)
  quantity : Nat (ge := 1) := 1

model Item (strict := true, extra := .forbid) where
  id : Nat (ge := 1)
  name : String (minLength := 1)
  quantity : Nat (ge := 1)

abbrev Store := Std.Mutex (Array Item)

@[post "/items" 201]
def create (store : Store) (body : NewItem) : IO Item :=
  store.atomically do
    let items ← getThe (Array Item)
    let item : Item := ⟨⟨items.size + 1, by exact Nat.succ_pos _⟩, body.name, body.quantity⟩
    set (items.push item)
    return item

@[get "/items/{id}"]
def findItem (store : Store) (id : Nat) : ApiM Item := do
  let items ← store.atomically (getThe (Array Item))
  let some item := items.find? (·.id.val == id) | throw (.notFound "Item not found")
  return item

@[get "/items"]
def listItems (store : Store) (q : Option String) : IO (List Item) := do
  let items ← store.atomically (getThe (Array Item))
  return items.toList.filter fun item => q.all fun s => item.name.val.contains s

def app (store : Store) : App := {
  title := "Inventory"
  routes := routes% store [create, findItem, listItems]
}

def main (args : List String) : IO Unit := do
  if args == ["--help"] || args == ["-h"] then
    IO.println "Usage: leanbolt-demo [port]"
    return
  if args.length > 1 then
    throw (IO.userError "Too many arguments (Usage: leanbolt-demo [port])")
  let rawPort := args.headD "8000"
  let some port := rawPort.toNat?
    | throw (IO.userError s!"Invalid port '{rawPort}' (expected an integer in 0-65535)")
  if port > 65535 then
    throw (IO.userError s!"Invalid port '{rawPort}' (expected an integer in 0-65535)")
  let store ← Std.Mutex.new #[]
  let server ← (app store).serve port.toUInt16
  let some addr := server.localAddr | throw (IO.userError "No local address")
  IO.println addr.port
  (← IO.getStdout).flush
  IO.eprintln s!"leanbolt-demo is running at http://127.0.0.1:{addr.port} (API docs at /docs)"
  Std.Async.Async.block server.waitShutdown
