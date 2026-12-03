-- | The machine registry on PostgreSQL: the lifecycle, convergence, expiry,
-- concurrency, supersession, corruption refusal and terminal revocation.
module MachinePack.StoreSpec (tests) where

import Control.Concurrent.Async (mapConcurrently, replicateConcurrently)
import Control.Monad (forM_)
import Crypto.PubKey.Ed25519 qualified as Ed25519
import Data.Either (lefts, rights)
import Data.Text qualified as Text
import MachinePack.Protocol (MachineFacts (..))
import MachinePack.Registry
import MachinePack.Store
import MachinePack.Types
import Shikigami.Migrations.TestSupport (DatabaseFixture)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))

tests :: DatabaseFixture -> TestTree
tests fixture =
  testGroup
    "machine registry"
    [ testCase "an offered machine is claimed, approved, connected and revoked" $ withRegistry fixture \env -> do
        (offer, code) <- offerFixture env "laptop-a"
        Just (offered, NeverConnected) <- expectStored env (inspectMachineTx offer.name)
        offered.status @?= Offered
        offered.publicKey @?= Nothing
        secret <- Ed25519.generateSecretKey
        let key = machinePublicKeyFrom secret
        claimed <- expectStored env (claimEnrollmentTx offer.offer (enrollmentCodeDigest code) key facts (at 10))
        claimed.status @?= AwaitingApproval
        claimed.fingerprint @?= Just (keyFingerprint key)
        claimed.platform @?= Just DarwinPlatform
        operator <- either (assertFailure . show) pure (parseOperatorLabel "operator")
        approved <- expectStored env (approveMachineTx offer.name (keyFingerprint key) operator (at 20))
        approved.status @?= Enrolled
        approved.enrolledAt @?= Just (at 20)
        session <- newMachineSessionId
        instance' <- gatewayInstance "central" <$> newMachineSessionId
        expectStored env (recordSessionOpenedTx session offer.machine key facts instance' (at 30)) >>= (@?= SessionOpened session Nothing)
        expectStored env (sessionIsOpenTx session) >>= (@?= Nothing)
        Just (_, Connected opened connected) <- expectStored env (inspectMachineTx offer.name)
        (opened, connected) @?= (at 30, session)
        revoked <- expectStored env (revokeMachineTx offer.name (at 40))
        revoked.status @?= Revoked
        revoked.revokedAt @?= Just (at 40)
        expectStored env (sessionIsOpenTx session) >>= (@?= Just ClosedRevoked)
        Just (_, Disconnected closed lastSession) <- expectStored env (inspectMachineTx offer.name)
        (closed, lastSession) @?= (at 40, session),
      testCase "a repeated claim, revocation and close converge" $ withRegistry fixture \env -> do
        (offer, code) <- offerFixture env "laptop-b"
        secret <- Ed25519.generateSecretKey
        let key = machinePublicKeyFrom secret
            claim = claimEnrollmentTx offer.offer (enrollmentCodeDigest code) key facts
        first' <- expectStored env (claim (at 10))
        -- A daemon that crashed after its proof reruns enroll, even past expiry.
        expectStored env (claim (at 2000)) >>= (@?= first')
        other <- machinePublicKeyFrom <$> Ed25519.generateSecretKey
        transact env (claimEnrollmentTx offer.offer (enrollmentCodeDigest code) other facts (at 11)) >>= (@?= Left OfferAlreadyClaimed)
        revoked <- expectStored env (revokeMachineTx offer.name (at 20))
        expectStored env (revokeMachineTx offer.name (at 30)) >>= (@?= revoked)
        (record, _) <- approveFixture env "laptop-c"
        session <- newMachineSessionId
        instance' <- gatewayInstance "central" <$> newMachineSessionId
        Just key' <- pure record.publicKey
        _ <- expectStored env (recordSessionOpenedTx session record.machine key' facts instance' (at 30))
        expectStored env (recordSessionClosedTx session ClosedByDaemon (at 31))
        expectStored env (recordSessionClosedTx session ClosedHeartbeatMissed (at 32))
        expectStored env (sessionIsOpenTx session) >>= (@?= Just ClosedByDaemon),
      testCase "offers refuse a taken name, a wrong code, an expired or missing offer and an enrolled key, and renew a name whose offers expired" $ withRegistry fixture \env -> do
        (offer, code) <- offerFixture env "laptop-d"
        machine <- newMachineId
        offerId <- newEnrollmentOfferId
        otherCode <- generateEnrollmentCode
        transact env (offerEnrollmentTx machine offerId offer.name (enrollmentCodeDigest otherCode) (at 0) (at 900)) >>= (@?= Left NameTaken)
        name <- either (assertFailure . show) pure (parseMachineName "laptop-e")
        transact env (offerEnrollmentTx machine offerId name (enrollmentCodeDigest otherCode) (at 0) (at 0)) >>= (@?= Left OfferExpired)
        key <- machinePublicKeyFrom <$> Ed25519.generateSecretKey
        transact env (claimEnrollmentTx offer.offer (enrollmentCodeDigest otherCode) key facts (at 10)) >>= (@?= Left CodeMismatch)
        transact env (claimEnrollmentTx offer.offer (enrollmentCodeDigest code) key facts (at 900)) >>= (@?= Left OfferExpired)
        transact env (claimEnrollmentTx offerId (enrollmentCodeDigest code) key facts (at 10)) >>= (@?= Left OfferMissing)
        -- A refused claim changed nothing.
        Just (unchanged, _) <- expectStored env (inspectMachineTx offer.name)
        unchanged.status @?= Offered
        (_, secret, _) <- claimFixture env "laptop-f"
        -- An offer that expired unclaimed frees its name for a new offer of
        -- the same machine; the expired code stays refused.
        renewedId <- newEnrollmentOfferId
        renewedCode <- generateEnrollmentCode
        transact env (offerEnrollmentTx machine renewedId offer.name (enrollmentCodeDigest renewedCode) (at 10) (at 900)) >>= (@?= Left NameTaken)
        renewed <- expectStored env (offerEnrollmentTx machine renewedId offer.name (enrollmentCodeDigest renewedCode) (at 1000) (at 1900))
        renewed.machine @?= offer.machine
        transact env (claimEnrollmentTx offer.offer (enrollmentCodeDigest code) key facts (at 1010)) >>= (@?= Left OfferExpired)
        claimedAgain <- expectStored env (claimEnrollmentTx renewedId (enrollmentCodeDigest renewedCode) key facts (at 1010))
        claimedAgain.machine @?= offer.machine
        claimedAgain.status @?= AwaitingApproval
        -- A claimed machine keeps its name, whatever its offers' expiry.
        laterId <- newEnrollmentOfferId
        transact env (offerEnrollmentTx machine laterId offer.name (enrollmentCodeDigest otherCode) (at 5000) (at 5900)) >>= (@?= Left NameTaken)
        (second', secondCode) <- offerFixture env "laptop-g"
        transact env (claimEnrollmentTx second'.offer (enrollmentCodeDigest secondCode) (machinePublicKeyFrom secret) facts (at 10)) >>= (@?= Left KeyAlreadyEnrolled),
      testCase "approval requires a machine awaiting approval with exactly that fingerprint" $ withRegistry fixture \env -> do
        operator <- either (assertFailure . show) pure (parseOperatorLabel "operator")
        (offer, secret, _) <- claimFixture env "laptop-h"
        other <- keyFingerprint . machinePublicKeyFrom <$> Ed25519.generateSecretKey
        transact env (approveMachineTx offer.name other operator (at 20)) >>= (@?= Left FingerprintMismatch)
        missing <- either (assertFailure . show) pure (parseMachineName "nowhere")
        transact env (approveMachineTx missing other operator (at 20)) >>= (@?= Left MachineMissing)
        (offered, _) <- offerFixture env "laptop-i"
        transact env (approveMachineTx offered.name other operator (at 20)) >>= (@?= Left NotAwaitingApproval)
        let fingerprint = keyFingerprint (machinePublicKeyFrom secret)
        _ <- expectStored env (approveMachineTx offer.name fingerprint operator (at 20))
        transact env (approveMachineTx offer.name fingerprint operator (at 21)) >>= (@?= Left NotAwaitingApproval),
      testCase "a session opens only for an enrolled machine's own key, and reveals nothing for another key" $ withRegistry fixture \env -> do
        instance' <- gatewayInstance "central" <$> newMachineSessionId
        (offer, secret, claimed) <- claimFixture env "laptop-j"
        let key = machinePublicKeyFrom secret
        stranger <- machinePublicKeyFrom <$> Ed25519.generateSecretKey
        session <- newMachineSessionId
        expectStored env (recordSessionOpenedTx session claimed.machine key facts instance' (at 30)) >>= (@?= SessionAwaiting claimed.machine)
        expectStored env (recordSessionOpenedTx session claimed.machine stranger facts instance' (at 30)) >>= (@?= SessionKeyUnknown)
        unknown <- newMachineId
        expectStored env (recordSessionOpenedTx session unknown key facts instance' (at 30)) >>= (@?= SessionKeyUnknown)
        _ <- expectStored env (revokeMachineTx offer.name (at 40))
        expectStored env (recordSessionOpenedTx session claimed.machine key facts instance' (at 50)) >>= (@?= SessionOfRevokedMachine)
        expectStored env (recordSessionOpenedTx session claimed.machine stranger facts instance' (at 50)) >>= (@?= SessionKeyUnknown)
        Just (_, NeverConnected) <- expectStored env (inspectMachineTx offer.name)
        pure (),
      testCase "a newer session supersedes the open one and records the facts" $ withRegistry fixture \env -> do
        (record, secret) <- approveFixture env "laptop-k"
        let key = machinePublicKeyFrom secret
        instance' <- gatewayInstance "central" <$> newMachineSessionId
        first' <- newMachineSessionId
        second' <- newMachineSessionId
        expectStored env (recordSessionOpenedTx first' record.machine key facts instance' (at 30)) >>= (@?= SessionOpened first' Nothing)
        let linux = MachineFacts {platform = LinuxPlatform, containment = NoProcessProfile, policy = Nothing}
        expectStored env (recordSessionOpenedTx second' record.machine key linux instance' (at 31)) >>= (@?= SessionOpened second' (Just first'))
        expectStored env (sessionIsOpenTx first') >>= (@?= Just ClosedSuperseded)
        expectStored env (sessionIsOpenTx second') >>= (@?= Nothing)
        Just (updated, Connected _ current) <- expectStored env (inspectMachineTx record.name)
        current @?= second'
        updated.platform @?= Just LinuxPlatform,
      testCase "concurrent claims and sessions serialize" $ withRegistry fixture \env -> do
        (offer, code) <- offerFixture env "laptop-l"
        keys <- mapM (const (machinePublicKeyFrom <$> Ed25519.generateSecretKey)) [1 .. 4 :: Int]
        results <- mapConcurrently (\key -> transact env (claimEnrollmentTx offer.offer (enrollmentCodeDigest code) key facts (at 10))) keys
        length (rights results) @?= 1
        assertBool "every loser is told the offer is claimed" (all (== OfferAlreadyClaimed) (lefts results))
        (record, secret) <- approveFixture env "laptop-m"
        instance' <- gatewayInstance "central" <$> newMachineSessionId
        sessions <- replicateConcurrently 6 newMachineSessionId
        opened <- mapConcurrently (\session -> expectStored env (recordSessionOpenedTx session record.machine (machinePublicKeyFrom secret) facts instance' (at 30))) sessions
        assertBool "every session opened" (all (\case SessionOpened _ _ -> True; _ -> False) opened)
        states <- mapM (expectStored env . sessionIsOpenTx) sessions
        length (filter (== Nothing) states) @?= 1,
      testCase "a corrupt row is refused, not repaired" $ withRegistry fixture \env -> do
        (record, _) <- approveFixture env "laptop-n"
        sql env ("UPDATE shikigami.machines SET key_fingerprint = repeat('0', 64) WHERE machine_id = '" <> machineIdText record.machine <> "'")
        refused <- transact env (inspectMachineTx record.name)
        assertBool "the fingerprint mismatch is corrupt" (case refused of Left (MachineCorrupt _) -> True; _ -> False)
        (other, _) <- offerFixture env "laptop-o"
        sql env ("UPDATE shikigami.machines SET containment = '{\"kind\":\"shell\"}' WHERE machine_id = '" <> machineIdText other.machine <> "'")
        page <- transact env (inspectMachinePageTx Nothing)
        assertBool "a malformed containment fails the page" (case page of Left (MachineCorrupt _) -> True; _ -> False),
      testCase "the page is ordered by name and bounded, after the cursor" $ withRegistry fixture \env -> do
        forM_ ["mac-c", "mac-a", "mac-b"] (offerFixture env)
        firstPage <- expectStored env (inspectMachinePageTx Nothing)
        fmap (machineNameText . (.name) . fst) firstPage @?= ["mac-a", "mac-b", "mac-c"]
        cursor <- either (assertFailure . show) pure (parseMachineName "mac-a")
        rest <- expectStored env (inspectMachinePageTx (Just cursor))
        fmap (machineNameText . (.name) . fst) rest @?= ["mac-b", "mac-c"]
        forM_ [Text.pack ("bulk-" <> show n) | n <- [10 .. 80 :: Int]] (offerFixture env)
        bounded <- expectStored env (inspectMachinePageTx Nothing)
        length bounded @?= 64,
      testCase "revocation is terminal" $ withRegistry fixture \env -> do
        (record, secret) <- approveFixture env "laptop-p"
        operator <- either (assertFailure . show) pure (parseOperatorLabel "operator")
        _ <- expectStored env (revokeMachineTx record.name (at 40))
        transact env (approveMachineTx record.name (keyFingerprint (machinePublicKeyFrom secret)) operator (at 41)) >>= (@?= Left MachineIsRevoked)
        (offer, code) <- offerFixture env "laptop-q"
        _ <- expectStored env (revokeMachineTx offer.name (at 40))
        key <- machinePublicKeyFrom <$> Ed25519.generateSecretKey
        transact env (claimEnrollmentTx offer.offer (enrollmentCodeDigest code) key facts (at 41)) >>= (@?= Left MachineIsRevoked)
        Just (revokedOffer, _) <- expectStored env (inspectMachineTx offer.name)
        revokedOffer.status @?= Revoked
        revokedOffer.publicKey @?= Nothing
    ]
