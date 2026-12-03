/- Controlled language-server replies for transport and projection regressions. -/
import Lean.Data.Lsp.Communication
import test.Fixture

open Lean Test.Fixture

private def obj := Json.mkObj
private def str := Json.str
private def empty := obj []
private def text (n : Nat) : String := String.ofList (List.replicate n 'x')
private def raw (out : IO.FS.Stream) (s : String) : IO Unit := do
  out.putStr s
  out.flush

private def frame (out : IO.FS.Stream) (s : String) : IO Unit :=
  raw out s!"Content-Length: {s.utf8ByteSize}\r\n\r\n{s}"

private def rpc (out : IO.FS.Stream) (fields : List (String × Json)) : IO Unit :=
  frame out (obj (("jsonrpc", "2.0") :: fields)).compress

private def result (out : IO.FS.Stream) (id : Nat) (value : Json := empty) : IO Unit :=
  rpc out [("id", toJson id), ("result", value)]

private def receive (input : IO.FS.Stream) : IO Json := do
  checked (Json.parse (← input.readLspMessageAsString))

private def expectMethod (message : Json) (name : String) : IO Unit :=
  expect ((message.getObjValAs? String "method").toOption == some name) s!"expected {name}"

private def span : Json :=
  obj [("start", obj [("line", toJson 0), ("character", toJson 0)]),
       ("end", obj [("line", toJson 0), ("character", toJson 1)])]

private def projectReply (mode : String) (input out : IO.FS.Stream) : IO Unit := do
  result out 1 (obj [("capabilities", empty)])
  expectMethod (← receive input) "initialized"
  let opened ← receive input
  expectMethod opened "textDocument/didOpen"
  let params ← checked (opened.getObjVal? "params")
  expect ((params.getObjValAs? String "dependencyBuildMode").toOption == some "never") "unexpected build mode"
  let doc ← checked (params.getObjVal? "textDocument")
  let uri ← checked (doc.getObjValAs? String "uri")
  expectMethod (← receive input) "textDocument/waitForDiagnostics"
  rpc out [("id", "register_lean_watcher"), ("method", "client/registerCapability"), ("params", empty)]
  rpc out [("id", toJson 2), ("method", "workspace/inlayHint/refresh")]
  rpc out [("id", toJson 2), ("method", "workspace/semanticTokens/refresh")]
  if mode == "diagnostics_projection" then
    let diagnostic (target : String) (version : Nat) (incremental : Bool) (details : Json) :=
      rpc out [("method", "textDocument/publishDiagnostics"), ("params", obj [
        ("uri", toJson target), ("version", toJson version), ("isIncremental", toJson incremental),
        ("diagnostics", .arr #[details])])]
    for (target, version, msg) in [("file:///private/Secret.lean", 1, "EXTERNAL-SECRET"),
                                  (uri, 0, "STALE-SECRET"), (uri, 1, "first")] do
      diagnostic target version false (obj [("range", span), ("message", toJson msg)])
    diagnostic uri 1 true (obj [("range", span), ("message", "second"),
      ("data", obj [("hidden", "HIDDEN-DATA")]),
      ("relatedInformation", .arr #[obj [("location", obj [("uri", "file:///private/Secret.lean"), ("range", span)]),
        ("message", "RELATED-SECRET")]])])
    result out 2
    return
  result out 2
  let query ← receive input
  let method ← checked (query.getObjValAs? String "method")
  expect (["textDocument/hover", "textDocument/definition", "textDocument/completion", "$/lean/plainGoal"].contains method)
    "unexpected query"
  let queryParams ← checked (query.getObjVal? "params")
  let queryDoc ← checked (queryParams.getObjVal? "textDocument")
  expect ((queryDoc.getObjValAs? String "uri").toOption == some uri) "query escaped the document"
  let value ← match mode with
    | "definition_projection" => do
      let extras ← ["LSP_OUTSIDE_URI", "LSP_SYMLINK_URI", "LSP_SIBLING_URI"].mapM fun key => do
        let some uri ← IO.getEnv key | throw (IO.userError s!"missing {key}")
        return uri
      let targets := [uri, "file:///private/Secret.lean"] ++ extras ++
        ["file:///private/%FF.lean", "file:///private/%00.lean", "file:///private/%GG.lean",
         "file://external-host/private/Secret.lean"]
      pure (.arr (targets.toArray.map fun target =>
        obj [("targetUri", toJson target), ("targetRange", span), ("targetSelectionRange", span)]))
    | "completion_projection" =>
      pure (obj [("isIncomplete", toJson false), ("items", .arr #[obj [
        ("label", "lspTarget"), ("kind", toJson 3), ("command", obj [("command", "fixture")]),
        ("data", obj [("uri", "file:///private/Secret.lean")]),
        ("textEdit", obj [("newText", "UNAUTHORIZED-EDIT"), ("insert", span), ("replace", span)])]])])
    | "result_budget" =>
      pure (obj [("isIncomplete", toJson false),
        ("items", .arr (Array.replicate 8 (obj [("label", toJson (text 11000))])))])
    | _ => pure (obj [("contents", obj [("kind", "markdown"), ("value", "[secret](file:///private/Secret.lean)")])])
  result out 3 value

/-- Respond with the selected language-server fixture on stdio. -/
def Test.LspFixture.run : IO Unit := do
  let mode := (← IO.getEnv "LSP_TEST_MODE").getD ""
  let input ← IO.getStdin
  let out ← IO.getStdout
  discard (receive input)
  match mode with
  | "timeout" => pure ()
  | "partial" => raw out "Content-Length: 100\r\n\r\n{"
  | "write_block" => result out 1 (obj [("capabilities", empty)])
  | "stderr_flood" => raw (← IO.getStderr) (text 1048576)
  | "oversize" => raw out "Content-Length: 262145\r\n\r\n"
  | "long_header" => raw out (text 2048)
  | "duplicate" => raw out "Content-Length: 2\r\nContent-Length: 2\r\n\r\n{}"
  | "bad_json" => frame out "{{"
  | "bad_utf8" =>
    raw out "Content-Length: 2\r\n\r\n"
    out.write ⟨#[255, 255]⟩
    out.flush
  | "nested" => frame out (String.ofList (List.replicate 65 '[' ++ List.replicate 65 ']'))
  | "exponent" => frame out "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":1e999999999999999999}"
  | "number" => frame out ("{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":" ++ String.ofList (List.replicate 1000 '1') ++ "}")
  | "server_command" => rpc out [("id", toJson 77), ("method", "workspace/applyEdit"), ("params", empty)]
  | "wrong_id" => result out 88
  | "wrong_version" => frame out "{\"jsonrpc\":\"1.0\",\"id\":1,\"result\":{}}"
  | "mixed_envelope" => rpc out [("id", toJson 1), ("method", "workspace/applyEdit"), ("result", empty)]
  | "mixed_result" => rpc out [("id", toJson 1), ("result", empty), ("error", obj [("message", "EXTERNAL-SECRET")])]
  | "flood" => for _ in [:300] do rpc out [("method", "ignored"), ("params", empty)]
  | "wire_budget" => for _ in [:8] do rpc out [("method", "ignored"), ("params", obj [("text", toJson (text 180000))])]
  | _ => projectReply mode input out
  IO.sleep 60000
