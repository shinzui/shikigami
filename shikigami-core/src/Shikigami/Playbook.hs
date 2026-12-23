-- | Dhall-declared playbooks (EP-4 of MasterPlan 22): the format, the checked
-- loader's rules, template rendering and the step tree.
--
-- A bundle names its main playbook and holds sibling playbooks; nesting and
-- fan-out name a sibling (@RunPlaybook@, @ForEach@) instead of embedding
-- steps, because Dhall has no recursive types. Text fields are templates:
-- @{{run.NAME}}@ reads a top-level string of the run's trigger payload and
-- @{{NAME}}@ reads a variable bound by an enclosing @ForEach@,
-- @{{steps.ID.summary}}@ and @{{steps.ID.output}}@ an earlier step of the same
-- playbook (observed, like step-sourced items), and @{{learnings}}@ the
-- learnings recorded so far. Validation
-- refuses a reference to nothing, an unknown sibling and a cycle, naming the
-- step that is wrong.
module Shikigami.Playbook
  ( Bundle (..),
    Playbook (..),
    PlaybookStep (..),
    Items (..),
    Expectation (..),
    Check (..),
    Ask (..),
    stepId,
    PlaybookError (..),
    renderPlaybookError,
    validateBundle,
    bundleRepositories,
    bundleReflects,
    payloadParameters,
    staticItems,
    bindItem,
    lookupPlaybook,
    renderTemplate,
    templateReferences,
    renderStepTree,
    loadBundle,
    loadBundlePinned,
    PinnedPlaybook (..),
    pinPlaybook,
  )
where

import Data.Aeson (FromJSON, ToJSON, Value (..))
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Char (isAlphaNum, isDigit)
import Data.Containers.ListUtils (nubOrd)
import Data.Either (partitionEithers)
import Data.Foldable (toList)
import Data.List (nub)
import Data.List qualified as List
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe, isJust)
import Data.Text (Text)
import Data.Text qualified as Text
import Dhall (FromDhall)
import Dhall qualified
import GHC.Generics (Generic)
import Numeric.Natural (Natural)
import Shikigami.Schema.Load (Loaded (..), RemoteFetch, dhallFetch, loadDeclaration, renderSchemaLoadError)
import System.Directory (doesPathExist, makeAbsolute)
import System.FilePath (makeRelative, takeDirectory, (</>))

data Bundle = Bundle
  { main :: !Text,
    playbooks :: ![Playbook]
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromDhall, ToJSON, FromJSON)

data Playbook = Playbook
  { name :: !Text,
    steps :: ![PlaybookStep]
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromDhall, ToJSON, FromJSON)

-- | Items of a @ForEach@: literal texts, a string array of the payload, or
-- an array in an earlier step's JSON output (a coding agent's last JSON
-- line, or a tool's standard output) at a JSON pointer. An array of objects
-- takes each item's key from its @key@ field and binds each string field
-- @f@ as @{{ITEM.f}}@. Items from step output are observed: they may be
-- quoted in prompts and passed as tool arguments, never name a workspace.
data Items
  = Literal ![Text]
  | FromPayload !Text
  | FromStep {step :: !Text, at :: !Text, key :: !Text}
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromDhall, ToJSON, FromJSON)

-- | What a 'Gate' requires of one earlier step of the same playbook. A
-- check that cannot be shown to hold fails ("Shikigami.Playbook.Gate"). The
-- meaning of each is fixed once shipped, because a replayed run evaluates it
-- again.
data Expectation
  = -- | The step's command exited 0.
    ExitZero
  | -- | It exited 0 and its standard output is blank.
    StdoutEmpty
  | -- | It exited 0 and neither stream holds any of these literal texts.
    OutputLacks ![Text]
  | -- | Both probes exited 0, and each line holding @marker@ (every nonblank
    -- line when it is empty) is also a line of the earlier step @baseline@.
    NoNewLines {baseline :: !Text, marker :: !Text}
  | -- | Every path a coding agent changed is one of these files or below one
    -- of these directories, which end with @/@.
    ChangesWithin ![Text]
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromDhall, ToJSON, FromJSON)

