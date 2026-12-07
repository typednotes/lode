/- Separate model inputs and fixed source layout for standalone Cell authoring. -/
import Lode.CellSystem
import Lode.Message
import Linen.System.Cell.Project

namespace Lode.CellAuthoring

open System.Cell.Project

/-- The host constructs the Linen contract from these elaborated Lean terms. -/
structure Formalization where
  definitions : Option String := none
  input : String
  output : String
  effects : CellSystem.Effects
  requires : String
  ensures : String
  deriving Lean.FromJson

/-- Separate output formats for typed code and transport adapters. -/
structure Definition where
  definitions : Option String := none
  body : String
  deriving Lean.FromJson

/-- Independent fidelity assessment of a built candidate. -/
structure Review where
  «matches» : Bool
  reason : String
  deriving Lean.FromJson

/-- Only the specification stage receives the human request as its sole message. -/
private def specificationPrompt : String :=
  r#"You are the specification agent. Translate the human request into a complete Lean 4
Cell contract using the system declarations below. Return a JSON object with fields
"definitions" (supporting Lean domain definitions, or ""), "input" (Lean type),
"output" (Lean function from input to result type), "effects" ("pure" or
"currentDirectory"), "requires" (input predicate), and "ensures" (predicate of input
and result). The JSON object is only a way of returning source fragments. Use standard
Lean domain types. Use the predicates and dependent types to encode every behavioral
requirement, including relevant defaults, conversions, ordering, and edge cases.
Use meaningful Lean names for types, fields, and predicates to suggest a helpful
algorithm or approach. If the task requires that approach, express it in the formal
contract.
The host adds the imports, namespace Cell, and the declared contract. Give Lean code
without comments, docstrings, Markdown, implementation, adapter, or request transcript.
Some requests need effects outside the standalone runtime. Never weaken the request to
fit those effects. If the task cannot be represented, return a JSON object with
"error" and a concise explanation. Use the formal system definitions below.

"# ++ include_str "CellSystem.lean"

/-- Core generation receives only the frozen Lean contract in its message. -/
private def implementationPrompt : String :=
  r#"Implement the Lean 4 contract in your only message. Return a JSON object with
"definitions" (helper Lean declarations or "") and "body" (a Lean term of type
Cell.spec.Run). The host supplies `import Cell.Contract`, namespace Cell and the
`def run : spec.Run` declaration. Inputs are subtypes whose .property establishes
Requires. Return a subtype carrying a proof of Ensures at that input. Use identifiers
in the contract as hints when choosing an approach. Follow the formal constraints.
Use ordinary Lean domain types and the declared effects. For a CurrentDirectory effect,
Control.Monad.Effect.FileSystem.CurrentDirectory.entries returns immediate entries
with name : String, kind : IO.FS.FileType, and sizeBytes : Nat. Use no comments,
axioms, unsafe declarations or proof holes. Keep transport out of the core.
"#

/-- Adapter generation receives the same frozen contract, without the core or intent. -/
private def adapterPrompt : String :=
  r#"Write the Linen wire adapter for the Lean 4 contract in your only message.
Return a JSON object with "definitions" (helper Lean declarations or "", including
local JSON instances when needed) and "body" (a term of type IO (Codecs signature)).
The host supplies import Cell.Contract, namespace Cell, open Lean System.Cell, and
the `def codecs` declaration. `contractRef` and `codecRef` are in scope with types
`Ref .contract` and `Ref .codec`. Use those refs for the adapter's identity.
Respect the types and ordering of inputs and outputs. Codec input and output decoding
must reconstruct the corresponding proofs. Keep all JSON and protocol handling here.
Use ArgumentCodec.none for Unit, ArgumentCodec.one for one value, and
ArgumentCodec.pair to compose positional arguments. Use ArgumentCodec.refine to
validate input and Codecs.withArguments to decode the result at that input. Use
local deriving instances in this module for custom domain types when appropriate.
Use no axioms, unsafe declarations or proof holes.
"#

