/- Per-run limits and fixed-point USD arithmetic for model inference. -/
import Lean.Data.Json

namespace Lode.Budget

open Lean (Json FromJson fromJson?)

private def million : Nat := 1000000

/-- Parse a nonnegative decimal dollar amount into exact millionths of a dollar. -/
def parseUsd (value : String) : Except String Nat := do
  let bad := "expected a nonnegative decimal USD amount with at most six fractional digits"
  let whole :: decimal := value.splitOn "." | throw bad
  let some units := whole.toNat? | throw bad
  match decimal with
  | [] => return units * million
  | [fraction] =>
    let some digits := fraction.toNat? | throw bad
    unless fraction.length ≤ 6 do throw bad
    return units * million + digits * 10 ^ (6 - fraction.length)
  | _ => throw bad

/-- An operator-selected spend ceiling and upper rates in microdollars per million tokens. -/
structure Pricing where
  limit : Nat
  inputRate : Nat
  outputRate : Nat
  deriving Repr, DecidableEq

/-- Compute the input and output charge, rounding up to the next microdollar. -/
def Pricing.quote (pricing : Pricing) (input output : Nat) : Nat :=
  (input * pricing.inputRate + output * pricing.outputRate + million - 1) / million

/-- A run can have a step limit, a model token spend limit, or no run limit. -/
inductive Limit where
  | steps (count : Nat)
  | usd (pricing : Pricing)
  | unlimited
  deriving Repr, DecidableEq

/-- Decode a legacy step count or the explicit `unlimited` setting. -/
def parseSteps (value : Json) : Except String Limit := do
  if value == .str "unlimited" then return .unlimited
  let count := match value with
    | .str text => text.toNat?
    | other => (fromJson? (α := Nat) other).toOption
  let some count := count | throw "maxSteps must be a nonnegative integer or unlimited"
  return .steps count

/-- The mutable token spend for one active run, shared by its main calls and compactions. -/
structure Spend where
  pricing : Pricing
  used : IO.Ref Nat

/-- Whether a monotonic run deadline has passed. -/
def expired (deadline : Option Nat) : IO Bool := do
  let some endMs := deadline | return false
  return (← IO.monoMsNow) ≥ endMs

/-- Clamp an operation's timeout to the remaining monotonic run time. -/
def capTimeout (deadline : Option Nat) (requestedMs : Nat) : IO Nat := do
  let some endMs := deadline | return requestedMs
  let remaining := endMs - (← IO.monoMsNow)
  unless remaining > 0 do throw (IO.userError "run deadline exceeded")
  return min requestedMs remaining

end Lode.Budget
