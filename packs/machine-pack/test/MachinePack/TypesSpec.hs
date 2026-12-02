-- | The machine vocabulary: checked identities and scalars, and the fixed
-- JSON tag vocabulary of every sum.
module MachinePack.TypesSpec (tests) where

import Control.Monad (forM_)
import Crypto.PubKey.Ed25519 qualified as Ed25519
import Data.Aeson (FromJSON, ToJSON, Value (..), decode, encode, object, (.=))
import Data.Aeson qualified as Aeson
import Data.ByteString qualified as ByteString
import Data.Either (isLeft, isRight)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.UUID qualified as UUID
import MachinePack.Types
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "machine vocabulary"
    [ identityTests,
      scalarTests,
      enumerationTests,
      refusalTests
    ]

identityTests :: TestTree
identityTests =
  testGroup
    "identities"
    [ testCase "a minted identity round-trips through its text and its JSON" do
        machine <- newMachineId
        parseMachineId (machineIdText machine) @?= Right machine
        decode (encode machine) @?= Just machine
        offer <- newEnrollmentOfferId
        parseEnrollmentOfferId (enrollmentOfferIdText offer) @?= Right offer
        session <- newMachineSessionId
        parseMachineSessionId (machineSessionIdText session) @?= Right session
        command <- newMachineCommandId
        parseMachineCommandId (machineCommandIdText command) @?= Right command
        assertBool "a machine ID carries its prefix" ("shikigami_machine_" `Text.isPrefixOf` machineIdText machine),
      testCase "another identity's prefix is refused" do
        offer <- newEnrollmentOfferId
        session <- newMachineSessionId
        assertBool "offer as machine" (isLeft (parseMachineId (enrollmentOfferIdText offer)))
        assertBool "session as command" (isLeft (parseMachineCommandId (machineSessionIdText session)))
        assertBool "machine as offer" (isLeft (parseEnrollmentOfferId "shikigami_machine_01h455vb4pex5vsknk084sn02q")),
      testCase "a non-UUIDv7 payload is refused" do
        let v4 = UUID.fromWords 0x9c8a2b1e 0x4d2c4f6a 0x8e3b7c1d 0x2f4a6b8c
        assertBool "from UUID" (isLeft (machineIdFromUUID v4))
        assertBool "from UUID (session)" (isLeft (machineSessionIdFromUUID v4)),
      testCase "noncanonical encodings and empty text are refused" do
        machine <- newMachineId
        assertBool "uppercase" (isLeft (parseMachineId (Text.toUpper (machineIdText machine))))
        assertBool "empty" (isLeft (parseMachineId ""))
        assertBool "JSON number" (isLeft (Aeson.eitherDecode @MachineId "42"))
    ]

scalarTests :: TestTree
scalarTests =
  testGroup
    "names, keys, fingerprints and codes"
    [ testCase "machine names are 1..64 of [a-z0-9-] without an edge hyphen" do
        forM_ ["laptop-a", "a", "build-box-2", Text.replicate 64 "x"] \name -> assertBool (Text.unpack name) (isRight (parseMachineName name))
        forM_ ["", "-laptop", "laptop-", "Laptop", "laptop a", "laptop_a", Text.replicate 65 "x", "café"] \name -> assertBool (Text.unpack name) (isLeft (parseMachineName name)),
      testCase "a public key is exactly 32 bytes, and its fingerprint is 64 lowercase hex" do
        secret <- Ed25519.generateSecretKey
        let key = machinePublicKeyFrom secret
        parseMachinePublicKey (machinePublicKeyBytes key) @?= Right key
        assertBool "31 bytes" (isLeft (parseMachinePublicKey (ByteString.replicate 31 1)))
        assertBool "33 bytes" (isLeft (parseMachinePublicKey (ByteString.replicate 33 1)))
        let fingerprint = keyFingerprintText (keyFingerprint key)
        Text.length fingerprint @?= 64
        parseKeyFingerprint fingerprint @?= Right (keyFingerprint key)
        assertBool "uppercase fingerprint" (isLeft (parseKeyFingerprint (Text.toUpper fingerprint)))
        decode (encode key) @?= Just key
        assertBool "Show renders the fingerprint" (Text.unpack fingerprint `elemInfix` show key),
      testCase "a certificate fingerprint is the SHA-256 of DER bytes, parsed from 64 lowercase hex" do
        -- SHA-256 of the empty string.
        let empty = certificateFingerprint ""
        certificateFingerprintText empty @?= "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        parseCertificateFingerprint (certificateFingerprintText empty) @?= Right empty
        ByteString.length (certificateFingerprintBytes empty) @?= 32
        forM_ ["", "e3b0", Text.toUpper (certificateFingerprintText empty), Text.replicate 64 "g"] \bad ->
          assertBool (Text.unpack bad) (isLeft (parseCertificateFingerprint bad)),
      testCase "an enrollment code is 32 lowercase hex, and only its digest is kept" do
        code <- generateEnrollmentCode
        let revealed = revealEnrollmentCode code
        Text.length revealed @?= 32
        fmap revealEnrollmentCode (parseEnrollmentCode (" " <> revealed <> "\n")) @?= Right revealed
        let digest = enrollmentCodeDigest code
        Text.length (enrollmentCodeDigestText digest) @?= 64
        assertBool "the digest is not the code" (not (revealed `Text.isInfixOf` enrollmentCodeDigestText digest))
        parseEnrollmentCodeDigest (enrollmentCodeDigestText digest) @?= Right digest
        forM_ ["", Text.toUpper revealed, Text.take 31 revealed, revealed <> "0"] \bad ->
          assertBool (Text.unpack bad) (isLeft (fmap revealEnrollmentCode (parseEnrollmentCode bad))),
      testCase "two generated codes differ" do
        first' <- revealEnrollmentCode <$> generateEnrollmentCode
        second' <- revealEnrollmentCode <$> generateEnrollmentCode
        assertBool "fresh randomness" (first' /= second')
    ]

