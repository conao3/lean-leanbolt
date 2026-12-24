import Leanbolt.Router
import Lean

namespace Leanbolt
open Lean Meta Elab Term

private structure Endpoint where
  verb : Name
  path : String
  captures : List String
  status : Option Name
  deriving Inhabited

syntax (name := httpEndpoint) (&"get" <|> &"post" <|> &"put" <|> &"patch" <|> &"delete")
  str (num)? : attr

private initialize endpoints : ParametricAttribute Endpoint ← do
  let ext ← registerParametricAttributeExt (α := Endpoint) `Leanbolt.endpoints
  registerParametricAttributeForExt (ext := ext) {
    name := `httpEndpoint
    descr := "Attach an HTTP method and path to a leanbolt handler"
    getParam := fun decl stx => do
      if (ParametricAttribute.getParamFromExt? ext false (← getEnv) decl).isSome then
        throwErrorAt stx "Only one HTTP method can be attached to {decl}"
      let verb ← match stx[0][0].getAtomVal with
        | "get" => pure ``Leanbolt.get
        | "post" => pure ``Leanbolt.post
        | "put" => pure ``Leanbolt.put
        | "patch" => pure ``Leanbolt.patch
        | "delete" => pure ``Leanbolt.delete
        | _ => throwErrorAt stx "Unknown HTTP method"
      let some path := stx[1].isStrLit? | throwErrorAt stx "Expected a literal path"
      let captures ← match templateParameters path with
        | .ok names => pure names
        | .error msg => throwErrorAt stx[1] "{msg} in {path}"
      unless captures.eraseDups == captures do throwErrorAt stx[1] "Repeated placeholder in {path}"
      let status ← match stx[2].getOptional? with
        | none => pure none
        | some code =>
          match code.isNatLit? with
          | some 200 => pure (some ``Std.Http.Status.ok)
          | some 201 => pure (some ``Std.Http.Status.created)
          | some 202 => pure (some ``Std.Http.Status.accepted)
          | some 204 => pure (some ``Std.Http.Status.noContent)
          | _ => throwErrorAt code "Expected 200, 201, 202 or 204"
      return { verb, path, captures, status }
  }

private def inputType (e : Endpoint) (n : Name) (ty : Expr) : MetaM Expr := do
  if (← synthInstance? (mkApp (mkConst ``Extract) ty)).isSome then return ty
  let raw := n.eraseMacroScopes.toString (escape := false)
  let key := mkStrLit raw
  if e.captures.contains raw then
    unless (← synthInstance? (mkApp (mkConst ``ParamCodec) ty)).isSome do
      throwError "No path codec for '{raw}' of type {ty}"
    return mkApp2 (mkConst ``Path) key ty
  let query := mkApp2 (mkConst ``Query) key ty
  if (← synthInstance? (mkApp (mkConst ``Extract) query)).isSome then return query
  if (← synthInstance? (mkApp (mkConst ``Leandantic.Model) ty)).isSome then
    return mkApp (mkConst ``Body) ty
  throwError "Cannot infer HTTP input '{raw}' of type {ty}. Use an explicit wrapper or supply the store to routes%"

private def adapt (e : Endpoint) (fn : Expr) (args : List Expr) (bodyType : Expr)
    (remaining : List String) (hasBody : Bool) : MetaM Expr := do
  match args with
  | [] =>
    if let key :: _ := remaining then
      throwError "Missing path argument '{key}' for {e.path}"
    return fn
  | x :: xs =>
    let d ← x.fvarId!.getDecl
    let argType ← instantiateMVars d.type
    let usedLater ← xs.anyM fun y => do
      let yd ← y.fvarId!.getDecl
      return (← instantiateMVars yd.type).containsFVar x.fvarId!
    unless d.binderInfo.isExplicit && !argType.hasFVar &&
        !usedLater && !bodyType.containsFVar x.fvarId! do
      throwError "Expected a nondependent explicit argument at '{d.userName}'"
    let explicit := (← synthInstance? (mkApp (mkConst ``Extract) argType)).isSome
    if !explicit && (d.userName.isAnonymous || d.userName.hasMacroScopes) then
      throwError "Cannot infer HTTP input for an unnamed or macro-generated parameter. Name the parameter or wrap it in Query, Path, Header or Body"
    let ty ← inputType e d.userName argType
    let head ← whnf ty
    let mut rest := remaining
    if head.isAppOf ``Path then
      let .lit (.strVal key) ← whnf head.getAppArgs[0]!
        | throwError "Expected a literal Path name"
      unless rest.contains key do throwError "Unexpected or repeated Path '{key}' for {e.path}"
      rest := rest.erase key
    let body := head.isAppOf ``Body
    if body && hasBody then throwError "Only one request body is allowed"
    if body && (e.verb == ``Leanbolt.get || e.verb == ``Leanbolt.delete) then
      throwError "GET and DELETE do not accept a request body"
    let binder := if d.userName.isAnonymous || d.userName.hasMacroScopes then `_arg else d.userName
    withLocalDeclD binder ty fun wrapped => do
      let value := if ty == argType then wrapped else mkProj head.getAppFn.constName! 0 wrapped
      let result ← adapt e (mkApp fn value) xs bodyType rest (hasBody || body)
      mkLambdaFVars #[wrapped] result

private def makeRoute (id : Ident) (store : Option Syntax) : TermElabM Expr := withRef id do
  let name ← realizeGlobalConstNoOverloadWithInfo id
  let some e := endpoints.getParam? (← getEnv) name
    | throwError "Missing HTTP attribute on {name}"
  let mut fn ← mkConstWithFreshMVarLevels name
  if let some arg := store then
    let .forallE _ domain _ .default ← whnf (← instantiateMVars (← inferType fn))
      | throwError "{name} does not take a store"
    fn := mkApp fn (← elabTermEnsuringType arg domain)
  let fnType ← instantiateMVars (← inferType fn)
  let handler ← forallTelescope fnType fun args bodyType => do
    let bodyType ← instantiateMVars bodyType
    adapt e fn args.toList bodyType e.captures false
  let status ← match e.status with
    | some status => pure (Lean.mkConst status)
    | none => mkAppOptM ``Handler.defaultStatus #[some (← inferType handler), none]
  mkAppOptM e.verb #[none, some (mkStrLit e.path), some handler, none, some status]

private def makeRoutes (ids : Array Ident) (store : Option Syntax) : TermElabM Expr := do
  let routes ← ids.mapM (makeRoute · store)
  mkListLit (mkConst ``Route) routes.toList

elab "routes% " "[" ids:ident,* "]" : term =>
  makeRoutes ids.getElems none

elab "routes% " store:term:max "[" ids:ident,* "]" : term =>
  makeRoutes ids.getElems (some store)

end Leanbolt
