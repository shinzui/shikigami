#!/usr/bin/env python3
"""Machine vocabulary: public parsers compile; checked values cannot be forged.

Each checked identity, scalar and content value of the machine pack
(plan 119) is refused by constructor, coerce, Generic and string literal, and
the enrollment code has no Show, ToJSON or FromJSON instance.
"""
from pathlib import Path
import json
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
plan = json.loads((ROOT / "dist-newstyle/cache/plan.json").read_text())
units = [entry["id"] for entry in plan["install-plan"]
         if entry["pkg-name"] == "shikigami-core" and entry.get("component-name") == "lib"]
assert len(units) == 1, units
# The vocabulary lives in the pack's protocol sublibrary; the probes compile
# against it and the pack's main library beside the core.
pack_units = [entry["id"] for entry in plan["install-plan"]
              if entry["pkg-name"] == "machine-pack" and entry.get("component-name") in ("lib:protocol", "lib", "lib:daemon")]
assert len(pack_units) == 3, pack_units
HEADER = '''{-# LANGUAGE DataKinds #-}
{-# LANGUAGE ImportQualifiedPost #-}
{-# LANGUAGE OverloadedStrings #-}
module MachineBoundary where
import Data.Aeson qualified as Aeson
import Data.ByteString (ByteString)
import Data.Coerce (coerce)
import Data.Text (Text)
import GHC.Generics qualified as Generics
import MachinePack.Types qualified as Types
import MachinePack.Protocol qualified as Protocol
import MachinePack.Admission qualified as Admission
import MachinePack.Policy qualified as Policy
'''
POSITIVE = '''
machine :: Text -> Either Text Types.MachineId
machine = Types.parseMachineId
name :: Text -> Either Text Types.MachineName
name = Types.parseMachineName
key :: ByteString -> Either Text Types.MachinePublicKey
key = Types.parseMachinePublicKey
code :: Text -> Either Text Types.EnrollmentCode
code = Types.parseEnrollmentCode
reveal :: Types.EnrollmentCode -> Text
reveal = Types.revealEnrollmentCode
content :: ByteString -> Either Text Protocol.BoundedContent
content = Protocol.boundedContent
nonce :: ByteString -> Either Text Protocol.SessionNonce
nonce = Protocol.sessionNonceFrom
codec :: Types.MachineRefusal -> Aeson.Value
codec = Aeson.toJSON
'''
CHECKED = [
    ("Types", "MachineId", "Text"),
    ("Types", "EnrollmentOfferId", "Text"),
    ("Types", "MachineSessionId", "Text"),
    ("Types", "MachineCommandId", "Text"),
    ("Types", "MachineName", "Text"),
    ("Types", "MachinePublicKey", "ByteString"),
    ("Types", "KeyFingerprint", "Text"),
    ("Types", "CertificateFingerprint", "ByteString"),
    ("Types", "EnrollmentCode", "Text"),
    ("Types", "PolicyRevision", "Text"),
    ("Protocol", "SessionNonce", "ByteString"),
    ("Protocol", "BoundedContent", "ByteString"),
]
with tempfile.TemporaryDirectory(prefix="shikigami-machine-values-") as directory:
    source = Path(directory) / "MachineBoundary.hs"

    def compile(body):
        source.write_text(HEADER + body)
        return subprocess.run(["cabal", "exec", "--", "ghc", "-fno-code", "-package-id", units[0],
                               *[flag for unit in pack_units for flag in ("-package-id", unit)], str(source)],
                              cwd=ROOT, capture_output=True, text=True, timeout=45)

    result = compile(POSITIVE)
    assert result.returncode == 0, (result.stdout, result.stderr)
    print("machine values: public parsers compile", flush=True)
    for module, name, raw in CHECKED:
        owner = f"{module}.{name}"
        for label, body in [
            ("constructor", f"bypass = {owner}\n"),
            ("coerce", f"bypass :: {raw} -> {owner}\nbypass = coerce\n"),
            ("Generic", f"bypass :: {owner} -> {owner}\nbypass = Generics.to . Generics.from\n"),
            ("fromString", f"bypass :: {owner}\nbypass = \"forged\"\n"),
        ]:
            result = compile(body)
            assert result.returncode != 0, (owner, label, result.stdout)
            print(f"machine values: {owner} {label} refused", flush=True)
    for instance, body in [
        ("Show", "bypass :: Types.EnrollmentCode -> String\nbypass = show\n"),
        ("ToJSON", "bypass :: Types.EnrollmentCode -> Aeson.Value\nbypass = Aeson.toJSON\n"),
        ("FromJSON", "bypass :: Aeson.Value -> Aeson.Result Types.EnrollmentCode\nbypass = Aeson.fromJSON\n"),
    ]:
        result = compile(body)
        assert result.returncode != 0 and instance in result.stderr, (instance, result.stderr)
        print(f"machine values: EnrollmentCode has no {instance}", flush=True)
    # The daemon's sealed values (plan 120): only admitCommand admits and only
    # machinePolicy builds a policy.
    for owner, raw in [("Admission.AdmittedCommand", "Protocol.CommandEnvelope"), ("Policy.MachinePolicy", "Types.PolicyRevision")]:
        for label, body in [
            ("constructor", f"bypass = {owner}\n"),
            ("record construction", f"bypass :: {owner}\nbypass = {owner} {{}}\n"),
            ("coerce", f"bypass :: {raw} -> {owner}\nbypass = coerce\n"),
            ("Generic", f"bypass :: {owner} -> {owner}\nbypass = Generics.to . Generics.from\n"),
            ("FromJSON", f"bypass :: Aeson.Value -> Aeson.Result {owner}\nbypass = Aeson.fromJSON\n"),
        ]:
            result = compile(body)
            assert result.returncode != 0, (owner, label, result.stdout)
            print(f"machine values: {owner} {label} refused", flush=True)
