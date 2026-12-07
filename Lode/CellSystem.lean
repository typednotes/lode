/- Formal system interface supplied to the Cell specification agent. -/
import Linen.System.Cell

namespace Lode.CellSystem

open System.Cell
open Control.Monad.Effect.FileSystem

/-- The effect rows implemented by Linen's standard standalone worker. -/
inductive Effects where
  | pure
  | currentDirectory
  deriving Lean.FromJson

/-- Interpret the worker's effect selection as a typed effect row. -/
def Effects.row : Effects → List (Type → Type)
  | .pure => []
  | .currentDirectory => [CurrentDirectory]

/-- Every part of the task must be represented by one of these Lean fields.
    `CurrentDirectory` grants access to the metadata of immediate entries. -/
structure Specification where
  Input : Type
  Output : Input → Type
  effects : Effects
  Requires : Input → Prop
  Ensures : (input : Input) → Output input → Prop

/-- The standard Linen contract requires precondition and postcondition witnesses. -/
abbrev Specification.contract (spec : Specification) : Contract :=
  ⟨⟨spec.Input, spec.Output, spec.effects.row⟩, spec.Requires, spec.Ensures⟩

end Lode.CellSystem
