-- | The routing table of a @shikigami@ front door, and the pure function that
-- reads an argument list against it.
--
-- The first word after the program name is a /plane/: it selects the
-- authority and the transport (docs/adr/0145). A plane is a 'Route': a 'Group'
-- of further words, a 'Native' command linked into this executable, or an
-- 'External' executable the front door replaces itself with. Earlier
-- top-level spellings of the administration commands ('LegacyVerbs') keep
-- working from a frozen list.
--
-- 'resolve' is hand-written rather than an optparse-applicative parser
-- because the front door must hand the remaining arguments on exactly as they
-- were typed, including options before a legacy verb
-- (@shikigami --json wf list@). Acting on a 'Resolution' is
-- "Shikigami.App.Cli.FrontDoor.Run", in @shikigami-core:local-host@, because
-- @shikigami version@ starts processes (docs/adr/0125).
module Shikigami.App.Cli.FrontDoor
  ( -- * Words
    CommandWord,
    mkCommandWord,
    commandWordText,

    -- * The table
    NativeCommand,
    Route (..),
    LegacyVerbs (..),
    LegacyTarget (..),
    FrontDoor,
    mkFrontDoor,
    frontDoorName,
    frontDoorDescription,
    frontDoorRoutes,
    frontDoorLegacy,
    frontDoorHelpers,
    ExternalPart (..),
    externalParts,

    -- * Resolution
    VersionFormat (..),
    Refusal (..),
    Resolution (..),
    resolve,
    renderHelp,
    renderRefusal,
    completionsHelp,

    -- * Completion
    Richness (..),
    CompletionRequest (..),
    parseCompletionRequest,
    encodeCompletionRequest,
    CompletionResolution (..),
    resolveCompletion,
    renderCandidates,
    Dispatch (..),
    dispatch,
  )
where

import Data.Char (isAsciiLower, isDigit)
import Data.Foldable (toList)
import Data.List (sortOn)
import Data.List.NonEmpty (NonEmpty)
import Data.List.NonEmpty qualified as NonEmpty
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Shikigami.App.Cli (ExecutableName, ProgramName, extendProgramName, programNameText, reservedFrontDoorWords)
import Shikigami.App.Cli.Completions (Shell (..), parseShell, shellName)
import Text.Read (readMaybe)

-- | One word of the command tree: @[a-z][a-z0-9-]*@, at most 32 characters.
newtype CommandWord = CommandWord Text
  deriving stock (Eq, Ord, Show)

mkCommandWord :: Text -> Either Text CommandWord
mkCommandWord candidate = case Text.uncons candidate of
  Just (first, rest)
    | isAsciiLower first,
      Text.all (\character -> isAsciiLower character || isDigit character || character == '-') rest,
      Text.length candidate <= 32 ->
        Right (CommandWord candidate)
  _ -> Left ("not a command word: " <> Text.pack (show candidate))

commandWordText :: CommandWord -> Text
commandWordText (CommandWord word) = word

-- | A command linked into the front door: it receives the words typed to
-- reach it and the arguments after them.
type NativeCommand = ProgramName -> [String] -> IO ()

data Route
  = -- | A summary and the words beneath it.
    Group !Text !(NonEmpty (CommandWord, Route))
  | -- | A summary and the command.
    Native !Text !NativeCommand
  | -- | A summary, the executable, and the package that installs it.
    External !Text !ExecutableName !Text

-- | Earlier top-level spellings and where they go.
data LegacyVerbs = LegacyVerbs
  { target :: !LegacyTarget,
    verbs :: !(Set CommandWord)
  }

-- | The stock command executes the administration binary; a pack
-- distribution, whose executables may link the administration command, runs
-- it in process.
data LegacyTarget = LegacyExternal !ExecutableName | LegacyNative !NativeCommand

-- | A checked table. Build it with 'mkFrontDoor'.
data FrontDoor = FrontDoor
  { name :: !ProgramName,
    description :: !Text,
    routes :: !(NonEmpty (CommandWord, Route)),
    legacy :: !(Maybe LegacyVerbs),
    -- | Executables other processes start, reported by @version@.
    helpers :: ![ExecutableName]
  }