data Check = Check {label :: !Text, step :: !Text, expect :: !Expectation}
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromDhall, ToJSON, FromJSON)

-- | When a 'Gate' asks the operator.
data Ask = OnFailure | Always
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromDhall, ToJSON, FromJSON)

data PlaybookStep
  = -- | A coding agent works in @workspace@ (the run's repository when
    -- empty) and its change is committed on the run branch.
    -- @skills@ are skill directories, relative to the bundle, attached to
    -- the agent.
    CodingAgent {id :: !Text, prompt :: !Text, workspace :: !Text, deadlineMinutes :: !Natural, skills :: ![Text]}
  | -- | A declared tool of the playbook's declaration, as a durable step.
    Tool {id :: !Text, tool :: !Text, args :: ![Text], deadlineMinutes :: !Natural}
  | -- | A declared tool that reports through its exit code: any exit is a
    -- result (quoted through @{{steps.ID.output}}@ with the exit code), and
    -- only a refusal, a failure to start, a timeout or an uncertain outcome
    -- ends the run.
    Probe {id :: !Text, tool :: !Text, args :: ![Text], deadlineMinutes :: !Natural}
  | -- | A 'Tool' step that runs in @workspace@ (the run's repository when
    -- empty), in that repository's worktree of this run, under the grant the
    -- declaration holds for it.
    ToolIn {id :: !Text, tool :: !Text, args :: ![Text], deadlineMinutes :: !Natural, workspace :: !Text}
  | -- | A 'Probe' step that runs in @workspace@, as 'ToolIn' does.
    ProbeIn {id :: !Text, tool :: !Text, args :: ![Text], deadlineMinutes :: !Natural, workspace :: !Text}
  | -- | Wait for the operator (the local inbox under the local operator).
    Approval {id :: !Text, prompt :: !Text}
  | -- | Decide declared checks over earlier steps of this playbook, and ask
    -- the operator as 'Approval' does only when one fails, or always.
    Gate {id :: !Text, prompt :: !Text, checks :: ![Check], ask :: !Ask}
  | -- | Run a sibling playbook once per item, binding the item to the
    -- variable named @item@.
    ForEach {id :: !Text, items :: !Items, item :: !Text, playbook :: !Text}
  | RunPlaybook {id :: !Text, playbook :: !Text}
  | -- | A read-only coding agent reflects on the work in @workspace@ and
    -- answers with learnings (quoted to later steps through
    -- @{{learnings}}@ and kept for later runs) and an optional suggestion
    -- for the bundle, which the run proposes on a branch when it ends.
    Reflect {id :: !Text, prompt :: !Text, workspace :: !Text}
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromDhall, ToJSON, FromJSON)

stepId :: PlaybookStep -> Text
stepId = \case
  CodingAgent {id = value} -> value
  Tool {id = value} -> value
  Probe {id = value} -> value
  ToolIn {id = value} -> value
  ProbeIn {id = value} -> value
  Approval {id = value} -> value
  Gate {id = value} -> value
  ForEach {id = value} -> value
  RunPlaybook {id = value} -> value
  Reflect {id = value} -> value

data PlaybookError
  = UnknownMainPlaybook !Text
  | DuplicatePlaybook !Text
  | DuplicateStep !Text !Text
  | UnknownSubPlaybook !Text !Text !Text
  | PlaybookCycle ![Text]
  | UndefinedReference !Text !Text !Text
  | EmptyStepId !Text
  | UnknownSourceStep !Text !Text !Text
  | ObservedWorkspace !Text !Text !Text
  | -- | A workspace names a run parameter the payload does not hold.
    UnresolvedWorkspace !Text !Text !Text
  | -- | A gate that asks only on failure and has no check would never ask.
    EmptyGate !Text !Text
  | -- | A check (or a baseline) names a step that is not an earlier step of this playbook.
    UnknownCheckStep !Text !Text !Text
  | -- | The expectation cannot read that kind of step.
    CheckKindMismatch !Text !Text !Text
  | -- | A gate, and what is wrong with one of its checks.
    InvalidExpectation !Text !Text !Text
  | -- | In a bundle with a gate, a step whose key could be another step's.
    AmbiguousStepKey !Text !Text !Text
  deriving stock (Eq, Show)

