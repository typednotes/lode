/- Trusted checks run by the pinned Lean compiler on a staged Cell. -/
import Lean

namespace Lode.CellAudit

open Lean Elab Command

private def hasComment (stx : Syntax) : Bool :=
  stx.isOfKind ``Parser.Command.docComment || stx.isOfKind ``Parser.Command.moduleDoc ||
    match stx.getHeadInfo with
    | .original leading _ trailing _ =>
      !leading.toString.trimAscii.isEmpty || !trailing.toString.trimAscii.isEmpty
    | _ => false

/-- The handoff accepts elaborated Lean declarations without prose comments.
    String literals remain available for requirements that involve text. -/
def checkContractSource : CommandElabM Unit := do
  let path := "Cell/Contract.lean"
  let parsed ← Parser.testParseFile (← getEnv) path
  if (parsed.find? hasComment).isSome then
    throwError "the Cell contract must express requirements in Lean declarations without prose comments"

/-- Exclude transport types from the formal interface and core, including
    dependencies reached through a user-defined alias or structure field. -/
def checkDomain (root : Name) : CommandElabM Unit := do
  let env ← getEnv
  let mut pending := #[root]
  let mut seen : NameSet := {}
  repeat
    let some name := pending.back? | break
    pending := pending.pop
    if seen.contains name then continue
    seen := seen.insert name
    if [`Lean.Json, `Lean.JsonNumber, `Lean.JsonRpc, `Lean.ToJson, `Lean.FromJson].any (·.isPrefixOf name) then
      throwError m!"{root} uses transport declaration {name}; use a Lean domain type"
    let some info := env.find? name | continue
    for dep in info.getUsedConstantsAsSet do
      pending := pending.push dep
    if let .inductInfo info := info then
      pending := pending ++ info.ctors.toArray

/-- Require Lean's standard foundations for the exported interface and code. -/
def checkAxioms (names : List Name) : CommandElabM Unit := do
  for name in names do
    for axiomName in ← Lean.collectAxioms name do
      unless axiomName == `propext || axiomName == `Classical.choice || axiomName == `Quot.sound do
        throwError m!"{name} depends on disallowed axiom {axiomName}"

end Lode.CellAudit
