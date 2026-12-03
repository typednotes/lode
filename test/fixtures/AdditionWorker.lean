import Lean.Data.Json
import Lean.Data.JsonRpc

open Lean

/-- Fixture for an executable export and a signed native cell. -/
def add (input : Nat × Nat) : Nat := input.1 + input.2

private def serve : IO Unit := do
  let stdin ← IO.getStdin
  let stdout ← IO.getStdout
  repeat
    let line ← stdin.getLine
    if line.isEmpty then break
    let req : Except String JsonRpc.Message := Json.parse line >>= fromJson?
    let .ok (.request id "call" (some (.arr #[a, b]))) := req
      | throw (IO.userError "expected an addition call")
    let input : Nat × Nat ← IO.ofExcept ((do
      return (← fromJson? a, ← fromJson? b) : Except String (Nat × Nat)).mapError IO.userError)
    stdout.putStrLn (toJson (JsonRpc.Message.response id (toJson (add input)))).compress
    stdout.flush

def main : List String → IO Unit
  | [a, b] => IO.println (add (a.toNat!, b.toNat!))
  | [] => serve
  | _ => throw (IO.userError "expected two arguments")
