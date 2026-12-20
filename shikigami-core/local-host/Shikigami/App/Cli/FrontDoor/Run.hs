-- | Acting on a front door's 'Resolution': print help, refuse, run a native
-- command, or replace this process with a plane binary.
--
-- This is the effectful half of "Shikigami.App.Cli.FrontDoor". It lives in
-- @shikigami-core:local-host@ because @version@ starts each sibling with
-- @--version@, and the core's domain library links no process library
-- (docs/adr/0125).
--
-- An external route replaces the process ('executeFile') rather than starting
-- a child: no parent lingers, signals and the terminal belong to the plane,
-- and the exit status is the plane's own.
module Shikigami.App.Cli.FrontDoor.Run
  ( runFrontDoor,
    runResolution,
    runCompletion,
    completionTraceVariable,
    traceLine,
    PartReport (..),
    PartState (..),
    probeParts,
    renderVersionReport,
    versionReportJson,
    versionsAgree,
  )
where

import Control.Exception (IOException, try)
import Data.Aeson (Value, object, (.=))
import Data.Aeson qualified as Aeson
import Data.ByteString.Lazy.Char8 qualified as LazyChar8
import Data.List (find)
import Data.Maybe (mapMaybe)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.IO qualified as TextIO
import Data.Time (getCurrentTime)
import GHC.Clock (getMonotonicTimeNSec)
import Shikigami.App.Cli
  ( ExecutableName,
    LocatedExecutable (..),
    MissingExecutable (..),
    ProgramName,
    executableNameString,
    executableNameText,
    invokedAsVariable,
    locateExecutable,
    programNameString,
    programNameText,
  )
import Shikigami.App.Cli.Completions (completionScript)
import Shikigami.App.Cli.FrontDoor
import Shikigami.App.Version (appVersionWithGit, gitCommitShort)
import System.Environment (getArgs, lookupEnv, setEnv, unsetEnv)
import System.Exit (ExitCode (..), exitWith)
import System.IO (hPutStr, stderr)
import System.Posix.Process (executeFile)
import System.Process (proc, readCreateProcessWithExitCode)
import System.Timeout (timeout)

-- | The whole @main@ of a front door.
runFrontDoor :: FrontDoor -> IO ()
runFrontDoor door = do
  -- A name meant for this process is not meant for what it starts.
  unsetEnv invokedAsVariable
  arguments <- getArgs
  case dispatch door arguments of
    Complete request completion -> do
      started <- getMonotonicTimeNSec
      case completion of
        CompleteHere _ _ -> do
          runCompletion request completion
          finished <- getMonotonicTimeNSec
          appendTrace (traceLine request completion (Just (fromIntegral (finished - started) `div` 1000000)))
        _ -> do
          -- Written before an external route replaces this process.
          appendTrace (traceLine request completion Nothing)
          runCompletion request completion
    Resolve resolution -> runResolution door resolution

runResolution :: FrontDoor -> Resolution -> IO ()
runResolution door = \case
  ShowHelp path -> TextIO.putStr (renderHelp door path)
  ShowVersion -> putStrLn (appVersionWithGit (programNameString (frontDoorName door)))
  ReportVersions format -> do
    parts <- probeParts door
    case format of
      VersionText -> TextIO.putStr (renderVersionReport door parts)
      VersionJson -> LazyChar8.putStrLn (Aeson.encode (versionReportJson door parts))
    if versionsAgree parts then pure () else exitWith (ExitFailure 1)
  Refuse refusal -> do
    hPutStr stderr (Text.unpack (renderRefusal door refusal))
    exitWith (ExitFailure 2)
  RunNative name command arguments -> command name arguments
  RunExternal name executable arguments -> runExternal door name executable arguments
  PrintCompletions shell -> TextIO.putStr (completionScript (frontDoorName door) shell)
  ShowCompletionsHelp -> TextIO.putStr (completionsHelp door)

