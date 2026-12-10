/- Separate model inputs and fixed source layout for standalone Cell authoring. -/
import Lode.CellSystem
import Lode.Message
import Linen.System.Cell.Project
import Lean.Data.JsonRpc
import Lean.Parser.Module

namespace Lode.CellAuthoring

open System.Cell.Project
open Lean (Json FromJson fromJson? toJson)

/-- The host constructs the Linen contract from these elaborated Lean terms. -/
structure Formalization where
  definitions : Option String := none
  input : String
  output : String
  effects : CellSystem.Effects
  requires : String
  ensures : String
  observable : Option Bool := none
  deriving Lean.FromJson

/-- Separate output formats for typed code and transport adapters. -/
structure Definition where
  definitions : Option String := none
  body : String
  deriving Lean.FromJson

/-- One regular file in a probe's private working directory. -/
structure ProbeFile where
  name : String
  sizeBytes : Nat
  deriving FromJson

/-- Positional arguments and an independently determined result for the built worker. -/
structure Probe where
  params : Array Json
  expected : Json
  files : Option (Array ProbeFile)

instance : FromJson Probe where
  fromJson? json := do
    let params ← json.getObjValAs? (Array Json) "params"
    let expected ← json.getObjVal? "expected"
    let files ← match json.getObjVal? "files" with
      | .ok value => fromJson? (α := Option (Array ProbeFile)) value
      | .error _ => pure none
    return {params, expected, files}

/-- Independent fidelity assessment of a built candidate and examples to run. -/
structure Review where
  «matches» : Bool
  reason : String
  examples : Option (Array Probe) := none
  deriving FromJson

/-- Check the example count and the file names and sizes before creating any fixtures. -/
def Review.probes (review : Review) (effects : Option CellSystem.Effects) : Except String (Array Probe) := do
  let probes := review.examples.getD #[]
  unless 2 ≤ probes.size && probes.size ≤ 5 do throw "expected two to five executable examples"
  let access : Control.Monad.Effect.FileSystem.DirectoryAccess := ⟨true, true, none⟩
  for probe in probes do
    let files := probe.files.getD #[]
    if let some .pure := effects then
      unless files.isEmpty do throw "a pure Cell example cannot request directory fixtures"
    let names := files.toList.map (·.name)
    unless names.all access.allows && names.eraseDups.length == names.length do
      throw "directory fixtures require distinct names with no path components"
    unless files.size ≤ 16 && files.foldl (fun size file => size + file.sizeBytes) 0 ≤ 8 * 1024 * 1024 do
      throw "directory fixtures are limited to 16 files and 8 MiB per example"
  return probes

/-- Render a bounded call to Linen's standard worker. -/
def Probe.request (probe : Probe) : Except String String := do
  let message : Lean.JsonRpc.Message := .request 1 "call" (some (.arr probe.params))
  let line := (toJson message).compress ++ "\n"
  unless line.utf8ByteSize ≤ 4096 do throw "an executable example request exceeds 4096 bytes"
  return line

/-- Require a successful JSON-RPC response with the expected value. -/
def Probe.checkResponse (probe : Probe) (stdout : String) : Except String Unit := do
  let reply : Lean.JsonRpc.Message ← Json.parse stdout >>= fromJson?
  match reply with
  | .response id result =>
    unless id == 1 do throw "worker returned the wrong request id"
    unless result == probe.expected do
      throw s!"expected {probe.expected.compress}, got {result.compress}"
  | .responseError _ code message _ => throw s!"worker returned error {(toJson code).compress}: {message}"
  | _ => throw "worker did not return a response"

private def formalizationInstructions : String :=
  r#"Return a JSON object with fields