renderPlaybookError :: PlaybookError -> Text
renderPlaybookError = \case
  UnknownMainPlaybook name -> "the main playbook " <> name <> " is not in the bundle"
  DuplicatePlaybook name -> "the bundle has two playbooks named " <> name
  DuplicateStep playbook step -> playbook <> "/" <> step <> ": two steps share this id"
  UnknownSubPlaybook playbook step target -> playbook <> "/" <> step <> ": no playbook named " <> target <> " in the bundle"
  PlaybookCycle path -> "playbooks run each other in a cycle: " <> Text.intercalate " -> " path
  UndefinedReference playbook step reference -> playbook <> "/" <> step <> ": {{" <> reference <> "}} names no run parameter or enclosing item"
  EmptyStepId playbook -> playbook <> ": a step has an empty id"
  UnknownSourceStep playbook step source -> playbook <> "/" <> step <> ": items come from " <> source <> ", which is not an earlier step of this playbook"
  ObservedWorkspace playbook step reference -> playbook <> "/" <> step <> ": the workspace names {{" <> reference <> "}}, which a run observes; a repository must come from the bundle or the payload"
  UnresolvedWorkspace playbook step reference -> playbook <> "/" <> step <> ": the workspace names {{" <> reference <> "}}, which the payload does not give as a string"
  EmptyGate playbook step -> playbook <> "/" <> step <> ": the gate asks only when a check fails and has no check"
  UnknownCheckStep playbook step source -> playbook <> "/" <> step <> ": a check reads " <> source <> ", which is not an earlier step of this playbook"
  CheckKindMismatch playbook step source -> playbook <> "/" <> step <> ": a check cannot read " <> source <> ": ChangesWithin reads a CodingAgent step, every other expectation a Tool, Probe, ToolIn or ProbeIn step"
  InvalidExpectation playbook step problem -> playbook <> "/" <> step <> ": " <> problem
  AmbiguousStepKey playbook step problem -> playbook <> "/" <> step <> ": " <> problem <> "; a bundle with a gate needs step ids that cannot be confused"

lookupPlaybook :: Bundle -> Text -> Maybe Playbook
lookupPlaybook Bundle {playbooks} wanted = case filter (\playbook -> playbook.name == wanted) playbooks of
  playbook : _ -> Just playbook
  [] -> Nothing

