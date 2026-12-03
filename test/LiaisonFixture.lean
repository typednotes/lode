/- Loopback Liaison stand-in with real Git views and compare-and-publish. -/
import test.Fixture
import Linen.Data.Base64
import Linen.Data.Hex
import Linen.System.Process

open Lean Network.WebApp Network.HTTP.Types Test.Fixture

private def obj := Json.mkObj
private def field (value : Json) (name : String) : IO Json := checked (value.getObjVal? name)
private def get [FromJson α] (value : Json) (name : String) : IO α :=
  checked (value.getObjValAs? α name)

private def answer (status : Nat) (body : Json) (headers : Json := obj []) : Json :=
  obj [("status", toJson status), ("headers", headers), ("body", toJson (Data.Hex.encode body.compress.toUTF8))]

private def gitResult (repo : String) (args : Array String) (input : Option String := none)
    (index : Option System.FilePath := none) : IO System.Process.Result :=
  System.Process.run "git" (#["--git-dir", repo] ++ args) 10000 none (System.Process.hermeticGit ++
    #[("GIT_AUTHOR_NAME", some "host"), ("GIT_AUTHOR_EMAIL", some "host@example.invalid"),
      ("GIT_COMMITTER_NAME", some "host"), ("GIT_COMMITTER_EMAIL", some "host@example.invalid"),
      ("GIT_INDEX_FILE", index.map (·.toString))]) input

private def git (repo : String) (args : Array String) (input : Option String := none)
    (index : Option System.FilePath := none) : IO String := do
  let r ← gitResult repo args input index
  expect r.ok (r.describe s!"git {args}")
  return r.stdout

private def stringField (value : Json) (name : String) : IO String := get value name
private def trim (s : String) : String := s.trimAscii.toString
private def cleanPart (part : String) : Bool :=
  !["", ".", "..", ".git", ".lake"].contains part && !part.contains '/'

private def readRepo (repo provider : String) (resource : List String) (payload : Json) : IO Json := do
  let ref ← stringField payload "ref"
  let view := (payload.getObjValAs? String "view").toOption.getD ""
  if view == "branch" then
    expect (resource == ["acme", "demo"] && ref == "main") "invalid branch view"
    let head ← gitResult repo #["rev-parse", "refs/heads/main"]
    let key := if provider == "github" then "sha" else "id"
    return if head.ok then answer 200 (obj [("commit", obj [(key, toJson (trim head.stdout))])])
      else answer 404 (obj [("message", "Branch not found")])
  expect (ref.length == 40 && ref.toList.all (fun c => c.isDigit || ('a' ≤ c && c ≤ 'f'))) "invalid commit SHA"
  if view == "tree" then
    expect (resource == ["acme", "demo"]) "invalid tree scope"
    let rows ← git repo #["ls-tree", "-rz", ref]
    let entries ← ((rows.splitOn (String.singleton '\x00')).filter (!·.isEmpty)).mapM fun row => do
      match row.splitOn "\t" with
      | [info, path] =>
        match info.splitOn " " with
        | [mode, kind, sha] => pure (obj [("path", toJson path), ("mode", toJson mode),
                                          ("type", toJson kind), ("sha", toJson sha)])
        | _ => throw (IO.userError "bad Git tree entry")
      | _ => throw (IO.userError "bad Git tree path")
    return answer 200 (obj [("tree", toJson entries), ("truncated", toJson false)])
  let path := resource.drop 2
  expect (!path.isEmpty && path.all cleanPart) "invalid file scope"
  let content ← git repo #["show", s!"{ref}:{"/".intercalate path}"]
  return answer 200 (obj [("encoding", "base64"), ("content", toJson (Data.Base64.encode content.toUTF8))])

