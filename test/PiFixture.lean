/- The same local Chat endpoint emits JSON to Lode and SSE to Pi. -/
import test.Fixture

open Lean Network.WebApp Network.HTTP.Types Test.Fixture

private def obj := Json.mkObj
private def args := obj [("path", "Addition.lean"), ("content", "def add (a b : Nat) : Nat := a + b\n")]

private def fixture (log : System.FilePath) : Application := fun req send => respond (do
  if req.pathInfo == ["_health"] then return jsonResponse status200 (obj [])
  expect (req.pathInfo == ["v1", "chat", "completions"] && req.requestMethod == .standard .POST) "unexpected provider route"
  expect (header req "Authorization" == some "Bearer local-fixture") "wrong fixture key"
  let body ← readJson req
  let messages ← checked (body.getObjValAs? (Array Json) "messages")
  let some last := messages.back? | throw (IO.userError "missing messages")
  let role ← checked (last.getObjValAs? String "role")
  let model ← checked (body.getObjVal? "model")
  let stream := (body.getObjValAs? Bool "stream").toOption.getD false
  IO.FS.withFile log .append fun file =>
    file.putStrLn (obj [("stream", toJson stream), ("role", toJson role), ("messages", toJson messages)]).compress
  let isResume := (last.compress.splitOn "Resume the fixture session.").length > 1
  let usesTool := role != "tool" && !isResume
  if usesTool then
    let tools ← checked (body.getObjValAs? (Array Json) "tools")
    expect (tools.any fun tool =>
      (tool.getObjVal? "function" >>= (·.getObjValAs? String "name")).toOption == some "write") "missing write tool"
  let tool := obj ([("id", Json.str "call_write"), ("type", "function"),
    ("function", obj [("name", "write"), ("arguments", toJson args.compress)])] ++
    if stream then [("index", toJson 0)] else [])
  let message : List (String × Json) := (if usesTool then [("tool_calls", Json.arr #[tool])]
    else [("content", if role == "tool" then "Wrote the fixture." else "Resumed the fixture.")]) ++
    [("role", Json.str "assistant")]
  let stop : Json := if usesTool then "tool_calls" else "stop"
  let reply (kind : String) (choice : List (String × Json)) :=
    obj [("id", "fixture"), ("created", toJson 1), ("model", model), ("object", toJson kind),
         ("choices", .arr #[obj (("index", toJson 0) :: choice)])]
  if !stream then
    return jsonResponse status200 (reply "chat.completion" [("message", obj message), ("finish_reason", stop)])
  let chunk := reply "chat.completion.chunk"
  let first := chunk [("delta", obj message), ("finish_reason", .null)]
  let second := chunk [("delta", obj []), ("finish_reason", stop)]
  return responseLBS status200 [(hContentType, "text/event-stream")]
    s!"data: {first.compress}\n\ndata: {second.compress}\n\ndata: [DONE]\n\n") send

/-- Serve a shared local Chat endpoint for the opt-in Pi comparison. -/
def Test.PiFixture.run : List String → IO Unit
  | [port, log] => Server.runSettings
    { settingsHost := "127.0.0.1", settingsPort := port.toNat!.toUInt16 } (fixture log)
  | _ => throw (IO.userError "expected PORT LOG")
