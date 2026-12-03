/- Model replies and request assertions for the native broker integration test. -/
import test.Fixture
import Linen.Data.Hex

open Lean Network.WebApp Network.HTTP.Types Test.Fixture

private inductive Protocol where
  | messages | chat | responses | gemini | pi
  deriving BEq

private def obj := Json.mkObj
private def arr := Json.arr
private def s := Json.str
private def n (v : Nat) := toJson v
private def empty := obj []
private def field (j : Json) (key : String) : IO Json := checked (j.getObjVal? key)
private def str (j : Json) (key : String) : IO String := checked (j.getObjValAs? String key)
private def array (j : Json) (key : String) : Array Json :=
  (j.getObjValAs? (Array Json) key).toOption.getD #[]
private def first (j : Json) (key : String) : IO Json :=
  (array j key)[0]?.getDM (throw (IO.userError s!"missing {key}[0]"))

private def cases : List (String × String × Protocol) :=
  [("anthropic", "claude-test", .messages), ("groq", "chat-test", .chat),
   ("openai", "gpt-6-test", .responses), ("gemini", "gemini-test", .gemini),
   ("radius", "radius-test", .pi), ("opencode-go", "minimax-m3", .messages),
   ("opencode-go", "qwen3.8-max", .messages), ("opencode", "qwen3.8-max", .chat),
   ("opencode-go", "muse-spark-1.3-contributor", .responses), ("github-copilot", "gpt-5-mini", .chat),
   ("github-copilot", "gpt-6", .responses), ("github-copilot", "claude-test", .messages),
   ("groq", "refresh-test", .chat)]

private def calls : Array (String × Json) :=
  #[("todo", obj [("todos", arr #[obj [("content", "checked"), ("status", "completed")]])]),
    ("read", obj [("path", "fixture.txt")]), ("ls", empty), ("grep", obj [("pattern", "fixture")]),
    ("write", obj [("path", "DENIED"), ("content", "must not be written")]),
    ("edit", obj [("path", "fixture.txt"), ("old", "fixture"), ("new", "changed")]),
    ("bash", obj [("command", "touch DENIED_BASH")]), ("check", empty),
    ("publish", obj [("message", "must not publish")]), ("lun_build", empty),
    ("lun_call", obj [("kind", "function"), ("name", "test")]), ("unknown", empty)]