enumerationTests :: TestTree
enumerationTests =
  testGroup
    "closed enumerations"
    [ testCase "every enumeration has its fixed kebab-case tag and round-trips" do
        tags machineStatusText @?= ["offered", "awaiting-approval", "enrolled", "revoked"]
        tags platformText @?= ["linux", "darwin", "other"]
        tags operationClassText @?= ["provision", "read", "edit", "process", "git", "integration", "ownership", "cleanup"]
        tags ceilingKindText @?= ["concurrent-commands", "process-seconds", "output-bytes", "disk-bytes"]
        roundTrips [minBound .. maxBound :: MachineStatus]
        roundTrips [minBound .. maxBound :: Platform]
        roundTrips [minBound .. maxBound :: OperationClass]
        roundTrips [minBound .. maxBound :: CeilingKind],
      testCase "an unknown tag is refused" do
        assertBool "status" (isLeft (Aeson.eitherDecode @MachineStatus "\"Offered\""))
        assertBool "platform" (isLeft (Aeson.eitherDecode @Platform "\"windows\""))
        assertBool "class" (isLeft (Aeson.eitherDecode @OperationClass "\"shell\"")),
      testCase "the containment profile and connection state are tagged objects with exact keys" do
        Aeson.toJSON NoProcessProfile @?= object ["kind" .= String "no-process-profile"]
        roundTrips [NoProcessProfile]
        assertBool "extra key" (isLeft (Aeson.eitherDecode @ContainmentProfile "{\"kind\":\"no-process-profile\",\"properties\":\"x\"}"))
        session <- newMachineSessionId
        let at = read "2026-12-01 10:00:00 UTC"
        roundTrips [NeverConnected, Connected at session, Disconnected at session]
        assertBool "missing session" (isLeft (Aeson.eitherDecode @ConnectionState "{\"state\":\"connected\",\"since\":\"2026-12-01T10:00:00Z\"}"))
    ]
  where
    tags :: (Bounded a, Enum a) => (a -> Text) -> [Text]
    tags render = render <$> [minBound .. maxBound]

refusalTests :: TestTree
refusalTests =
  testGroup
    "refusals"
    [ testCase "every refusal has a fixed tag and round-trips" do
        let refusals =
              [OutsidePolicy class' | class' <- [minBound .. maxBound]]
                <> [WrongMachine, StaleEpoch, UnknownRepository, PrincipalNotApproved, UnqualifiedContainment]
                <> [CeilingExceeded kind | kind <- [minBound .. maxBound]]
                <> [DeadlinePassed, MalformedCommand, MachineRevoked, PathUnavailable]
        roundTrips refusals
        Aeson.toJSON (OutsidePolicy ReadClass) @?= object ["kind" .= String "outside-policy", "class" .= String "read"]
        Aeson.toJSON (CeilingExceeded DiskBytes) @?= object ["kind" .= String "ceiling-exceeded", "ceiling" .= String "disk-bytes"]
        Aeson.toJSON PrincipalNotApproved @?= object ["kind" .= String "principal-not-approved"],
      testCase "a refusal with an unexpected key is refused" do
        assertBool "extra key" (isLeft (Aeson.eitherDecode @MachineRefusal "{\"kind\":\"stale-epoch\",\"class\":\"read\"}"))
        assertBool "missing class" (isLeft (Aeson.eitherDecode @MachineRefusal "{\"kind\":\"outside-policy\"}"))
    ]

roundTrips :: (Eq a, Show a, ToJSON a, FromJSON a) => [a] -> IO ()
roundTrips values = forM_ values \value -> case Aeson.eitherDecode (encode value) of
  Right decoded -> decoded @?= value
  Left err -> assertFailure (show value <> ": " <> err)

elemInfix :: String -> String -> Bool
elemInfix needle haystack = Text.pack needle `Text.isInfixOf` Text.pack haystack
