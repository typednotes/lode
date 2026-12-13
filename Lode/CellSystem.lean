/- Formal system interface supplied to the Cell specification agent. -/
import Linen.System.Cell

namespace Lode.CellSystem

open System.Cell
open Control.Monad.Effect.FileSystem

/-- The selected effect row from Linen's standalone worker contract. -/
abbrev Effects := Standalone.Effects

/-- Every part of the task must be represented by one of these Lean fields.
    `CurrentDirectory` grants access to immediate entry metadata. A Linen
    revision with `[Random]` can supply bounded draws from host entropy. -/
structure Specification where
  Input : Type
  Output : Input → Type
  effects : Effects
  Requires : Input → Prop
  Ensures : (input : Input) → Output input → Prop

/-- The standard Linen contract requires precondition and postcondition witnesses. -/
abbrev Specification.contract (spec : Specification) : Contract :=
  ⟨⟨spec.Input, spec.Output, spec.effects.row⟩, spec.Requires, spec.Ensures⟩

namespace Examples

/-- Give records an explicit ordering key while preserving their payload. -/
structure Keyed (Payload : Type) where
  key : Int
  payload : Payload

/-- A standalone boundary instantiates the payload type. -/
abbrev KeyedTextInput : Type := List (Keyed String)

/-- A type-correct shape for a standalone operation on those records. -/
def keyedTextShape : Specification where
  Input := KeyedTextInput
  Output _ := KeyedTextInput
  effects := .pure
  Requires _ := True
  Ensures input output := input.Perm output ∧ output.Pairwise (fun a b => a.key ≤ b.key)

end Examples

end Lode.CellSystem
