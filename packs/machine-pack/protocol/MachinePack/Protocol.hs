{-# LANGUAGE DataKinds #-}

-- | The machine wire protocol (MasterPlan 21, plan 119).
--
-- Every frame is one JSON object @{"format": 1, "frame": <tag>, "body": …}@
-- sent as one WebSocket message. Every object in the protocol is decoded
-- with an exact key check, so an unexpected key is refused, as
-- "Shikigami.Workspace.Protocol" does. 'decodeFrame' checks a frame's length
-- against its phase's bound before parsing; 'encodeFrame' refuses to produce
-- a frame above it. The 'Show' instance of every frame, envelope and content
-- value renders @<protected>@.
--
-- The payloads reuse the kernel's existing edit, process, Git and fence
-- vocabulary; no second one is defined here.
module MachinePack.Protocol
  ( -- * Frames
    MachineFrame (..),
    frameTag,
    HelloFrame (..),
    MachineFacts (..),
    SessionNonce,
    newSessionNonce,
    sessionNonceFrom,
    sessionNonceBytes,
    MachineSignature,
    machineSignature,
    verifyMachineSignature,
    ProofFrame (..),
    WelcomeFrame (..),
    SessionRefusal (..),
    HeartbeatSequence (..),
    HeartbeatSeconds,
    parseHeartbeatSeconds,
    heartbeatSecondsNumber,

    -- * The signed session message
    SessionSubject (..),
    sessionMessage,

    -- * Commands
    CommandBinding (..),
    CommandOrigin (..),
    originOperation,
    BaseSelector,
    parseBaseSelector,
    baseSelectorText,
    CommandEnvelope (..),
    MachineOperation (..),
    operationClass,
    validCommand,

    -- * Receipts
    BoundedContent,
    boundedContent,
    boundedContentBytes,
    LaunchInput,
    mkLaunchInput,
    launchSeconds,
    launchOutputBytes,
    ProcessOutput (..),
    OutputPrefix (..),
    noOutput,
    boundedOutput,
    MachineOutcome (..),
    replacementFingerprint,
    ReceiptEnvelope (..),
    outcomeContentBytes,
    validReceipt,

    -- * Fences
    FenceEnvelope (..),

    -- * Stored values

    -- | The exact JSON a frame carries, for the central command store
    -- (plan 122), so a stored envelope is the one a machine receives.
    bindingValue,
    commandValue,
    parseCommand,
    operationValue,
    operationTag,
    receiptValue,
    parseReceipt,
    outcomeValue,
    parseOutcome,
    fenceValue,
    parseFence,

    -- * Encoding
    FramePhase (..),
    FrameError (..),
    encodeFrame,
    decodeFrame,
  )
where

import Control.Monad (unless, when)
import Crypto.Error (CryptoFailable (..))
import Crypto.PubKey.Ed25519 qualified as Ed25519
import Crypto.Random (getRandomBytes)
import Data.Aeson (FromJSON (..), ToJSON (..), Value, object, withObject, withScientific, withText, (.:), (.:?), (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Aeson.Types (Pair, Parser, parseMaybe)
import Data.Bifunctor (first)
import Data.ByteArray qualified as ByteArray
import Data.ByteString (ByteString)
import Data.ByteString qualified as ByteString
import Data.ByteString.Base64 qualified as Base64
import Data.ByteString.Lazy qualified as Lazy
import Data.List.NonEmpty (NonEmpty)
import Data.Maybe (isNothing)
import Data.Scientific (toBoundedInteger)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text.Encoding
import Data.Time (UTCTime)
import MachinePack.Bounds (contentBytes, frameBytes, heartbeatSecondsRange, preAuthFrameBytes)
import MachinePack.Types
import Numeric.Natural (Natural)
import Shikigami.Agent.Name (AgentName)
import Shikigami.Agent.Principal (AgentIdentity)
import Shikigami.Decision.Contract (versionedDigest)
import Shikigami.Execution.AssignmentKey (AssignmentKey)
import Shikigami.Execution.Claim (ClaimOwner)
import Shikigami.Execution.Identity (AttemptId, OperationId)
import Shikigami.Repository (RepositoryId)
import Shikigami.StateRevision (StateRevision)
import Shikigami.Trust.LocalOperator.Approvals (RuleName, mkRuleName, ruleNameText)
import Shikigami.WorkerSession.Transfer (FenceOutcome, TransferIntent, WorkspaceRef)
import Shikigami.WorkerSession.Types (WorkerSessionId)
import Shikigami.Workspace.GitTypes (GitCandidate, GitCommitRequest)
import Shikigami.Workspace.Instructions (InstructionBundle)
import Shikigami.Workspace.Protocol (ProcessView, validView)
import Shikigami.Workspace.Provider (FileReceipt, Replacement (..))
import Shikigami.Workspace.Value (CapturedBytes, OutputTruncation (..), WorkspaceCoordinate, workspaceCoordinate)

-- Frames ---------------------------------------------------------------------

data MachineFrame
  = -- | daemon to gateway, the first frame
    Hello !HelloFrame
  | -- | gateway to daemon, always sent in answer to a well-formed Hello
    Challenge !SessionNonce
  | -- | daemon to gateway
    Proof !ProofFrame
  | -- | gateway to daemon
    Welcome !WelcomeFrame
  | -- | gateway to daemon; the gateway then closes
    SessionRefused !SessionRefusal
  | -- | gateway to daemon; the daemon echoes the sequence
    Heartbeat !HeartbeatSequence
  | -- | gateway to daemon (plan 122 sends them)
    Command !CommandEnvelope
  | -- | daemon to gateway
    Receipt !ReceiptEnvelope
  | -- | gateway to daemon: the receipt is retained centrally
    Ack !MachineCommandId
  | -- | gateway to daemon
    Fence !FenceEnvelope
  | -- | daemon to gateway
    FenceApplied !FenceEnvelope
  deriving stock (Eq)

instance Show MachineFrame where show frame = "MachineFrame " <> Text.unpack (frameTag frame) <> " <protected>"

-- | The frame's tag on the wire; safe to log.
frameTag :: MachineFrame -> Text
frameTag = \case
  Hello _ -> "hello"
  Challenge _ -> "challenge"
  Proof _ -> "proof"
  Welcome _ -> "welcome"
  SessionRefused _ -> "session-refused"
  Heartbeat _ -> "heartbeat"
  Command _ -> "command"
  Receipt _ -> "receipt"
  Ack _ -> "ack"
  Fence _ -> "fence"
  FenceApplied _ -> "fence-applied"

-- | Positional, so neither identity is a partial field.
data HelloFrame
  = ReturningMachine !MachineId !MachinePublicKey !MachineFacts
  | EnrollingMachine !EnrollmentOfferId !MachinePublicKey !MachineFacts
  deriving stock (Eq)

instance Show HelloFrame where show _ = "HelloFrame <protected>"

-- | Recorded only after a valid proof. The policy revision is absent until
-- plan 120.
data MachineFacts = MachineFacts {platform :: !Platform, containment :: !ContainmentProfile, policy :: !(Maybe PolicyRevision)}
  deriving stock (Eq, Show)

-- | Exactly 32 bytes; base64 on the wire.
newtype SessionNonce = SessionNonce ByteString
  deriving stock (Eq)

instance Show SessionNonce where show _ = "SessionNonce <protected>"

newSessionNonce :: IO SessionNonce
newSessionNonce = SessionNonce <$> getRandomBytes 32

sessionNonceFrom :: ByteString -> Either Text SessionNonce
sessionNonceFrom bytes
  | ByteString.length bytes == 32 = Right (SessionNonce bytes)
  | otherwise = Left "session nonce must be 32 bytes"

sessionNonceBytes :: SessionNonce -> ByteString
sessionNonceBytes (SessionNonce bytes) = bytes

-- | An Ed25519 signature; base64 on the wire.
newtype MachineSignature = MachineSignature Ed25519.Signature
  deriving stock (Eq)

instance Show MachineSignature where show _ = "MachineSignature <protected>"

-- | Sign a session message with the machine's secret key.
machineSignature :: Ed25519.SecretKey -> ByteString -> MachineSignature
machineSignature secret message = MachineSignature (Ed25519.sign secret (Ed25519.toPublic secret) message)

verifyMachineSignature :: MachinePublicKey -> ByteString -> MachineSignature -> Bool
verifyMachineSignature key message (MachineSignature signature) = Ed25519.verify (machinePublicKeyEd25519 key) message signature

-- | The enrollment code is present only when enrolling.
data ProofFrame = ProofFrame {signature :: !MachineSignature, code :: !(Maybe EnrollmentCode)}

instance Eq ProofFrame where
  left == right = left.signature == right.signature && fmap revealEnrollmentCode left.code == fmap revealEnrollmentCode right.code

instance Show ProofFrame where show _ = "ProofFrame <protected>"

data WelcomeFrame = WelcomeFrame
  {session :: !MachineSessionId, machine :: !MachineId, heartbeatSeconds :: !HeartbeatSeconds, fences :: ![FenceEnvelope]}
  deriving stock (Eq)

instance Show WelcomeFrame where show _ = "WelcomeFrame <protected>"

data SessionRefusal
  = -- | every failure before a valid proof, and a wrong, expired or reused code
    NotAccepted
  | -- | after a valid proof: claimed, or still awaiting approval
    SessionPendingApproval !MachineId
  | -- | after a valid proof whose key matches a revoked machine
    SessionRevoked
  | -- | after a valid proof: no machine with that id has that key
    SessionUnknownKey
  | -- | the same machine opened a newer session
    SessionSuperseded
  deriving stock (Eq, Show)

newtype HeartbeatSequence = HeartbeatSequence Natural
  deriving stock (Eq, Show)

-- | Within 'heartbeatSecondsRange'.
newtype HeartbeatSeconds = HeartbeatSeconds Int
  deriving stock (Eq, Show)

parseHeartbeatSeconds :: Int -> Either Text HeartbeatSeconds
parseHeartbeatSeconds value
  | value >= fst heartbeatSecondsRange && value <= snd heartbeatSecondsRange = Right (HeartbeatSeconds value)
  | otherwise = Left "heartbeat seconds outside its admitted range"

heartbeatSecondsNumber :: HeartbeatSeconds -> Int
heartbeatSecondsNumber (HeartbeatSeconds value) = value

instance ToJSON HeartbeatSeconds where toJSON = toJSON . heartbeatSecondsNumber

instance FromJSON HeartbeatSeconds where parseJSON value = parseJSON value >>= orFail . parseHeartbeatSeconds

-- The signed session message ----------------------------------------------------

-- | Whom a proof speaks for: a returning machine, or an enrollment offer.
data SessionSubject = SubjectMachine !MachineId | SubjectOffer !EnrollmentOfferId
  deriving stock (Eq, Show)

-- | The bytes a daemon signs: domain-separated, bound to one fresh nonce, to
-- the subject and to this gateway's certificate.
--
-- @"shikigami-machine-session/1" <> 0x00 <> nonce (32) <> subject <> 0x00 <> certificate SHA-256 (32)@
--
-- The subject text carries its KindID prefix, so a machine subject and an
-- offer subject never produce the same bytes.
sessionMessage :: SessionNonce -> SessionSubject -> CertificateFingerprint -> ByteString
sessionMessage (SessionNonce nonce) subject fingerprint =
  mconcat
    [ "shikigami-machine-session/1",
      ByteString.singleton 0,
      nonce,
      Text.Encoding.encodeUtf8 subjectText,
      ByteString.singleton 0,
      certificateFingerprintBytes fingerprint
    ]
  where
    subjectText = case subject of
      SubjectMachine machine -> machineIdText machine
      SubjectOffer offer -> enrollmentOfferIdText offer

-- Commands ---------------------------------------------------------------------

data CommandBinding = CommandBinding
  { machine :: !MachineId,
    workspace :: !WorkspaceRef,
    bindingDigest :: !(WorkspaceCoordinate "binding-digest"),
    repository :: !RepositoryId,
    -- | 'Nothing' only for 'Provision'; later commands carry the provisioned commit.
    base :: !(Maybe (WorkspaceCoordinate "git-object")),
    assignment :: !AssignmentKey,
    -- | The declared agent name, the key the approvals file is written in.
    principal :: !AgentName,
    -- | Its resolved identity.
    owner :: !AgentIdentity,
    epoch :: !(StateRevision "worker-owner"),
    origin :: !CommandOrigin
  }
  deriving stock (Eq)

instance Show CommandBinding where show _ = "CommandBinding <protected>"

-- | Who issued the command. Plan 122 derives the command's convergence key
-- from it: (operation, attempt) for a dispatch, the operation for a control
-- command. Positional, so no field is partial.
data CommandOrigin
  = -- | A dispatched tool: operation, attempt, claim owner and claim generation.
    ToolDispatch !OperationId !AttemptId !ClaimOwner !(StateRevision "execution-attempt")
  | -- | Provisioning, fencing, write admission and cleanup issued by the
    -- central workspace host, which have no dispatch context.
    SiteControl !OperationId
  deriving stock (Eq, Show)

originOperation :: CommandOrigin -> OperationId
originOperation = \case
  ToolDispatch operation _ _ _ -> operation
  SiteControl operation -> operation

-- | The text of the approvals entry's base: a commit or a reference. The
-- machine resolves it in its own object store. 1 to 256 printable
-- characters with no whitespace.
newtype BaseSelector = BaseSelector Text
  deriving stock (Eq, Show)

parseBaseSelector :: Text -> Either Text BaseSelector
parseBaseSelector value
  | Text.null value || Text.length value > 256 = Left "base selector must be 1 to 256 characters"
  | Text.any (\c -> c <= ' ' || c == '\DEL') value = Left "base selector allows no whitespace or control characters"
  | otherwise = Right (BaseSelector value)

baseSelectorText :: BaseSelector -> Text
baseSelectorText (BaseSelector value) = value

data CommandEnvelope = CommandEnvelope
  {commandId :: !MachineCommandId, binding :: !CommandBinding, operation :: !MachineOperation, deadline :: !UTCTime, issuedAt :: !UTCTime}
  deriving stock (Eq)

instance Show CommandEnvelope where show _ = "CommandEnvelope <protected>"

-- | The closed set of operations a machine performs. There is no shell.
-- Positional, so no field is partial.
data MachineOperation
  = -- | The machine returns the resolved commit.
    Provision !BaseSelector
  | ReadFile !(WorkspaceCoordinate "relative-path") !CapturedBytes
  | ListFiles !(WorkspaceCoordinate "path-prefix") !CapturedBytes
  | ReplaceFile !Replacement
  | -- | The approvals file's rule name; never a program or argv.
    LaunchProcess !RuleName !LaunchInput
  | ObserveProcess
  | CancelProcess
  | GitStatus
  | GitDiff !CapturedBytes
  | GitCommit !GitCommitRequest
  | Integrate !(NonEmpty WorkspaceRef)
  | FenceOwner !TransferIntent
  | AdmitWrite !WorkerSessionId
  | Cleanup
  deriving stock (Eq)

instance Show MachineOperation where show operation = "MachineOperation " <> Text.unpack (operationTag operation) <> " <protected>"

-- | Total, with no wildcard.
operationClass :: MachineOperation -> OperationClass
operationClass = \case
  Provision _ -> ProvisionClass
  ReadFile _ _ -> ReadClass
  ListFiles _ _ -> ReadClass
  ReplaceFile _ -> EditClass
  LaunchProcess _ _ -> ProcessClass
  ObserveProcess -> ProcessClass
  CancelProcess -> ProcessClass
  GitStatus -> GitClass
  GitDiff _ -> GitClass
  GitCommit _ -> GitClass
  Integrate _ -> IntegrationClass
  FenceOwner _ -> OwnershipClass
  AdmitWrite _ -> OwnershipClass
  Cleanup -> CleanupClass

operationTag :: MachineOperation -> Text
operationTag = \case
  Provision _ -> "provision"
  ReadFile _ _ -> "read-file"
  ListFiles _ _ -> "list-files"
  ReplaceFile _ -> "replace-file"
  LaunchProcess _ _ -> "launch-process"
  ObserveProcess -> "observe-process"
  CancelProcess -> "cancel-process"
  GitStatus -> "git-status"
  GitDiff _ -> "git-diff"
  GitCommit _ -> "git-commit"
  Integrate _ -> "integrate"
  FenceOwner _ -> "fence-owner"
  AdmitWrite _ -> "admit-write"
  Cleanup -> "cleanup"

-- | A command a sender may send: replacement content within 'contentBytes',
-- a deadline after issue, and a base exactly when the operation is not
-- 'Provision'.
validCommand :: CommandEnvelope -> Bool
validCommand envelope =
  envelope.deadline > envelope.issuedAt
    && baseMatches
    && case envelope.operation of
      ReplaceFile replacement -> ByteString.length (Text.Encoding.encodeUtf8 replacement.content) <= contentBytes
      _ -> True
  where
    baseMatches = case envelope.operation of
      Provision _ -> isNothing envelope.binding.base
      _ -> not (isNothing envelope.binding.base)

-- Receipts ---------------------------------------------------------------------

-- | Raw bytes, at most 'contentBytes'; base64 on the wire, and decoding
-- refuses more.
newtype BoundedContent = BoundedContent ByteString
  deriving stock (Eq)

instance Show BoundedContent where show _ = "BoundedContent <protected>"

boundedContent :: ByteString -> Either Text BoundedContent
boundedContent bytes
  | ByteString.length bytes <= contentBytes = Right (BoundedContent bytes)
  | otherwise = Left "content exceeds the receipt content bound"

boundedContentBytes :: BoundedContent -> ByteString
boundedContentBytes (BoundedContent bytes) = bytes

instance ToJSON BoundedContent where toJSON = toJSON . base64Text . boundedContentBytes

instance FromJSON BoundedContent where
  parseJSON = withText "bounded content" \text -> orFail (unbase64 text >>= boundedContent)

-- | What a process launch asks for, checked by admission against the rule
-- and the machine's ceilings (plan 120, check 10). It names no program and
-- no argument: the rule does. Plan 121 owns its meaning. An absent limit
-- asks for the rule's, within the machine's ceiling; the central side does
-- not know the rule's limits, which only the machine's approvals file holds.
data LaunchInput = LaunchInput
  { -- | requested run time, 1 .. the ceiling's process seconds
    seconds :: !(Maybe Natural),
    -- | requested prefix bound, 1 .. 'contentBytes'
    outputBytes :: !(Maybe Natural)
  }
  deriving stock (Eq, Show)

mkLaunchInput :: Maybe Natural -> Maybe Natural -> Either Text LaunchInput
mkLaunchInput seconds outputBytes
  | seconds == Just 0 = Left "launch seconds must be positive"
  | outputBytes == Just 0 = Left "launch output bytes must be positive"
  | maybe False (> fromIntegral contentBytes) outputBytes = Left "launch output bytes exceed the receipt content bound"
  | otherwise = Right (LaunchInput seconds outputBytes)

launchSeconds :: LaunchInput -> Maybe Natural
launchSeconds input = input.seconds

launchOutputBytes :: LaunchInput -> Maybe Natural
launchOutputBytes input = input.outputBytes

-- | The bounded stdout and stderr prefixes of one process; together at most
-- 'contentBytes'.
data ProcessOutput = ProcessOutput {stdout :: !OutputPrefix, stderr :: !OutputPrefix}
  deriving stock (Eq, Show)

data OutputPrefix = OutputPrefix {bytes :: !BoundedContent, truncation :: !OutputTruncation}
  deriving stock (Eq, Show)

-- | The output of a view that is not settled: both streams empty and whole.
noOutput :: ProcessOutput
noOutput = ProcessOutput {stdout = empty, stderr = empty}
  where
    empty = OutputPrefix {bytes = BoundedContent ByteString.empty, truncation = OutputUntruncated}

-- | Bound a process's stdout and stderr to @limit@ bytes together, clamped to
-- 'contentBytes'. Both streams stay whole when they fit; otherwise each gets
-- at most half the limit plus whatever the other leaves unused, and a cut
-- stream is marked 'OutputTruncated'.
boundedOutput :: Int -> ByteString -> ByteString -> ProcessOutput
boundedOutput requested out err =
  ProcessOutput {stdout = prefix outShare out, stderr = prefix errShare err}
  where
    limit = max 0 (min contentBytes requested)
    outHalf = limit `div` 2
    errHalf = limit - outHalf
    outShare = min (ByteString.length out) (outHalf + max 0 (errHalf - ByteString.length err))
    errShare = min (ByteString.length err) (limit - outShare)
    prefix share bytes =
      OutputPrefix
        { bytes = BoundedContent (ByteString.take share bytes),
          truncation = if share < ByteString.length bytes then OutputTruncated else OutputUntruncated
        }

-- | Positional where a field would be partial.
-- | The fingerprint of one replacement in one bound workspace: the machine's
-- 'FileReceipt' carries it, and a worker's central reservation predicts it.
replacementFingerprint :: WorkspaceCoordinate "binding-digest" -> OperationId -> Replacement -> WorkspaceCoordinate "file-fingerprint"
replacementFingerprint bindingDigest operationId replacement = workspaceCoordinate (versionedDigest "shikigami.machine-replacement/1" (bindingDigest, operationId, replacement))

data MachineOutcome
  = -- | The resolved base and the workspace's instruction bundle.
    Provisioned !(WorkspaceCoordinate "git-object") !InstructionBundle
  | -- | Content digest, content, truncation.
    FileRead !(WorkspaceCoordinate "content-digest") !BoundedContent !OutputTruncation
  | FilesListed ![WorkspaceCoordinate "relative-path"] !OutputTruncation
  | FileReplaced !FileReceipt
  | ProcessObserved !ProcessView !ProcessOutput
  | -- | Head, changed paths, the bounded diff when one was asked for.
    GitObserved !(WorkspaceCoordinate "git-object") ![WorkspaceCoordinate "relative-path"] !(Maybe BoundedContent)
  | GitCommitted !GitCandidate
  | -- | The integration commit and any conflicting paths.
    Integrated !(WorkspaceCoordinate "git-object") ![WorkspaceCoordinate "relative-path"]
  | Fenced !FenceOutcome
  | WriteAdmitted !Bool
  | CleanedUp
  | RefusedByMachine !MachineRefusal
  | Unresolved
  deriving stock (Eq)

instance Show MachineOutcome where show _ = "MachineOutcome <protected>"

data ReceiptEnvelope = ReceiptEnvelope {commandId :: !MachineCommandId, binding :: !CommandBinding, outcome :: !MachineOutcome}
  deriving stock (Eq)

instance Show ReceiptEnvelope where show _ = "ReceiptEnvelope <protected>"

-- | The raw bounded content an outcome carries in total.
outcomeContentBytes :: MachineOutcome -> Int
outcomeContentBytes = \case
  FileRead _ content _ -> size content
  ProcessObserved _ output -> size output.stdout.bytes + size output.stderr.bytes
  GitObserved _ _ diff -> maybe 0 size diff
  _ -> 0
  where
    size = ByteString.length . boundedContentBytes

-- | A receipt a sender may send: its bounded content totals at most
-- 'contentBytes', and a process view passes the kernel's 'validView'.
validReceipt :: ReceiptEnvelope -> Bool
validReceipt envelope =
  outcomeContentBytes envelope.outcome <= contentBytes && case envelope.outcome of
    ProcessObserved view _ -> validView view
    _ -> True

-- Fences -----------------------------------------------------------------------

-- | A machine retains, per workspace, the greatest 'fencedBelow' it has
-- applied, which is the successor's epoch. A command whose epoch is below it
-- is refused with 'StaleEpoch'.
data FenceEnvelope = FenceEnvelope
  {workspace :: !WorkspaceRef, fencedBelow :: !(StateRevision "worker-owner"), transfer :: !OperationId}
  deriving stock (Eq, Show)

-- Encoding ---------------------------------------------------------------------

data FramePhase = BeforeAuthentication | Authenticated
  deriving stock (Eq, Show)

data FrameError = FrameTooLarge | FrameMalformed | FrameUnsupportedFormat | FrameContentTooLarge
  deriving stock (Eq, Show)

phaseBound :: FramePhase -> Int
phaseBound = \case
  BeforeAuthentication -> preAuthFrameBytes
  Authenticated -> frameBytes

-- | Encode one frame, refusing a frame whose own content is invalid or whose
-- encoding exceeds its phase's bound.
encodeFrame :: FramePhase -> MachineFrame -> Either FrameError ByteString
encodeFrame phase frame = do
  case frame of
    Command envelope | not (validCommand envelope) -> Left FrameContentTooLarge
    Receipt envelope | not (validReceipt envelope) -> Left FrameContentTooLarge
    _ -> Right ()
  let encoded = Lazy.toStrict (Aeson.encode (frameValue frame))
  when (ByteString.length encoded > phaseBound phase) (Left FrameTooLarge)
  pure encoded

-- | Decode one frame. The length is checked before any parsing.
decodeFrame :: FramePhase -> ByteString -> Either FrameError MachineFrame
decodeFrame phase bytes = do
  when (ByteString.length bytes > phaseBound phase) (Left FrameTooLarge)
  value <- maybe (Left FrameMalformed) Right (Aeson.decodeStrict' bytes)
  format <- maybe (Left FrameMalformed) Right (parseMaybe formatOf value)
  when (format /= (1 :: Int)) (Left FrameUnsupportedFormat)
  frame <- maybe (Left FrameMalformed) Right (parseMaybe parseFrame value)
  case frame of
    Command envelope | not (validCommand envelope) -> Left FrameContentTooLarge
    Receipt envelope | not (validReceipt envelope) -> Left FrameContentTooLarge
    _ -> Right frame
  where
    formatOf = withObject "machine frame" (.: "format")

frameValue :: MachineFrame -> Value
frameValue frame = object ["format" .= (1 :: Int), "frame" .= frameTag frame, "body" .= body]
  where
    body = case frame of
      Hello hello -> helloValue hello
      Challenge nonce -> toJSON (base64Text (sessionNonceBytes nonce))
      Proof proof -> proofValue proof
      Welcome welcome -> welcomeValue welcome
      SessionRefused refusal -> refusalValue refusal
      Heartbeat (HeartbeatSequence n) -> toJSON n
      Command envelope -> commandValue envelope
      Receipt envelope -> receiptValue envelope
      Ack command -> toJSON command
      Fence fence -> fenceValue fence
      FenceApplied fence -> fenceValue fence

parseFrame :: Value -> Parser MachineFrame
parseFrame = withObject "machine frame" \fields -> do
  exactKeys fields ["format", "frame", "body"]
  tag <- fields .: "frame"
  body <- fields .: "body"
  case tag :: Text of
    "hello" -> Hello <$> parseHello body
    "challenge" -> Challenge <$> withText "nonce" (\text -> orFail (unbase64 text >>= sessionNonceFrom)) body
    "proof" -> Proof <$> parseProof body
    "welcome" -> Welcome <$> parseWelcome body
    "session-refused" -> SessionRefused <$> parseRefusal body
    "heartbeat" -> Heartbeat . HeartbeatSequence <$> parseNatural body
    "command" -> Command <$> parseCommand body
    "receipt" -> Receipt <$> parseReceipt body
    "ack" -> Ack <$> parseJSON body
    "fence" -> Fence <$> parseFence body
    "fence-applied" -> FenceApplied <$> parseFence body
    _ -> fail "unknown frame"

helloValue :: HelloFrame -> Value
helloValue = \case
  ReturningMachine machine key facts -> tagged "returning" ["machine" .= machine, "publicKey" .= key, "facts" .= factsValue facts]
  EnrollingMachine offer key facts -> tagged "enrolling" ["offer" .= offer, "publicKey" .= key, "facts" .= factsValue facts]

parseHello :: Value -> Parser HelloFrame
parseHello = withObject "hello" \fields -> do
  kind <- fields .: "kind"
  case kind :: Text of
    "returning" -> do
      exactKeys fields ["kind", "machine", "publicKey", "facts"]
      ReturningMachine <$> fields .: "machine" <*> fields .: "publicKey" <*> (fields .: "facts" >>= parseFacts)
    "enrolling" -> do
      exactKeys fields ["kind", "offer", "publicKey", "facts"]
      EnrollingMachine <$> fields .: "offer" <*> fields .: "publicKey" <*> (fields .: "facts" >>= parseFacts)
    _ -> fail "unknown hello"

factsValue :: MachineFacts -> Value
factsValue facts = object ["platform" .= facts.platform, "containment" .= facts.containment, "policy" .= facts.policy]

parseFacts :: Value -> Parser MachineFacts
parseFacts = withObject "machine facts" \fields -> do
  exactKeys fields ["platform", "containment", "policy"]
  MachineFacts <$> fields .: "platform" <*> fields .: "containment" <*> fields .: "policy"

proofValue :: ProofFrame -> Value
proofValue proof =
  object
    [ "signature" .= signatureText proof.signature,
      "code" .= fmap revealEnrollmentCode proof.code
    ]
  where
    signatureText (MachineSignature signature) = base64Text (ByteArray.convert signature)

parseProof :: Value -> Parser ProofFrame
parseProof = withObject "proof" \fields -> do
  exactKeys fields ["signature", "code"]
  signatureText <- fields .: "signature"
  bytes <- orFail (unbase64 signatureText)
  signature <- case Ed25519.signature bytes of
    CryptoPassed value | ByteString.length bytes == 64 -> pure (MachineSignature value)
    _ -> fail "invalid signature"
  codeText <- fields .: "code"
  code <- traverse (orFail . parseEnrollmentCode) codeText
  pure ProofFrame {signature, code}

welcomeValue :: WelcomeFrame -> Value
welcomeValue welcome =
  object
    [ "session" .= welcome.session,
      "machine" .= welcome.machine,
      "heartbeatSeconds" .= welcome.heartbeatSeconds,
      "fences" .= fmap fenceValue welcome.fences
    ]

parseWelcome :: Value -> Parser WelcomeFrame
parseWelcome = withObject "welcome" \fields -> do
  exactKeys fields ["session", "machine", "heartbeatSeconds", "fences"]
  session <- fields .: "session"
  machine <- fields .: "machine"
  heartbeatSeconds <- fields .: "heartbeatSeconds"
  fences <- fields .: "fences" >>= traverse parseFence
  pure WelcomeFrame {session, machine, heartbeatSeconds, fences}

refusalValue :: SessionRefusal -> Value
refusalValue = \case
  NotAccepted -> tagged "not-accepted" []
  SessionPendingApproval machine -> tagged "pending-approval" ["machine" .= machine]
  SessionRevoked -> tagged "revoked" []
  SessionUnknownKey -> tagged "unknown-key" []
  SessionSuperseded -> tagged "superseded" []

parseRefusal :: Value -> Parser SessionRefusal
parseRefusal = withObject "session refusal" \fields -> do
  kind <- fields .: "kind"
  let simple value = exactKeys fields ["kind"] >> pure value
  case kind :: Text of
    "not-accepted" -> simple NotAccepted
    "pending-approval" -> exactKeys fields ["kind", "machine"] >> SessionPendingApproval <$> fields .: "machine"
    "revoked" -> simple SessionRevoked
    "unknown-key" -> simple SessionUnknownKey
    "superseded" -> simple SessionSuperseded
    _ -> fail "unknown session refusal"

bindingValue :: CommandBinding -> Value
bindingValue binding =
  object
    [ "machine" .= binding.machine,
      "workspace" .= binding.workspace,
      "bindingDigest" .= binding.bindingDigest,
      "repository" .= binding.repository,
      "base" .= binding.base,
      "assignment" .= binding.assignment,
      "principal" .= binding.principal,
      "owner" .= binding.owner,
      "epoch" .= binding.epoch,
      "origin" .= originValue binding.origin
    ]

parseBinding :: Value -> Parser CommandBinding
parseBinding = withObject "command binding" \fields -> do
  exactKeys fields ["machine", "workspace", "bindingDigest", "repository", "base", "assignment", "principal", "owner", "epoch", "origin"]
  machine <- fields .: "machine"
  workspace <- fields .: "workspace"
  bindingDigest <- fields .: "bindingDigest"
  repository <- fields .: "repository"
  base <- fields .: "base"
  assignment <- fields .: "assignment"
  principal <- fields .: "principal"
  owner <- fields .: "owner"
  epoch <- fields .: "epoch"
  origin <- fields .: "origin" >>= parseOrigin
  pure CommandBinding {machine, workspace, bindingDigest, repository, base, assignment, principal, owner, epoch, origin}

originValue :: CommandOrigin -> Value
originValue = \case
  ToolDispatch operation attempt claimOwner generation ->
    tagged "tool-dispatch" ["operationId" .= operation, "attemptId" .= attempt, "claimOwner" .= claimOwner, "generation" .= generation]
  SiteControl operation -> tagged "site-control" ["operationId" .= operation]

parseOrigin :: Value -> Parser CommandOrigin
parseOrigin = withObject "command origin" \fields -> do
  kind <- fields .: "kind"
  case kind :: Text of
    "tool-dispatch" -> do
      exactKeys fields ["kind", "operationId", "attemptId", "claimOwner", "generation"]
      ToolDispatch <$> fields .: "operationId" <*> fields .: "attemptId" <*> fields .: "claimOwner" <*> fields .: "generation"
    "site-control" -> exactKeys fields ["kind", "operationId"] >> SiteControl <$> fields .: "operationId"
    _ -> fail "unknown command origin"

commandValue :: CommandEnvelope -> Value
commandValue envelope =
  object
    [ "commandId" .= envelope.commandId,
      "binding" .= bindingValue envelope.binding,
      "operation" .= operationValue envelope.operation,
      "deadline" .= envelope.deadline,
      "issuedAt" .= envelope.issuedAt
    ]

parseCommand :: Value -> Parser CommandEnvelope
parseCommand = withObject "command" \fields -> do
  exactKeys fields ["commandId", "binding", "operation", "deadline", "issuedAt"]
  commandId <- fields .: "commandId"
  binding <- fields .: "binding" >>= parseBinding
  operation <- fields .: "operation" >>= parseOperation
  deadline <- fields .: "deadline"
  issuedAt <- fields .: "issuedAt"
  pure CommandEnvelope {commandId, binding, operation, deadline, issuedAt}

operationValue :: MachineOperation -> Value
operationValue operation = tagged (operationTag operation) case operation of
  Provision selector -> ["base" .= baseSelectorText selector]
  ReadFile path limit -> ["path" .= path, "limit" .= limit]
  ListFiles prefix limit -> ["prefix" .= prefix, "limit" .= limit]
  ReplaceFile replacement -> ["replacement" .= replacement]
  LaunchProcess rule input -> ["rule" .= ruleNameText rule, "input" .= launchInputValue input]
  ObserveProcess -> []
  CancelProcess -> []
  GitStatus -> []
  GitDiff limit -> ["limit" .= limit]
  GitCommit request -> ["request" .= request]
  Integrate workspaces -> ["workspaces" .= workspaces]
  FenceOwner intent -> ["intent" .= intent]
  AdmitWrite session -> ["session" .= session]
  Cleanup -> []

parseOperation :: Value -> Parser MachineOperation
parseOperation = withObject "machine operation" \fields -> do
  kind <- fields .: "kind"
  let with keys parser = exactKeys fields ("kind" : keys) >> parser
  case kind :: Text of
    "provision" -> with ["base"] (Provision <$> (fields .: "base" >>= orFail . parseBaseSelector))
    "read-file" -> with ["path", "limit"] (ReadFile <$> fields .: "path" <*> fields .: "limit")
    "list-files" -> with ["prefix", "limit"] (ListFiles <$> fields .: "prefix" <*> fields .: "limit")
    "replace-file" -> with ["replacement"] (ReplaceFile <$> fields .: "replacement")
    "launch-process" -> with ["rule", "input"] (LaunchProcess <$> (fields .: "rule" >>= orFail . mkRuleName) <*> (fields .: "input" >>= parseLaunchInput))
    "observe-process" -> with [] (pure ObserveProcess)
    "cancel-process" -> with [] (pure CancelProcess)
    "git-status" -> with [] (pure GitStatus)
    "git-diff" -> with ["limit"] (GitDiff <$> fields .: "limit")
    "git-commit" -> with ["request"] (GitCommit <$> fields .: "request")
    "integrate" -> with ["workspaces"] (Integrate <$> fields .: "workspaces")
    "fence-owner" -> with ["intent"] (FenceOwner <$> fields .: "intent")
    "admit-write" -> with ["session"] (AdmitWrite <$> fields .: "session")
    "cleanup" -> with [] (pure Cleanup)
    _ -> fail "unknown machine operation"

launchInputValue :: LaunchInput -> Value
launchInputValue input = object (["seconds" .= seconds | Just seconds <- [input.seconds]] <> ["outputBytes" .= bytes | Just bytes <- [input.outputBytes]])

parseLaunchInput :: Value -> Parser LaunchInput
parseLaunchInput = withObject "launch input" \fields -> do
  unless (all (`elem` ["seconds", "outputBytes"]) (KeyMap.keys fields)) (fail "unexpected launch input keys")
  seconds <- traverse parseNatural =<< fields .:? "seconds"
  outputBytes <- traverse parseNatural =<< fields .:? "outputBytes"
  orFail (mkLaunchInput seconds outputBytes)

receiptValue :: ReceiptEnvelope -> Value
receiptValue envelope =
  object
    [ "commandId" .= envelope.commandId,
      "binding" .= bindingValue envelope.binding,
      "outcome" .= outcomeValue envelope.outcome
    ]

parseReceipt :: Value -> Parser ReceiptEnvelope
parseReceipt = withObject "receipt" \fields -> do
  exactKeys fields ["commandId", "binding", "outcome"]
  commandId <- fields .: "commandId"
  binding <- fields .: "binding" >>= parseBinding
  outcome <- fields .: "outcome" >>= parseOutcome
  pure ReceiptEnvelope {commandId, binding, outcome}

outcomeValue :: MachineOutcome -> Value
outcomeValue = \case
  Provisioned commit instructions -> tagged "provisioned" ["commit" .= commit, "instructions" .= instructions]
  FileRead digest content truncation -> tagged "file-read" ["digest" .= digest, "content" .= content, "truncation" .= truncation]
  FilesListed paths truncation -> tagged "files-listed" ["paths" .= paths, "truncation" .= truncation]
  FileReplaced receipt -> tagged "file-replaced" ["receipt" .= receipt]
  ProcessObserved view output -> tagged "process-observed" ["view" .= view, "output" .= processOutputValue output]
  GitObserved headCommit changed diff -> tagged "git-observed" ["head" .= headCommit, "changed" .= changed, "diff" .= diff]
  GitCommitted candidate -> tagged "git-committed" ["candidate" .= candidate]
  Integrated commit conflicts -> tagged "integrated" ["commit" .= commit, "conflicts" .= conflicts]
  Fenced outcome -> tagged "fenced" ["outcome" .= outcome]
  WriteAdmitted admitted -> tagged "write-admitted" ["admitted" .= admitted]
  CleanedUp -> tagged "cleaned-up" []
  RefusedByMachine refusal -> tagged "refused-by-machine" ["refusal" .= refusal]
  Unresolved -> tagged "unresolved" []

parseOutcome :: Value -> Parser MachineOutcome
parseOutcome = withObject "machine outcome" \fields -> do
  kind <- fields .: "kind"
  let with keys parser = exactKeys fields ("kind" : keys) >> parser
  case kind :: Text of
    "provisioned" -> with ["commit", "instructions"] (Provisioned <$> fields .: "commit" <*> fields .: "instructions")
    "file-read" -> with ["digest", "content", "truncation"] (FileRead <$> fields .: "digest" <*> fields .: "content" <*> fields .: "truncation")
    "files-listed" -> with ["paths", "truncation"] (FilesListed <$> fields .: "paths" <*> fields .: "truncation")
    "file-replaced" -> with ["receipt"] (FileReplaced <$> fields .: "receipt")
    "process-observed" -> with ["view", "output"] (ProcessObserved <$> fields .: "view" <*> (fields .: "output" >>= parseProcessOutput))
    "git-observed" -> with ["head", "changed", "diff"] (GitObserved <$> fields .: "head" <*> fields .: "changed" <*> fields .: "diff")
    "git-committed" -> with ["candidate"] (GitCommitted <$> fields .: "candidate")
    "integrated" -> with ["commit", "conflicts"] (Integrated <$> fields .: "commit" <*> fields .: "conflicts")
    "fenced" -> with ["outcome"] (Fenced <$> fields .: "outcome")
    "write-admitted" -> with ["admitted"] (WriteAdmitted <$> fields .: "admitted")
    "cleaned-up" -> with [] (pure CleanedUp)
    "refused-by-machine" -> with ["refusal"] (RefusedByMachine <$> fields .: "refusal")
    "unresolved" -> with [] (pure Unresolved)
    _ -> fail "unknown machine outcome"

processOutputValue :: ProcessOutput -> Value
processOutputValue output = object ["stdout" .= prefixValue output.stdout, "stderr" .= prefixValue output.stderr]
  where
    prefixValue prefix = object ["bytes" .= prefix.bytes, "truncation" .= prefix.truncation]

parseProcessOutput :: Value -> Parser ProcessOutput
parseProcessOutput = withObject "process output" \fields -> do
  exactKeys fields ["stdout", "stderr"]
  stdout <- fields .: "stdout" >>= parsePrefix
  stderr <- fields .: "stderr" >>= parsePrefix
  when (ByteString.length (boundedContentBytes stdout.bytes) + ByteString.length (boundedContentBytes stderr.bytes) > contentBytes) (fail "process output exceeds the receipt content bound")
  pure ProcessOutput {stdout, stderr}
  where
    parsePrefix = withObject "output prefix" \fields -> do
      exactKeys fields ["bytes", "truncation"]
      OutputPrefix <$> fields .: "bytes" <*> fields .: "truncation"

fenceValue :: FenceEnvelope -> Value
fenceValue fence = object ["workspace" .= fence.workspace, "fencedBelow" .= fence.fencedBelow, "transfer" .= fence.transfer]

parseFence :: Value -> Parser FenceEnvelope
parseFence = withObject "fence" \fields -> do
  exactKeys fields ["workspace", "fencedBelow", "transfer"]
  FenceEnvelope <$> fields .: "workspace" <*> fields .: "fencedBelow" <*> fields .: "transfer"

-- Helpers ------------------------------------------------------------------------

tagged :: Text -> [Pair] -> Value
tagged kind pairs = object (("kind" .= kind) : pairs)

-- | A non-negative integer; refuses fractions and negatives.
parseNatural :: Value -> Parser Natural
parseNatural = withScientific "natural number" \number -> case toBoundedInteger @Int number of
  Just value | value >= 0 -> pure (fromIntegral value)
  _ -> fail "expected a non-negative integer"

base64Text :: ByteString -> Text
base64Text = Text.Encoding.decodeUtf8 . Base64.encode

unbase64 :: Text -> Either Text ByteString
unbase64 = first Text.pack . Base64.decode . Text.Encoding.encodeUtf8

orFail :: Either Text a -> Parser a
orFail = either (fail . Text.unpack) pure
