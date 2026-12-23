-- | @shikigami-local doctor@: every prerequisite of a routine agent, one line
-- per check, each failure with the command that fixes it (EP-9 M2 of
-- MasterPlan 22). @--agent@ adds a declaration outside the routine agents'
-- directory, such as a playbook campaign, and @--workspace@ also checks that
-- each declaration is granted on that repository (FRIC-100, FRIC-101).
module Shikigami.Agent.Command.Doctor
  ( DoctorOptions (..),
    runDoctor,
  )
where

import Control.Exception (SomeException, try)
import Control.Monad (forM, unless)
import Data.Aeson qualified as Aeson
import Data.List (isSuffixOf, sort)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text.Encoding
import Data.Text.IO qualified as TextIO
import Shikigami.Agent.Command.Routine (defaultAgentsDirectory)
import Shikigami.Agent.Command.Schema (declarationSchemaFiles, schemaNotices)
import Shikigami.Agent.Decl (AgentDecl (..), Behavior (..))
import Shikigami.Agent.Loader (loadAgentFile)
import Shikigami.Agent.Name (agentNameText)
import Shikigami.Agent.Payload (readPayloadArgument)
import Shikigami.Agent.Preflight (Check (..), PlaybookReadiness (..), PreflightHost (..), Problem (..), grantCheck, localRunChecks, passed, playbookRunChecks, renderCheck, renderProposal)
import Shikigami.App.Config (AppConfig (..), ProviderSelection (..), revealSecretText)
import Shikigami.App.Config.Load (requireDatabaseUrl)
import Shikigami.Capability.Declared (cliTools, mcpRequests)
import Shikigami.Capability.Declared.Catalog (checkDeclaredTools, checkMcpRequests, defaultToolCatalogPath, loadToolCatalog, renderToolResolutionError)
import Shikigami.Capability.Declared.Local (locateCliTools)
import Shikigami.Flow (FlowDef (..))
import Shikigami.Flow.Builtin (builtinFlowRegistry)
import Shikigami.Flow.Pack (PackFlow (..), RegisteredFlow (..), flowDeclarationErrors, lookupFlow)
import Shikigami.Migrations (verifyShikigamiMigrations)
import Shikigami.Playbook (pinPlaybook)
import Shikigami.RuntimePolicy (DefaultModelRequirement (..))
import Shikigami.Schema.Load (renderSchemaPinWarning)
import Shikigami.Trust.LocalOperator.Approvals (defaultApprovalsPath, loadLocalApprovals, renderApprovalsError)
import Shikigami.Trust.LocalOperator.Grant (defaultStateDirectory, openGrantStore)
import Shikigami.Trust.LocalOperator.Host (repositorySelectorText)
import Shikigami.Workspace.Local.Checkout (processCheckoutResolver)
import System.Directory (doesDirectoryExist, listDirectory)
import System.Exit (exitFailure)
import System.FilePath ((</>))

data DoctorOptions = DoctorOptions
  { -- | Declarations to check beside the routine agents.
    agents :: ![FilePath],
    -- | The repository whose grants to check: a checkout path or a Mori
    -- identity. Absent, no grant is checked.
    workspace :: !(Maybe Text.Text),
    agentOnly :: !Bool,
    -- | A payload whose repositories to check for each playbook in 'agents'.
    payload :: !(Maybe String)
  }

