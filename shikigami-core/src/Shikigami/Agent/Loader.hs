module Shikigami.Agent.Loader
  ( LoadError (..),
    AgentLoadEntry (..),
    AgentLoadReport (..),
    loadAgent,
    loadAgentFile,
    loadAgentPinned,
    loadAgentFilePinned,
    loadAgentsReport,
    loadAgentsLoud,
    loadedAgents,
    enabledAgentsFromReport,
  )
where

import Control.Exception (IOException, try)
import Data.Aeson ((.=))
import Data.Aeson qualified as Aeson
import Data.Foldable (traverse_)
import Data.List (isSuffixOf, sort)
import Data.Text qualified as Text
import Dhall (auto)
import Shikigami.Agent.Decl (AgentDecl (..), Behavior (..))
import Shikigami.Agent.DeclarationValue
import Shikigami.Capability.Overlay (capabilityIdText)
import Shikigami.Execution.Transcript (validValidationRules)
import Shikigami.Log qualified as Log
import Shikigami.Prelude hiding ((.=))
import Shikigami.Repository.Evidence (validPolicyKey)
import Shikigami.RuntimePolicy
import Shikigami.Schema.Load (Loaded (..), RemoteFetch, SchemaPinWarning (..), dhallFetch, loadDeclaration, renderSchemaLoadError, schemaPinWarnings)
import Shikigami.Schema.TrustRoot (schemaCommitText)
import System.Directory (canonicalizePath, listDirectory)
import System.Exit (exitFailure)
import System.FilePath (isRelative, normalise, takeDirectory, (</>))

-- | A typed loader error. The Text carries Dhall's own (already very precise)
-- type-error / parse-error message.
newtype LoadError = LoadError Text
  deriving stock (Eq, Show)

data AgentLoadEntry
  = AgentLoaded {path :: !FilePath, declaration :: !AgentDecl}
  | AgentLoadFailed {path :: !FilePath, error :: !LoadError}
  deriving stock (Eq, Show)

newtype AgentLoadReport = AgentLoadReport {entries :: [AgentLoadEntry]}
  deriving stock (Eq, Show)

-- | Parse and type-check a Dhall agent manifest into an AgentDecl. Returns Left
-- with a typed error if the file does not exist, fails to parse, or does not
-- type-check against the AgentDecl shape. A shikigami-schema import is
-- answered from the embedded schema ("Shikigami.Schema.Load").
loadAgent :: FilePath -> IO (Either LoadError AgentDecl)
loadAgent path = fmap (.value) <$> loadAgentPinned dhallFetch path

-- | 'loadAgent' with the fetch for other remote imports, returning the
-- shikigami-schema pins the declaration's files named.
loadAgentPinned :: RemoteFetch -> FilePath -> IO (Either LoadError (Loaded AgentDecl))
loadAgentPinned fetch path = do
  result <- loadDeclaration fetch auto path
  pure $ case result of
    Left err -> Left (LoadError (renderSchemaLoadError err))
    Right Loaded {value, pins} -> (\decl -> Loaded {value = decl, pins}) <$> checked value
  where
    checked decl | Just names <- decl.validatedCommit = case decl.behavior of
      Skill {} | validValidationRules names && all (\key -> key `elem` map capabilityIdText decl.capabilityOverlays) ["workspace.exec", "workspace.git"] && isNothing decl.repositoryEvidence -> Right decl
      _ -> Left (LoadError "validatedCommit requires a Skill, workspace.exec and workspace.git, and distinct validation rules")
    checked decl = case decl.repositoryEvidence of
      Just key -> case decl.behavior of
        Flow {} | validPolicyKey key -> Right decl
        _ -> Left (LoadError "repositoryEvidence requires a Flow and a valid policy key")
      Nothing -> Right (anchorBundle decl)
    -- A playbook bundle named relative to the declaration is found beside it,
    -- wherever the run is started (EP-4).
    anchorBundle decl@AgentDecl {behavior = Playbook {bundle, provider, access, model, effort}}
      | isRelative (Text.unpack bundle) = decl {behavior = Playbook {bundle = Text.pack (normalise (takeDirectory path </> Text.unpack bundle)), provider, access, model, effort}}
    anchorBundle decl = decl

-- | 'loadAgent' from the file's canonical path. A playbook bundle is anchored
-- beside the declaration, and the anchored path is part of the declaration's
-- journal JSON and so of its local-operator grant digest; loading the
-- canonical path makes one file one declaration however its path was typed
-- (@agents/x.dhall@, @./agents/x.dhall@ or an absolute path). Every command
-- and worker loads through this; 'loadAgent' keeps the path as given, which
-- the API baseline's repository-relative corpus relies on.
loadAgentFile :: FilePath -> IO (Either LoadError AgentDecl)
loadAgentFile path = fmap (.value) <$> loadAgentFilePinned dhallFetch path