private def writeRepo (repo : String) (resource : List String) (payload : Json) : IO Json := do
  expect (resource == ["acme", "demo", "lean"]) "invalid publication scope"
  expect ((← stringField payload "view") == "commit" && (← stringField payload "branch") == "main")
    "invalid publication target"
  let old ← stringField payload "expectedHead"
  let head := "refs/heads/main"
  if trim (← git repo #["rev-parse", head]) != old then
    return answer 409 (obj [("message", "branch moved since expectedHead")])
  let changes : Array Json ← get payload "changes"
  let zero := String.ofList (List.replicate 40 '0')
  let edits ← changes.mapM fun change => do
    let parts : List String ← get change "resource"
    expect (!parts.isEmpty && parts.all cleanPart) "invalid changed path"
    let path := "/".intercalate (resource.drop 2 ++ parts)
    let mode ← stringField change "mode"
    let contents ← field change "contents"
    if (← get (α := Bool) change "delete") then
      expect (mode == "000000" && contents == .null) "invalid deletion"
      return s!"0 {zero}\t{path}\n"
    expect (["100644", "100755"].contains mode) "invalid file mode"
    let sha ← git repo #["hash-object", "-w", "--stdin"] (some (← checked (fromJson? contents)))
    return s!"{mode} {trim sha}\t{path}\n"
  IO.FS.withTempDir fun dir => do
    let index := some (dir / "index")
    discard (git repo #["read-tree", old] none index)
    discard (git repo #["update-index", "--index-info"] (some (String.join edits.toList)) index)
    let tree := trim (← git repo #["write-tree"] none index)
    let new := trim (← git repo #["commit-tree", tree, "-p", old, "-m", ← stringField payload "message"])
    let update ← gitResult repo #["update-ref", head, new, old]
    return if update.ok then answer 201 (obj [("commit", toJson new)])
      else answer 409 (obj [("message", "branch moved during publication")])

private def anthropic (script : Array Json) (steps : IO.Ref Nat) : IO Json := do
  let i ← steps.modifyGet fun i => (i, i + 1)
  let reply := script[i]?.getD (obj [("content", .arr #[obj [("type", "text"), ("text", "(end)")]])])
  if let .ok status := reply.getObjValAs? Nat "_status" then
    return answer status (obj [("type", "error"), ("error", obj [("type", "rate_limit_error")])])
      ((reply.getObjVal? "_headers").toOption.getD (obj []))
  let defaults := [("type", toJson "message"), ("role", toJson "assistant"), ("stop_reason", toJson "end_turn"),
    ("usage", obj [("input_tokens", toJson 100), ("output_tokens", toJson 10)])]
  return answer 200 (obj (defaults ++ (← checked reply.getObj?).toList))

private def fixture (github gitlab : String) (script : Array Json) (log : System.FilePath)
    (steps : IO.Ref Nat) : Application := fun req send => respond (do
  if req.pathInfo == ["_health"] then return jsonResponse status200 (obj [("ok", toJson true)])
  if req.pathInfo != ["v0", "egress"] || req.requestMethod != .standard .POST then
    return jsonResponse status404 (obj [("error", "not_found")])
  let body ← readJson req
  let fields ← checked body.getObj?
  IO.FS.withFile log .append fun stream => do
    let now ← IO.monoMsNow
    stream.putStrLn (obj (fields.toList ++ [("received", toJson (now.toFloat / 1000))])).compress
  for key in ["now", "cost", "provider", "action", "resource", "runId", "orgId"] do
    if !(body.getObjValAs? String key).isOk then
      return jsonResponse status400 (obj [("error", "malformed_warrant"), ("field", toJson key)])
  let warrant ← field body "warrant"
  let caveats : Array Json ← get warrant "caveats"
  let now := (← stringField body "now").toNat!
  for caveat in caveats do
    if (← stringField caveat "kind") == "expiresAt" then
      if (← stringField caveat "value").toNat! < now then
        return jsonResponse status403 (obj [("error", "expired")])
  let call ← field body "call"
  let account ← stringField call "account"
  let kind ← stringField call "kind"
  if (account.splitOn "/").getLast? != some (← stringField body "resource") || kind != "connector" then
    return jsonResponse status400 (obj [("error", "malformed_warrant")])
  let op ← stringField call "operation"
  let provider ← stringField body "provider"
  expect ((← stringField body "action") == op && !(call.getObjVal? "url").isOk && !(call.getObjVal? "headers").isOk)
    "not a native connector request"
  expect (caveats.any fun c => (c.getObjValAs? String "kind").toOption == some "capability" &&
    (c.getObjValAs? String "provider").toOption == some provider &&
    (c.getObjValAs? String "action").toOption == some op) "missing operation grant"
  let resource : List String ← get call "resource"
  let payload ← checked (Json.parse (← stringField call "payload"))
  let result ← match provider with
    | "github" | "gitlab" =>
      let repo := if provider == "github" then github else gitlab
      expect (resource.take 2 == ["acme", "demo"]) "wrong repo"
      match op with
      | "repositories.read" => readRepo repo provider resource payload
      | "repositories.write" => writeRepo repo resource payload
      | _ => throw (IO.userError "unexpected repo operation")
    | "anthropic" => do
      let context ← field call "context"
      expect (op == "inference.generate" && resource == ["claude-test"] &&
        (← stringField context "client") == "typednotes-lode") "wrong inference dispatch"
      anthropic script steps
    | _ => return jsonResponse status403 (obj [("error", "provider_denied")])
  return jsonResponse status200 result) send

/-- Serve the Git and Anthropic fixture used by `test/liaison.sh`. -/
def Test.LiaisonFixture.run : List String → IO Unit
  | [port, github, gitlab, script, log] => do
    let replies : Array Json ← checked (Json.parse (← IO.FS.readFile script) >>= fromJson?)
    let steps ← IO.mkRef 0
    Server.runSettings { settingsHost := "127.0.0.1", settingsPort := port.toNat!.toUInt16 }
      (fixture github gitlab replies log steps)
  | _ => throw (IO.userError "expected PORT GITHUB_REPO GITLAB_REPO SCRIPT LOG")
