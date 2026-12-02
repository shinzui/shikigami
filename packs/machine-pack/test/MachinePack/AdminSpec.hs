-- | The @machines@ admin verb: its options parse and refuse before IO, and
-- each subcommand changes the registry through the store.
module MachinePack.AdminSpec (tests) where

import Control.Exception (try)
import Control.Monad (forM_)
import Crypto.PubKey.Ed25519 qualified as Ed25519
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import MachinePack (machinePack)
import MachinePack.Admin
import MachinePack.Registry
import MachinePack.Store
import MachinePack.Types
import Options.Applicative qualified as Options
import Shikigami.Flow.Pack (AdminVerb (..), FlowPack (..))
import Shikigami.Migrations.TestSupport (DatabaseFixture)
import System.Exit (ExitCode (..))
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))

tests :: DatabaseFixture -> TestTree
tests fixture =
  testGroup
    "machine admin verbs"
    [ testCase "the pack mounts exactly the machines verb" do
        [verb.name | verb <- machinePack.adminVerbs] @?= ["machines"],
      testCase "the subcommands parse" do
        forM_
          [ ["offer", "--name", "laptop-a", "--json"],
            ["offer", "--name", "laptop-a", "--expires-minutes", "1440"],
            ["approve", "laptop-a", "--fingerprint", replicate 64 'a', "--operator", "ops", "--json"],
            ["revoke", "laptop-a"]
          ]
          \args -> case parse args of
            Options.Success _ -> pure ()
            _ -> assertFailure (unwords args),
      testCase "invalid names, fingerprints, labels and lifetimes are refused before IO" do
        forM_
          [ ["offer", "--name", "Laptop"],
            ["offer", "--name", "laptop-a", "--expires-minutes", "0"],
            ["offer", "--name", "laptop-a", "--expires-minutes", "1441"],
            ["approve", "laptop-a", "--fingerprint", "abc", "--operator", "ops"],
            ["approve", "laptop-a", "--fingerprint", replicate 64 'a', "--operator", ""],
            ["approve", "laptop-a", "--operator", "ops"],
            ["revoke"]
          ]
          \args -> case parse args of
            Options.Failure _ -> pure ()
            _ -> assertFailure (unwords args),
      testCase "offer, approve and revoke change the registry; a refusal exits with the error" $ withRegistry fixture \env -> do
        let context = adminContextFor env
        name <- either (assertFailure . show) pure (parseMachineName "laptop-a")
        runMachinesCommand context (Offer OfferRequest {name, minutes = 15} True)
        Just (offered, _) <- expectStored env (inspectMachineTx name)
        offered.status @?= Offered
        refused <- try @ExitCode (runMachinesCommand context (Offer OfferRequest {name, minutes = 15} True))
        refused @?= Left (ExitFailure 2)
        -- Approve a machine claimed through the store.
        (claimedOffer, secret, _) <- claimFixture env "laptop-b"
        operator <- either (assertFailure . show) pure (parseOperatorLabel "ops")
        let fingerprint = keyFingerprint (machinePublicKeyFrom secret)
        wrong <- keyFingerprint . machinePublicKeyFrom <$> Ed25519.generateSecretKey
        try @ExitCode (runMachinesCommand context (Approve claimedOffer.name wrong operator True)) >>= (@?= Left (ExitFailure 2))
        runMachinesCommand context (Approve claimedOffer.name fingerprint operator True)
        Just (approved, _) <- expectStored env (inspectMachineTx claimedOffer.name)
        approved.status @?= Enrolled
        runMachinesCommand context (Revoke claimedOffer.name True)
        Just (revoked, _) <- expectStored env (inspectMachineTx claimedOffer.name)
        revoked.status @?= Revoked,
      testCase "the offer view prints the code once, beside its identities" do
        machine <- newMachineId
        offer <- newEnrollmentOfferId
        code <- generateEnrollmentCode
        name <- either (assertFailure . show) pure (parseMachineName "laptop-a")
        case offerView OfferRecord {offer, machine, name, expiresAt = at 900} code of
          Aeson.Object fields -> do
            KeyMap.keys fields `sameKeys` ["machine", "machineId", "offerId", "code", "expiresAt"]
            KeyMap.lookup "code" fields @?= Just (Aeson.String (revealEnrollmentCode code))
          _ -> assertFailure "the offer view is an object"
    ]
  where
    parse = case machinePack.adminVerbs of
      [verb] -> Options.execParserPure Options.defaultPrefs verb.parser
      _ -> error "the pack mounts exactly one verb"
    sameKeys actual expected = assertBool (show actual) (length actual == length expected && all (`elem` actual) expected)