frontDoorName :: FrontDoor -> ProgramName
frontDoorName door = door.name

frontDoorDescription :: FrontDoor -> Text
frontDoorDescription door = door.description

frontDoorRoutes :: FrontDoor -> NonEmpty (CommandWord, Route)
frontDoorRoutes door = door.routes

frontDoorLegacy :: FrontDoor -> Maybe LegacyVerbs
frontDoorLegacy door = door.legacy

frontDoorHelpers :: FrontDoor -> [ExecutableName]
frontDoorHelpers door = door.helpers

-- | The front door's own verbs, which no plane or legacy verb may take.
ownVerbs :: Set Text
ownVerbs = Set.fromList ["version", "completions"]

-- | Refuses a table in which a word repeats at one level, a plane is not one
-- of 'reservedFrontDoorWords' or is one of the front door's own verbs, or a
-- legacy verb is reserved, so a legacy spelling can never shadow a plane.
mkFrontDoor ::
  ProgramName -> Text -> NonEmpty (CommandWord, Route) -> Maybe LegacyVerbs -> [ExecutableName] -> Either Text FrontDoor
mkFrontDoor name description routes legacy helpers = do
  checkLevel [] routes
  mapM_ checkPlane (NonEmpty.toList (NonEmpty.map fst routes))
  mapM_ checkLegacy (maybe [] (Set.toList . (.verbs)) legacy)
  pure FrontDoor {name, description, routes, legacy, helpers}
  where
    checkPlane word
      | commandWordText word `Set.member` ownVerbs = Left ("a plane may not be named after a front-door verb: " <> commandWordText word)
      | not (commandWordText word `Set.member` reservedFrontDoorWords) = Left ("a plane must be a reserved front-door word: " <> commandWordText word)
      | otherwise = Right ()
    checkLegacy word
      | commandWordText word `Set.member` reservedFrontDoorWords = Left ("a legacy verb may not be a plane or a front-door verb: " <> commandWordText word)
      | otherwise = Right ()
    checkLevel path level = do
      let words' = map fst (toList level)
      case [word | (word, later) <- zip words' (drop 1 (iterate (drop 1) words')), word `elem` later] of
        repeated : _ -> Left ("the word " <> commandWordText repeated <> " appears twice under " <> renderPath path)
        [] -> pure ()
      mapM_
        ( \(word, route) -> case route of
            Group _ children -> checkLevel (path <> [word]) children
            _ -> Right ()
        )
        (toList level)
    renderPath [] = "the root"
    renderPath path = Text.unwords (map commandWordText path)

-- | An executable the table names, for @version@ and for the message when
-- one is missing.
data ExternalPart = ExternalPart
  { -- | The words that reach it, such as @admin@ or @agent run@; @helper@
    -- for a helper.
    role :: !Text,
    executable :: !ExecutableName,
    -- | The package that installs it, when the table says.
    package :: !(Maybe Text)
  }
  deriving stock (Eq, Show)

-- | Every external route in table order, then every helper.
externalParts :: FrontDoor -> [ExternalPart]
externalParts door = concatMap (walk []) (toList door.routes) <> map helper door.helpers
  where
    walk path (word, route) = case route of
      Group _ children -> concatMap (walk (path <> [word])) (toList children)
      Native {} -> []
      External _ executable package -> [ExternalPart {role = Text.unwords (map commandWordText (path <> [word])), executable, package = Just package}]
    helper executable = ExternalPart {role = "helper", executable, package = Nothing}

data VersionFormat = VersionText | VersionJson
  deriving stock (Eq, Show)

data Refusal
  = NoCommand
  | -- | The words accepted before the unknown one, what was typed, and the
    -- known words close to it.
    UnknownCommand ![CommandWord] !Text ![CommandWord]
  | -- | @completions@ without a shell, or with one it does not know.
    NoShell !(Maybe Text)
  deriving stock (Eq, Show)