private def reply (api : Protocol) (stage : Nat) : String := Id.run do
  let tools := if stage == 0 then calls else #[]
  let content := s (if stage == 0 then "working" else if stage == 1 then "partial" else "done")
  let finish (tool limit stop : String) : Json :=
    s (if !tools.isEmpty then tool else if stage == 1 then limit else stop)
  let render (f : String → String → Json → Json) :=
    tools.zipIdx.map fun ((name, args), i) => f s!"c{i}" name args
  match api with
  | .messages => return (obj [
      ("content", arr (#[obj [("type", "thinking"), ("thinking", "private reasoning"), ("signature", "signed")],
                         obj [("type", "text"), ("text", content)]] ++
        render (fun id name args => obj [("type", "tool_use"), ("id", s id), ("name", s name), ("input", args)]))),
      ("stop_reason", finish "tool_use" "max_tokens" "end_turn"),
      ("usage", obj [("input_tokens", n 6), ("output_tokens", n 2), ("cache_read_input_tokens", n 4)])]).compress
  | .chat =>
    let message := obj ([("content", content), ("reasoning_content", "reasoning-replay")] ++
      if tools.isEmpty then [] else [("tool_calls", arr (render fun id name args =>
        obj [("id", s id), ("type", "function"),
             ("function", obj [("name", s name), ("arguments", s args.compress)])]))])
    return (obj [("choices", arr #[obj [("message", message), ("finish_reason", finish "tool_calls" "length" "stop")]]),
      ("usage", obj [("prompt_tokens", n 10), ("completion_tokens", n 2),
                     ("prompt_tokens_details", obj [("cached_tokens", n 4)])])]).compress
  | .responses =>
    let output := #[obj [("type", "reasoning"), ("id", s s!"reasoning-{stage}"), ("summary", arr #[]),
                        ("encrypted_content", "encrypted-replay")],
                    obj [("type", "message"), ("role", "assistant"), ("id", s s!"msg-{stage}"),
                         ("status", "completed"), ("content", arr #[obj [
                           ("type", "output_text"), ("text", content), ("annotations", arr #[])]])]]
    return (obj [("status", if stage == 1 then "incomplete" else "completed"),
      ("output", arr (output ++ render (fun id name args =>
        obj [("type", "function_call"), ("id", s ("fc-" ++ id)), ("call_id", s id), ("name", s name),
             ("arguments", s args.compress), ("status", "completed")]))),
      ("incomplete_details", if stage == 1 then obj [("reason", "max_output_tokens")] else .null),
      ("usage", obj [("input_tokens", n 10), ("output_tokens", n 2),
                     ("input_tokens_details", obj [("cached_tokens", n 4)])])]).compress
  | .gemini =>
    let parts := #[obj [("text", content), ("thoughtSignature", "text-signature")]] ++
      render (fun id name args => obj [("functionCall", obj [("id", s id), ("name", s name), ("args", args)]),
                                      ("thoughtSignature", s ("tool-signature-" ++ id))])
    return (obj [("candidates", arr #[obj [("content", obj [("role", "model"), ("parts", arr parts)]),
                                     ("finishReason", if stage == 1 then "MAX_TOKENS" else "STOP")]]),
      ("usageMetadata", obj [("promptTokenCount", n 10), ("candidatesTokenCount", n 2),
                            ("cachedContentTokenCount", n 4)])]).compress
  | .pi =>
    let event (kind : String) (fields : List (String × Json) := []) := obj (("type", s kind) :: fields)
    let mut events := #[event "start", event "thinking_start" [("contentIndex", n 0)],
      event "thinking_end" [("contentIndex", n 0), ("content", "thought"), ("contentSignature", "pi-signature")],
      event "text_start" [("contentIndex", n 1)], event "text_delta" [("contentIndex", n 1), ("delta", content)],
      event "text_end" [("contentIndex", n 1), ("content", content), ("contentSignature", "pi-text-signature")]]
    for ((name, args), i) in tools.zipIdx do
      let id := s s!"c{i}"
      events := events.push (event "toolcall_start" [("contentIndex", n (i+2)), ("id", id), ("toolName", s name)])
      events := events.push (event "toolcall_end" [("contentIndex", n (i+2)), ("toolCall", obj [
        ("type", "toolCall"), ("id", id), ("name", s name), ("arguments", args),
        ("thoughtSignature", "pi-tool-signature")])])
    events := events.push (event "done" [("reason", finish "toolUse" "length" "stop"),
      ("usage", obj [("input", n 6), ("output", n 2), ("cacheRead", n 4), ("cacheWrite", n 0)])])
    return String.join (events.toList.map fun e => "data: " ++ e.compress ++ "\r\n\r\n")

private def hasKeys (j : Json) (keys : List String) : Bool :=
  match j.getObj? with
  | .ok o => o.toList.length == keys.length && keys.all (fun key => (j.getObjVal? key).isOk)
  | .error _ => false

private def modelRequest (api : Protocol) (body : Json) (session : String) : IO (String × Array String) := do
  match api with
  | .messages =>
    let system ← field body "system"
    let prompt ← if let .arr xs := system then str xs[0]! "text" else checked (fromJson? system)
    return (prompt, ← (array body "tools").mapM (str · "name"))
  | .chat =>
    let prompt ← str (← first body "messages") "content"
    return (prompt, ← (array body "tools").mapM fun t => do str (← field t "function") "name")
  | .responses =>
    expect ((← field body "store") == toJson false &&
            (← field body "include") == toJson ["reasoning.encrypted_content"]) "wrong Responses replay mode"
    return (← str body "instructions", ← (array body "tools").mapM (str · "name"))
  | .gemini =>
    let prompt ← str (← first (← field body "systemInstruction") "parts") "text"
    let tools := (array body "tools").flatMap (array · "functionDeclarations")
    return (prompt, ← tools.mapM (str · "name"))
  | .pi =>
    expect ((← str (← field body "options") "sessionId") == session) "wrong Pi session"
    let first ← first (← field body "context") "messages"
    return (← str first "content", ← (array first "toolsAdded").mapM (str · "name"))