-- | Every error of the bundle, walking from the main playbook with the
-- variables each step can see.
validateBundle :: Bundle -> [PlaybookError]
validateBundle bundle@Bundle {main, playbooks} =
  [DuplicatePlaybook name | name <- nub names, length (filter (== name) names) > 1]
    <> case lookupPlaybook bundle main of
      Nothing -> [UnknownMainPlaybook main]
      Just root -> nub (walk [] [] root <> [problem | gated, problem <- ambiguousKeys bundle root])
  where
    names = (.name) <$> playbooks
    gated = reachesStep (\case Gate {} -> True; _ -> False) bundle
    -- Bindings are innermost first, as execution resolves them.
    walk path variables Playbook {name, steps} =
      let ids = stepId <$> steps
       in [EmptyStepId name | any Text.null ids]
            <> [DuplicateStep name step | step <- nub ids, length (filter (== step) ids) > 1]
            <> concat (zipWith (\earlier step -> checkStep (path <> [name]) variables name earlier step) (List.inits steps) steps)
    checkStep path variables playbookName before step =
      let earlier = stepId <$> before
       in [UndefinedReference playbookName (stepId step) reference | reference <- references step, not (defined variables reference || earlierStepReference earlier reference)]
            <> [ObservedWorkspace playbookName (stepId step) reference | Just workspace <- [stepWorkspace step], reference <- templateReferences workspace, observedReference variables reference]
            <> case step of
              ForEach {items = FromStep {step = source}}
                | source `notElem` earlier -> [UnknownSourceStep playbookName (stepId step) source]
              _ -> []
            <> case step of
              Gate {checks, ask} -> [EmptyGate playbookName (stepId step) | null checks, ask == OnFailure] <> concatMap (checkProblems playbookName (stepId step) before) checks
              ForEach {playbook = target, item = variable, items} -> into path (Binding {variable, observed = isObserved items} : variables) playbookName (stepId step) target
              RunPlaybook {playbook = target} -> into path variables playbookName (stepId step) target
              _ -> []
    isObserved = \case
      FromStep {} -> True
      _ -> False
    observedReference variables reference =
      reference == "learnings" || "steps." `Text.isPrefixOf` reference || (not ("run." `Text.isPrefixOf` reference) && maybe False (.observed) (bindingFor variables reference))
    -- steps.ID.summary or steps.ID.output of an earlier step of this playbook.
    earlierStepReference earlier reference = case Text.splitOn "." reference of
      ["steps", source, field] -> source `elem` earlier && field `elem` ["summary", "output"]
      _ -> False
    into path variables playbookName step target
      | target `elem` path = [PlaybookCycle (path <> [target])]
      | otherwise = case lookupPlaybook bundle target of
          Nothing -> [UnknownSubPlaybook playbookName step target]
          Just child -> walk path variables child
    defined variables reference =
      "run." `Text.isPrefixOf` reference
        || reference == "learnings"
        || isJust (bindingFor variables reference)
    references = \case
      CodingAgent {prompt, workspace} -> templateReferences prompt <> templateReferences workspace
      Tool {args} -> concatMap templateReferences args
      Probe {args} -> concatMap templateReferences args
      ToolIn {args, workspace} -> concatMap templateReferences args <> templateReferences workspace
      ProbeIn {args, workspace} -> concatMap templateReferences args <> templateReferences workspace
      Approval {prompt} -> templateReferences prompt
      Gate {prompt} -> templateReferences prompt
      Reflect {prompt, workspace} -> templateReferences prompt <> templateReferences workspace
      _ -> []

-- | What is wrong with one check of a gate, given the steps before it.
checkProblems :: Text -> Text -> [PlaybookStep] -> Check -> [PlaybookError]
checkProblems playbook gate before Check {label, step, expect} =
  [invalid "a check needs a one-line label" | not (oneLine label)] <> case expect of
    ExitZero -> reads' isTool step
    StdoutEmpty -> reads' isTool step
    OutputLacks needles ->
      reads' isTool step <> [invalid (named <> "OutputLacks needs at least one text, and none of them empty") | null needles || any Text.null needles]
    NoNewLines {baseline, marker} ->
      reads' isTool step
        <> reads' isTool baseline
        <> [invalid (named <> "NoNewLines compares " <> step <> " with itself") | baseline == step]
        <> [invalid (named <> "a NoNewLines marker is part of one line") | Text.any (`elem` ("\n\r" :: String)) marker]
    ChangesWithin allowed ->
      reads' (\case CodingAgent {} -> True; _ -> False) step
        <> [invalid (named <> "ChangesWithin needs at least one path") | null allowed]
        <> [invalid (named <> "\"" <> path <> "\" is not a relative path without empty, . or .. parts") | path <- allowed, not (relativePath path)]
  where
    invalid = InvalidExpectation playbook gate
    named = "check \"" <> label <> "\": "
    oneLine value = not (Text.null (Text.strip value)) && not (Text.any (`elem` ("\n\r" :: String)) value)
    reads' wanted source = case List.find (\earlier -> stepId earlier == source) before of
      Nothing -> [UnknownCheckStep playbook gate source]
      Just found -> [CheckKindMismatch playbook gate source | not (wanted found)]
    isTool = \case
      Tool {} -> True
      Probe {} -> True
      ToolIn {} -> True
      ProbeIn {} -> True
      _ -> False
    relativePath path = all (`notElem` ["", ".", ".."]) (Text.splitOn "/" (fromMaybe path (Text.stripSuffix "/" path)))

