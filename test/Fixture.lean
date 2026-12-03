/- Shared helpers for local protocol fixtures. -/
import Lean.Data.Json
import Linen.Network.WebApp.Server.WithApplication

namespace Test.Fixture

open Lean Network.WebApp Network.HTTP.Types

/-- Fail with a useful fixture assertion. -/
def expect (ok : Bool) (message : String) : IO Unit :=
  unless ok do throw (IO.userError message)

/-- Lift a fixture's JSON decoding error, preserving its detail. -/
def checked (value : Except String α) : IO α :=
  IO.ofExcept (value.mapError IO.userError)

/-- Read the JSON body of an incoming test request. -/
def readJson (req : Request) : IO Json := do
  let bytes ← strictRequestBody req
  checked (Json.parse (String.fromUTF8! bytes))

/-- Case-insensitive request header lookup. -/
def header (req : Request) (name : String) : Option String :=
  (req.requestHeaders.find? (·.1 == Data.CI.mk' name)).map (·.2)

/-- Send a JSON fixture response. -/
def jsonResponse (status : Status) (body : Json) (headers : ResponseHeaders := []) : Response :=
  responseLBS status ((hContentType, "application/json") :: headers) body.compress

/-- Turn a fixture exception into an observable HTTP test failure. -/
def respond (action : IO Response)
    (send : Response → Control.Concurrent.Green.Green ResponseReceived) :
    AppM .pending .sent ResponseReceived :=
  AppM.respondIO send do
    try action catch e =>
      IO.eprintln s!"Fixture: {e}"
      pure (jsonResponse status500 (Json.mkObj [("error", toJson (toString e))]))

/-- Let the OS choose and report a vacant loopback TCP port for a shell test. -/
def freePort : IO UInt16 := do
  let socket ← Network.Socket.listenTCP "127.0.0.1" 0 1
  try return (← Network.Socket.getSockName socket).port
  finally discard (Network.Socket.close socket)

end Test.Fixture