/-- Review compares the completed candidate with the request in its own fresh context. -/
private def reviewPrompt : String :=
  r#"You are the final Cell reviewer. Your first message is the user's intent.
Your second message contains the Lean contract, core, and wire adapter. The
candidate has already built with Lean. Check whether its formal contract captures
all of the intent and the built Cell implements that behavior, including effects,
edge cases and value representations. Return JSON with "matches" (boolean) and
"reason" (a brief explanation). Approve only a complete match.
"#

/-- Each role accepts only its phase inputs and has a dedicated response type. -/
inductive Request : Type → Type where
  | specification (intent : String) : Request Formalization
  | implementation (contract : String) : Request Definition
  | adapter (contract : String) : Request Definition
  | review (intent : String) (candidate : String) : Request Review

/-- The progress event, fixed instructions and complete input for a fresh call. -/
def Request.context : Request α → String × String × Array Message
  | .specification intent => ("cell_specification", specificationPrompt, #[.user intent])
  | .implementation contract => ("cell_implementation", implementationPrompt, #[.user contract])
  | .adapter contract => ("cell_adapter", adapterPrompt, #[.user contract])
  | .review intent candidate => ("cell_review", reviewPrompt, #[.user intent, .user candidate])

private def indent (width : Nat) (source : String) : String :=
  let spaces := String.ofList (List.replicate width ' ')
  String.intercalate "\n" ((source.splitOn "\n").map (spaces ++ ·))

private def condition (name source : String) : String :=
  s!"  {name} := (\n{indent 4 source}\n  )\n"

/-- Render the frozen semantic interface with the host's fixed effect selection. -/
def Formalization.source (spec : Formalization) : String := Id.run do
  let row := match spec.effects with
    | .pure => "[]"
    | .currentDirectory => "[Control.Monad.Effect.FileSystem.CurrentDirectory]"
  return "import Linen.System.Cell\n\nnamespace Cell\nopen System.Cell\n\n" ++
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
  ⟨"Cell/Implementation/Wire.lean", "import Cell.Contract\n\nnamespace Cell\nopen Lean System.Cell\n\n" ++
    definition.definitions.getD "" ++ "\n\ndef codecs : IO (Codecs signature) := do\n" ++
    s!"  let contractRef : Ref .contract := ⟨← Digest.ofBytes {reprStr contractSource}.toUTF8⟩\n" ++
    s!"  let codecRef : Ref .codec := ⟨← Digest.ofBytes {reprStr (definition.definitions.getD "" ++ "\n" ++ definition.body)}.toUTF8⟩\n" ++
    "  (\n" ++ indent 4 definition.body ++ "\n  )\n\nend Cell\n"⟩

/-- The standard Linen worker imports this host-authored entry module. -/
def entry : File := ⟨"Cell/Implementation.lean", "import Cell.Implementation.Core\nimport Cell.Implementation.Wire\n"⟩

private def auditSource : String := include_str "CellAudit.lean"

/-- Run trusted checks with the compiler that elaborated the candidate. -/
def audit (imports : String) (names : List Lean.Name) (checkContract : Bool := false) : File :=
  let checks := if checkContract then
    "run_cmd Lode.CellAudit.checkContractSource\nrun_cmd Lode.CellAudit.checkDomain `Cell.spec\n"
  else "run_cmd Lode.CellAudit.checkDomain `Cell.run\n"
  let names := ", ".intercalate (names.map fun name => s!"`{name}")
  ⟨"Cell/Contract/Audit.lean", imports ++ "\n" ++ auditSource ++ "\n" ++
    checks ++ s!"run_cmd Lode.CellAudit.checkAxioms [{names}]\n"⟩

/-- Collect the exact review and publication sources in standard project order. -/
def candidateFiles (contract : String) (core wire : File) : Array File :=
  #[⟨"Cell/Contract.lean", contract⟩, core, wire, entry]

end Lode.CellAuthoring