-- | Steps whose keys, or the attempt directories named after them, could be
-- one another's. A gate reads a step's result by its key, so a bundle with a
-- gate may not leave that open.
ambiguousKeys :: Bundle -> Playbook -> [PlaybookError]
ambiguousKeys bundle root =
  [AmbiguousStepKey playbook step "a step id may not contain . or :, which separate the parts of its key" | (playbook, step, _) <- reached, Text.any (`elem` (".:" :: String)) step]
    <> [AmbiguousStepKey playbook step "playbook-propose is the key of the run's own proposal" | (playbook, step, key) <- reached, key == (KeyChar <$> "playbook_propose") || key == (KeyChar <$> "playbook-propose")]
    <> [ AmbiguousStepKey playbook step ("its key could be the same as that of " <> otherPlaybook <> "/" <> other)
       | (playbook, step, key) : rest <- List.tails reached,
         (otherPlaybook, other, otherKey) <- rest,
         overlap key otherKey
       ]
  where
    reached = visit [] [] root
    visit path prefix Playbook {name, steps}
      | name `elem` path = []
      | otherwise = concatMap (stepKeys (path <> [name]) prefix name) steps
    stepKeys path prefix name step =
      let key = prefix <> attemptName (stepId step)
       in (name, stepId step, key) : case step of
            ForEach {playbook} -> into path (key <> [KeyChar '_', KeyIndex, KeyChar '_']) playbook
            RunPlaybook {playbook} -> into path (key <> [KeyChar '_']) playbook
            _ -> []
    into path prefix target = maybe [] (visit path prefix) (lookupPlaybook bundle target)
    -- As the runners name an attempt directory; a file system may ignore case.
    attemptName = fmap (\c -> KeyChar (if isAlphaNum c || c == '-' then c else '_')) . Text.unpack . Text.toCaseFold
    overlap (KeyChar a : one) (KeyChar b : two) = a == b && overlap one two
    overlap (KeyIndex : one) (KeyIndex : two) = overlap one two || overlap one (KeyIndex : two) || overlap (KeyIndex : one) two
    overlap one@(KeyIndex : rest) (KeyChar c : two) = isDigit c && (overlap rest two || overlap one two)
    overlap one two@(KeyIndex : _) = not (null one) && overlap two one
    overlap one two = null one && null two

-- | One character of a step's key, or the number of a 'ForEach' item.
data KeyPart = KeyChar !Char | KeyIndex
  deriving stock (Eq)

-- | A variable an enclosing 'ForEach' binds. An observed one may also bind any
-- @NAME.FIELD@, which only its item decides.
data Binding = Binding {variable :: !Text, observed :: !Bool}

-- | The binding a reference may resolve to, given the innermost first. An
-- observed binding that could supply the reference counts, so that a static
-- name behind it is never mistaken for the value a step will see.
bindingFor :: [Binding] -> Text -> Maybe Binding
bindingFor bindings reference = List.find binds bindings
  where
    binds binding = binding.variable == reference || (binding.observed && (binding.variable <> ".") `Text.isPrefixOf` reference)

-- | The workspace template of a step that can work in another repository.
stepWorkspace :: PlaybookStep -> Maybe Text
stepWorkspace = \case
  CodingAgent {workspace} -> Just workspace
  Reflect {workspace} -> Just workspace
  ToolIn {workspace} -> Just workspace
  ProbeIn {workspace} -> Just workspace
  _ -> Nothing

-- | The top-level string fields of the payload: the run parameters.
payloadParameters :: Value -> Map Text Text
payloadParameters = \case
  Object fields -> Map.fromList [(Key.toText name, value) | (name, String value) <- KeyMap.toList fields]
  _ -> Map.empty

-- | The items a 'ForEach' runs over when the bundle and the payload decide
-- them; 'Nothing' for items an earlier step's output decides.
staticItems :: Value -> Items -> Maybe [Text]
staticItems payload = \case
  Literal values -> Just values
  FromPayload field -> Just case payload of
    Object fields | Just (Array values) <- KeyMap.lookup (Key.fromText field) fields -> [value | String value <- toList values]
    _ -> []
  FromStep {} -> Nothing

