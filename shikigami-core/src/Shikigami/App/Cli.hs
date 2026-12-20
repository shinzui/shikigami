-- | What every Shikigami command line shares about its own name and its
-- siblings.
--
-- A person types @shikigami admin runs show ...@, and the front door replaces
-- itself with @shikigami-admin@. That executable must still say
-- @Usage: shikigami admin runs show@, so the front door tells it the words that
-- were typed in 'invokedAsVariable' and the executable renders usage, errors
-- and completion under that name ('resolveProgramName', 'execParserAs').
--
-- The front door, the local operator's helper lookups and later the pack
-- distributions all find a sibling executable the same way
-- ('locateExecutable'), so an install that works for one works for all.
--
-- Nothing here parses a command line or knows a plane; that is
-- "Shikigami.App.Cli.FrontDoor".
module Shikigami.App.Cli
  ( -- * The invoked name
    ProgramName,
    mkProgramName,
    programNameText,
    programNameString,
    extendProgramName,
    shikigamiProgramName,
    binaryProgramName,
    invokedAsVariable,
    resolveProgramName,
    execParserAs,
    helpPrefs,
    maxAutoColumns,
    clampColumns,

    -- * Sibling executables
    ExecutableName,
    mkExecutableName,
    executableNameText,
    executableNameString,
    ExecutableSource (..),
    LocatedExecutable (..),
    MissingExecutable (..),
    libexecVariable,
    locateExecutable,
    Locator (..),
    currentLocator,
    locateExecutableWith,

    -- * Reserved words
    reservedFrontDoorWords,
  )
where

import Control.Exception (IOException, try)
import Data.Char (isAsciiLower, isDigit)
import Data.Maybe (catMaybes)
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Options.Applicative
  ( ParserInfo,
    ParserPrefs,
    ParserResult (..),
    PrefsMod,
    columns,
    execCompletion,
    execParserPure,
    prefs,
    renderFailure,
  )
import System.Console.Terminal.Size qualified as Terminal
import System.Directory (Permissions, canonicalizePath, doesFileExist, executable, getPermissions)
import System.Environment (getExecutablePath, getProgName, lookupEnv, unsetEnv)
import System.Exit (ExitCode (..), exitSuccess, exitWith)
import System.FilePath (takeDirectory, (</>))
import System.IO (hIsTerminalDevice, hPutStrLn, stderr, stdout)

-- | The words a person typed to reach a parser, such as @shikigami admin@.
-- One to four words of lower-case letters, digits and hyphens, separated by
-- single spaces, at most 64 characters.
newtype ProgramName = ProgramName Text
  deriving stock (Eq, Ord, Show)

mkProgramName :: Text -> Either Text ProgramName
mkProgramName candidate
  | Text.null candidate = Left "a program name must not be empty"
  | Text.length candidate > 64 = Left "a program name is at most 64 characters"
  | length parts > 4 = Left "a program name is at most four words"
  | any (not . validWord) parts = Left ("not a program name: " <> Text.pack (show candidate))
  | otherwise = Right (ProgramName candidate)
  where
    parts = Text.splitOn " " candidate
    validWord part = not (Text.null part) && Text.all wordCharacter part
    wordCharacter character = isAsciiLower character || isDigit character || character == '-'

programNameText :: ProgramName -> Text
programNameText (ProgramName name) = name

programNameString :: ProgramName -> String
programNameString = Text.unpack . programNameText

-- | @shikigami@.
shikigamiProgramName :: ProgramName
shikigamiProgramName = ProgramName "shikigami"

-- | An executable's file name as a program name, or 'shikigamiProgramName'
-- when it is not one. For a fallback written as a literal.
binaryProgramName :: String -> ProgramName
binaryProgramName = either (const shikigamiProgramName) id . mkProgramName . Text.pack