-- | @SHIKIGAMI_COMPLETION_TRACE@: when it names a file, each completion
-- request appends one JSON line to it, for diagnosing a Tab that offers
-- nothing.
completionTraceVariable :: String
completionTraceVariable = "SHIKIGAMI_COMPLETION_TRACE"

-- | One trace line: the time is added by the writer. It holds the route words
-- the front door consumed, which are words of its own table, and never a word
-- the person typed beyond them, because a command line can hold a token.
traceLine :: CompletionRequest -> CompletionResolution -> Maybe Int -> [(Aeson.Key, Value)]
traceLine request completion elapsed =
  [ "routeWords" .= routeWords,
    "index" .= request.index,
    "words" .= length request.words,
    "handling" .= handling
  ]
    <> maybe [] (\milliseconds -> ["elapsedMs" .= milliseconds]) elapsed
  where
    (handling, routeWords) = case completion of
      -- Every word before the cursor was a plane, a group's command or one
      -- of the front door's own verbs, or it would not be answered here.
      CompleteHere _ _ -> ("here" :: Text, map Text.pack (take (request.index - 1) (drop 1 request.words)))
      CompleteNative name _ _ -> ("native", drop 1 (Text.words (programNameText name)))
      CompleteExternal name _ _ -> ("external", drop 1 (Text.words (programNameText name)))
      CompleteNothing -> ("nothing", [])

appendTrace :: [(Aeson.Key, Value)] -> IO ()
appendTrace fields = do
  target <- lookupEnv completionTraceVariable
  case target of
    Just path | not (null path) -> do
      at <- getCurrentTime
      _ <- try (LazyChar8.appendFile path (Aeson.encode (object (("at" .= at) : fields)) <> "\n")) :: IO (Either IOException ())
      pure ()
    _ -> pure ()

-- | Answer a completion request. A shell shows whatever a completion
-- function writes, so this never prints an error and always exits 0: a plane
-- that is not installed completes nothing.
runCompletion :: CompletionRequest -> CompletionResolution -> IO ()
runCompletion original = \case
  CompleteHere candidates typed -> TextIO.putStr (renderCandidates original.richness candidates typed)
  CompleteNothing -> pure ()
  CompleteNative name command request -> command name (encodeCompletionRequest request)
  CompleteExternal name executable request -> do
    located <- locateExecutable Nothing executable
    case located of
      Left _ -> pure ()
      Right found -> do
        setEnv invokedAsVariable (programNameString name)
        _ <- try (executeFile found.path False (encodeCompletionRequest request) Nothing) :: IO (Either IOException ())
        pure ()

runExternal :: FrontDoor -> ProgramName -> ExecutableName -> [String] -> IO ()
runExternal door name executable arguments = do
  located <- locateExecutable Nothing executable
  case located of
    Left missing -> do
      hPutStr stderr (Text.unpack (renderMissing door missing))
      exitWith (ExitFailure 127)
    Right found -> do
      setEnv invokedAsVariable (programNameString name)
      replaced <- try (executeFile found.path False arguments Nothing) :: IO (Either IOException ())
      case replaced of
        Right () -> pure ()
        Left failure -> do
          hPutStr stderr (programNameString (frontDoorName door) <> ": cannot run " <> found.path <> ": " <> show failure <> "\n")
          exitWith (ExitFailure 126)

renderMissing :: FrontDoor -> MissingExecutable -> Text
renderMissing door missing =
  Text.unlines
    ( [root <> ": " <> what <> " is not installed: " <> executableNameText missing.name <> " was not found."]
        <> maybe [] (\package -> ["  It ships with the " <> package <> " package."]) (part >>= (.package))
        <> ["  Searched: " <> Text.intercalate ", " (map Text.pack missing.searched)]
    )
  where
    root = programNameText (frontDoorName door)
    part = find (\candidate -> candidate.executable == missing.name) (externalParts door)
    what = maybe "the command" (\found -> if found.role == "helper" then "the helper" else "the " <> found.role <> " plane") part