-- | An item's variables over those of the enclosing steps.
bindItem :: Map Text Text -> Map Text Text -> Map Text Text
bindItem = Map.union

-- | Every repository a run of this bundle with this payload can name in a
-- step's workspace, in first-use order, without duplicates. The run's own
-- repository (an empty workspace) is not included. A step under a 'ForEach'
-- over step output is visited once: validation guarantees that its
-- workspace cannot name the observed item.
bundleRepositories :: Bundle -> Value -> Either [PlaybookError] [Text]
bundleRepositories bundle payload = case validateBundle bundle of
  problems@(_ : _) -> Left problems
  [] -> case partitionEithers (maybe [] (visit Map.empty) (lookupPlaybook bundle bundle.main)) of
    ([], targets) -> Right (nubOrd (filter (not . Text.null) targets))
    (problems, _) -> Left (nub problems)
  where
    parameters = payloadParameters payload
    visit variables playbook = concatMap (step variables playbook.name) playbook.steps
    step variables playbookName current = case current of
      ForEach {items, item, playbook} -> case staticItems payload items of
        Just values -> concat [into (bindItem (Map.singleton item value) variables) playbook | value <- values]
        Nothing -> into (Map.filterWithKey (\name _ -> name /= item && not ((item <> ".") `Text.isPrefixOf` name)) variables) playbook
      RunPlaybook {playbook} -> into variables playbook
      _ -> maybe [] (pure . target variables playbookName (stepId current)) (stepWorkspace current)
    into variables name = maybe [] (visit variables) (lookupPlaybook bundle name)
    target variables playbookName name workspace =
      case [reference | reference <- templateReferences workspace, not (resolves variables reference)] of
        reference : _ -> Left (UnresolvedWorkspace playbookName name reference)
        [] -> Right (renderTemplate parameters variables workspace)
    resolves variables reference = maybe (Map.member reference variables) (`Map.member` parameters) (Text.stripPrefix "run." reference)

-- | Whether any step of the bundle, reachable from its main playbook, is a 'Reflect'.
bundleReflects :: Bundle -> Bool
bundleReflects = reachesStep \case
  Reflect {} -> True
  _ -> False

-- | Whether the main playbook reaches a step like this.
reachesStep :: (PlaybookStep -> Bool) -> Bundle -> Bool
reachesStep wanted bundle = go [] [bundle.main]
  where
    go _ [] = False
    go seen (name : rest)
      | name `elem` seen = go seen rest
      | otherwise =
          let steps = maybe [] (.steps) (lookupPlaybook bundle name)
           in any wanted steps || go (name : seen) (concatMap children steps <> rest)
    children = \case
      ForEach {playbook} -> [playbook]
      RunPlaybook {playbook} -> [playbook]
      _ -> []

-- | The names inside @{{…}}@.
templateReferences :: Text -> [Text]
templateReferences template = case Text.breakOn "{{" template of
  (_, rest) | Text.null rest -> []
  (_, rest) ->
    let (reference, after) = Text.breakOn "}}" (Text.drop 2 rest)
     in Text.strip reference : templateReferences (Text.drop 2 after)

-- | Replace each @{{run.NAME}}@ and @{{NAME}}@; an unknown name is left as is
-- (validation refused it already).
renderTemplate :: Map Text Text -> Map Text Text -> Text -> Text
renderTemplate parameters variables template = case Text.breakOn "{{" template of
  (before, rest) | Text.null rest -> before
  (before, rest) ->
    let (reference, after) = Text.breakOn "}}" (Text.drop 2 rest)
        key = Text.strip reference
        value = case Text.stripPrefix "run." key of
          Just parameter -> Map.lookup parameter parameters
          Nothing -> Map.lookup key variables
     in before <> maybe ("{{" <> reference <> "}}") id value <> renderTemplate parameters variables (Text.drop 2 after)