-- | The name with the words of a route appended: @shikigami@ and @[admin]@
-- give @shikigami admin@. 'Nothing' when the result is not a program name.
extendProgramName :: ProgramName -> [Text] -> Maybe ProgramName
extendProgramName (ProgramName name) extra =
  either (const Nothing) Just (mkProgramName (Text.unwords (name : extra)))

-- | Set by the front door to the words typed up to the route, before it
-- executes a plane binary.
invokedAsVariable :: String
invokedAsVariable = "SHIKIGAMI_INVOKED_AS"

-- | The name to render usage under: 'invokedAsVariable' when it holds a
-- program name, else the process's own name (which is what
-- optparse-applicative shows by default, and what a distribution's executable
-- running a stock 'Shikigami.App.Role.RoleInfo' must keep showing), else the
-- fallback.
--
-- The variable is removed from the environment either way, so a process this
-- one starts does not inherit a name that was meant for this one.
resolveProgramName :: ProgramName -> IO ProgramName
resolveProgramName fallback = do
  invoked <- lookupEnv invokedAsVariable
  unsetEnv invokedAsVariable
  own <- getProgName
  pure case catMaybes [invoked >>= accepted, accepted own] of
    name : _ -> name
    [] -> fallback
  where
    accepted = either (const Nothing) Just . mkProgramName . Text.pack

-- | 'Options.Applicative.execParser' with the program name supplied rather
-- than read from the process: help and errors print exactly what
-- @handleParseResult@ prints, under the given name.
execParserAs :: ProgramName -> ParserPrefs -> ParserInfo a -> [String] -> IO a
execParserAs name preferences parser arguments =
  case execParserPure preferences parser arguments of
    Success value -> pure value
    Failure failure -> do
      let (message, exit) = renderFailure failure (programNameString name)
      case exit of
        ExitSuccess -> putStrLn message
        _ -> hPutStrLn stderr message
      exitWith exit
    CompletionInvoked completion -> do
      execCompletion completion (programNameString name) >>= putStr
      exitSuccess

-- | Widest help an automatically detected terminal gets.
maxAutoColumns :: Int
maxAutoColumns = 120

-- | The parser preferences every Shikigami command line renders help with,
-- over the caller's own modifiers. When standard output is a terminal whose
-- width is known, help is laid out to that width, at least 80 and at most
-- 'maxAutoColumns'. Otherwise the layout is optparse's default of 80 columns,
-- so piped help, which the API baseline pins, is the same bytes on every
-- machine.
helpPrefs :: PrefsMod -> IO ParserPrefs
helpPrefs modifiers = do
  terminal <- hIsTerminalDevice stdout
  window <- if terminal then Terminal.size else pure Nothing
  pure (prefs (modifiers <> foldMap (columns . clampColumns . Terminal.width) window))

-- | A detected terminal width, held between 80 and 'maxAutoColumns'.
clampColumns :: Int -> Int
clampColumns = max 80 . min maxAutoColumns

-- | A file name with no directory part.
newtype ExecutableName = ExecutableName Text
  deriving stock (Eq, Ord, Show)

mkExecutableName :: Text -> Either Text ExecutableName
mkExecutableName candidate
  | Text.null candidate = Left "an executable name must not be empty"
  | candidate `elem` [".", ".."] = Left "an executable name must name a file"
  | Text.any (`elem` ("/\NUL" :: String)) candidate = Left ("an executable name has no directory part: " <> candidate)
  | Text.length candidate > 255 = Left "an executable name is at most 255 characters"
  | otherwise = Right (ExecutableName candidate)

executableNameText :: ExecutableName -> Text
executableNameText (ExecutableName name) = name

executableNameString :: ExecutableName -> String
executableNameString = Text.unpack . executableNameText

-- | Which rule of 'locateExecutable' found an executable.
data ExecutableSource
  = -- | The named variable, which holds a path.
    FromVariable !String
  | -- | The directory in 'libexecVariable'.
    FromLibexecVariable
  | -- | @../libexec/shikigami@ beside the running executable.
    FromLibexecBeside
  | -- | The running executable's own directory.
    FromBeside
  | FromPath
  deriving stock (Eq, Show)

