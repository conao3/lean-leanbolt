import Leanbolt
import Leanquill
import LeanquillSqlite

open Leanbolt
open Leanquill
open LeanquillSqlite
open scoped Leandantic.Syntax
open scoped Leanquill.Syntax

model NewItem (strict := true, extra := .forbid) where
  name : String (minLength := 1)
  quantity : Nat (ge := 1) := 1

model Item (strict := true, extra := .forbid) where
  id : Nat (ge := 1)
  name : String (minLength := 1)
  quantity : Nat (ge := 1)

private abbrev itemsSchema : Schema :=
  [ .int "id" .primaryKey
  , .text "name"
  , .int "quantity"
  ]

private def items : Table "items" itemsSchema := {}

private def maxInt64Nat : Nat := 9223372036854775807

instance : FromRow Item (Schema.stripConstraints itemsSchema) where
  fromRow
    | (idRaw, nameRaw, qtyRaw, ()) =>
      let idVal : Int64 := idRaw
      let nameVal : String := nameRaw
      let qtyVal : Int64 := qtyRaw
      if idVal < 1 then
        .error s!"Item id must be >= 1, got {idVal}"
      else if qtyVal < 1 then
        .error s!"Item quantity must be >= 1, got {qtyVal}"
      else
        let idNat := idVal.toInt.toNat
        let qtyNat := qtyVal.toInt.toNat
        if hId : idNat ≥ 1 then
          if hName : nameVal.length ≥ 1 then
            if hQty : qtyNat ≥ 1 then
              .ok {
                id := ⟨idNat, hId⟩
                name := ⟨nameVal, hName⟩
                quantity := ⟨qtyNat, hQty⟩
              }
            else .error s!"Item quantity must be >= 1, got {qtyVal}"
          else .error "Item name must be non-empty"
        else .error s!"Item id must be >= 1, got {idVal}"

@[post "/items" 201]
def create (db : Database) (body : NewItem) : ApiM Item := do
  if body.quantity.val > maxInt64Nat then
    throw (.badRequest "Quantity exceeds 64-bit signed integer range")
  if body.name.val.toList.contains (Char.ofNat 0) then
    throw (.badRequest "Name must not contain NUL bytes")
  let q :=
    insertInto items
      |>.col "name" body.name.val
      |>.col "quantity" (Int64.ofNat body.quantity.val)
      |>.returningAll
  let item ← (db.insertReturningOneAs (α := Item) q : IO Item)
  return item

@[get "/items/{id}"]
def findItem (db : Database) (id : Nat) : ApiM Item := do
  if id == 0 || id > maxInt64Nat then
    throw (.notFound "Item not found")
  let q :=
    fromTable items
      |>.where' (fun r => r.col "items" "id" ==. Int64.ofNat id)
      |>.selectAll
  let some item ← db.queryOneAs (α := Item) q | throw (.notFound "Item not found")
  return item

@[get "/items"]
def listItems (db : Database) (q : Option String) : IO (List Item) := do
  match q with
  | none =>
    db.queryAs (α := Item)
      (fromTable items
        |>.orderBy (fun r => r.col "items" "id") .asc
        |>.selectAll)
  | some s =>
    let rows ← db.queryAs (α := Item)
      (fromTable items
        |>.where' (fun r => r.col "items" "name" like. s!"%{s}%")
        |>.orderBy (fun r => r.col "items" "id") .asc
        |>.selectAll)
    return rows.filter fun item => item.name.val.contains s

def app (db : Database) : App := {
  title := "Inventory"
  routes := routes% db [create, findItem, listItems]
}

def main (args : List String) : IO Unit := do
  if args == ["--help"] || args == ["-h"] then
    IO.println "Usage: leanbolt-sqlite-demo [port]"
    return
  if args.length > 1 then
    throw (IO.userError "Too many arguments (Usage: leanbolt-sqlite-demo [port])")
  let rawPort := args.headD "8000"
  let some port := rawPort.toNat?
    | throw (IO.userError s!"Invalid port '{rawPort}' (expected an integer in 0-65535)")
  if port > 65535 then
    throw (IO.userError s!"Invalid port '{rawPort}' (expected an integer in 0-65535)")
  let db ← match ← IO.getEnv "LEANBOLT_DB_PATH" with
    | some path =>
      if path.isEmpty then Database.openMemory else Database.openFile path
    | none => Database.openMemory
  let _ ← db.migrateTable items
  let server ← (app db).serve port.toUInt16
  let some addr := server.localAddr | throw (IO.userError "No local address")
  IO.println addr.port
  (← IO.getStdout).flush
  IO.eprintln s!"leanbolt-sqlite-demo is running at http://127.0.0.1:{addr.port} (API docs at /docs)"
  Std.Async.Async.block server.waitShutdown