"definitions" (supporting Lean domain definitions, or ""), "input" (Lean type),
"output" (Lean function from input to result type), "effects" ("pure" or
"currentDirectory"), "requires" (input predicate), and "ensures" (predicate of input
and result). For a finite Observable Cell, add "observable": true. This imports
Linen.Control.Observable. Use `fun _ => Control.Observable B` as the output when
the element type B is input-independent. The postcondition must constrain the
observable's ordered emissions, duplicates, empty cases and delays as required;
they are represented by its `.instructions` of type
`List (Control.Observable.Event B)` (`.emit value` or `.wait milliseconds`).
An ordinary collection result is still a collection. The JSON object is only a
way of returning source fragments. Use standard
Lean domain types such as Int, String, lists, and domain records. Keep Lean.Json,
Lean.JsonNumber, serialization classes, and arbitrary wire values out of the Lean
declarations. Both the input and each result must be closed types in `Type`. You
can parameterize helper definitions by a type, then instantiate them at the worker
boundary. Avoid unbound type parameters, existential Type fields, and comparator
functions in runtime payloads. For sortable records, use the requested ordering
field or an explicit key on a typed payload that preserves the objects. The
keyed-text example below illustrates a closed boundary. Write any task-specific
declarations in "definitions".
Use predicates and dependent types to encode every behavioral
requirement, including relevant defaults, conversions, ordering, and edge cases.
Use meaningful Lean names for types, fields, and predicates to suggest a helpful
algorithm or approach. If the task requires that approach, express it in the formal
contract. For a deterministic algorithm, prefer a concise executable reference and
an output equality when they capture the requirement. Use a typed transition
relation when the contract needs to express a trace.
The host adds the imports, namespace Cell, and the declared contract. Give Lean code
without comments, docstrings, Markdown, implementation, adapter, or request transcript.
Use explicit types on binders where inference is ambiguous. Avoid Lean keywords
such as `prefix` when naming variables.
Some requests need effects outside the standalone runtime. Never weaken the request to
fit those effects. If the task cannot be represented, return a JSON object with
"error" and a concise explanation. Use the formal system definitions below.

"# ++ include_str "CellSystem.lean"

/-- Initial formalization receives the human request as its sole message. -/
private def specificationPrompt : String :=
  "You are the specification agent. Translate the request into a complete Lean 4 Cell contract.\n\n" ++
    formalizationInstructions

/-- Repair a rejected formalization using its Lean source and the pinned compiler's diagnostics. -/
private def repairPrompt : String :=
  "You are the specification repair agent. Your inputs are a rejected Lean contract and the compiler or audit diagnostics. Correct the reported failures. Preserve the domain semantics, required algorithm, and guarantees expressed by the draft. Return the complete corrected formalization.\n\n" ++
    formalizationInstructions

/-- Core generation receives only the frozen Lean contract in its message. -/
private def implementationPrompt : String :=
  r#"Implement the checked Lean 4 contract. Return a JSON object with
"definitions" (helper Lean declarations or "") and "body" (a Lean term of type
Cell.spec.Run). The host supplies `import Cell.Contract`, namespace Cell and the
`def run : spec.Run` declaration. Inputs are subtypes whose .property establishes
Requires. Return a subtype carrying a proof of Ensures at that input. Use identifiers
in the contract as hints when choosing an approach. Follow the formal constraints.
If the contract gives a computable reference algorithm, reuse it when appropriate
and prove the required equality directly. Use `ite_eq_left`, `ite_eq_right`,
`ite_true`, and `ite_false` for if expressions. Warnings fail the build, including
deprecated names and unused simp arguments. Keep compiler and linter checks enabled.
Use ordinary Lean domain types and the declared effects. For a CurrentDirectory effect,
Control.Monad.Effect.FileSystem.CurrentDirectory.entries returns immediate entries
with name : String, kind : IO.FS.FileType, and sizeBytes : Nat. Use no comments,
axioms, unsafe declarations or proof holes. Keep transport out of the core.
If the result is `Control.Observable B`, `Control.Observable.ofList` emits a list
in order, `delay milliseconds stream` delays it, `append` concatenates streams,
and `do` notation (or `>>=`) concatenates an inner observable per emission.
Build the observable with pure instructions; perform declared effects in the
outer Eff. Return a proof about the observable described by the contract.
"#

/-- Adapter generation receives the same frozen contract, without the core or intent. -/
private def adapterPrompt : String :=
  r#"Write the Linen wire adapter for the checked Lean 4 contract.
