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
import Data.List (isSuffixOf, sort)
import Data.Text qualified as Text
import Data.Text.IO qualified as TextIO
import Shikigami.Agent.Command.Routine (defaultAgentsDirectory)
import Shikigami.Agent.Command.Schema (declarationSchemaFiles, schemaNotices)
import Shikigami.Agent.Decl (AgentDecl (..), Behavior (..))
import Shikigami.Agent.Loader (loadAgentFile)
import Shikigami.Agent.Name (agentNameText)
import Shikigami.Agent.Preflight (Check (..), Problem (..), grantCheck, localRunChecks, passed, renderCheck)
import Shikigami.App.Config (AppConfig (..), ProviderSelection (..), revealSecretText)
import Shikigami.App.Config.Load (requireDatabaseUrl)
import Shikigami.Capability.Declared (cliTools, mcpRequests)
import Shikigami.Capability.Declared.Catalog (checkDeclaredTools, checkMcpRequests, defaultToolCatalogPath, loadToolCatalog, renderToolResolutionError)
import Shikigami.Capability.Declared.Local (locateCliTools)
import Shikigami.Flow (FlowDef (..))
import Shikigami.Flow.Builtin (builtinFlowRegistry)
import Shikigami.Flow.Pack (PackFlow (..), RegisteredFlow (..), flowDeclarationErrors, lookupFlow)
import Shikigami.Migrations (verifyShikigamiMigrations)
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
    agentOnly :: !Bool
  }

runDoctor :: DoctorOptions -> AppConfig -> IO ()
runDoctor options config = do
  whenAgentMissing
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
  grants <- grantChecker
  catalog <- loadToolCatalog =<< defaultToolCatalogPath
  agentChecks <- forM loaded \(path, result) -> case result of
    Left failure -> pure [Check (Text.pack path <> " loads") (Just (Problem (Text.take 300 (Text.pack (show failure))) "fix the declaration, or recreate it with: shikigami local new NAME"))]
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
      granted <- grants path decl
      let selectedChecks
            | options.agentOnly =
                [providerCheck | needsModel decl.behavior]
                  <> [Check (name <> ": flow resolves") (Just (Problem problem "use a declaration for this executable's built-in flow pack")) | problem <- flowDeclarationErrors builtinFlowRegistry decl]
            | otherwise = []
      pure (Check (name <> " loads") Nothing : selectedChecks <> [Check (name <> ": declared tools resolve") toolCheck | not (null decl.tools)] <> machine <> granted)
  let directoryCheck = Check ("agents directory " <> Text.pack agentsDirectory) (if exists then Nothing else Just (Problem "missing" "create a routine agent: shikigami local new NAME"))
      checks = [databaseCheck] <> [check | not options.agentOnly, check <- [providerCheck, directoryCheck]] <> concat agentChecks
  -- A file that names another shikigami-schema commit still loads; the
  -- notice says so and how to repin, without failing the check.
  notices <- do
    others <- concat <$> forM [decl | (_, Right decl) <- loaded] (declarationSchemaFiles config)
    approvalsPath <- maybe defaultApprovalsPath pure config.localOperatorApprovalsFile
    toolsPath <- defaultToolCatalogPath
    schemaNotices ((fst <$> loaded) <> others <> [approvalsPath, toolsPath])
  mapM_ (TextIO.putStrLn . renderCheck) checks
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
    grantChecker = case options.workspace of
      Nothing -> pure (\_ _ -> pure [])
      Just named -> do
        approvalsPath <- maybe defaultApprovalsPath pure config.localOperatorApprovalsFile
        stateDirectory <- maybe defaultStateDirectory pure config.localOperatorStateDirectory
        approvals <- loadLocalApprovals processCheckoutResolver approvalsPath
        store <- openGrantStore stateDirectory
        pure case (approvals, store) of
          (Left problem, _) -> \_ _ -> pure [Check ("approvals file " <> Text.pack approvalsPath) (Just (Problem (renderApprovalsError problem) "fix the approvals file"))]
          (_, Left problem) -> \_ _ -> pure [Check "grant store" (Just (Problem (Text.pack (show problem)) ("check the permissions of " <> Text.pack stateDirectory)))]
          (Right loadedApprovals, Right grantStore) -> \path decl -> (: []) <$> grantCheck loadedApprovals grantStore path decl (repositorySelectorText named)