private def answer (status : Nat) (body : String) (headers : Json := empty) : Response :=
  jsonResponse status200 (obj [("status", n status), ("body", s (Data.Hex.encode body.toUTF8)), ("headers", headers)])

private def append (path : System.FilePath) (text : String) : IO Unit :=
  IO.FS.withFile path .append fun stream => stream.putStrLn text

private structure Progress where
  stage : Nat := 0
  retried : Bool := false
  deriving Inhabited

private def dispatch (work : System.FilePath) (progress : IO.Ref (List (String × Progress)))
    (req : Request) : IO Response := do
  expect (req.pathInfo == ["v0", "egress"] && req.requestMethod == .standard .POST) "unexpected native route"
  let envelope ← readJson req
  let call ← field envelope "call"
  expect (hasKeys call ["kind", "account", "operation", "resource", "payload", "context"]) "unexpected connector fields"
  expect ((← str call "kind") == "connector" && (← str call "operation") == "inference.generate" &&
    (← str envelope "action") == "inference.generate") "wrong native operation"
  expect ((← str call "account") == "user/conn" && (← str envelope "resource") == "conn" &&
    (← str envelope "cost") == "3") "wrong account or billing"
  for key in ["now", "runId", "orgId"] do discard (str envelope key)
  let provider ← str envelope "provider"
  let models : List String ← checked (call.getObjValAs? _ "resource")
  let [model] := models | throw (IO.userError "expected one model selector")
  let some (_, _, protocol) := cases.find? (fun (p, m, _) => p == provider && m == model)
    | throw (IO.userError s!"unexpected model {provider}/{model}")
  let body ← checked (Json.parse (← str call "payload"))
  let ctx ← field call "context"
  expect (hasKeys ctx ["sessionId", "initiator", "client"]) "unexpected native context fields"
  let session ← str ctx "sessionId"
  let initiator ← str ctx "initiator"
  expect ((← str ctx "client") == "typednotes-lode" && ["user", "agent"].contains initiator) "wrong identity"
  append (work / "native.jsonl") envelope.compress
  let (system, names) ← modelRequest protocol body session
  if system.startsWith "You summarize a coding session" then
    expect (names.isEmpty && initiator == "agent") "summary may not call tools"
    return answer 200 (reply protocol 2)
  let current := ((← progress.get).lookup session).getD {}
  let stage := current.stage
  let save (state : Progress) := progress.modify (fun states => (session, state) :: states.filter (·.1 != session))
  expect (names == (if model == "refresh-test" && stage > 0 then #[] else #["todo"])) "wrong tool policy"
  if stage == 0 && model == "chat-test" && !current.retried then
    save { current with retried := true }
    return answer 429 "{\"error\":{\"message\":\"fixture rate limit\"}}" (obj [("retry-after", "0")])
  if stage == 0 && model == "refresh-test" then
    IO.FS.writeFile (work / "entered") session
    for _ in [:400] do
      if ← (work / "release").pathExists then break
      IO.sleep 50
    expect (← (work / "release").pathExists) "timed out waiting for credential refresh"
  if stage == 1 then
    let encoded := body.compress
    expect ((encoded.toLower.splitOn "denied").length > 1 || (encoded.toLower.splitOn "not available").length > 1)
      "retired history did not note denial"
    expect ((encoded.splitOn "removed from replay").length > 1 && (encoded.splitOn "\"c1\"").length == 1)
      "denied function leaked into native replay"
  save { current with stage := stage + 1 }
  return answer 200 (reply protocol stage)

/-- Serve the native protocol and credential-refresh cases. -/
def Test.NativeFixture.run : List String → IO Unit
  | [port, path] => do
    let work : System.FilePath := path
    let progress ← IO.mkRef []
    Server.runSettings { settingsHost := "127.0.0.1", settingsPort := port.toNat!.toUInt16 }
      fun req send => respond (do
        if req.pathInfo == ["_health"] then return jsonResponse status200 empty
        try dispatch work progress req catch e =>
          append (work / "native-errors.log") (toString e)
          return answer 400 (toString e)) send
  | _ => throw (IO.userError "expected PORT WORKDIR")
