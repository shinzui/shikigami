-- | Database fixtures shared by the registry and admin specs.
module MachinePack.Registry
  ( withRegistry,
    transact,
    expectStored,
    sql,
    offerFixture,
    claimFixture,
    approveFixture,
    facts,
    at,
    adminContextFor,
  )
where

import Crypto.PubKey.Ed25519 qualified as Ed25519
import Data.Text (Text)
import Data.Text.Encoding qualified as Text.Encoding
import Data.Time (UTCTime, addUTCTime)
import Hasql.Transaction (Transaction)
import Hasql.Transaction qualified as Tx
import Kiroku.Store.Connection (defaultConnectionSettings)
import Kiroku.Store.Transaction (runTransaction)
import MachinePack.Protocol (MachineFacts (..))
import MachinePack.Store
import MachinePack.Types
import Shikigami.App (AppEnv (..), noopTracer, runAppIO)
import Shikigami.Flow.Pack (AdminContext (..))
import Shikigami.Migrations.TestSupport (DatabaseFixture, withShikigamiFreshDatabase)
import Shikigami.Objective.Types (defaultObjectiveSettings)
import Shikigami.Pack.Setting (noPackSettings)
import Test.Tasty.HUnit (assertFailure)

withRegistry :: DatabaseFixture -> (AppEnv -> IO a) -> IO a
withRegistry fixture use = withShikigamiFreshDatabase fixture \connection -> do
  tracer <- noopTracer
  use (AppEnv (defaultConnectionSettings connection) tracer Nothing Nothing)

transact :: AppEnv -> Transaction a -> IO a
transact env transaction = runAppIO env (runTransaction transaction) >>= either (assertFailure . show) pure

-- | A transaction that must succeed.
expectStored :: (Show e) => AppEnv -> Transaction (Either e a) -> IO a
expectStored env transaction = transact env transaction >>= either (assertFailure . ("store refused: " <>) . show) pure

-- | Raw SQL, for planting corrupt rows.
sql :: AppEnv -> Text -> IO ()
sql env statement = transact env (Tx.sql (Text.Encoding.encodeUtf8 statement))

at :: Int -> UTCTime
at seconds = addUTCTime (fromIntegral seconds) (read "2026-12-01 10:00:00 UTC")

facts :: MachineFacts
facts = MachineFacts {platform = DarwinPlatform, containment = NoProcessProfile, policy = Nothing}

-- | An offer for the name, valid for 15 minutes from @at 0@.
offerFixture :: AppEnv -> Text -> IO (OfferRecord, EnrollmentCode)
offerFixture env raw = do
  name <- either (assertFailure . show) pure (parseMachineName raw)
  machine <- newMachineId
  offer <- newEnrollmentOfferId
  code <- generateEnrollmentCode
  record <- expectStored env (offerEnrollmentTx machine offer name (enrollmentCodeDigest code) (at 0) (at 900))
  pure (record, code)

-- | An offer claimed with a fresh key.
claimFixture :: AppEnv -> Text -> IO (OfferRecord, Ed25519.SecretKey, MachineRecord)
claimFixture env raw = do
  (offer, code) <- offerFixture env raw
  secret <- Ed25519.generateSecretKey
  record <- expectStored env (claimEnrollmentTx offer.offer (enrollmentCodeDigest code) (machinePublicKeyFrom secret) facts (at 10))
  pure (offer, secret, record)

-- | A claimed and approved machine.
approveFixture :: AppEnv -> Text -> IO (MachineRecord, Ed25519.SecretKey)
approveFixture env raw = do
  (offer, secret, _) <- claimFixture env raw
  operator <- either (assertFailure . show) pure (parseOperatorLabel "operator")
  record <- expectStored env (approveMachineTx offer.name (keyFingerprint (machinePublicKeyFrom secret)) operator (at 20))
  pure (record, secret)

adminContextFor :: AppEnv -> AdminContext
adminContextFor env =
  AdminContext
    { settings = noPackSettings,
      objectives = defaultObjectiveSettings,
      repositories = [],
      declarations = pure [],
      principalActive = const (pure False),
      runStore = runAppIO env
    }