-- | The step tree, one line per step, nested playbooks indented.
renderStepTree :: Bundle -> [Text]
renderStepTree bundle@Bundle {main} = maybe [] (go 0 []) (lookupPlaybook bundle main)
  where
    go depth path Playbook {name, steps} =
      (indent depth <> "playbook " <> name) : concatMap (stepLine (depth + 1) (path <> [name])) steps
    stepLine depth path step =
      let line = indent depth <> stepId step <> "  " <> describe step
          nested target = if target `elem` path then [] else maybe [] (go (depth + 1) path) (lookupPlaybook bundle target)
       in line : case step of
            ForEach {playbook = target} -> nested target
            RunPlaybook {playbook = target} -> nested target
            _ -> []
    describe = \case
      CodingAgent {deadlineMinutes, workspace} -> "coding agent, " <> Text.pack (show deadlineMinutes) <> " min" <> (if Text.null workspace then "" else " in " <> workspace)
      Tool {tool, args} -> "tool " <> tool <> " " <> Text.unwords args
      Probe {tool, args} -> "probe " <> tool <> " " <> Text.unwords args
      ToolIn {tool, args, workspace} -> "tool " <> tool <> " " <> Text.unwords args <> inWorkspace workspace
      ProbeIn {tool, args, workspace} -> "probe " <> tool <> " " <> Text.unwords args <> inWorkspace workspace
      Approval {} -> "approval"
      Gate {checks, ask} -> "gate, " <> (case ask of OnFailure -> "asks on failure"; Always -> "always asks") <> ": " <> Text.pack (show (length checks)) <> (if length checks == 1 then " check" else " checks")
      ForEach {items, item, playbook} -> "for each " <> item <> " in " <> itemsText items <> " run " <> playbook
      RunPlaybook {playbook} -> "run " <> playbook
      Reflect {workspace} -> "reflect" <> (if Text.null workspace then "" else " in " <> workspace)
    itemsText = \case
      Literal values -> "[" <> Text.intercalate ", " values <> "]"
      FromPayload field -> "run." <> field
      FromStep {step, at} -> step <> " output" <> (if Text.null at then "" else " at " <> at)
    indent depth = Text.replicate (2 * depth) " "
    inWorkspace workspace = if Text.null workspace then "" else " in " <> workspace

-- | Load and check a bundle file: a Dhall error, or every validation error.
loadBundle :: FilePath -> IO (Either [Text] Bundle)
loadBundle path = fmap (.value) <$> loadBundlePinned dhallFetch path

-- | 'loadBundle' with the fetch for other remote imports, returning the
-- shikigami-schema pins the bundle's files named.
loadBundlePinned :: RemoteFetch -> FilePath -> IO (Either [Text] (Loaded Bundle))
loadBundlePinned fetch path = do
  loaded <- loadDeclaration fetch Dhall.auto path
  pure case loaded of
    Left failure -> Left ["the playbook " <> Text.pack path <> " does not load: " <> renderSchemaLoadError failure]
    Right Loaded {value, pins} -> case validateBundle value of
      [] -> Right Loaded {value, pins}
      problems -> Left (renderPlaybookError <$> problems)

-- | A checked bundle as a run pins it: the bundle, its file, and the Git
-- repository that holds the file (where a suggestion is proposed).
data PinnedPlaybook = PinnedPlaybook
  { bundle :: !Bundle,
    file :: !FilePath,
    repository :: !(Maybe FilePath),
    -- | The file relative to 'repository'.
    relative :: !FilePath
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

pinPlaybook :: FilePath -> IO (Either [Text] PinnedPlaybook)
pinPlaybook path = do
  file <- makeAbsolute path
  loaded <- loadBundle file
  case loaded of
    Left problems -> pure (Left problems)
    Right bundle -> do
      repository <- enclosingRepository (takeDirectory file)
      pure (Right PinnedPlaybook {bundle, file, repository, relative = maybe file (`makeRelative` file) repository})
  where
    enclosingRepository directory = do
      found <- doesPathExist (directory </> ".git")
      if found
        then pure (Just directory)
        else
          let parent = takeDirectory directory
           in if parent == directory then pure Nothing else enclosingRepository parent
