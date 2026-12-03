/- One executable links all the local fixtures; the application binary stays separate. -/
import test.LiaisonFixture
import test.LspFixture
import test.LspSmoke
import test.McpSmoke
import test.NativeFixture
import test.PiFixture
import test.SettingsFixture

/-- Dispatch test-only endpoints and subprocess fixtures. -/
def main : List String → IO Unit
  | ["port"] => do IO.println (← Test.Fixture.freePort)
  | ["mcp"] => Test.McpSmoke.run
  | ["mcp-stdio"] => Test.McpSmoke.runStdio
  | ["lsp-fixture"] => Test.LspFixture.run
  | ["lsp-dispatch"] => Test.LspSmoke.run
  | "liaison" :: args => Test.LiaisonFixture.run args
  | "native" :: args => Test.NativeFixture.run args
  | "settings" :: args => Test.SettingsFixture.run args
  | "pi" :: args => Test.PiFixture.run args
  | _ => throw (IO.userError "expected port, mcp, mcp-stdio, lsp-fixture, lsp-dispatch, liaison, native, settings, or pi")
