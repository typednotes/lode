/-
  Tests for the remaining pure parts: dates and the log endpoint's shape.
  (lake's diagnostics and the token comparison are linen's
  `System.LakeLog` and `Crypto.ConstantTime`, tested there.)
-/
import LodeTest.Util
import Lode.Server

open Lean (Json toJson)
open Lode

namespace LodeTests.Misc

-- ── Dates ───────────────────────────────────────────────────────────────────

#guard isoDate 0 == "1970-01-01"
#guard isoDate (951782400 * 1000) == "2000-02-29"
#guard isoDate (1790380800 * 1000) == "2026-09-26"

-- ── The API's shapes ────────────────────────────────────────────────────────

#guard (entriesJson #[.user "a" 1, .user "b" 2] 1 false).compress ==
  "{\"entries\":[{\"index\":1,\"text\":\"b\",\"time\":2,\"type\":\"user\"}],\"next\":2,\"running\":false}"

-- S11: older formalization replies need no stream flag; Observable contracts import it explicitly.
private def formalization : Json := Json.mkObj [
  ("input", "Nat"), ("output", "fun _ => Nat"), ("effects", "pure"),
  ("requires", "fun _ => True"), ("ensures", "fun _ _ => True")]

private def renderedContract (reply : Json) : Option String :=
  (Lean.fromJson? (α := CellAuthoring.Formalization) reply).toOption.map (·.source)

#guard (renderedContract formalization).any (·.startsWith "import Linen.System.Cell\n\n")
#guard (renderedContract (formalization.setObjVal! "observable" (.bool true))).any
  (·.startsWith "import Linen.System.Cell\nimport Linen.Control.Observable\n")
#guard (renderedContract ((formalization.setObjVal! "scheduled" (.bool true))
  |>.setObjVal! "effects" (.str "random"))).any
  (·.startsWith "import Linen.System.Cell\nimport Linen.Control.Observable\nimport Linen.Control.Monad.Effect.Random\n")

open CellAuthoring in
private def randomProbe : Probe := {params := #[], expected := .oneOf #["one", "two"], files := none}

#guard (randomProbe.checkResponse "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":\"two\"}").isOk
#guard (randomProbe.checkResponse "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":\"three\"}").isOk == false
#guard (CellAuthoring.Review.probes {«matches» := true, reason := "", examples := some #[randomProbe, randomProbe]}
  (some .pure)).isOk == false
#guard (Lean.Json.parse "{\"params\":[],\"expected\":null,\"expectedOneOf\":[null]}" >>=
  Lean.fromJson? (α := CellAuthoring.Probe)).isOk == false

end LodeTests.Misc