data Resolution
  = -- | The extended program name, the command and the remaining arguments.
    RunNative !ProgramName !NativeCommand ![String]
  | RunExternal !ProgramName !ExecutableName ![String]
  | ShowHelp ![CommandWord]
  | ShowVersion
  | ReportVersions !VersionFormat
  | Refuse !Refusal
  | -- | Print the completion script for a shell.
    PrintCompletions !Shell
  | -- | @completions --help@.
    ShowCompletionsHelp

-- | Read the arguments after the program name. The first rule that matches
-- decides:
--
-- 1. no arguments is 'NoCommand';
-- 2. @--help@ or @-h@ shows the root help, @--version@ the front door's version;
-- 3. a plane follows its route, consuming one word per group;
-- 4. @version@ reports every part, in JSON after @--json@;
-- 5. a legacy verb goes, with every argument, to the legacy target;
-- 6. so does an argument list that starts with any other option;
-- 7. anything else is refused with the close words.
resolve :: FrontDoor -> [String] -> Resolution
resolve door arguments = case arguments of
  [] -> Refuse NoCommand
  first : _ | first `elem` ["--help", "-h"] -> ShowHelp []
  "--version" : _ -> ShowVersion
  first : rest
    | Just (word, route) <- lookupWord first (toList door.routes) -> follow [word] route rest
  "completions" : more -> case more of
    [flag] | flag `elem` ["--help", "-h"] -> ShowCompletionsHelp
    [shell] -> either (const (Refuse (NoShell (Just (Text.pack shell))))) PrintCompletions (parseShell (Text.pack shell))
    [] -> Refuse (NoShell Nothing)
    shell : _ -> Refuse (NoShell (Just (Text.pack shell)))
  -- optparse-applicative's own script options, which installers and the
  -- contract tests call; the path after them is ignored.
  "--bash-completion-script" : _ -> PrintCompletions Bash
  "--zsh-completion-script" : _ -> PrintCompletions Zsh
  "--fish-completion-script" : _ -> PrintCompletions Fish
  ["version"] -> ReportVersions VersionText
  ["version", "--json"] -> ReportVersions VersionJson
  "version" : flag : _
    | flag `elem` ["--help", "-h"] -> ShowHelp []
    | otherwise -> Refuse (UnknownCommand [versionWord] (Text.pack flag) [])
  first : _
    | Just legacy <- door.legacy,
      Right word <- mkCommandWord (Text.pack first),
      word `Set.member` legacy.verbs ->
        legacyResolution legacy
    | Just legacy <- door.legacy,
      "-" `isPrefixOfString` first ->
        legacyResolution legacy
    | otherwise -> Refuse (UnknownCommand [] (Text.pack first) (suggest (Text.pack first) rootWords))
  where
    legacyResolution legacy = case legacy.target of
      LegacyExternal executable -> RunExternal door.name executable arguments
      LegacyNative command -> RunNative door.name command arguments
    rootWords =
      map fst (toList door.routes)
        <> [versionWord]
        <> maybe [] (Set.toList . (.verbs)) door.legacy
    follow path route rest = case route of
      Group _ children -> case rest of
        [] -> ShowHelp path
        next : _ | next `elem` ["--help", "-h"] -> ShowHelp path
        next : remaining -> case lookupWord next (toList children) of
          Just (word, child) -> follow (path <> [word]) child remaining
          Nothing -> Refuse (UnknownCommand path (Text.pack next) (suggest (Text.pack next) (map fst (toList children))))
      Native _ command -> RunNative (extended path) command rest
      External _ executable _ -> RunExternal (extended path) executable rest
    -- A route's words are command words and the name is at most four, so the
    -- extension fails only for a table deeper than any this repository builds;
    -- the unextended name is then the honest fallback.
    extended path = maybe door.name id (extendProgramName door.name (map commandWordText path))
    lookupWord typed level = case mkCommandWord (Text.pack typed) of
      Right word -> (word,) <$> lookup word level
      Left _ -> Nothing
    isPrefixOfString prefix value = take (length prefix) value == prefix

