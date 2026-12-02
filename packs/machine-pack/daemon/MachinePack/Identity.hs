-- | The machine daemon's identity (plan 119, Milestone 3): its Ed25519 key,
-- the offer or machine it speaks for, and the gateway certificate it pins.
--
-- The state directory is the daemon's alone: it is created with mode 0700,
-- and one that is group- or world-accessible or owned by another user is
-- refused. The key is written once, with mode 0600, and never overwritten.
-- Every file is published by writing a temporary file, syncing it, renaming
-- it into place and syncing the directory, so a crash leaves either the old
-- file or the new one.
--
-- Per-workspace fences, provisioned commits and per-command records are not
-- identity; plan 120's ledger owns them and reads this identity.
module MachinePack.Identity
  ( MachineIdentity (..),
    IdentitySubject (..),
    IdentityError (..),
    identityErrorText,
    prepareStateDirectory,
    createIdentity,
    recordEnrolledMachine,
    loadIdentity,
    identityPublicKey,
  )
where

import Control.Exception (IOException, bracket, try)
import Control.Monad (unless, when)
import Crypto.Error (CryptoFailable (..))
import Crypto.PubKey.Ed25519 qualified as Ed25519
import Data.Aeson (FromJSON (..), ToJSON (..), object, withObject, (.:), (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Bits ((.&.))
import Data.ByteArray qualified as ByteArray
import Data.ByteString (ByteString)
import Data.ByteString qualified as ByteString
import Data.ByteString.Lazy qualified as Lazy
import Data.ByteString.Unsafe (unsafeUseAsCStringLen)
import Data.Text (Text)
import Data.Text qualified as Text
import Foreign.Ptr (castPtr, plusPtr)
import MachinePack.Types
import System.Directory (doesFileExist)
import System.FilePath ((</>))
import System.IO.Error (isDoesNotExistError)
import System.Posix.Directory (createDirectory)
import System.Posix.Files (fileMode, fileOwner, getFileStatus, isDirectory, rename, setFileMode)
import System.Posix.IO (OpenMode (..), closeFd, creat, defaultFileFlags, exclusive, fdWriteBuf, openFd, trunc)
import System.Posix.Types (Fd)
import System.Posix.Unistd (fileSynchronise)
import System.Posix.User (getEffectiveUserID)

-- | Who the daemon speaks for: an offer until the gateway names the machine.
data IdentitySubject = OfferSubject !EnrollmentOfferId | MachineSubject !MachineId
  deriving stock (Eq, Show)

data MachineIdentity = MachineIdentity
  { secret :: !Ed25519.SecretKey,
    subject :: !IdentitySubject,
    gatewayFingerprint :: !CertificateFingerprint
  }

instance Show MachineIdentity where
  show identity = "MachineIdentity " <> show identity.subject <> " <protected>"

data IdentityError
  = -- | The directory is group- or world-accessible, or not ours.
    UnsafeStateDirectory !FilePath
  | -- | 'createIdentity' found a key already there.
    KeyAlreadyExists
  | -- | 'loadIdentity' found no key or no identity file.
    IdentityMissing
  | -- | A key or identity file that does not parse.
    IdentityCorrupt !Text
  | IdentityIOFailure !Text
  deriving stock (Eq, Show)

identityErrorText :: IdentityError -> Text
identityErrorText = \case
  UnsafeStateDirectory path -> "the state directory " <> Text.pack path <> " must be owned by this user with mode 0700"
  KeyAlreadyExists -> "the state directory already holds a machine key; enrolling again needs a fresh state directory"
  IdentityMissing -> "the state directory holds no machine identity; enroll first"
  IdentityCorrupt reason -> "the machine identity is unreadable: " <> reason
  IdentityIOFailure reason -> "the machine identity could not be written: " <> reason

identityPublicKey :: MachineIdentity -> MachinePublicKey
identityPublicKey identity = machinePublicKeyFrom identity.secret

-- | Create the state directory with mode 0700 if it is absent; refuse one
-- that is not ours or that others can reach.
prepareStateDirectory :: FilePath -> IO (Either IdentityError ())
prepareStateDirectory directory = do
  existing <- try (getFileStatus directory)
  case existing of
    Left err
      | isDoesNotExistError err -> guarded (createDirectory directory 0o700 >> setFileMode directory 0o700) >>= either (pure . Left) (const (check directory))
      | otherwise -> pure (Left (IdentityIOFailure (Text.pack (show err))))
    Right _ -> check directory
  where
    check path = do
      status <- getFileStatus path
      owner <- getEffectiveUserID
      pure
        if isDirectory status && fileOwner status == owner && fileMode status .&. 0o077 == 0
          then Right ()
          else Left (UnsafeStateDirectory path)

-- | Generate a key and write it with the offer and the gateway pin. Refuses
-- to overwrite a key.
createIdentity :: FilePath -> EnrollmentOfferId -> CertificateFingerprint -> IO (Either IdentityError MachineIdentity)
createIdentity directory offer pin = do
  prepared <- prepareStateDirectory directory
  case prepared of
    Left err -> pure (Left err)
    Right () -> do
      present <- doesFileExist (keyPath directory)
      if present
        then pure (Left KeyAlreadyExists)
        else do
          secret <- Ed25519.generateSecretKey
          let identity = MachineIdentity {secret, subject = OfferSubject offer, gatewayFingerprint = pin}
          written <- guarded do
            publish directory "key" (ByteArray.convert secret)
            publish directory "identity.json" (identityDocument identity)
          pure (identity <$ written)

-- | Replace the offer with the machine the gateway named.
recordEnrolledMachine :: FilePath -> MachineIdentity -> MachineId -> IO (Either IdentityError MachineIdentity)
recordEnrolledMachine directory identity machine = do
  let enrolled = MachineIdentity {secret = identity.secret, subject = MachineSubject machine, gatewayFingerprint = identity.gatewayFingerprint}
  written <- guarded (publish directory "identity.json" (identityDocument enrolled))
  pure (enrolled <$ written)

loadIdentity :: FilePath -> IO (Either IdentityError MachineIdentity)
loadIdentity directory = do
  prepared <- prepareStateDirectory directory
  case prepared of
    Left err -> pure (Left err)
    Right () -> do
      keyBytes <- readOptional (keyPath directory)
      document <- readOptional (directory </> "identity.json")
      pure case (keyBytes, document) of
        (Right (Just bytes), Right (Just json)) -> do
          secret <- case Ed25519.secretKey bytes of
            CryptoPassed key -> Right key
            CryptoFailed _ -> Left (IdentityCorrupt "the key is not a 32-byte Ed25519 secret key")
          stored :: StoredIdentity <- either (Left . IdentityCorrupt . Text.pack) Right (Aeson.eitherDecodeStrict json)
          unless' (stored.publicKey == machinePublicKeyFrom secret) (IdentityCorrupt "identity.json names another key")
          Right MachineIdentity {secret, subject = stored.subject, gatewayFingerprint = stored.gatewayFingerprint}
        (Left err, _) -> Left err
        (_, Left err) -> Left err
        _ -> Left IdentityMissing
  where
    unless' condition err = if condition then Right () else Left err
    readOptional path = do
      read' <- try (ByteString.readFile path)
      pure case read' of
        Right bytes -> Right (Just bytes)
        Left err
          | isDoesNotExistError err -> Right Nothing
          | otherwise -> Left (IdentityCorrupt (Text.pack (show (err :: IOException))))

keyPath :: FilePath -> FilePath
keyPath directory = directory </> "key"

-- The identity document ---------------------------------------------------------

data StoredIdentity = StoredIdentity {subject :: !IdentitySubject, publicKey :: !MachinePublicKey, gatewayFingerprint :: !CertificateFingerprint}

instance FromJSON StoredIdentity where
  parseJSON = withObject "identity.json" \fields -> do
    format <- fields .: "format"
    when (format /= (1 :: Int)) (fail "unknown identity format")
    subject <- case (KeyMap.member "offer" fields, KeyMap.member "machine" fields) of
      (True, False) -> OfferSubject <$> fields .: "offer"
      (False, True) -> MachineSubject <$> fields .: "machine"
      _ -> fail "exactly one of offer and machine"
    unless (KeyMap.size fields == 4) (fail "unexpected identity field")
    StoredIdentity subject <$> fields .: "publicKey" <*> fields .: "gatewayFingerprint"

identityDocument :: MachineIdentity -> ByteString
identityDocument identity =
  Lazy.toStrict . Aeson.encode $
    object
      [ "format" .= (1 :: Int),
        subjectPair identity.subject,
        "publicKey" .= toJSON (identityPublicKey identity),
        "gatewayFingerprint" .= identity.gatewayFingerprint
      ]
  where
    subjectPair = \case
      OfferSubject offer -> "offer" .= offer
      MachineSubject machine -> "machine" .= machine

-- Durable publication -----------------------------------------------------------

-- | Write @name@ in @directory@ through a synced temporary file and a
-- rename, then sync the directory. The file has mode 0600.
publish :: FilePath -> FilePath -> ByteString -> IO ()
publish directory name bytes = do
  let temporary = directory </> ("." <> name <> ".tmp")
      target = directory </> name
  bracket (openFd temporary WriteOnly defaultFileFlags {creat = Just 0o600, trunc = True, exclusive = False}) closeFd \fd -> do
    writeAll fd bytes
    fileSynchronise fd
  setFileMode temporary 0o600
  rename temporary target
  bracket (openFd directory ReadOnly defaultFileFlags) closeFd fileSynchronise

writeAll :: Fd -> ByteString -> IO ()
writeAll fd bytes = unsafeUseAsCStringLen bytes \(pointer, size) -> go (castPtr pointer) size
  where
    go _ 0 = pure ()
    go pointer remaining = do
      written <- fromIntegral <$> fdWriteBuf fd pointer (fromIntegral remaining)
      go (pointer `plusPtr` written) (remaining - written)

guarded :: IO a -> IO (Either IdentityError a)
guarded action = either (Left . IdentityIOFailure . Text.pack . show @IOException) Right <$> try action
