import Cell.Contract

namespace Cell
open Control.Monad.Effect.FileSystem

private def readable (bytes : Nat) : String :=
  if bytes < 1024 then s!"{bytes} B"
  else
    let tenths := bytes * 10 / 1024
    s!"{tenths / 10}.{tenths % 10} KiB"

def run : signature.Run := fun _ => do
  let entries ← CurrentDirectory.entries
  return entries.filterMap fun entry =>
    if entry.kind == .file then some ⟨entry.name, readable entry.sizeBytes⟩ else none

end Cell
