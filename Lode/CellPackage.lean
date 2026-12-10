/- Compiler packaging and verified transfer for Linen's versioned cell format. -/
import Linen.System.Cell

namespace Lode.CellPackage

open Lean (Json FromJson fromJson?)
open System (FilePath)
open System.Cell

private structure ArchiveBuild where
  release : Release
  keyring : String
  records : String
  source : Option String := none
  deriving FromJson

private structure BuildRecord where
  revision : Revision
  inputs : BuildInputs
  runtime : Runtime
  archive : Option ArchiveBuild := none
  deriving FromJson

private structure AdmissionRecord where
  pin : Ref .manifest
  runtime : Runtime
  keyring : String
  deriving FromJson

private def io (result : Except String α) : IO α :=
  IO.ofExcept (result.mapError IO.userError)

private def bytes (path : FilePath) (limit : Nat) : IO ByteArray := do
  let metadata ← path.metadata
  unless metadata.type == .file && metadata.byteSize.toNat ≤ limit do
    throw (IO.userError "expected a regular cell file within its size limit")
  System.Process.readBounded (← IO.FS.Handle.mk path .read) limit

private def readRecord [FromJson α] (path : FilePath) : IO α := do
  let some text := String.fromUTF8? (← bytes path 65536) | throw (IO.userError "expected a UTF-8 cell record")
  io (Json.parse text >>= fromJson?)

private def relativeTo (record : FilePath) (file : String) : FilePath :=
  let path : FilePath := ⟨file⟩
  if path.isAbsolute then path else record.parent.getD ⟨"."⟩ / path

/-- Path and variant pin of a staged compiler directory or release archive. -/
structure Export where
  pin : Ref .manifest
  archive : Bool := false

private def archiveName : String := "worker.cell"

/-- Locate the export after its staging directory has been published. -/
def Export.path (exported : Export) (directory : FilePath) : FilePath :=
  if exported.archive then directory / archiveName else directory

/-- Immutable Git coordinates shared by a session and its cell package. -/
structure SourcePin where
  repository : String
  commit : String
  project : String

private def SourcePin.check (pin : SourcePin) (source : GitSource) : IO Unit := do
  let expected ← io (GitSource.check pin.repository pin.commit pin.project
    source.moduleName.toString source.declaration.toString)
  unless source == expected do throw (IO.userError "cell package does not match the session's published source")

private def writeVariant (out : FilePath) (manifest : Manifest) (fingerprint : String)
    (artifact : ByteArray) : IO (Ref .manifest) := do
  let signature ← manifest.sign fingerprint
  IO.FS.writeBinFile (out / "worker") artifact
  IO.FS.writeFile (out / "manifest.asc") signature
  IO.FS.writeFile (out / "manifest.json") manifest.render
  manifestPin manifest.render

/-- Sign a checked compiler worker in a private staging directory. A build
record with release inputs emits a Linen `.cell`; other records emit a
compiler variant directory. -/
def pack (record out : FilePath) (fingerprint : String) (worker : IO FilePath)
    (pin : Option SourcePin := none) : IO Export := do
  let build : BuildRecord ← readRecord record
  if let some pin := pin then pin.check build.revision.source
  let artifact ← bytes (← worker) maxArtifactBytes
  let manifest ← Manifest.make build.revision build.inputs build.runtime artifact
  let some archive := build.archive | return {pin := ← writeVariant out manifest fingerprint artifact}
  IO.FS.withTempDir fun variant => do
    let records := relativeTo record archive.records
    let spec ← bytes (records / "system-spec.lean") (Archive.Member.systemSpec.limit maxArtifactBytes)
    let some systemSpec := String.fromUTF8? spec | throw (IO.userError "expected a UTF-8 Lean system specification")
    let manifest ← (← io (manifest.withRelease archive.release)).withSystemSpec systemSpec
    let manifest ← match archive.source with
      | none => pure manifest
      | some path => do
        let source ← SourceTree.capture (relativeTo record path)
        source.writeFiles (variant / "source")
        manifest.withSource source
    for member in Archive.records do
      let content ← if member == .systemSpec then pure spec else
        bytes (records / member.name) (member.limit maxArtifactBytes)
      IO.FS.writeBinFile (variant / member.name) content
    let pin ← writeVariant variant manifest fingerprint artifact
    packArchive (relativeTo record archive.keyring) fingerprint (out / archiveName) [(pin, variant)]
    return {pin, archive := true}

/-- Verify a staged copy of a compiler directory or entire release archive.
    The selected variant must match the session's published source and the
    independent admission profile. -/
def stageVerified (location record out : FilePath) (pin : SourcePin) : IO Export := do
  let admission : AdmissionRecord ← readRecord record
  let keyring := relativeTo record admission.keyring
  if location.extension == some "cell" && !(← location.isDir) then
    discard <| Archive.openIndex location maxArtifactBytes
    let archive := out / archiveName
    let copied ← System.Process.run "cp" #[location.toString, archive.toString] 30000
    unless copied.ok do throw (IO.userError (copied.describe "staging Cell archive"))
    let signed ← inspectPackage admission.pin keyring (.local archive)
    unless signed.manifest.runtime == admission.runtime do
      throw (IO.userError "cell archive does not match the selected runtime")
    pin.check signed.manifest.revision.source
    IO.FS.withTempDir fun temp => unpackArchive signed.pin keyring archive (temp / "verified")
    return {pin := signed.pin, archive := true}
  for (name, limit) in [("manifest.json", 65536), ("manifest.asc", 65536), ("worker", maxArtifactBytes)] do
    IO.FS.writeBinFile (out / name) (← bytes (location / name) limit)
  let admitted ← openPackage { pin := admission.pin, runtime := admission.runtime, keyring } (.local out)
  pin.check admitted.manifest.revision.source
  return {pin := admitted.pin}

end Lode.CellPackage