Return a JSON object with "definitions" (helper Lean declarations or "", including
local JSON instances when needed) and "body" (a term of type IO (Codecs signature)).
The host supplies import Cell.Contract, namespace Cell, open Lean System.Cell, and
the `def codecs` declaration. `contractRef` and `codecRef` are in scope with types
`Ref .contract` and `Ref .codec`. Use those refs for the adapter's identity.
Respect the types and ordering of inputs and outputs. Codec input and output decoding
must reconstruct the corresponding proofs. Keep all JSON and protocol handling here.
Use ArgumentCodec.none for Unit and ArgumentCodec.pair to compose positional
arguments. ArgumentCodec.one takes the Lean type, as in `ArgumentCodec.one (List Item)`.
Use ArgumentCodec.refine to validate input. The order of the adapter arguments is
`Codecs.withArguments (sig := signature) contractRef codecRef arguments encodeOutput decodeOutput`.
The output encoder has type `(input : signature.Input) → signature.Output input → Json`
and the decoder has type `(input : signature.Input) → Json → Except String (signature.Output input)`.
Use `deriving instance ToJson, FromJson for Item` when appropriate. Prefix an
unused named binder with `_` or use `_`. Keep compiler and linter checks enabled.
Use no axioms, unsafe declarations or proof holes.
"#

private def moduleRepairInstructions : String :=
  "\n\nRepair your module. The first message is the frozen contract, the second is your rejected Lean module, and the third is its diagnostics. Keep the contract, generated module wrapper, and checked guarantees fixed. Return the complete corrected definitions and body.\n"

/-- Review compares the completed candidate with the request in its own fresh context. -/
private def reviewPrompt : String :=
  r#"You are the final Cell reviewer. Your first message is the user's intent.
Your second message contains the Lean contract, core, and wire adapter. The
candidate has already built with Lean. Check whether its formal contract captures
all of the intent and the built Cell implements that behavior, including effects,
edge cases and value representations. Return JSON with "matches" (boolean) and
"reason" (a brief explanation). Approve only a complete match. If it matches, also
return "examples", an array of two to five small executable cases. Each case has
"params" (positional JSON arguments to call) and "expected" (the expected JSON result).
Derive expected values from the user's intent, including ordinary cases and boundary
cases where the domain permits. For a directory Cell, each case starts in an empty
working directory and can create "files" as an array of objects with "name" (a simple
file name) and "sizeBytes" (a natural number). Choose fixtures with deterministic
expected results. The host executes the examples and requires all results to match.
For an Observable Cell the standalone call returns its finite instructions
through the wire adapter. Check the serialized sequence including waits,
duplicate emissions, and the empty stream when applicable.
"#

/-- Each role accepts only its phase inputs and has a dedicated response type. -/
inductive Request : Type → Type where
  | specification (intent : String) : Request Formalization
  | repairSpecification (source diagnostics : String) : Request Formalization
  | implementation (contract : String) : Request Definition
  | repairImplementation (contract source diagnostics : String) : Request Definition
  | adapter (contract : String) : Request Definition
  | repairAdapter (contract source diagnostics : String) : Request Definition
  | review (intent : String) (candidate : String) : Request Review
  | reviewLean (contract candidate : String) : Request Review

