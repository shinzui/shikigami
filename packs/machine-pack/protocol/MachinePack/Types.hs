{-# LANGUAGE DataKinds #-}

-- | The shared vocabulary of enrolled machines (MasterPlan 21, plan 119).
--
-- Every child plan of the initiative names machines, keys, sessions,
-- commands, operation classes and refusals through this module and defines
-- no second vocabulary. Allocated identities are private 'KindID' UUIDv7
-- values minted only by their owning store or ledger (ADR 0094); checked
-- scalars have private constructors and checked parsers (ADR 0080). Every sum
-- has a hand-written JSON codec with a fixed kebab-case vocabulary, so a
-- stored or transmitted value is never widened by a derived encoding.
module MachinePack.Types
  ( -- * Allocated identities
    MachineId,
    parseMachineId,
    machineIdFromUUID,
    machineIdText,
    newMachineId,
    EnrollmentOfferId,
    parseEnrollmentOfferId,
    enrollmentOfferIdFromUUID,
    enrollmentOfferIdText,
    newEnrollmentOfferId,
    MachineSessionId,
    parseMachineSessionId,
    machineSessionIdFromUUID,
    machineSessionIdText,
    newMachineSessionId,
    MachineCommandId,
    parseMachineCommandId,
    machineCommandIdFromUUID,
    machineCommandIdText,
    newMachineCommandId,

    -- * Names, keys and fingerprints
    MachineName,
    parseMachineName,
    machineNameText,
    MachinePublicKey,
    parseMachinePublicKey,
    machinePublicKeyBytes,
    machinePublicKeyFrom,
    machinePublicKeyEd25519,
    KeyFingerprint,
    keyFingerprint,
    parseKeyFingerprint,
    keyFingerprintText,
    CertificateFingerprint,
    certificateFingerprint,
    parseCertificateFingerprint,
    certificateFingerprintText,
    certificateFingerprintBytes,

    -- * Enrollment codes
    EnrollmentCode,
    generateEnrollmentCode,
    parseEnrollmentCode,
    revealEnrollmentCode,
    EnrollmentCodeDigest,
    enrollmentCodeDigest,
    parseEnrollmentCodeDigest,
    enrollmentCodeDigestText,

    -- * Closed enumerations
    MachineStatus (..),
    machineStatusText,
    parseMachineStatus,
    Platform (..),
    platformText,
    parsePlatform,
    ContainmentProfile (..),
    PolicyRevision,
    policyRevision,
    policyRevisionCoordinate,
    policyRevisionText,
    ConnectionState (..),
    OperationClass (..),
    operationClassText,
    parseOperationClass,
    CeilingKind (..),
    ceilingKindText,
    parseCeilingKind,
    MachineRefusal (..),

    -- * Codec helpers shared with the protocol
    exactKeys,
    hexText,
    parseHex,
  )
where

import Control.Monad (unless, when)
import Crypto.Error (CryptoFailable (..))
import Crypto.Hash (Digest, SHA256, hash)
import Crypto.PubKey.Ed25519 qualified as Ed25519
import Crypto.Random (getRandomBytes)
import Data.Aeson (FromJSON (..), ToJSON (..), Value (..), object, withObject, withText, (.:), (.=))
import Data.Aeson.Key (Key)
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Aeson.Types (Parser)
import Data.Bifunctor (first)
import Data.ByteArray qualified as ByteArray
import Data.ByteString (ByteString)
import Data.ByteString qualified as ByteString
import Data.ByteString.Base16 qualified as Base16
import Data.Char (isAsciiLower, isDigit, isHexDigit)
import Data.KindID.V7 qualified as KindID
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text.Encoding
import Data.Time (UTCTime)
import Data.UUID (UUID)
import Shikigami.Workspace.Value (WorkspaceCoordinate, workspaceCoordinate, workspaceCoordinateText)

-- Allocated identities -------------------------------------------------------

-- | An enrolled machine. Minted only by the registry store.
newtype MachineId = MachineId (KindID.KindID "shikigami_machine")
  deriving stock (Eq, Ord, Show)

-- | One enrollment offer. Minted only by the offer verb.
newtype EnrollmentOfferId = EnrollmentOfferId (KindID.KindID "shikigami_machine_enrollment")
  deriving stock (Eq, Ord, Show)

-- | One authenticated session. Minted only by the gateway.
newtype MachineSessionId = MachineSessionId (KindID.KindID "shikigami_machine_session")
  deriving stock (Eq, Ord, Show)

-- | One bound command. Minted only by the central command store.
newtype MachineCommandId = MachineCommandId (KindID.KindID "shikigami_machine_command")
  deriving stock (Eq, Ord, Show)

parseMachineId :: Text -> Either Text MachineId
parseMachineId input = do
  value <- first (const "invalid machine ID encoding or prefix") (KindID.parseText @"shikigami_machine" input)
  case KindID.checkKindID value of
    Just _ -> Left "machine ID requires UUIDv7"
    Nothing
      | KindID.toText value == input -> Right (MachineId value)
      | otherwise -> Left "machine ID requires canonical encoding"

machineIdFromUUID :: UUID -> Either Text MachineId
machineIdFromUUID uuid =
  let value = KindID.decorateKindID @"shikigami_machine" uuid
   in case KindID.checkKindID value of
        Just _ -> Left "machine ID requires UUIDv7"
        Nothing -> Right (MachineId value)

machineIdText :: MachineId -> Text
machineIdText (MachineId value) = KindID.toText value

newMachineId :: IO MachineId
newMachineId = MachineId <$> KindID.genKindID @"shikigami_machine"

parseEnrollmentOfferId :: Text -> Either Text EnrollmentOfferId
parseEnrollmentOfferId input = do
  value <- first (const "invalid enrollment offer ID encoding or prefix") (KindID.parseText @"shikigami_machine_enrollment" input)
  case KindID.checkKindID value of
    Just _ -> Left "enrollment offer ID requires UUIDv7"
    Nothing
      | KindID.toText value == input -> Right (EnrollmentOfferId value)
      | otherwise -> Left "enrollment offer ID requires canonical encoding"

enrollmentOfferIdFromUUID :: UUID -> Either Text EnrollmentOfferId
enrollmentOfferIdFromUUID uuid =
  let value = KindID.decorateKindID @"shikigami_machine_enrollment" uuid
   in case KindID.checkKindID value of
        Just _ -> Left "enrollment offer ID requires UUIDv7"
        Nothing -> Right (EnrollmentOfferId value)

enrollmentOfferIdText :: EnrollmentOfferId -> Text
enrollmentOfferIdText (EnrollmentOfferId value) = KindID.toText value

newEnrollmentOfferId :: IO EnrollmentOfferId
newEnrollmentOfferId = EnrollmentOfferId <$> KindID.genKindID @"shikigami_machine_enrollment"

parseMachineSessionId :: Text -> Either Text MachineSessionId
parseMachineSessionId input = do
  value <- first (const "invalid machine session ID encoding or prefix") (KindID.parseText @"shikigami_machine_session" input)
  case KindID.checkKindID value of
    Just _ -> Left "machine session ID requires UUIDv7"
    Nothing
      | KindID.toText value == input -> Right (MachineSessionId value)
      | otherwise -> Left "machine session ID requires canonical encoding"

machineSessionIdFromUUID :: UUID -> Either Text MachineSessionId
machineSessionIdFromUUID uuid =
  let value = KindID.decorateKindID @"shikigami_machine_session" uuid
   in case KindID.checkKindID value of
        Just _ -> Left "machine session ID requires UUIDv7"
        Nothing -> Right (MachineSessionId value)

machineSessionIdText :: MachineSessionId -> Text
machineSessionIdText (MachineSessionId value) = KindID.toText value

newMachineSessionId :: IO MachineSessionId
newMachineSessionId = MachineSessionId <$> KindID.genKindID @"shikigami_machine_session"

parseMachineCommandId :: Text -> Either Text MachineCommandId
parseMachineCommandId input = do
  value <- first (const "invalid machine command ID encoding or prefix") (KindID.parseText @"shikigami_machine_command" input)
  case KindID.checkKindID value of
    Just _ -> Left "machine command ID requires UUIDv7"
    Nothing
      | KindID.toText value == input -> Right (MachineCommandId value)
      | otherwise -> Left "machine command ID requires canonical encoding"

machineCommandIdFromUUID :: UUID -> Either Text MachineCommandId
machineCommandIdFromUUID uuid =
  let value = KindID.decorateKindID @"shikigami_machine_command" uuid
   in case KindID.checkKindID value of
        Just _ -> Left "machine command ID requires UUIDv7"
        Nothing -> Right (MachineCommandId value)

machineCommandIdText :: MachineCommandId -> Text
machineCommandIdText (MachineCommandId value) = KindID.toText value

newMachineCommandId :: IO MachineCommandId
newMachineCommandId = MachineCommandId <$> KindID.genKindID @"shikigami_machine_command"

instance ToJSON MachineId where toJSON = toJSON . machineIdText

instance FromJSON MachineId where parseJSON = withText "machine ID" (orFail . parseMachineId)

instance ToJSON EnrollmentOfferId where toJSON = toJSON . enrollmentOfferIdText

instance FromJSON EnrollmentOfferId where parseJSON = withText "enrollment offer ID" (orFail . parseEnrollmentOfferId)

instance ToJSON MachineSessionId where toJSON = toJSON . machineSessionIdText

instance FromJSON MachineSessionId where parseJSON = withText "machine session ID" (orFail . parseMachineSessionId)

instance ToJSON MachineCommandId where toJSON = toJSON . machineCommandIdText

instance FromJSON MachineCommandId where parseJSON = withText "machine command ID" (orFail . parseMachineCommandId)

-- Names, keys and fingerprints -----------------------------------------------

-- | The operator-facing label: 1 to 64 characters of @[a-z0-9-]@ with no
-- leading or trailing hyphen.
newtype MachineName = MachineName Text
  deriving stock (Eq, Ord, Show)

parseMachineName :: Text -> Either Text MachineName
parseMachineName value
  | Text.null value = Left "machine name is empty"
  | Text.length value > 64 = Left "machine name exceeds 64 characters"
  | not (Text.all (\c -> isAsciiLower c || isDigit c || c == '-') value) = Left "machine name allows only a-z, 0-9 and -"
  | Text.head value == '-' || Text.last value == '-' = Left "machine name cannot start or end with -"
  | otherwise = Right (MachineName value)

machineNameText :: MachineName -> Text
machineNameText (MachineName value) = value

instance ToJSON MachineName where toJSON = toJSON . machineNameText

instance FromJSON MachineName where parseJSON = withText "machine name" (orFail . parseMachineName)

-- | An Ed25519 public key the machine holds the private half of. 'Show'
-- renders its fingerprint, never the key bytes.
newtype MachinePublicKey = MachinePublicKey Ed25519.PublicKey
  deriving stock (Eq)

instance Show MachinePublicKey where
  show key = "MachinePublicKey " <> Text.unpack (keyFingerprintText (keyFingerprint key))

-- | Exactly 32 bytes that form a valid Ed25519 public key.
parseMachinePublicKey :: ByteString -> Either Text MachinePublicKey
parseMachinePublicKey bytes
  | ByteString.length bytes /= 32 = Left "machine public key must be 32 bytes"
  | otherwise = case Ed25519.publicKey bytes of
      CryptoPassed key -> Right (MachinePublicKey key)
      CryptoFailed _ -> Left "machine public key is not an Ed25519 key"

machinePublicKeyBytes :: MachinePublicKey -> ByteString
machinePublicKeyBytes (MachinePublicKey key) = ByteArray.convert key

-- | The public half of a key this process generated.
machinePublicKeyFrom :: Ed25519.SecretKey -> MachinePublicKey
machinePublicKeyFrom = MachinePublicKey . Ed25519.toPublic

-- | The key for signature verification.
machinePublicKeyEd25519 :: MachinePublicKey -> Ed25519.PublicKey
machinePublicKeyEd25519 (MachinePublicKey key) = key

instance ToJSON MachinePublicKey where toJSON = toJSON . hexText . machinePublicKeyBytes

instance FromJSON MachinePublicKey where
  parseJSON = withText "machine public key" \text -> orFail (parseHex 32 text >>= parseMachinePublicKey)

-- | Lowercase hex SHA-256 of the raw public key, 64 characters.
newtype KeyFingerprint = KeyFingerprint Text
  deriving stock (Eq, Ord, Show)

keyFingerprint :: MachinePublicKey -> KeyFingerprint
keyFingerprint key = KeyFingerprint (hexText (sha256 (machinePublicKeyBytes key)))

parseKeyFingerprint :: Text -> Either Text KeyFingerprint
parseKeyFingerprint value
  | Text.length value == 64 && Text.all lowerHex value = Right (KeyFingerprint value)
  | otherwise = Left "key fingerprint must be 64 lowercase hex characters"

keyFingerprintText :: KeyFingerprint -> Text
keyFingerprintText (KeyFingerprint value) = value

instance ToJSON KeyFingerprint where toJSON = toJSON . keyFingerprintText

instance FromJSON KeyFingerprint where parseJSON = withText "key fingerprint" (orFail . parseKeyFingerprint)

-- | SHA-256 of the gateway's DER certificate: the pin a daemon checks on every
-- connection. A different type from a machine key's fingerprint.
newtype CertificateFingerprint = CertificateFingerprint ByteString
  deriving stock (Eq)

instance Show CertificateFingerprint where
  show value = "CertificateFingerprint " <> Text.unpack (certificateFingerprintText value)

-- | The fingerprint of a certificate's DER bytes.
certificateFingerprint :: ByteString -> CertificateFingerprint
certificateFingerprint = CertificateFingerprint . sha256

-- | 64 lowercase hex characters, as the operations guide's @openssl@ prints them.
parseCertificateFingerprint :: Text -> Either Text CertificateFingerprint
parseCertificateFingerprint value
  | Text.length value == 64 && Text.all lowerHex value = CertificateFingerprint <$> parseHex 32 value
  | otherwise = Left "gateway fingerprint must be 64 lowercase hex characters"

certificateFingerprintText :: CertificateFingerprint -> Text
certificateFingerprintText (CertificateFingerprint bytes) = hexText bytes

-- | The 32 raw bytes, as the signed session message embeds them.
certificateFingerprintBytes :: CertificateFingerprint -> ByteString
certificateFingerprintBytes (CertificateFingerprint bytes) = bytes

instance ToJSON CertificateFingerprint where toJSON = toJSON . certificateFingerprintText

instance FromJSON CertificateFingerprint where parseJSON = withText "gateway fingerprint" (orFail . parseCertificateFingerprint)

-- Enrollment codes -----------------------------------------------------------

-- | The one-time enrollment secret: 16 random bytes as 32 lowercase hex
-- characters. It has no 'Show', 'ToJSON' or 'FromJSON' instance; the offer
-- verb prints it once through 'revealEnrollmentCode' and the registry stores
-- only its digest.
newtype EnrollmentCode = EnrollmentCode Text

generateEnrollmentCode :: IO EnrollmentCode
generateEnrollmentCode = EnrollmentCode . hexText <$> (getRandomBytes 16 :: IO ByteString)

parseEnrollmentCode :: Text -> Either Text EnrollmentCode
parseEnrollmentCode raw
  | Text.length value == 32 && Text.all lowerHex value = Right (EnrollmentCode value)
  | otherwise = Left "enrollment code must be 32 lowercase hex characters"
  where
    value = Text.strip raw

-- | The code itself: for the offer verb's single print and the enrolling
-- daemon's proof frame only.
revealEnrollmentCode :: EnrollmentCode -> Text
revealEnrollmentCode (EnrollmentCode value) = value

-- | Lowercase hex SHA-256 of the code; what the registry stores.
newtype EnrollmentCodeDigest = EnrollmentCodeDigest Text
  deriving stock (Eq, Show)

enrollmentCodeDigest :: EnrollmentCode -> EnrollmentCodeDigest
enrollmentCodeDigest (EnrollmentCode value) = EnrollmentCodeDigest (hexText (sha256 (Text.Encoding.encodeUtf8 value)))

parseEnrollmentCodeDigest :: Text -> Either Text EnrollmentCodeDigest
parseEnrollmentCodeDigest value
  | Text.length value == 64 && Text.all lowerHex value = Right (EnrollmentCodeDigest value)
  | otherwise = Left "enrollment code digest must be 64 lowercase hex characters"

enrollmentCodeDigestText :: EnrollmentCodeDigest -> Text
enrollmentCodeDigestText (EnrollmentCodeDigest value) = value

-- Closed enumerations --------------------------------------------------------

data MachineStatus = Offered | AwaitingApproval | Enrolled | Revoked
  deriving stock (Eq, Show, Enum, Bounded)

machineStatusText :: MachineStatus -> Text
machineStatusText = \case
  Offered -> "offered"
  AwaitingApproval -> "awaiting-approval"
  Enrolled -> "enrolled"
  Revoked -> "revoked"

parseMachineStatus :: Text -> Either Text MachineStatus
parseMachineStatus = enumerated "machine status" machineStatusText

instance ToJSON MachineStatus where toJSON = toJSON . machineStatusText

instance FromJSON MachineStatus where parseJSON = withText "machine status" (orFail . parseMachineStatus)

data Platform = LinuxPlatform | DarwinPlatform | OtherPlatform
  deriving stock (Eq, Show, Enum, Bounded)

platformText :: Platform -> Text
platformText = \case
  LinuxPlatform -> "linux"
  DarwinPlatform -> "darwin"
  OtherPlatform -> "other"

parsePlatform :: Text -> Either Text Platform
parsePlatform = enumerated "platform" platformText

instance ToJSON Platform where toJSON = toJSON . platformText

instance FromJSON Platform where parseJSON = withText "platform" (orFail . parsePlatform)

-- | The containment a machine has qualified. Not to be confused with the
-- refusal 'UnqualifiedContainment'.
data ContainmentProfile
  = SystemdCgroupV2 !(WorkspaceCoordinate "process-properties")
  | NoProcessProfile
  deriving stock (Eq, Show)

instance ToJSON ContainmentProfile where
  toJSON = \case
    SystemdCgroupV2 properties -> object ["kind" .= ("systemd-cgroup-v2" :: Text), "properties" .= properties]
    NoProcessProfile -> object ["kind" .= ("no-process-profile" :: Text)]

instance FromJSON ContainmentProfile where
  parseJSON = withObject "containment profile" \fields -> do
    kind <- fields .: "kind"
    case kind :: Text of
      "systemd-cgroup-v2" -> exactKeys fields ["kind", "properties"] >> SystemdCgroupV2 <$> fields .: "properties"
      "no-process-profile" -> exactKeys fields ["kind"] >> pure NoProcessProfile
      _ -> fail "unknown containment profile"

-- | The versioned digest of a machine's decoded local policy (plan 120).
newtype PolicyRevision = PolicyRevision (WorkspaceCoordinate "machine-policy")
  deriving stock (Eq, Show)

policyRevision :: WorkspaceCoordinate "machine-policy" -> PolicyRevision
policyRevision = PolicyRevision

policyRevisionCoordinate :: PolicyRevision -> WorkspaceCoordinate "machine-policy"
policyRevisionCoordinate (PolicyRevision value) = value

policyRevisionText :: PolicyRevision -> Text
policyRevisionText (PolicyRevision value) = workspaceCoordinateText value

instance ToJSON PolicyRevision where toJSON = toJSON . policyRevisionText

instance FromJSON PolicyRevision where
  parseJSON = withText "policy revision" \value ->
    if Text.null value || Text.length value > 256
      then fail "policy revision must be 1 to 256 characters"
      else pure (PolicyRevision (workspaceCoordinate value))

-- | Derived from a machine's newest session row. Positional, so no record
-- field is partial: 'Connected' carries when and which session opened,
-- 'Disconnected' when the last session closed and which it was.
data ConnectionState
  = NeverConnected
  | Connected !UTCTime !MachineSessionId
  | Disconnected !UTCTime !MachineSessionId
  deriving stock (Eq, Show)

instance ToJSON ConnectionState where
  toJSON = \case
    NeverConnected -> object ["state" .= ("never-connected" :: Text)]
    Connected since session -> object ["state" .= ("connected" :: Text), "since" .= since, "session" .= session]
    Disconnected since lastSession -> object ["state" .= ("disconnected" :: Text), "since" .= since, "lastSession" .= lastSession]

instance FromJSON ConnectionState where
  parseJSON = withObject "connection state" \fields -> do
    state <- fields .: "state"
    case state :: Text of
      "never-connected" -> exactKeys fields ["state"] >> pure NeverConnected
      "connected" -> exactKeys fields ["state", "since", "session"] >> (Connected <$> fields .: "since" <*> fields .: "session")
      "disconnected" -> exactKeys fields ["state", "since", "lastSession"] >> (Disconnected <$> fields .: "since" <*> fields .: "lastSession")
      _ -> fail "unknown connection state"

data OperationClass
  = ProvisionClass
  | ReadClass
  | EditClass
  | ProcessClass
  | GitClass
  | IntegrationClass
  | OwnershipClass
  | CleanupClass
  deriving stock (Eq, Ord, Show, Enum, Bounded)

operationClassText :: OperationClass -> Text
operationClassText = \case
  ProvisionClass -> "provision"
  ReadClass -> "read"
  EditClass -> "edit"
  ProcessClass -> "process"
  GitClass -> "git"
  IntegrationClass -> "integration"
  OwnershipClass -> "ownership"
  CleanupClass -> "cleanup"

parseOperationClass :: Text -> Either Text OperationClass
parseOperationClass = enumerated "operation class" operationClassText

instance ToJSON OperationClass where toJSON = toJSON . operationClassText

instance FromJSON OperationClass where parseJSON = withText "operation class" (orFail . parseOperationClass)

-- | The opaque 'Shikigami.Workspace.Value.ProcessSeconds' type is not
-- imported here, so its name does not clash with this constructor.
data CeilingKind = ConcurrentCommands | ProcessSeconds | OutputBytes | DiskBytes
  deriving stock (Eq, Show, Enum, Bounded)

ceilingKindText :: CeilingKind -> Text
ceilingKindText = \case
  ConcurrentCommands -> "concurrent-commands"
  ProcessSeconds -> "process-seconds"
  OutputBytes -> "output-bytes"
  DiskBytes -> "disk-bytes"

parseCeilingKind :: Text -> Either Text CeilingKind
parseCeilingKind = enumerated "ceiling kind" ceilingKindText

instance ToJSON CeilingKind where toJSON = toJSON . ceilingKindText

instance FromJSON CeilingKind where parseJSON = withText "ceiling kind" (orFail . parseCeilingKind)

-- | Why a machine refused a command. Plan 122 maps every constructor to a
-- central command state, so a new constructor is a MasterPlan change first.
data MachineRefusal
  = OutsidePolicy !OperationClass
  | WrongMachine
  | StaleEpoch
  | UnknownRepository
  | PrincipalNotApproved
  | UnqualifiedContainment
  | CeilingExceeded !CeilingKind
  | DeadlinePassed
  | MalformedCommand
  | MachineRevoked
  | -- | The path names no regular file in the workspace, names @.git@, or
    -- passes through a symbolic link (plan 121).
    PathUnavailable
  deriving stock (Eq, Show)

instance ToJSON MachineRefusal where
  toJSON = \case
    OutsidePolicy class' -> object ["kind" .= ("outside-policy" :: Text), "class" .= class']
    WrongMachine -> tag "wrong-machine"
    StaleEpoch -> tag "stale-epoch"
    UnknownRepository -> tag "unknown-repository"
    PrincipalNotApproved -> tag "principal-not-approved"
    UnqualifiedContainment -> tag "unqualified-containment"
    CeilingExceeded kind -> object ["kind" .= ("ceiling-exceeded" :: Text), "ceiling" .= kind]
    DeadlinePassed -> tag "deadline-passed"
    MalformedCommand -> tag "malformed-command"
    MachineRevoked -> tag "machine-revoked"
    PathUnavailable -> tag "path-unavailable"
    where
      tag (name :: Text) = object ["kind" .= name]

