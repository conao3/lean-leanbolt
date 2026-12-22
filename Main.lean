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

def create (store : Store) (body : Body NewItem) : IO Item :=
  store.atomically do
    let items ← getThe (Array Item)
    let item : Item := ⟨⟨items.size + 1, by exact Nat.succ_pos _⟩, body.val.name, body.val.quantity⟩
    set (items.push item)
    return item

def findItem (store : Store) (id : Path "id" Nat) : ApiM Item := do
  let items ← store.atomically (getThe (Array Item))
  let some item := items.find? (·.id.val == id.val) | throw (.notFound "Item not found")
  return item

def listItems (store : Store) (q : Query "q" (Option String)) : IO (List Item) := do
  let items ← store.atomically (getThe (Array Item))
  return items.toList.filter fun item => q.val.all fun s => item.name.val.contains s

def app (store : Store) : App := {
  title := "Inventory"
  routes := [
    post "/items" (create store) (status := .created),
    get "/items/{id}" (findItem store),
    get "/items" (listItems store)
  ]
}

def main (args : List String) : IO Unit := do
  let some port := (args.headD "8000").toNat? | throw (IO.userError "Invalid port")
  if port > 65535 then throw (IO.userError "Invalid port")
  let store ← Std.Mutex.new #[]
  let server ← (app store).serve port.toUInt16
  let some addr := server.localAddr | throw (IO.userError "No local address")
  IO.println addr.port
  (← IO.getStdout).flush
  Std.Async.Async.block server.waitShutdown