/-- The progress event, fixed instructions and complete input for a fresh call. -/
def Request.context : Request α → String × String × Array Message
  | .specification intent => ("cell_specification", specificationPrompt, #[.user intent])
  | .repairSpecification source diagnostics =>
    ("cell_specification_repair", repairPrompt, #[.user source, .user diagnostics])
  | .implementation contract => ("cell_implementation", implementationPrompt, #[.user contract])
  | .repairImplementation contract source diagnostics =>
    ("cell_implementation_repair", implementationPrompt ++ moduleRepairInstructions,
      #[.user contract, .user source, .user diagnostics])
  | .adapter contract => ("cell_adapter", adapterPrompt, #[.user contract])
  | .repairAdapter contract source diagnostics =>
    ("cell_adapter_repair", adapterPrompt ++ moduleRepairInstructions,
      #[.user contract, .user source, .user diagnostics])
  | .review intent candidate => ("cell_review", reviewPrompt, #[.user intent, .user candidate])
  | .reviewLean contract candidate =>
    let instructions := reviewPrompt.replace "the user's intent" "the caller-owned Lean contract"
      |>.replace "all of the intent" "the required interface"
    ("cell_review", instructions, #[.user contract, .user candidate])

private def indent (width : Nat) (source : String) : String :=
  let spaces := String.ofList (List.replicate width ' ')
  String.intercalate "\n" ((source.splitOn "\n").map (spaces ++ ·))

private def condition (name source : String) : String :=
  s!"  {name} := (\n{indent 4 source}\n  )\n"

/-- Supply the elaborator used by Linen's generated bare-signature adapter.
    Insert the import after the caller's module header, before any declarations. -/
def providedContract (source : String) : IO File := do
  let (_, parser, _) ← Lean.Parser.parseHeader (Lean.Parser.mkInputContext source "Cell/Contract.lean")
  let header := (0 : String.Pos.Raw).extract source parser.pos
  let newline := if header.isEmpty || header.endsWith "\n" then "" else "\n"
  let body := parser.pos.extract source ⟨source.utf8ByteSize⟩
  return System.Cell.Project.providedContract (header ++ newline ++ "import Lean.Elab.Command\n" ++ body)

/-- Render the frozen semantic interface with the host's fixed effect selection. -/
def Formalization.source (spec : Formalization) : String := Id.run do
  let row := match spec.effects with
    | .pure => "[]"
    | .currentDirectory => "[Control.Monad.Effect.FileSystem.CurrentDirectory]"
  let observableImport := if spec.observable.getD false then "import Linen.Control.Observable\n" else ""
  return "import Linen.System.Cell\n" ++ observableImport ++ "\nnamespace Cell\nopen System.Cell\n\n" ++
    spec.definitions.getD "" ++ "\n\n" ++
    "abbrev shape : System.Cell.Signature where\n" ++ condition "Input" spec.input ++
    condition "Output" spec.output ++ s!"  effects := {row}\n\n" ++
    "abbrev spec : System.Cell.Contract where\n  shape := shape\n" ++
    condition "Requires" spec.requires ++ condition "Ensures" spec.ensures ++
    "\nabbrev signature := spec.signature\n\nend Cell\n"

/-- Render the core in a module that never imports the adapter. -/
def Definition.core (definition : Definition) : File :=
  ⟨"Cell/Implementation/Core.lean", "import Cell.Contract\n\nnamespace Cell\nopen Control.Monad.Effect\n\n" ++
    definition.definitions.getD "" ++ "\n\ndef run : spec.Run := (\n" ++ indent 2 definition.body ++ "\n)\n\nend Cell\n"⟩

/-- Render the adapter with the typed identities supplied by Lode. -/
def Definition.wire (definition : Definition) (contractSource : String) : File :=
  ⟨"Cell/Implementation/Wire.lean", "import Cell.Contract\n\nnamespace Cell\nopen Lean System.Cell\nlocal notation \"signature\" => Cell.spec.signature\n\n" ++
    definition.definitions.getD "" ++ "\n\ndef codecs : IO (Codecs signature) := do\n" ++
    s!"  let contractRef : Ref .contract := ⟨← Digest.ofBytes {reprStr contractSource}.toUTF8⟩\n" ++
    s!"  let codecRef : Ref .codec := ⟨← Digest.ofBytes {reprStr (definition.definitions.getD "" ++ "\n" ++ definition.body)}.toUTF8⟩\n" ++
    "  (\n" ++ indent 4 definition.body ++ "\n  )\n\nend Cell\n"⟩

/-- The standard Linen worker imports this host-authored entry module. -/
def entry : File := ⟨"Cell/Implementation.lean", "import Cell.Implementation.Core\nimport Cell.Implementation.Wire\n"⟩

private def auditSource : String := include_str "CellAudit.lean"

/-- The trusted checks for one independently authored Cell module. -/
inductive Audit where
  | contract | core | wire

private def audit (imports target checks : String) : File :=
  ⟨"Cell/Contract/Audit.lean", imports ++ "\n" ++ auditSource ++ "\n" ++
    checks ++ s!"run_cmd Lode.CellAudit.checkAxioms [`{target}]\n"⟩

/-- Render the audit used to check one module with the pinned compiler. -/
def Audit.file : Audit → File
  | .contract => audit "import Cell.Contract" "Cell.spec"
      ("example : System.Cell.Contract := Cell.spec\n" ++
        "example : System.Cell.Standalone.Supported Cell.spec.signature.effects := inferInstance\n" ++
        "run_cmd Lode.CellAudit.checkContractSource\nrun_cmd Lode.CellAudit.checkDomain `Cell.spec\n")
  | .core => audit "import Cell.Implementation.Core" "Cell.run"
      "run_cmd Lode.CellAudit.checkDomain `Cell.run\n"
  | .wire => audit "import Cell.Implementation.Wire" "Cell.codecs" ""

/-- Collect the exact review and publication sources in standard project order. -/
def candidateFiles (contract : String) (core wire : File) : Array File :=
  #[⟨"Cell/Contract.lean", contract⟩, core, wire, entry]

end Lode.CellAuthoring
