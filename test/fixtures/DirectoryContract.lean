import Linen.System.Cell

namespace Cell
open System.Cell
open Control.Monad.Effect.FileSystem

structure Listing where
  name : String
  size : String
  deriving Lean.ToJson, Lean.FromJson

abbrev signature : Signature := ⟨Unit, fun _ => Array Listing, [CurrentDirectory]⟩

def codecs : IO (Codecs signature) := do
  let hash ← Digest.ofBytes "directory acceptance test".toUTF8
  return Codecs.ofJson ⟨hash⟩ ⟨hash⟩ ArgumentCodec.none

end Cell
