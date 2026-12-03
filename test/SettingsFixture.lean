/- The settings/CLI tests share one local Secrets, OAuth and Chat fixture. -/
import test.Fixture
import Linen.Crypto.SHA256
import Linen.Data.Base64
import Linen.Network.HTTP.Types.URI

open Lean Network.WebApp Network.HTTP.Types Test.Fixture

private def obj := Json.mkObj

private def append (path : System.FilePath) (entry : Json) : IO Unit :=
  IO.FS.withFile path .append fun stream => stream.putStrLn entry.compress

private def form (s : String) : List (String × String) :=
  (s.splitOn "&").filterMap fun pair =>
    match pair.splitOn "=" with
    | [key, val] => some (urlDecode key, urlDecode (val.replace "+" " "))
    | _ => none

private def fixture (work : System.FilePath) : Application := fun req send => respond (do
  let auth := header req "authorization"
  match req.pathInfo, req.requestMethod with
  | ["_health"], .standard .GET => return jsonResponse status200 (obj [])
  | ["v1", "secret", "data", "lode", "test-model"], method =>
    expect (auth == some "Bearer fixture-vault-token") "unexpected vault credential"
    append (work / "vault.jsonl") (toJson (toString method))
    if method == .standard .POST then
      IO.FS.writeFile (work / "record.json") (← readJson req).compress
      return responseLBS status204 [] ""
    expect (method == .standard .GET) "unexpected vault method"
    let record ← checked (Json.parse (← IO.FS.readFile (work / "record.json")))
    return jsonResponse status200 (obj [("data", record)])
  | ["token"], .standard .POST =>
    let fields := form (String.fromUTF8! (← strictRequestBody req))
    expect (fields.lookup "client_id" == some "lode-fixture") "wrong OAuth client"
    expect (fields.lookup "client_secret" == some "fixture-client-secret") "wrong OAuth secret"
    expect auth.isNone "OAuth token fixture received a bearer"
    let grant := (fields.lookup "grant_type").getD ""
    append (work / "grants.jsonl") (toJson grant)
    if grant == "authorization_code" then
      expect (fields.lookup "code" == some "ab+012") "wrong OAuth code"
      let digest ← Crypto.SHA256.digest ((fields.lookup "code_verifier").getD "").toUTF8
      let calculated := (Data.Base64.encode digest).replace "+" "-" |>.replace "/" "_" |>.replace "=" ""
      expect (calculated == (← IO.FS.readFile (work / "challenge")).trimAscii.toString) "PKCE mismatch"
      return jsonResponse status200 (obj [("access_token", "fixture-oauth-access"),
        ("refresh_token", "fixture-oauth-refresh"), ("expires_in", toJson 2), ("token_type", "Bearer")])
    expect (grant == "refresh_token" && fields.lookup "refresh_token" == some "fixture-oauth-refresh")
      "wrong OAuth refresh grant"
    return jsonResponse status200 (obj [("access_token", "fixture-oauth-rotated"),
      ("refresh_token", "fixture-oauth-next"), ("expires_in", toJson 3600), ("token_type", "Bearer")])
  | ["v1", "chat", "completions"], .standard .POST =>
    let body ← readJson req
    append (work / "inference.jsonl") (obj [("auth", toJson auth), ("body", body)])
    if auth == some "Bearer fixture-declined-key" then
      return jsonResponse status401 (obj [("error", "rejected fixture-declined-key")])
    return jsonResponse status200 (obj [("choices", .arr #[obj [
      ("message", obj [("role", "assistant"), ("content", "Fixture reply.")]), ("finish_reason", "stop")]])])
  | _, _ => return jsonResponse status404 (obj [("error", "missing fixture route")])) send

/-- Serve the external dependencies used by the settings integration. -/
def Test.SettingsFixture.run : List String → IO Unit
  | [port, work] =>
    Server.runSettings { settingsHost := "127.0.0.1", settingsPort := port.toNat!.toUInt16 } (fixture work)
  | _ => throw (IO.userError "expected PORT WORKDIR")