versionWord :: CommandWord
versionWord = CommandWord "version"

-- | The known words within edit distance two of what was typed, closest
-- first.
suggest :: Text -> [CommandWord] -> [CommandWord]
suggest typed known =
  map snd (sortOn fst [(distance, word) | word <- known, let distance = editDistance typed (commandWordText word), distance <= 2, distance > 0])

editDistance :: Text -> Text -> Int
editDistance left right = last (foldl row [0 .. length rightString] (Text.unpack left))
  where
    rightString = Text.unpack right
    -- One row of the Levenshtein table: the distances from one more
    -- character of the left word to every prefix of the right one.
    row previous character = case previous of
      [] -> []
      first : _ -> scanl compute (first + 1) (zip3 rightString previous (drop 1 previous))
      where
        compute fromLeft (other, diagonal, above) =
          minimum [fromLeft + 1, above + 1, diagonal + if other == character then 0 else 1]

-- | The help of the root (@[]@) or of a group. A path that names no group
-- renders the root.
renderHelp :: FrontDoor -> [CommandWord] -> Text
renderHelp door path = case groupAt path of
  Just (summary, children) ->
    Text.unlines
      ( [ "Usage: " <> program <> " COMMAND [ARGS...]",
          "",
          "  " <> summary,
          "",
          "Available commands:"
        ]
          <> concatMap entry (toList children)
          <> ["", "Available options:"]
          <> item "-h,--help" "Show this help text"
      )
  Nothing ->
    Text.unlines
      ( [ "Usage: " <> programNameText door.name <> " COMMAND [ARGS...]",
          "",
          "  " <> door.description,
          "",
          "Planes"
        ]
          <> concatMap entry (toList door.routes)
          <> ["", "This command"]
          <> item "version" "Show every installed part and its build"
          <> item "completions" "Print the Tab completion script for bash, zsh or fish"
          <> ["", "Available options:"]
          <> item "-h,--help" "Show this help text"
          <> item "--version" "Show version"
          <> legacyFooter
      )
  where
    program = Text.unwords (programNameText door.name : map commandWordText path)
    groupAt [] = Nothing
    groupAt (word : more) = descend (toList door.routes) (word : more)
    descend level (word : more) = case lookup word level of
      Just (Group summary children)
        | null more -> Just (summary, children)
        | otherwise -> descend (toList children) more
      _ -> Nothing
    descend _ [] = Nothing
    entry (word, route) = item (commandWordText word) (summaryOf route)
    legacyFooter = case door.legacy of
      Nothing -> []
      Just legacy ->
        let example = if CommandWord "validate" `Set.member` legacy.verbs then "validate" else maybe "" commandWordText (Set.lookupMin legacy.verbs)
            root = programNameText door.name
         in [ "",
              "Earlier top-level spellings of admin commands, such as '" <> root <> " " <> example <> "',",
              "are still accepted. Prefer '" <> root <> " admin " <> example <> "'."
            ]

summaryOf :: Route -> Text
summaryOf = \case
  Group summary _ -> summary
  Native summary _ -> summary
  External summary _ _ -> summary

-- | One help entry in optparse-applicative's layout: the name from column 2,
-- the description from column 27, wrapped at 80 columns.
item :: Text -> Text -> [Text]
item label description = case wrap (80 - 27) (Text.words description) of
  [] -> [indent label]
  first : rest
    | Text.length label <= 23 -> (indent label <> Text.replicate (25 - Text.length label) " " <> first) : map (Text.replicate 27 " " <>) rest
    | otherwise -> indent label : map (Text.replicate 27 " " <>) (first : rest)
  where
    indent = ("  " <>)

wrap :: Int -> [Text] -> [Text]
wrap width = go [] 0
  where
    go [] _ [] = []
    go current _ [] = [Text.unwords (reverse current)]
    go [] _ (word : more) = go [word] (Text.length word) more
    go current used (word : more)
      | used + 1 + Text.length word <= width = go (word : current) (used + 1 + Text.length word) more
      | otherwise = Text.unwords (reverse current) : go [word] (Text.length word) more

