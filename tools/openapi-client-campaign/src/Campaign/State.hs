module Campaign.State
  ( Settings (..),
    Claim (..),
    Receipt (..),
    Phase (..),
    settings,
    targetName,
    validId,
    loadJob,
    currentClaims,
    readClaim,
    writeClaim,
    saveJob,
    jobDirectory,
    receiptPath,
    locked,
    atomicJSON,
    readJSON,
  )
where

import Campaign.Discover (Job (..), jobId, owner)
import Control.Exception (bracket, bracketOnError)
import Control.Monad (unless)
import Data.Aeson (FromJSON, ToJSON, eitherDecodeFileStrict', encode)
import Data.ByteString.Lazy qualified as Lazy
import Data.Char (isAsciiLower, isDigit, isHexDigit)
import Data.Text (Text)
import Data.Text qualified as Text
import GHC.Generics (Generic)
import System.Directory (createDirectoryIfMissing, doesDirectoryExist, doesFileExist, listDirectory, removeFile, renameFile)
import System.Environment (getEnv)
import System.FileLock (SharedExclusive (Exclusive), tryLockFile, unlockFile)
import System.FilePath (isAbsolute, takeBaseName, takeDirectory, takeExtension, (</>))
import System.IO qualified as IO
import System.IO.Temp (openBinaryTempFile)

data Settings = Settings {stateRoot :: FilePath, clientRoot :: FilePath}

data Claim = Claim
  { jobId :: Text,
    workflowId :: Text,
    previousRuns :: [Text],
    result :: Maybe Text
  }
  deriving stock (Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

data Phase
  = Creating
  | Scaffold Text
  | Tested Text FilePath Text
  | Published Text
  | Registered Text
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

data Receipt = Receipt {phase :: Phase, lastError :: Maybe Text}
  deriving stock (Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

settings :: IO Settings
settings = do
  stateRoot <- absolute "OPENAPI_CAMPAIGN_STATE"
  clientRoot <- absolute "OPENAPI_CAMPAIGN_CLIENT_ROOT"
  pure Settings {stateRoot, clientRoot}
  where
    absolute variable = do
      value <- getEnv variable
      unless (isAbsolute value) (ioError (userError (variable <> " must be an absolute path")))
      pure value

targetName :: Job -> IO FilePath
targetName job = case Text.stripPrefix (owner <> "/") job.target of
  Just slug | validSlug slug && job.visibility == "private" -> pure (Text.unpack slug)
  _ -> ioError (userError "job destination is outside the private shinzui scope")

validSlug :: Text -> Bool
validSlug value = case Text.uncons value of
  Just (first, rest) -> isAsciiLower first && Text.length value <= 100 && Text.all (\c -> isAsciiLower c || isDigit c || c == '-') rest
  Nothing -> False

validId :: Text -> Bool
validId value = Text.length value == 64 && Text.all isHexDigit value && Text.toLower value == value

jobDirectory :: Settings -> Text -> FilePath
jobDirectory config identifier = config.stateRoot </> "jobs" </> Text.unpack identifier

receiptPath :: Settings -> Text -> FilePath
receiptPath config identifier = jobDirectory config identifier </> "receipt.json"

loadJob :: Settings -> Text -> IO Job
loadJob config identifier = do
  unless (validId identifier) (ioError (userError "job ID must be 64 lowercase hexadecimal digits"))
  job <- readJSON (jobDirectory config identifier </> "job.json")
  unless (jobId job == identifier && job.clientRoot == config.clientRoot) $
    ioError (userError "immutable job or configured client root differs from the recorded job")
  _ <- targetName job
  pure job

saveJob :: Settings -> Job -> IO ()
saveJob config job = do
  let identifier = jobId job
      path = jobDirectory config identifier </> "job.json"
  exists <- doesFileExist path
  if exists
    then do
      recorded <- loadJob config identifier
      unless (recorded == job) (ioError (userError "stored job disagrees with discovery"))
    else atomicJSON path job

claimPath :: Settings -> FilePath -> FilePath
claimPath config slug = config.stateRoot </> "destinations" </> slug <> ".json"

readClaim :: Settings -> FilePath -> IO (Maybe Claim)
readClaim config slug = do
  let path = claimPath config slug
  exists <- doesFileExist path
  if exists then Just <$> readJSON path else pure Nothing

writeClaim :: Settings -> FilePath -> Claim -> IO ()
writeClaim config slug = atomicJSON (claimPath config slug)

currentClaims :: Settings -> IO [(FilePath, Claim)]
currentClaims config = do
  let directory = config.stateRoot </> "destinations"
  exists <- doesDirectoryExist directory
  if exists
    then do
      files <- listDirectory directory
      traverse
        (\path -> (takeBaseName path,) <$> readJSON (directory </> path))
        [path | path <- files, takeExtension path == ".json", validSlug (Text.pack (takeBaseName path))]
    else pure []

locked :: Settings -> FilePath -> String -> IO a -> IO (Maybe a)
locked config slug purpose action = do
  let directory = config.stateRoot </> "locks"
  createDirectoryIfMissing True directory
  bracket (tryLockFile (directory </> slug <> "." <> purpose) Exclusive) (mapM_ unlockFile) (traverse (const action))

atomicJSON :: (ToJSON a) => FilePath -> a -> IO ()
atomicJSON path value = do
  let directory = takeDirectory path
  createDirectoryIfMissing True directory
  bracketOnError
    (openBinaryTempFile directory ".writing.json")
    (\(temporary, handle) -> IO.hClose handle >> removeFile temporary)
    \(temporary, handle) -> do
      Lazy.hPut handle (encode value <> "\n")
      IO.hClose handle
      renameFile temporary path

readJSON :: (FromJSON a) => FilePath -> IO a
readJSON path = either (ioError . userError . ((path <> ": ") <>)) pure =<< eitherDecodeFileStrict' path