data LocatedExecutable = LocatedExecutable
  { path :: !FilePath,
    source :: !ExecutableSource
  }
  deriving stock (Eq, Show)

-- | Nothing was found; @searched@ lists every candidate path, in order.
data MissingExecutable = MissingExecutable
  { name :: !ExecutableName,
    searched :: ![FilePath]
  }
  deriving stock (Eq, Show)

-- | A directory that holds Shikigami's plane binaries and helpers, for an
-- install that keeps them off @PATH@.
libexecVariable :: String
libexecVariable = "SHIKIGAMI_LIBEXEC"

-- | What 'locateExecutableWith' consults, so a test can supply it.
data Locator = Locator
  { lookupVariable :: !(String -> IO (Maybe String)),
    -- | The running executable, with symbolic links resolved.
    self :: !FilePath,
    -- | The directories of @PATH@, in order.
    searchPath :: ![FilePath]
  }

-- | The process's own environment and location.
currentLocator :: IO Locator
currentLocator = do
  running <- getExecutablePath
  resolved <- either (const running) id <$> (try (canonicalizePath running) :: IO (Either IOException FilePath))
  directories <- maybe [] splitPath <$> lookupEnv "PATH"
  pure Locator {lookupVariable = lookupEnv, self = resolved, searchPath = directories}
  where
    -- An empty entry would mean the current directory; it is never searched.
    splitPath = filter (not . null) . map Text.unpack . Text.splitOn ":" . Text.pack

-- | Find a sibling executable: the named variable, which holds a path, if it
-- is given and set; then 'libexecVariable'; then @../libexec/shikigami@
-- relative to the running executable; then the running executable's own
-- directory; then @PATH@. This is the one rule every Shikigami executable
-- uses (docs/masterplans/24).
locateExecutable :: Maybe String -> ExecutableName -> IO (Either MissingExecutable LocatedExecutable)
locateExecutable variable executableName = do
  locator <- currentLocator
  locateExecutableWith locator variable executableName

locateExecutableWith :: Locator -> Maybe String -> ExecutableName -> IO (Either MissingExecutable LocatedExecutable)
locateExecutableWith locator variable executableName = do
  configured <- maybe (pure Nothing) locator.lookupVariable variable
  case (variable, configured) of
    (Just named, Just given) | not (null given) -> pure (Right LocatedExecutable {path = given, source = FromVariable named})
    _ -> do
      libexec <- locator.lookupVariable libexecVariable
      let file = executableNameString executableName
          beside = takeDirectory locator.self
          candidates =
            [(directory </> file, FromLibexecVariable) | Just directory <- [libexec], not (null directory)]
              <> [ (beside </> ".." </> "libexec" </> "shikigami" </> file, FromLibexecBeside),
                   (beside </> file, FromBeside)
                 ]
              <> [(directory </> file, FromPath) | directory <- locator.searchPath]
      firstExecutable candidates
  where
    firstExecutable = go []
      where
        go searched [] = pure (Left MissingExecutable {name = executableName, searched = reverse searched})
        go searched ((candidate, source) : rest) = do
          found <- isExecutableFile candidate
          if found then pure (Right LocatedExecutable {path = candidate, source}) else go (candidate : searched) rest

isExecutableFile :: FilePath -> IO Bool
isExecutableFile candidate = do
  exists <- doesFileExist candidate
  if not exists
    then pure False
    else either (const False) executable <$> (try (getPermissions candidate) :: IO (Either IOException Permissions))

-- | Words no administration or pack verb may take: the planes and the front
-- door's own verbs, including @completions@, which plan 149 adds.
reservedFrontDoorWords :: Set Text
reservedFrontDoorWords = Set.fromList ["local", "agent", "admin", "api", "db", "version", "completions"]