-- | The text of a refusal, for standard error.
renderRefusal :: FrontDoor -> Refusal -> Text
renderRefusal door = \case
  NoShell typed ->
    root
      <> " completions: "
      <> maybe "name a shell" (\shell -> "unknown shell '" <> shell <> "'") typed
      <> ": bash, zsh or fish.\nRun '"
      <> root
      <> " completions --help' for how to enable completion.\n"
  NoCommand ->
    root <> ": no command given; run '" <> root <> " --help' for the list\n"
  UnknownCommand path typed suggestions ->
    let program = Text.unwords (root : map commandWordText path)
        hint = case map (\word -> "'" <> commandWordText word <> "'") suggestions of
          [] -> ""
          [only] -> " Did you mean " <> only <> "?"
          several -> " Did you mean " <> Text.intercalate ", " (init several) <> " or " <> last several <> "?"
     in program
          <> ": unknown command '"
          <> typed
          <> "'."
          <> hint
          <> "\nRun '"
          <> program
          <> " --help' for the commands.\n"
  where
    root = programNameText door.name

-- | The help of @completions@: the one line that enables each shell.
completionsHelp :: FrontDoor -> Text
completionsHelp door =
  Text.unlines
    [ "Usage: " <> root <> " completions (bash | zsh | fish)",
      "",
      "  Print the Tab completion script for a shell. The script asks " <> root <> " what to",
      "  offer on every Tab, so it never needs regenerating.",
      "",
      "Enable it:",
      "  bash   source <(" <> root <> " completions bash)            in ~/.bashrc",
      "  zsh    source <(" <> root <> " completions zsh)             in ~/.zshrc, after compinit",
      "  fish   " <> root <> " completions fish | source             in config.fish"
    ]
  where
    root = programNameText door.name

-- | Whether the completion protocol asks for descriptions.
data Richness = Plain | Enriched
  deriving stock (Eq, Show)

-- | One completion request, as optparse-applicative's protocol states it.
data CompletionRequest = CompletionRequest
  { -- | The position of the word under the cursor, counting the program as 0.
    index :: !Int,
    -- | Every word of the command line, the program first.
    words :: ![String],
    richness :: !Richness,
    -- | The protocol options other than index and words, passed on unchanged.
    passthrough :: ![String]
  }
  deriving stock (Eq, Show)

-- | Read an argument list that consists only of protocol options, with an
-- index. Anything else is not a completion request.
parseCompletionRequest :: [String] -> Maybe CompletionRequest
parseCompletionRequest = go Nothing [] Plain []
  where
    go found collected richness passthrough = \case
      [] -> (\index -> CompletionRequest {index, words = reverse collected, richness, passthrough = reverse passthrough}) <$> found
      "--bash-completion-index" : value : rest -> readMaybe value >>= \index -> go (Just index) collected richness passthrough rest
      "--bash-completion-word" : word : rest -> go found (word : collected) richness passthrough rest
      "--bash-completion-enriched" : rest -> go found collected Enriched ("--bash-completion-enriched" : passthrough) rest
      option : value : rest
        | option `elem` ["--bash-completion-option-desc-length", "--bash-completion-command-desc-length"],
          Just (_ :: Int) <- readMaybe value ->
            go found collected richness (value : option : passthrough) rest
      _ -> Nothing

-- | The request in protocol form, for a plane binary.
encodeCompletionRequest :: CompletionRequest -> [String]
encodeCompletionRequest request =
  request.passthrough
    <> ["--bash-completion-index", show request.index]
    <> concatMap (\word -> ["--bash-completion-word", word]) request.words

data CompletionResolution
  = -- | The cursor is on a word the front door owns: the candidates at that
    -- level with their summaries, and what was typed of the word.
    CompleteHere ![(Text, Text)] !String
  | -- | A native route answers the rewritten request.
    CompleteNative !ProgramName !NativeCommand !CompletionRequest
  | -- | A plane binary answers the rewritten request.
    CompleteExternal !ProgramName !ExecutableName !CompletionRequest
  | CompleteNothing

