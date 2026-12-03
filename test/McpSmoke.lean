import Lode.Mcp
import test.Fixture

open Lean Lode
open Network.WebApp Network.HTTP.Types Test.Fixture

private def protocol : String := "2025-11-25"

private def rpc (id result : Json) : Json :=
  Json.mkObj [("jsonrpc", "2.0"), ("id", id), ("result", result)]

private def initialized : Json :=
  Json.mkObj [("protocolVersion", toJson protocol), ("capabilities", Json.mkObj [("tools", Json.mkObj [])]),
    ("serverInfo", Json.mkObj [("name", "fixture"), ("version", "1")])]

private def echo (message : Json) : IO Json := do
  let params ← checked (message.getObjVal? "params")
  expect ((params.getObjValAs? String "name").toOption == some "fixture_echo") "wrong MCP tool"
  let args ← checked (params.getObjVal? "arguments")
  let value ← checked (args.getObjVal? "value")
  return Json.mkObj [("content", .arr #[]), ("structuredContent", Json.mkObj [("echo", value)])]

private def stdioFixture : IO Unit := do
  expect ((← IO.getEnv "LODE_MODEL_API_KEY").isNone && (← IO.getEnv "LODE_SECRETS_TOKEN").isNone)
    "operator credentials reached the fixture"
  let input ← IO.getStdin
  let output ← IO.getStdout
  let receive := do
    let message ← checked (Json.parse (← input.getLine))
    expect ((message.getObjValAs? String "jsonrpc").toOption == some "2.0") "wrong JSON-RPC version"
    return message
  let send (message result : Json) := do
    let id ← checked (message.getObjVal? "id")
    output.putStrLn (rpc id result).compress
    output.flush
  let init ← receive
  expect ((init.getObjValAs? String "method").toOption == some "initialize") "expected initialize"
  let params ← checked (init.getObjVal? "params")
  expect ((params.getObjValAs? String "protocolVersion").toOption == some protocol) "wrong protocol"
  send init initialized
  let notice ← receive
  expect (notice == Json.mkObj [("jsonrpc", "2.0"), ("method", "notifications/initialized")]) "wrong notification"
  let call ← receive
  expect ((call.getObjValAs? String "method").toOption == some "tools/call") "expected tools/call"
  send call (← echo call)
  expect (← input.getLine).isEmpty "expected stdin closure"

private def toolPage (name : String) (cursor : Option String := none) : Json :=
  Json.mkObj ([("tools", .arr #[Json.mkObj [("name", toJson name),
    ("inputSchema", Json.mkObj [("type", "object")])]])] ++
    (cursor.toList.map fun c => ("nextCursor", toJson c)))

