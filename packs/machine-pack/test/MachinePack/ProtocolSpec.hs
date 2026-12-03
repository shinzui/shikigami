{-# LANGUAGE DataKinds #-}

-- | The machine wire protocol: frame codecs, the exact key rule, the phase
-- bounds, the signed session message and the command and receipt checks.
module MachinePack.ProtocolSpec (tests) where

import Control.Monad (forM_)
import Crypto.PubKey.Ed25519 qualified as Ed25519
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString qualified as ByteString
import Data.ByteString.Lazy qualified as Lazy
import Data.Either (isLeft, isRight)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Text qualified as Text
import Data.Time (UTCTime, addUTCTime)
import MachinePack.Bounds (contentBytes, frameBytes, preAuthFrameBytes)
import MachinePack.Protocol
import MachinePack.Types
import Shikigami.Agent.Name (mkAgentName)
import Shikigami.Agent.Principal (AgentIdentity (..), mkAgentPrincipal)
import Shikigami.Execution.AssignmentKey (parseAssignmentKey)
import Shikigami.Execution.Claim (parseClaimOwner)
import Shikigami.Execution.Identity (newAttemptId, parseOperationId)
import Shikigami.Repository (repositoryId)
import Shikigami.StateRevision (advanceRevision, initialRevision)
import Shikigami.Trust.LocalOperator.Approvals (mkRuleName)
import Shikigami.WorkerSession.Input (workerSessionId)
import Shikigami.WorkerSession.Transfer (WorkspaceRef (..))
import Shikigami.Workspace.Provider (Replacement (..))
import Shikigami.Workspace.Value (OutputTruncation (..), parseCapturedBytes, workspaceCoordinate)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "machine protocol"
    [ sessionTests,
      frameTests,
      boundTests,
      commandTests
    ]

sessionTests :: TestTree
sessionTests =
  testGroup
    "the signed session message"
    [ testCase "the message is domain-separated, nonce-bound, subject-bound and certificate-bound" do
        nonce <- newSessionNonce
        machine <- newMachineId
        let certificate = certificateFingerprint "der"
            message = sessionMessage nonce (SubjectMachine machine) certificate
        message
          @?= mconcat
            [ "shikigami-machine-session/1",
              ByteString.singleton 0,
              sessionNonceBytes nonce,
              encodeText (machineIdText machine),
              ByteString.singleton 0,
              certificateFingerprintBytes certificate
            ]
        other <- newSessionNonce
        assertBool "another nonce" (sessionMessage other (SubjectMachine machine) certificate /= message)
        assertBool "another certificate" (sessionMessage nonce (SubjectMachine machine) (certificateFingerprint "other") /= message),
      testCase "a signature verifies under its key and message only" do
        secret <- Ed25519.generateSecretKey
        otherSecret <- Ed25519.generateSecretKey
        nonce <- newSessionNonce
        offer <- newEnrollmentOfferId
        let message = sessionMessage nonce (SubjectOffer offer) (certificateFingerprint "der")
            signature = machineSignature secret message
        assertBool "verifies" (verifyMachineSignature (machinePublicKeyFrom secret) message signature)
        assertBool "another key" (not (verifyMachineSignature (machinePublicKeyFrom otherSecret) message signature))
        assertBool "another message" (not (verifyMachineSignature (machinePublicKeyFrom secret) (message <> "x") signature)),
      testCase "a nonce is exactly 32 bytes" do
        assertBool "31" (isLeft (sessionNonceFrom (ByteString.replicate 31 0)))
        assertBool "32" (isRight (sessionNonceFrom (ByteString.replicate 32 0)))
    ]

frameTests :: TestTree
frameTests =
  testGroup
    "frames"
    [ testCase "every frame round-trips in its phase" do
        frames <- sampleFrames
        forM_ frames \(phase, frame) -> case encodeFrame phase frame of
          Left err -> assertFailure (Text.unpack (frameTag frame) <> ": " <> show err)
          Right bytes -> decodeFrame phase bytes @?= Right frame
        fmap (frameTag . snd) frames
          @?= ["hello", "hello", "challenge", "proof", "proof", "welcome", "session-refused", "session-refused", "heartbeat", "command", "receipt", "receipt", "ack", "fence", "fence-applied"],
      testCase "an unexpected key, an unknown tag or another format is refused" do
        frames <- sampleFrames
        forM_ frames \(phase, frame) -> do
          value <- either (assertFailure . show) (pure . Aeson.decodeStrict' @Aeson.Value) (encodeFrame phase frame)
          case value of
            Just (Aeson.Object fields) -> do
              decodeFrame phase (Lazy.toStrict (Aeson.encode (KeyMap.insert "extra" Aeson.Null fields))) @?= Left FrameMalformed
              decodeFrame phase (Lazy.toStrict (Aeson.encode (KeyMap.insert "format" (Aeson.Number 2) fields))) @?= Left FrameUnsupportedFormat
              decodeFrame phase (Lazy.toStrict (Aeson.encode (KeyMap.insert "frame" (Aeson.String "shell") fields))) @?= Left FrameMalformed
            _ -> assertFailure "a frame is a JSON object"
        decodeFrame Authenticated "not json" @?= Left FrameMalformed,
      testCase "a nested object with an unexpected key is refused" do
        decodeFrame BeforeAuthentication "{\"format\":1,\"frame\":\"session-refused\",\"body\":{\"kind\":\"revoked\",\"why\":\"x\"}}" @?= Left FrameMalformed
        decodeFrame BeforeAuthentication "{\"format\":1,\"frame\":\"session-refused\",\"body\":{\"kind\":\"revoked\"}}" @?= Right (SessionRefused SessionRevoked),
      testCase "Show renders protected frames, envelopes and content" do
        frames <- sampleFrames
        forM_ frames \(_, frame) -> assertBool (show frame) ("<protected>" `Text.isInfixOf` Text.pack (show frame))
        content <- either (assertFailure . Text.unpack) pure (boundedContent "secret")
        show content @?= "BoundedContent <protected>"
    ]

boundTests :: TestTree
boundTests =
  testGroup
    "bounds"
    [ testCase "a frame above its phase's bound is refused before parsing" do
        decodeFrame BeforeAuthentication (ByteString.replicate (preAuthFrameBytes + 1) 0x20) @?= Left FrameTooLarge
        decodeFrame Authenticated (ByteString.replicate (frameBytes + 1) 0x20) @?= Left FrameTooLarge
        -- The same bytes within the authenticated bound are parsed (and are malformed).
        decodeFrame Authenticated (ByteString.replicate (preAuthFrameBytes + 1) 0x20) @?= Left FrameMalformed,
      testCase "an authenticated frame does not fit before authentication" do
        receipt <- maximalReceipt
        bytes <- either (assertFailure . show) pure (encodeFrame Authenticated (Receipt receipt))
        assertBool "a maximal receipt fits in an authenticated frame" (ByteString.length bytes <= frameBytes)
        encodeFrame BeforeAuthentication (Receipt receipt) @?= Left FrameTooLarge
        decodeFrame BeforeAuthentication bytes @?= Left FrameTooLarge,
      testCase "content is bounded per value, and a receipt counts its content" do
        assertBool "one byte over" (isLeft (boundedContent (ByteString.replicate (contentBytes + 1) 0)))
        envelope <- maximalReceipt
        half <- either (assertFailure . Text.unpack) pure (boundedContent (ByteString.replicate (contentBytes `div` 2) 0))
        empty <- either (assertFailure . Text.unpack) pure (boundedContent "")
        assertBool "a maximal receipt is valid" (validReceipt envelope)
        outcomeContentBytes envelope.outcome @?= contentBytes
        outcomeContentBytes (GitObserved commit [] (Just half)) @?= contentBytes `div` 2
        outcomeContentBytes (GitObserved commit [] Nothing) @?= 0
        outcomeContentBytes (FileRead (workspaceCoordinate "d") empty OutputUntruncated) @?= 0,
      testCase "launch input is checked" do
        assertBool "zero seconds" (isLeft (mkLaunchInput (Just 0) (Just 1)))
        assertBool "zero bytes" (isLeft (mkLaunchInput (Just 1) (Just 0)))
        assertBool "over the content bound" (isLeft (mkLaunchInput (Just 1) (Just (fromIntegral contentBytes + 1))))
        fmap launchSeconds (mkLaunchInput (Just 30) (Just 1024)) @?= Right (Just 30)
        fmap launchOutputBytes (mkLaunchInput (Just 30) (Just 1024)) @?= Right (Just 1024)
        fmap launchSeconds (mkLaunchInput Nothing Nothing) @?= Right Nothing,
      testCase "process output is bounded with a fair share per stream" do
        let shown output = (boundedContentBytes output.stdout.bytes, output.stdout.truncation, boundedContentBytes output.stderr.bytes, output.stderr.truncation)
        shown noOutput @?= ("", OutputUntruncated, "", OutputUntruncated)
        shown (boundedOutput 10 "abc" "de") @?= ("abc", OutputUntruncated, "de", OutputUntruncated)
        shown (boundedOutput 10 "0123456789ab" "de") @?= ("01234567", OutputTruncated, "de", OutputUntruncated)
        shown (boundedOutput 10 "abc" "0123456789ab") @?= ("abc", OutputUntruncated, "0123456", OutputTruncated)
        shown (boundedOutput 10 "0123456789" "0123456789") @?= ("01234", OutputTruncated, "01234", OutputTruncated)
        shown (boundedOutput 0 "a" "") @?= ("", OutputTruncated, "", OutputUntruncated)
        let big = ByteString.replicate (contentBytes + 1) 0
            clamped = boundedOutput (contentBytes * 2) big big
        ByteString.length (boundedContentBytes clamped.stdout.bytes) + ByteString.length (boundedContentBytes clamped.stderr.bytes) @?= contentBytes
        forM_ [(limit, o, e) | limit <- [0 .. 9], o <- [0 .. 9], e <- [0 .. 9]] \(limit, o, e) -> do
          let output = boundedOutput limit (ByteString.replicate o 1) (ByteString.replicate e 2)
              kept prefix = ByteString.length (boundedContentBytes prefix.bytes)
          assertBool "within the limit" (kept output.stdout + kept output.stderr <= limit)
          assertBool "uses the limit" (kept output.stdout + kept output.stderr == min limit (o + e))
          assertBool "fair" (kept output.stdout >= min o (limit `div` 2) && kept output.stderr >= min e (limit - limit `div` 2))
          assertBool "marked" ((output.stdout.truncation == OutputTruncated) == (kept output.stdout < o) && (output.stderr.truncation == OutputTruncated) == (kept output.stderr < e)),
      testCase "heartbeat seconds are within their range" do
        assertBool "4" (isLeft (parseHeartbeatSeconds 4))
        assertBool "301" (isLeft (parseHeartbeatSeconds 301))
        fmap heartbeatSecondsNumber (parseHeartbeatSeconds 30) @?= Right 30
    ]
  where
    commit = workspaceCoordinate "0123456789abcdef0123456789abcdef01234567"

commandTests :: TestTree
commandTests =
  testGroup
    "commands"
    [ testCase "a base is absent exactly for Provision, and the deadline follows issue" do
        envelope <- sampleCommand
        selector <- either (assertFailure . Text.unpack) pure (parseBaseSelector "main")
        assertBool "a read with a base" (validCommand envelope)
        assertBool "a read without a base" (not (validCommand (rebind envelope envelope.binding {base = Nothing})))
        assertBool "a provision without a base" (validCommand (rebind envelope {operation = Provision selector} envelope.binding {base = Nothing}))
        assertBool "a provision with a base" (not (validCommand envelope {operation = Provision selector}))
        assertBool "a deadline at issue" (not (validCommand envelope {deadline = envelope.issuedAt}))
        encodeFrame Authenticated (Command envelope {deadline = envelope.issuedAt}) @?= Left FrameContentTooLarge,
      testCase "replacement content is bounded" do
        envelope <- sampleCommand
        let replace content = envelope {operation = ReplaceFile Replacement {path = workspaceCoordinate "README.md", expected = Nothing, content}}
        assertBool "within" (validCommand (replace (Text.replicate contentBytes "a")))
        assertBool "over" (not (validCommand (replace (Text.replicate (contentBytes + 1) "a")))),
      testCase "every operation has its class" do
        selector <- either (assertFailure . Text.unpack) pure (parseBaseSelector "main")
        rule <- either (assertFailure . Text.unpack) pure (mkRuleName "test")
        input <- either (assertFailure . Text.unpack) pure (mkLaunchInput (Just 30) Nothing)
        limit <- either (assertFailure . Text.unpack) pure (parseCapturedBytes 1024)
        let workspace = WorkspaceRef {provider = workspaceCoordinate "machine", resource = workspaceCoordinate "w1"}
        fmap operationClass [Provision selector, ReadFile (workspaceCoordinate "a") limit, ListFiles (workspaceCoordinate "") limit, LaunchProcess rule input, ObserveProcess, CancelProcess, GitStatus, GitDiff limit, Integrate (workspace :| []), AdmitWrite (workerSessionId "s"), Cleanup]
          @?= [ProvisionClass, ReadClass, ReadClass, ProcessClass, ProcessClass, ProcessClass, GitClass, GitClass, IntegrationClass, OwnershipClass, CleanupClass],
      testCase "a base selector is printable and bounded" do
        forM_ ["", " main", "ma in", "a\tb", Text.replicate 257 "a"] \bad -> assertBool (show bad) (isLeft (parseBaseSelector bad))
        fmap baseSelectorText (parseBaseSelector "refs/heads/main") @?= Right "refs/heads/main",
      testCase "the origin names the operation" do
        envelope <- sampleCommand
        operation <- either (assertFailure . Text.unpack) pure (parseOperationId "op-1")
        originOperation envelope.binding.origin @?= operation
        originOperation (SiteControl operation) @?= operation
    ]

-- | Replace a command's binding without an ambiguous record update.
rebind :: CommandEnvelope -> CommandBinding -> CommandEnvelope
rebind CommandEnvelope {commandId, operation, deadline, issuedAt} binding = CommandEnvelope {commandId, binding, operation, deadline, issuedAt}

-- Samples ----------------------------------------------------------------------

issued :: UTCTime
issued = read "2026-12-01 10:00:00 UTC"

sampleBinding :: IO CommandBinding
sampleBinding = do
  machine <- newMachineId
  assignment <- either (fail . Text.unpack) pure (parseAssignmentKey "assignment-1")
  principal <- either (fail . Text.unpack) pure (mkAgentName "coder")
  agent <- either (fail . Text.unpack) pure (mkAgentPrincipal "agent_coder")
  operation <- either (fail . Text.unpack) pure (parseOperationId "op-1")
  attempt <- newAttemptId
  claimOwner <- either (fail . Text.unpack) pure (parseClaimOwner "worker-1")
  pure
    CommandBinding
      { machine,
        workspace = WorkspaceRef {provider = workspaceCoordinate "machine", resource = workspaceCoordinate "w1"},
        bindingDigest = workspaceCoordinate "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
        repository = repositoryId "shikigami",
        base = Just (workspaceCoordinate "0123456789abcdef0123456789abcdef01234567"),
        assignment,
        principal,
        owner = VerifiedIdentity agent,
        epoch = advanceRevision initialRevision,
        origin = ToolDispatch operation attempt claimOwner (advanceRevision initialRevision)
      }

sampleCommand :: IO CommandEnvelope
sampleCommand = do
  binding <- sampleBinding
  commandId <- newMachineCommandId
  limit <- either (fail . Text.unpack) pure (parseCapturedBytes 4096)
  pure CommandEnvelope {commandId, binding, operation = ReadFile (workspaceCoordinate "README.md") limit, deadline = addUTCTime 60 issued, issuedAt = issued}

maximalReceipt :: IO ReceiptEnvelope
maximalReceipt = do
  binding <- sampleBinding
  commandId <- newMachineCommandId
  content <- either (fail . Text.unpack) pure (boundedContent (ByteString.replicate contentBytes 0xff))
  pure ReceiptEnvelope {commandId, binding, outcome = FileRead (workspaceCoordinate "sha256:00") content OutputTruncated}

sampleFrames :: IO [(FramePhase, MachineFrame)]
sampleFrames = do
  secret <- Ed25519.generateSecretKey
  machine <- newMachineId
  offer <- newEnrollmentOfferId
  session <- newMachineSessionId
  nonce <- newSessionNonce
  code <- generateEnrollmentCode
  command <- sampleCommand
  binding <- sampleBinding
  heartbeat <- either (fail . Text.unpack) pure (parseHeartbeatSeconds 30)
  transfer <- either (fail . Text.unpack) pure (parseOperationId "transfer-1")
  let key = machinePublicKeyFrom secret
      facts = MachineFacts {platform = DarwinPlatform, containment = NoProcessProfile, policy = Nothing}
      signature = machineSignature secret (sessionMessage nonce (SubjectMachine machine) (certificateFingerprint "der"))
      fence = FenceEnvelope {workspace = binding.workspace, fencedBelow = advanceRevision (advanceRevision initialRevision), transfer}
  pure
    [ (BeforeAuthentication, Hello (ReturningMachine machine key facts)),
      (BeforeAuthentication, Hello (EnrollingMachine offer key facts {policy = Just (policyRevision (workspaceCoordinate "sha256:policy"))})),
      (BeforeAuthentication, Challenge nonce),
      (BeforeAuthentication, Proof ProofFrame {signature, code = Nothing}),
      (BeforeAuthentication, Proof ProofFrame {signature, code = Just code}),
      (BeforeAuthentication, Welcome WelcomeFrame {session, machine, heartbeatSeconds = heartbeat, fences = [fence]}),
      (BeforeAuthentication, SessionRefused (SessionPendingApproval machine)),
      (BeforeAuthentication, SessionRefused NotAccepted),
      (Authenticated, Heartbeat (HeartbeatSequence 7)),
      (Authenticated, Command command),
      (Authenticated, Receipt ReceiptEnvelope {commandId = command.commandId, binding, outcome = RefusedByMachine (OutsidePolicy ProcessClass)}),
      (Authenticated, Receipt ReceiptEnvelope {commandId = command.commandId, binding, outcome = Integrated (workspaceCoordinate "0123456789abcdef0123456789abcdef01234567") [workspaceCoordinate "a.txt"]}),
      (Authenticated, Ack command.commandId),
      (Authenticated, Fence fence),
      (Authenticated, FenceApplied fence)
    ]

encodeText :: Text.Text -> ByteString.ByteString
encodeText = ByteString.pack . map (fromIntegral . fromEnum) . Text.unpack