-- | Walk the request along the route tree as 'resolve' walks an argument
-- list. While the cursor is on a plane or a group's child, the front door
-- answers; past a leaf, the request is rewritten for the leaf: the route's
-- words leave, its program name comes first, and the index moves with them.
-- A legacy verb or option sends the request unchanged to the legacy target;
-- legacy verbs are completed once typed but never offered.
resolveCompletion :: FrontDoor -> CompletionRequest -> CompletionResolution
resolveCompletion door request
  | request.index < 1 || request.index > length request.words = CompleteNothing
  | otherwise = at 1 [] rootCandidates (toList door.routes)
  where
    typed position = case drop position request.words of
      word : _ -> word
      [] -> ""
    rootCandidates =
      entries (toList door.routes)
        <> [ ("version", "Show every installed part and its build"),
             ("completions", "Print the Tab completion script for bash, zsh or fish"),
             ("--help", "Show this help text"),
             ("--version", "Show version")
           ]
    entries level = [(commandWordText word, summaryOf route) | (word, route) <- level]
    -- The cursor is at or beyond @position@, which holds a word of @level@.
    at position path candidates level
      | request.index == position = CompleteHere candidates (typed position)
      | otherwise =
          let word = typed position
           in case (lookupLevel word level, path) of
                (Just (commandWord, route), _) -> leaf (position + 1) (path <> [commandWord]) route
                (Nothing, [])
                  | word == "completions" && request.index == position + 1 ->
                      CompleteHere [(shellName shell, "") | shell <- [minBound .. maxBound]] (typed (position + 1))
                  | word == "version" && request.index == position + 1 ->
                      CompleteHere [("--json", "Report as one JSON object")] (typed (position + 1))
                  | Just legacy <- door.legacy,
                    isLegacy legacy word -> case legacy.target of
                      LegacyExternal executable -> CompleteExternal door.name executable request
                      LegacyNative command -> CompleteNative door.name command request
                _ -> CompleteNothing
    leaf position path route = case route of
      Group _ children -> at position path (entries (toList children)) (toList children)
      Native _ command -> CompleteNative (extendedName path) command (rewrite position path)
      External _ executable _ -> CompleteExternal (extendedName path) executable (rewrite position path)
    -- Words 1 .. position-1 were the route; the leaf sees its name, then the rest.
    rewrite position path =
      request
        { index = request.index - (position - 1),
          words = Text.unpack (programNameText (extendedName path)) : drop position request.words
        }
    extendedName path = maybe door.name id (extendProgramName door.name (map commandWordText path))
    isLegacy legacy word =
      either (const False) (`Set.member` legacy.verbs) (mkCommandWord (Text.pack word))
        || ("-" `isPrefixOfString` word && word `notElem` ["--help", "-h", "--version"])
    lookupLevel word level = case mkCommandWord (Text.pack word) of
      Right commandWord -> (commandWord,) <$> lookup commandWord level
      Left _ -> Nothing
    isPrefixOfString prefix value = take (length prefix) value == prefix

-- | The candidates that start with what was typed, one per line, with the
-- summary after a tab when the request is enriched.
renderCandidates :: Richness -> [(Text, Text)] -> String -> Text
renderCandidates richness candidates typed =
  Text.concat
    [ line <> "\n"
    | (word, summary) <- candidates,
      Text.pack typed `Text.isPrefixOf` word,
      let line = case richness of
            Enriched | not (Text.null summary) -> word <> "\t" <> summary
            _ -> word
    ]

-- | What the front door does with an argument list: answer a completion
-- request, or resolve a command. A completion request is tested first, so
-- rule 6 of 'resolve' never sees one.
data Dispatch = Complete !CompletionRequest !CompletionResolution | Resolve !Resolution

dispatch :: FrontDoor -> [String] -> Dispatch
dispatch door arguments = case parseCompletionRequest arguments of
  Just request -> Complete request (resolveCompletion door request)
  Nothing -> Resolve (resolve door arguments)