runDoctor :: DoctorOptions -> AppConfig -> IO ()
runDoctor options config = do
  whenAgentMissing
  campaign <- traverse readCampaignPayload options.payload
  database <- try @SomeException do
    connection <- revealSecretText <$> requireDatabaseUrl "shikigami-local doctor" config
    verifyShikigamiMigrations connection
  let databaseCheck = Check "database reachable and migrated" (either (\failure -> Just (Problem (Text.take 200 (Text.pack (show failure))) "start PostgreSQL, set PG_CONNECTION_STRING and DATABASE_URL to the same database, then run: shikigami-migrate up")) (const Nothing) database)
      providerCheck = case config.behaviorProvider of
        UseStub -> Check "model provider" (Just (Problem "behavior.provider is the stub; no model will be called" "set behavior.provider and its API key, for example --set behavior.provider=openai --set behavior.model=…"))
        _ -> Check "model provider configured" Nothing
  agentsDirectory <- defaultAgentsDirectory
  exists <- doesDirectoryExist agentsDirectory
  routine <-
    if exists && not options.agentOnly
      then fmap (agentsDirectory </>) . sort . filter (".dhall" `isSuffixOf`) <$> listDirectory agentsDirectory
      else pure []
  loaded <- forM (routine <> options.agents) \path -> (path,) <$> loadAgentFile path
  granting <- openGrants
  catalog <- loadToolCatalog =<< defaultToolCatalogPath
  outcomes <- forM loaded \(path, result) -> case result of
    Left failure -> pure ([Check (Text.pack path <> " loads") (Just (Problem (Text.take 300 (Text.pack (show failure))) "fix the declaration, or recreate it with: shikigami local new NAME"))], [])
    Right decl -> do
      let name = agentNameText decl.name
      located <- locateCliTools (cliTools decl.tools)
      let toolCheck = case (catalog, located) of
            (Left failure, _) -> Just (Problem failure "fix ~/.config/shikigami/tools.dhall")
            (_, Left failure) -> Just (Problem (renderToolResolutionError failure) "install the executable or correct the declaration's tools")
            (Right tools, Right _) -> case (checkDeclaredTools tools (cliTools decl.tools), checkMcpRequests tools (mcpRequests decl.tools)) of
              (Left failure, _) -> Just (Problem (renderToolResolutionError failure) "widen the ceiling in ~/.config/shikigami/tools.dhall or narrow the declaration")
              (_, Left failure) -> Just (Problem (renderToolResolutionError failure) "bind the server in ~/.config/shikigami/tools.dhall; shikigami local mcp SERVER lists its tools")
              _ -> Nothing
      machine <- localRunChecks decl
      (granted, proposals) <- case (campaign, decl.behavior) of
        (Just payload, Playbook {bundle}) | path `elem` options.agents -> campaignChecks granting path decl (Text.unpack bundle) payload
        _ -> (,[]) <$> grantChecks granting path decl
      let selectedChecks
            | options.agentOnly =
                [providerCheck | needsModel decl.behavior]
                  <> [Check (name <> ": flow resolves") (Just (Problem problem "use a declaration for this executable's built-in flow pack")) | problem <- flowDeclarationErrors builtinFlowRegistry decl]
            | otherwise = []
      pure (Check (name <> " loads") Nothing : selectedChecks <> [Check (name <> ": declared tools resolve") toolCheck | not (null decl.tools)] <> machine <> granted, proposals)
  let directoryCheck = Check ("agents directory " <> Text.pack agentsDirectory) (if exists then Nothing else Just (Problem "missing" "create a routine agent: shikigami local new NAME"))
      checks = [databaseCheck] <> [check | not options.agentOnly, check <- [providerCheck, directoryCheck]] <> concatMap fst outcomes
  -- A file that names another shikigami-schema commit still loads; the
  -- notice says so and how to repin, without failing the check.
  notices <- do
    others <- concat <$> forM [decl | (_, Right decl) <- loaded] (declarationSchemaFiles config)
    approvalsPath <- maybe defaultApprovalsPath pure config.localOperatorApprovalsFile
    toolsPath <- defaultToolCatalogPath
    schemaNotices ((fst <$> loaded) <> others <> [approvalsPath, toolsPath])
  mapM_ (TextIO.putStrLn . renderCheck) checks
  mapM_ (\proposal -> TextIO.putStrLn ("note  " <> renderProposal proposal)) (concatMap snd outcomes)
  mapM_ (\notice -> TextIO.putStrLn ("note  " <> renderSchemaPinWarning notice)) notices
  unless (all passed checks) exitFailure
  where
    whenAgentMissing =
      unless (not options.agentOnly || not (null options.agents)) do
        TextIO.putStrLn "FAIL  --agent-only requires at least one --agent"
        exitFailure
    needsModel = \case
      Skill {} -> True
      CoordinatingSkill {} -> True
      Flow {name} -> case lookupFlow builtinFlowRegistry name of
        Just entry -> entry.flow.definition.requiresDefaultModel /= DefaultModelOptional
        Nothing -> False
      _ -> False
    -- The operator's approvals and grants, or the check that says why not;
    -- read only when a grant is to be checked.
    openGrants
      | null options.workspace && null options.payload = pure Nothing
      | otherwise = do
          approvalsPath <- maybe defaultApprovalsPath pure config.localOperatorApprovalsFile
          stateDirectory <- maybe defaultStateDirectory pure config.localOperatorStateDirectory
          approvals <- loadLocalApprovals processCheckoutResolver approvalsPath
          store <- openGrantStore stateDirectory
          pure . Just $ case (approvals, store) of
            (Left problem, _) -> Left (Check ("approvals file " <> Text.pack approvalsPath) (Just (Problem (renderApprovalsError problem) "fix the approvals file")))
            (_, Left problem) -> Left (Check "grant store" (Just (Problem (Text.pack (show problem)) ("check the permissions of " <> Text.pack stateDirectory))))
            (Right loadedApprovals, Right grantStore) -> Right (\declaration -> PreflightHost {approvals = loadedApprovals, store = grantStore, stateDirectory, declaration})
    grantChecks granting path decl = case (granting, options.workspace) of
      (Just (Left problem), _) -> pure [problem]
      (Just (Right hostFor), Just named) -> let host = hostFor path in (: []) <$> grantCheck host.approvals host.store path decl (repositorySelectorText named)
      _ -> pure []
    -- What a run of the playbook would check, in the workspace it would use.
    campaignChecks granting path decl bundle payload = case granting of
      Just (Right hostFor) ->
        pinPlaybook bundle >>= \case
          Left problems -> pure ([Check (agentNameText decl.name <> ": playbook loads") (Just (Problem (Text.intercalate "; " problems) "correct the bundle; shikigami local playbook validate checks it"))], [])
          Right pinned -> do
            readiness <- playbookRunChecks (hostFor path) decl pinned payload (repositorySelectorText <$> options.workspace) Nothing
            let together = [Check (agentNameText decl.name <> ": all repositories granted") (Just (Problem (Text.pack (show (length readiness.missing)) <> " not granted") ("confirm them with one answer in a terminal: " <> repair))) | length readiness.missing > 1, Just repair <- [readiness.repair]]
            pure (readiness.checks <> together, foldMap (: []) readiness.proposal)
      Just (Left problem) -> pure ([problem], [])
      Nothing -> pure ([], [])
    readCampaignPayload argument =
      readPayloadArgument (Just argument) >>= \supplied -> case supplied >>= Aeson.decodeStrict . Text.Encoding.encodeUtf8 . Text.pack of
        Just payload -> pure (payload :: Aeson.Value)
        Nothing -> TextIO.putStrLn "FAIL  payload input is not valid JSON" >> exitFailure