-- | One part of an install, as @version@ found it.
data PartReport = PartReport
  { part :: !ExternalPart,
    state :: !PartState
  }

data PartState
  = NotInstalled ![FilePath]
  | -- | The path, and the first line of its @--version@.
    Reported !FilePath !Text
  | -- | The path, and why it gave no answer.
    Unreadable !FilePath !Text

-- | Ask every external part for its version, at most two seconds each, with
-- an empty standard input.
probeParts :: FrontDoor -> IO [PartReport]
probeParts door = traverse probe (externalParts door)
  where
    probe part = do
      located <- locateExecutable Nothing part.executable
      state <- case located of
        Left missing -> pure (NotInstalled missing.searched)
        Right found -> do
          answered <- try (timeout 2_000_000 (readCreateProcessWithExitCode (proc found.path ["--version"]) "")) :: IO (Either IOException (Maybe (ExitCode, String, String)))
          pure case answered of
            Left failure -> Unreadable found.path (Text.pack (show failure))
            Right Nothing -> Unreadable found.path "no answer within two seconds"
            Right (Just (ExitSuccess, output, _)) -> Reported found.path (Text.strip (Text.takeWhile (/= '\n') (Text.pack output)))
            Right (Just (ExitFailure code, _, _)) -> Unreadable found.path ("exited " <> Text.pack (show code))
      pure PartReport {part, state}

-- | The seven-character revision in parentheses at the end of a version line.
revisionOf :: Text -> Maybe Text
revisionOf line = case Text.breakOnEnd "(" (Text.strip line) of
  (before, after)
    | not (Text.null before),
      Just revision <- Text.stripSuffix ")" after,
      not (Text.null revision) ->
        Just revision
  _ -> Nothing

-- | No installed part reports a build revision other than the front door's.
versionsAgree :: [PartReport] -> Bool
versionsAgree parts = case gitCommitShort of
  Nothing -> True
  Just own -> all (\revision -> revision == own) (mapMaybe reportedRevision parts)
  where
    reportedRevision report = case report.state of
      Reported _ line -> revisionOf line
      _ -> Nothing

renderVersionReport :: FrontDoor -> [PartReport] -> Text
renderVersionReport door parts =
  Text.unlines (Text.pack (appVersionWithGit (programNameString (frontDoorName door))) : map line parts)
  where
    roleWidth = maximum (0 : map (Text.length . (.role) . (.part)) parts)
    executableWidth = maximum (0 : map (Text.length . executableNameText . (.executable) . (.part)) parts)
    pad width text = text <> Text.replicate (width - Text.length text + 2) " "
    line report =
      let name = executableNameText report.part.executable
       in Text.stripEnd
            ( "  "
                <> pad roleWidth report.part.role
                <> pad executableWidth name
                <> case report.state of
                  NotInstalled _ -> "not installed"
                  Reported path reported -> withoutName name reported <> "  " <> Text.pack path
                  Unreadable path reason -> "unreadable (" <> reason <> ")  " <> Text.pack path
            )
    withoutName name reported = maybe reported Text.strip (Text.stripPrefix (name <> " ") reported)

versionReportJson :: FrontDoor -> [PartReport] -> Value
versionReportJson door parts =
  object
    [ "name" .= programNameText (frontDoorName door),
      "version" .= Text.pack (appVersionWithGit (programNameString (frontDoorName door))),
      "revision" .= gitCommitShort,
      "consistent" .= versionsAgree parts,
      "parts" .= map part parts
    ]
  where
    part report =
      object
        ( [ "role" .= report.part.role,
            "executable" .= executableNameString report.part.executable,
            "package" .= report.part.package
          ]
            <> case report.state of
              NotInstalled searched -> ["installed" .= False, "searched" .= searched]
              Reported path reported -> ["installed" .= True, "path" .= path, "reported" .= reported, "revision" .= revisionOf reported]
              Unreadable path reason -> ["installed" .= True, "path" .= path, "unreadable" .= reason]
        )