instance FromJSON MachineRefusal where
  parseJSON = withObject "machine refusal" \fields -> do
    kind <- fields .: "kind"
    let simple value = exactKeys fields ["kind"] >> pure value
    case kind :: Text of
      "outside-policy" -> exactKeys fields ["kind", "class"] >> OutsidePolicy <$> fields .: "class"
      "wrong-machine" -> simple WrongMachine
      "stale-epoch" -> simple StaleEpoch
      "unknown-repository" -> simple UnknownRepository
      "principal-not-approved" -> simple PrincipalNotApproved
      "unqualified-containment" -> simple UnqualifiedContainment
      "ceiling-exceeded" -> exactKeys fields ["kind", "ceiling"] >> CeilingExceeded <$> fields .: "ceiling"
      "deadline-passed" -> simple DeadlinePassed
      "malformed-command" -> simple MalformedCommand
      "machine-revoked" -> simple MachineRevoked
      "path-unavailable" -> simple PathUnavailable
      _ -> fail "unknown machine refusal"

-- Helpers --------------------------------------------------------------------

-- | Refuse an object whose key set is not exactly the expected one.
exactKeys :: KeyMap.KeyMap Value -> [Key] -> Parser ()
exactKeys fields expected = do
  unless (KeyMap.size fields == length expected && all (`KeyMap.member` fields) expected) (fail "unexpected or missing keys")

-- | Lowercase hex.
hexText :: ByteString -> Text
hexText = Text.Encoding.decodeUtf8 . Base16.encode

-- | Exactly @n@ bytes from lowercase hex.
parseHex :: Int -> Text -> Either Text ByteString
parseHex n value = do
  when (Text.length value /= 2 * n || not (Text.all lowerHex value)) (Left "expected lowercase hex of the exact length")
  first (const "invalid hex") (Base16.decode (Text.Encoding.encodeUtf8 value))

lowerHex :: Char -> Bool
lowerHex c = isHexDigit c && not (c >= 'A' && c <= 'F')

sha256 :: ByteString -> ByteString
sha256 bytes = ByteArray.convert (hash bytes :: Digest SHA256)

enumerated :: (Bounded a, Enum a) => Text -> (a -> Text) -> Text -> Either Text a
enumerated label render value = case filter ((== value) . render) [minBound .. maxBound] of
  [found] -> Right found
  _ -> Left ("unknown " <> label)

orFail :: Either Text a -> Parser a
orFail = either (fail . Text.unpack) pure
