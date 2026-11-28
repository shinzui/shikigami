module Campaign.System
  ( Result (..),
    command,
    checked,
    checkedWithEnv,
    jsonCommand,
    explain,
    withEvidence,
    digest,
  )
where

import Control.Exception (IOException, try)
import Crypto.Hash.SHA256 qualified as SHA256
import Data.Aeson (FromJSON, eitherDecodeStrict')
import Data.ByteString (ByteString)
import Data.ByteString qualified as Bytes
import Data.ByteString.Lazy qualified as Lazy
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding (decodeUtf8Lenient)
import Numeric (showHex)
import System.Environment (getEnvironment)
import System.Exit (ExitCode (..))
import System.Process.Typed qualified as Process
import System.Timeout (timeout)

data Result = Result
  { exit :: ExitCode,
    output :: ByteString,
    diagnostic :: Text
  }

command :: Maybe FilePath -> FilePath -> [String] -> IO Result
command = commandWithEnv []

commandWithEnv :: [(String, String)] -> Maybe FilePath -> FilePath -> [String] -> IO Result
commandWithEnv overrides cwd program args = do
  inherited <- Map.fromList <$> getEnvironment
  let environment = Map.fromList (overrides <> [("GIT_TERMINAL_PROMPT", "0"), ("GH_PROMPT_DISABLED", "1")]) `Map.union` inherited
      process = Process.setEnv (Map.toList environment) $ Process.setStdin (Process.byteStringInput "") (Process.proc program args)
      inDirectory = maybe process (\path -> Process.setWorkingDir path process) cwd
  result <- timeout (45 * 60 * 1000000) (Process.readProcess inDirectory)
  case result of
    Nothing -> ioError (userError (program <> " exceeded the command deadline"))
    Just (exit, out, err) -> pure Result {exit, output = Lazy.toStrict out, diagnostic = decodeUtf8Lenient (Lazy.toStrict err)}

checked :: Maybe FilePath -> FilePath -> [String] -> IO ByteString
checked = checkedWithEnv []

checkedWithEnv :: [(String, String)] -> Maybe FilePath -> FilePath -> [String] -> IO ByteString
checkedWithEnv overrides cwd program args = do
  result <- commandWithEnv overrides cwd program args
  case result.exit of
    ExitSuccess -> pure result.output
    ExitFailure _ -> ioError (userError (Text.unpack (explain program result)))

jsonCommand :: (FromJSON a) => Maybe FilePath -> FilePath -> [String] -> IO a
jsonCommand cwd program args = do
  output <- checked cwd program args
  either (ioError . userError . ((program <> ": invalid JSON: ") <>)) pure (eitherDecodeStrict' output)

explain :: FilePath -> Result -> Text
explain program result =
  Text.pack program
    <> " "
    <> Text.pack (show result.exit)
    <> ": "
    <> Text.intercalate
      "\n"
      ( filter
          (not . Text.null)
          [ Text.take 1500 (Text.strip result.diagnostic),
            Text.takeEnd 1800 (Text.strip (decodeUtf8Lenient result.output))
          ]
      )

withEvidence :: IO a -> IO (Either Text a)
withEvidence action = either (Left . Text.pack . show @IOException) Right <$> try action

digest :: ByteString -> Text
digest input = Text.pack (concatMap render (Bytes.unpack (SHA256.hash input)))
  where
    render byte = case showHex byte "" of
      [digit] -> ['0', digit]
      digits -> digits