-- | 'loadAgentFile' with the fetch for other remote imports, returning the
-- pins. @shikigami-local run@, @up@ and @doctor@ read their schema notices
-- from it.
loadAgentFilePinned :: RemoteFetch -> FilePath -> IO (Either LoadError (Loaded AgentDecl))
loadAgentFilePinned fetch path = do
  canonical <- try @IOException (canonicalizePath path)
  loadAgentPinned fetch (either (const path) id canonical)

-- | Load every manifest once, preserving both successes and failures in
-- filename order so callers can inspect, report, or persist the complete view.
loadAgentsReport :: FilePath -> IO AgentLoadReport
loadAgentsReport dir = fst <$> loadAgentsReportPinned dir

-- | 'loadAgentsReport', with the notice for every loaded file that names
-- another shikigami-schema commit than the embedded one.
loadAgentsReportPinned :: FilePath -> IO (AgentLoadReport, [SchemaPinWarning])
loadAgentsReportPinned dir = do
  names <- listDirectory dir
  let paths = [dir </> name | name <- sort names, ".dhall" `isSuffixOf` name]
  loaded <-
    traverse
      ( \path ->
          loadAgentFilePinned dhallFetch path <&> \case
            Left err -> (AgentLoadFailed {path, error = err}, [])
            Right Loaded {value, pins} -> (AgentLoaded {path, declaration = value}, schemaPinWarnings pins)
      )
      paths
  pure (AgentLoadReport (fst <$> loaded), concatMap snd loaded)

-- | Report every failed manifest and a summary, then optionally refuse to start.
--
-- Every failure is reported /before/ the refusal, so an operator running a
-- strict process sees all of them in one go rather than fixing one manifest per
-- restart. The default is lenient (@agents.strict = false@) so that upgrading
-- does not turn a deployment that has been tolerating a broken manifest into a
-- failed deploy without an explicit configuration change.
--
-- The logger is a parameter rather than a bare @stderr@ write because these are
-- lines a long-running process emits, and plan 28's rule is that every one of
-- those is a single JSON object an operator can filter with @jq@.
loadAgentsLoud :: Log.Logger -> FilePath -> ManifestStrictness -> (AgentLoadReport -> IO ()) -> IO AgentLoadReport
loadAgentsLoud logger dir strictMode afterReport = do
  (report@AgentLoadReport {entries}, warnings) <- loadAgentsReportPinned dir
  traverse_ reportFailure entries
  traverse_ reportPin warnings
  let loadedCount = length [() | AgentLoaded {} <- entries]
      failedCount = length entries - loadedCount
      summary =
        [ "directory" .= dir,
          "loaded" .= loadedCount,
          "total" .= length entries,
          "failed" .= failedCount
        ]
  if failedCount > 0
    then Log.logError logger "agents.manifest.loaded" summary
    else Log.logInfo logger "agents.manifest.loaded" summary
  -- Persistence and other whole-report effects belong here: after every entry
  -- has been logged, but before strict mode can terminate the process. The
  -- callback receives the same report callers later select from, so no second
  -- directory traversal can observe a different set of files.
  afterReport report
  when (manifestsStrict strictMode && failedCount > 0) do
    Log.logError
      logger
      "agents.manifest.strict_refused"
      ["directory" .= dir, "failed" .= failedCount]
    exitFailure
  pure report
  where
    reportPin SchemaPinWarning {file, pinned, embedded} =
      Log.logWarn
        logger
        "agents.manifest.schema_pin"
        ["path" .= file, "pinned" .= schemaCommitText pinned, "embedded" .= schemaCommitText embedded]
    reportFailure = \case
      AgentLoaded {} -> pure ()
      AgentLoadFailed {path, error = LoadError message} ->
        Log.logError
          logger
          "agents.manifest.load_failed"
          ["path" .= path, "error" .= message]

loadedAgents :: AgentLoadReport -> [AgentDecl]
loadedAgents AgentLoadReport {entries} =
  [declaration | AgentLoaded {declaration} <- entries]

-- | Select runnable declarations while retaining single-file load behavior for
-- validation and operator commands. Every explicit disable is visible.
enabledAgentsFromReport :: Log.Logger -> AgentLoadReport -> IO [AgentDecl]
enabledAgentsFromReport logger AgentLoadReport {entries} = do
  traverse_ reportDisabled entries
  pure
    [ declaration
    | AgentLoaded {declaration = declaration@AgentDecl {enabled = AgentEnabled}} <- entries
    ]
  where
    reportDisabled = \case
      AgentLoaded {path, declaration = AgentDecl {name, enabled = AgentDisabled}} ->
        Log.logInfo
          logger
          "agents.manifest.disabled"
          ["agent" .= name, "path" .= path]
      _ -> pure ()