private def httpFixture (visits : IO.Ref (Array String)) (session : IO.Ref (Option String)) :
    Application := fun req send => respond (do
  expect (req.pathInfo == ["mcp"]) "wrong MCP URL"
  expect (header req "Authorization" == some "Bearer fixture-mcp-token") "missing MCP bearer"
  expect (header req "Accept" == some "application/json, text/event-stream") "wrong Accept"
  let checkSession := do
    expect (header req "Mcp-Protocol-Version" == some protocol) "wrong protocol header"
    let active ← session.get
    expect (active.isSome && header req "Mcp-Session-Id" == active) "wrong MCP session"
  if req.requestMethod == .standard .DELETE then
    checkSession
    visits.modify (·.push "delete")
    session.set none
    return responseLBS status204 [] ""
  expect (req.requestMethod == .standard .POST) "expected POST"
  let message ← readJson req
  expect ((message.getObjValAs? String "jsonrpc").toOption == some "2.0") "wrong JSON-RPC version"
  let method ← checked (message.getObjValAs? String "method")
  visits.modify (·.push method)
  if method == "initialize" then
    let params ← checked (message.getObjVal? "params")
    expect ((params.getObjValAs? String "protocolVersion").toOption == some protocol) "wrong MCP version"
    expect ((header req "Mcp-Protocol-Version").isNone) "premature protocol header"
    expect (← session.get).isNone "previous MCP session not closed"
    let sid := s!"session-{(← visits.get).size}"
    session.set (some sid)
    let id ← checked (message.getObjVal? "id")
    return jsonResponse status200 (rpc id initialized) [(Data.CI.mk' "Mcp-Session-Id", sid)]
  checkSession
  if method == "notifications/initialized" then
    expect ((message.getObjVal? "id").isOk == false) "notification has an ID"
    return responseLBS status202 [] ""
  let result ← match method with
    | "tools/list" => do
      let params ← checked (message.getObjVal? "params")
      match (params.getObjValAs? String "cursor").toOption with
      | none => pure (toolPage "other" (some "page2"))
      | some "page2" => pure (toolPage "fixture_echo")
      | _ => throw (IO.userError "wrong tools/list cursor")
    | "tools/call" => echo message
    | _ => throw (IO.userError s!"unexpected MCP method {method}")
  let id ← checked (message.getObjVal? "id")
  let notice := Json.mkObj [("jsonrpc", "2.0"), ("method", "notifications/message"), ("params", Json.mkObj [])]
  return responseLBS status200 [(hContentType, "text/event-stream")]
    s!"id: 1\r\ndata:\r\n\r\ndata: {notice.compress}\r\n\r\ndata: {(rpc id result).compress}\r\n\r\n") send

private def validate (json : Json) : Except String Json := do
  let value ← json.getObjValAs? String "value"
  return Json.mkObj [("value", .str value)]

private def exercise (url : Option String) : IO Unit := do
  let schema := Json.mkObj [("type", "object")]
  let context : Extension.Context := { project := ".", abort := ← IO.mkRef false, timeoutMs := 10000 }
  let tool ← match url with
    | none => pure (Mcp.stdioTool { command := (← IO.appPath).toString, args := #["mcp-stdio"] }
        "fixture_echo" "echo" "Echo the fixture argument." schema validate)
    | some url => do
      let target ← IO.ofExcept ((Mcp.HttpEndpoint.check url (some "fixture-mcp-token") true).mapError IO.userError)
      let tools ← Mcp.listHttpTools target context
      unless tools.map (·.name) == #["other", "fixture_echo"] do throw (IO.userError "MCP HTTP discovery lost a page")
      pure (Mcp.httpTool target "fixture_echo" "echo" "Echo the fixture argument." schema validate)
  let catalog ← IO.ofExcept ((Extension.Catalog.check [tool]).mapError IO.userError)
  let rejected ← catalog.dispatch context "echo" (Json.mkObj [("value", toJson 42)])
  unless rejected.2 do throw (IO.userError "MCP adapter accepted an invalid argument")
  let (text, isError) ← catalog.dispatch context "echo" (Json.mkObj [("value", "hello")])
  unless !isError && text == "{\"echo\":\"hello\"}" do throw (IO.userError "MCP round trip failed")

/-- Exercise the compiled MCP adapters against a real subprocess and HTTP fixture. -/
def Test.McpSmoke.run : IO Unit := do
  exercise none
  let visits ← IO.mkRef #[]
  let session ← IO.mkRef none
  Server.withApplication (pure (httpFixture visits session)) fun port =>
    exercise (some s!"http://127.0.0.1:{port}/mcp")
  expect ((← visits.get) == #["initialize", "notifications/initialized", "tools/list", "tools/list", "delete",
    "initialize", "notifications/initialized", "tools/list", "tools/list", "tools/call", "delete"]) "wrong MCP lifecycle"
  expect (← session.get).isNone "MCP leaked its session"
  IO.println "PASS: MCP stdio and HTTP lifecycle, discovery, SSE and cleanup"

/-- Stdio child of the compiled MCP test. -/
def Test.McpSmoke.runStdio : IO Unit := stdioFixture
