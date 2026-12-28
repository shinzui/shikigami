{-# LANGUAGE DataKinds #-}
{-# LANGUAGE ViewPatterns #-}

-- | The trust-tier composition of the two light commands.
--
-- Under @contained@ and @multi-tenant@ each light command keeps what it does
-- today: the deny-all authority, the observation-only @workspace.read@
-- runtime and no workspace host. Under @local-operator@ the operator is the
-- authority: 'lightComposition' loads the approvals file, selects the
-- repository, resolves the declaration's grant (asking once in a terminal)
-- and installs the local authority over the action record (ADR-124).
module Shikigami.Agent.Trust
  ( WorkspaceArgument (..),
    parseWorkspaceArgument,
    workspaceSelector,
    workspaceArgumentText,
    lightComposition,
    LightSites (..),
    noLightSites,
    terminalInteraction,
    withGrantHint,
    compatibilityPrincipal,
  )
where

import Control.Exception (IOException, try)
import Data.Bifunctor (first)
import Data.Functor ((<&>))
import Data.IORef (atomicModifyIORef', newIORef, readIORef)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Maybe (isJust)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.IO qualified as TextIO
import Shikigami.Agent.Capability.OneOff (oneOffCapabilityRuntime, renderOneOffCapabilityError)
import Shikigami.Agent.Capability.Workspace (renderWorkspaceError, resolveWorkspaceScope, workspaceReadDescriptor, workspaceReadProvider)
import Shikigami.Agent.Decl (AgentDecl (..), Behavior (..), codingAgentAccessOf, requestedOverlays)
import Shikigami.Agent.DeclarationValue (declarationCoordinateText)
import Shikigami.Agent.Name (agentNameText)
import Shikigami.App (AppEnv)
import Shikigami.App.Config (AppConfig (..))
import Shikigami.Authority
import Shikigami.Capability.Catalog (CapabilityResolutionError (..), ResolutionSubject, mkCapabilityCatalog)
import Shikigami.Capability.Declared (cliTools, mcpRequests)
import Shikigami.Capability.Declared.Catalog (ToolResolutionError (..), checkDeclaredTools, checkMcpRequests, defaultToolCatalogPath, loadToolCatalog, renderToolResolutionError, stdioMcpOnly)
import Shikigami.Capability.Declared.Local (CliToolHost (..), LocatedCliTool (..), cliToolProvider, locateCliTools)
import Shikigami.Capability.Mcp (McpServerBinding (..), McpToolRequest (..))
import Shikigami.Capability.Mcp.Local (mcpToolProvider)
import Shikigami.Capability.Mcp.Provider (McpHost (..))
import Shikigami.Capability.Mcp.Remote (RemoteMcpHost (..), environmentCredentials, remoteMcpToolProvider)
import Shikigami.Capability.Overlay (CapabilityDescriptor (..), capabilityIdText)
import Shikigami.Capability.Provider (CapabilityProvider (..), CapabilityRuntime (..), installDurableAdapters, mkCapabilityProviderRegistry)
import Shikigami.CodingAgent.Local (LocalCodingAgentConfig (..), localCodingAgentRunner)
import Shikigami.CodingAgent.Types (FailureReason (Misconfigured, MissingGrant, TierRefused, WorkspaceUnavailable))
import Shikigami.CodingAgent.Workflow (CodingAgentStepInput (..), fixedCodingAgentRunner, refusingCodingAgentRunner)
import Shikigami.DeclaredTool.Local (localDeclaredToolRunner)
import Shikigami.DeclaredTool.Workflow (DeclaredToolStepInput (..), noDeclaredTools)
import Shikigami.Output (DefaultOutput (..), OutputRegistry, mkOutputRegistry, renderOutputLoadError, validateOutputs)
import Shikigami.Output.Local (defaultLocalReport, localReportAdapter)
import Shikigami.Record (ActionRecord (..))
import Shikigami.Trust.LocalOperator.Approvals
import Shikigami.Trust.LocalOperator.Grant
import Shikigami.Trust.LocalOperator.Host (codingAgentLauncher, compatibilityPrincipal, gateExecutable, grantFailure, localRunAuthority, nothingGranted, openLocalRun, recordGrantIn, repositorySelectorText)
import Shikigami.Trust.Runtime
import Shikigami.Trust.Tier
import Shikigami.Workflow.Identity (checkWorkflowId)
import Shikigami.Workspace.Admission (WorkspaceHost (..))
import Shikigami.Workspace.Launch (worktreeRootPath)
import Shikigami.Workspace.Local.Adapters (LocalWorkspace (..), localWorkspaceAdapters, localWorkspaceDescriptors, localWorkspaceHost)
import Shikigami.Workspace.Local.Checkout (processCheckoutResolver)
import Shikigami.Workspace.Local.Launcher (hostProcessLauncher)
import Shikigami.Workspace.Local.Worktree (RunWorktree (..), releaseRunWorktree)
import Shikigami.Workspace.Site
import System.FilePath ((</>))
import System.IO (hFlush, hIsTerminalDevice, stdin, stdout)
import System.IO.Error (isEOFError)

-- | How @--workspace@ names a repository: a @mori://@ identity or a path.
data WorkspaceArgument
  = WorkspacePath !FilePath
  | WorkspaceRepository !Text
  deriving stock (Eq, Show)

parseWorkspaceArgument :: String -> WorkspaceArgument
parseWorkspaceArgument raw
  | "mori://" `Text.isPrefixOf` Text.pack raw = WorkspaceRepository (Text.pack raw)
  | otherwise = WorkspacePath raw

workspaceSelector :: WorkspaceArgument -> RepositorySelector
workspaceSelector = repositorySelectorText . workspaceArgumentText

-- | How a run journals the repository it was given.
workspaceArgumentText :: WorkspaceArgument -> Text
workspaceArgumentText = \case
  WorkspacePath path -> Text.pack path
  WorkspaceRepository identity -> identity

-- | Ask on the terminal only when standard input and output are both
-- terminals and the caller did not pass @--no-confirm@.
terminalInteraction :: Bool -> IO Interaction
terminalInteraction noConfirm = do
  input <- hIsTerminalDevice stdin
  output <- hIsTerminalDevice stdout
  pure
    if noConfirm || not (input && output)
      then Unattended
      else Interactive \request -> do
        TextIO.putStr request
        TextIO.putStr "Grant this declaration? [y/N] "
        hFlush stdout
        -- End of input is a refusal, never a crash and never a yes.
        answer <- try TextIO.getLine
        pure case answer of
          Right line -> Text.toLower (Text.strip line) `elem` ["y", "yes"]
          Left (problem :: IOException) | isEOFError problem -> False
          Left _ -> False

-- | Add a line under the request a run shows, naming the command that
-- confirms the same grant under another placement or without a run
-- (FRIC-102, FRIC-103).
withGrantHint :: Text -> Interaction -> Interaction
withGrantHint hint = \case
  Interactive ask -> Interactive (\request -> ask (request <> hint <> "\n"))
  Unattended -> Unattended

-- | The composition of one light command invocation.
-- | @organization@ is the output registry of the non-local tiers: the
-- adapters a contained run enqueues its outputs through. Under the local
-- operator the only output is a local report. @organizationAuthority@ decides
-- a non-local run's actions: the authority @authorization.actions.mode@
-- selects among the composed packs' (the Kikan-En authority under the Kikan
-- distribution, plan 135 M6), or the deny-all one when it is @disabled@.
lightComposition :: AppConfig -> LightSites -> OutputRegistry -> Authority -> Interaction -> ActionRecord -> TierComposition
lightComposition config sites organization organizationAuthority interaction record =
  TierComposition {tier = config.trustTier, resolve}
  where
    tierLabel = trustTierLabel config.trustTier
    -- The local operator's reports go under the tier's state directory; a
    -- declaration with no outputs gets a Markdown report (EP-8 M2).
    localOutputs stateDirectory = either (error . Text.unpack) id (mkOutputRegistry [localReportAdapter (stateDirectory </> "reports")] (DefaultOutput defaultLocalReport))
    resolve subject@RunSubject {agent = decl, run, repository, site} = case config.trustTier of
      -- A declaration naming an output kind this composition does not
      -- register is refused before the run (EP-8 M2).
      LocalOperator
        | Left problems <- validateOutputs (localOutputs "/") decl.outputs -> pure (Left (CompositionFailed (Text.intercalate "; " (renderOutputLoadError <$> foldr (:) [] problems))))
        | otherwise -> resolveLocal subject
      _
        | not (isCentralSite site) -> pure (Left (CompositionFailed ("a workspace on site " <> workspaceSiteText site <> " needs trust.tier=local-operator")))
      _
        | Left problems <- validateOutputs organization decl.outputs -> pure (Left (CompositionFailed (Text.intercalate "; " (renderOutputLoadError <$> foldr (:) [] problems))))
      _ | not (null decl.tools) -> pure (Left (CompositionFailed (renderToolResolutionError (ToolsUnsupportedForTier (trustTierText config.trustTier)))))
      _ -> do
        workspace <- sequence <$> traverse (selectRepository processCheckoutResolver emptyApprovals) repository
        case workspace of
          Left problem -> pure (Left (RepositoryUnavailable problem))
          Right selected ->
            oneOffCapabilityRuntime ((.source) <$> selected) decl >>= \case
              Left problem -> pure (Left (CompositionFailed (renderOneOffCapabilityError problem)))
              Right capabilities ->
                pure
                  ( Right
                      TierRuntime
                        { tier = config.trustTier,
                          authority = scopeToRun run decl.name (recorded record tierLabel organizationAuthority),
                          record,
                          capabilities,
                          workspace = Nothing,
                          grant = Nothing,
                          codingAgents = fixedCodingAgentRunner (refusingCodingAgentRunner containedCodingAgents),
                          outputs = organization,
                          declaredTools = noDeclaredTools,
                          release = pure ()
                        }
                  )

    resolveLocal RunSubject {agent = decl, principal, run, repository, site}
      -- A workspace on another site runs only the kernel's workspace tools:
      -- refused before anything is asked or resolved (plan 122).
      | not (isCentralSite site), not (null decl.tools) = pure (Left (CompositionFailed (renderSiteRefusal DeclaredToolsOffCentralSite)))
      | not (isCentralSite site), isCodingAgent decl = pure (Left (CompositionFailed (renderSiteRefusal CodingAgentOffCentralSite)))
      -- Checked before the operator is asked: capability overlays (declared
      -- tools among them) are resolved for an identity (FRIC-77).
      | not (null (requestedOverlays decl)),
        Nothing <- decl.identity =
          pure (Left (CompositionFailed (agentNameText decl.name <> " requests capabilities (" <> Text.intercalate ", " (capabilityIdText <$> requestedOverlays decl) <> ") but declares no identity; add identity = Some { principal = \"principal_<name>\" }")))
      | null (requestedOverlays decl) && null decl.tools && not (isCodingAgent decl) =
          -- Nothing to grant: no repository is opened and every action is
          -- outside the (empty) grant.
          do
            stateDirectory <- maybe defaultStateDirectory pure config.localOperatorStateDirectory
            oneOffCapabilityRuntime Nothing decl >>= \case
              Left problem -> pure (Left (CompositionFailed (renderOneOffCapabilityError problem)))
              Right capabilities ->
                pure (Right TierRuntime {tier = LocalOperator, authority = scopeToRun run decl.name (recorded record tierLabel nothingGranted), record, capabilities, workspace = Nothing, grant = Nothing, codingAgents = fixedCodingAgentRunner (refusingCodingAgentRunner containedCodingAgents), declaredTools = noDeclaredTools, outputs = localOutputs stateDirectory, release = pure ()})
      | otherwise =
          prepareDeclaredTools decl >>= \case
            Left problem -> pure (Left (CompositionFailed (renderToolResolutionError problem)))
            Right prepared -> resolveGranted prepared RunSubject {agent = decl, principal, run, repository, site}

    resolveGranted (located, servers) RunSubject {agent = decl, principal, run, repository, site} = do
      approvalsPath <- maybe defaultApprovalsPath pure config.localOperatorApprovalsFile
      stateDirectory <- maybe defaultStateDirectory pure config.localOperatorStateDirectory
      loaded <- loadLocalApprovals processCheckoutResolver approvalsPath
      case loaded of
        Left problem -> pure (Left (RepositoryUnavailable problem))
        Right approvals -> do
          selected <- selectRepository processCheckoutResolver approvals (maybe (SelectByPath ".") id repository)
          store <- openGrantStore stateDirectory
          case (selected, store) of
            (Left problem, _) -> pure (Left (RepositoryUnavailable problem))
            (_, Left problem) -> pure (Left (CompositionFailed (Text.pack (show problem))))
            (Right repo, Right grants) ->
              resolveGrant interaction approvals grants (recordGrantIn record principal run decl.name) site decl repo >>= \case
                Left refusal -> pure (Left (NoGrant refusal))
                Right grant | not (isCentralSite site) -> siteRuntime stateDirectory decl principal run grant repo site
                Right grant -> do
                  let runAuthority = localRunAuthority record decl run grant
                      done capabilities workspace runner steps release = Right TierRuntime {tier = LocalOperator, authority = runAuthority, record, capabilities, workspace, grant = Just grant, codingAgents = runner, declaredTools = steps, outputs = localOutputs stateDirectory, release}
                      toolsIn root =
                        (cliToolProvider CliToolHost {record, tier = tierLabel, agent = decl.name, root, launcher = hostProcessLauncher, host = "skill"} <$> located)
                          <> [mcpProvider root binding request | (binding, request) <- servers]
                      -- Every MCP server is asked through this run's authority
                      -- before every transmission (plans 142 and 143).
                      mcpProvider root binding request = case binding of
                        StdioServer stdio -> mcpToolProvider McpHost {record, tier = tierLabel, agent = decl.name, authority = runAuthority} root stdio request.tools
                        RemoteServer remote -> remoteMcpToolProvider RemoteMcpHost {record, tier = tierLabel, agent = decl.name, authority = runAuthority, resolver = environmentCredentials} remote request.tools
                  if not (requestsMutation decl || isCodingAgent decl || runsToolSteps decl)
                    then
                      if null located && null servers
                        then
                          oneOffCapabilityRuntime (Just repo.source) decl <&> \case
                            Left problem -> Left (CompositionFailed (renderOneOffCapabilityError problem))
                            Right capabilities -> done capabilities Nothing (fixedCodingAgentRunner (refusingCodingAgentRunner containedCodingAgents)) noDeclaredTools (pure ())
                        else
                          readToolsRuntime repo.source (toolsIn repo.source) <&> \case
                            Left problem -> Left (CompositionFailed problem)
                            Right capabilities -> done capabilities Nothing (fixedCodingAgentRunner (refusingCodingAgentRunner containedCodingAgents)) noDeclaredTools (pure ())
                    else case run of
                      Nothing -> pure (Left (CompositionFailed "workspace.edit, workspace.exec, workspace.git and coding agents need a durable run; use shikigami agent run"))
                      Just runId ->
                        openLocalRun stateDirectory record decl runAuthority grant repo runId >>= \case
                          Left problem -> pure (Left (CompositionFailed problem))
                          Right (local, worktree) -> do
                            launcherPath <- codingAgentLauncher
                            gatePath <- gateExecutable
                            -- Worktrees opened in other repositories, released
                            -- with the run's own when this process ends (an
                            -- in-place one holds its checkout's lock).
                            elsewhere <- newIORef []
                            let config' = LocalCodingAgentConfig {launcher = launcherPath, gate = gatePath}
                                -- A playbook step may name another repository: it
                                -- is selected through the same approvals, granted
                                -- for this declaration (asked once, then stored)
                                -- and worked in its own worktree of this run. The
                                -- step's coding agent or declared tool works there.
                                workspaceFor asking parent = \case
                                  Nothing -> pure (Right local)
                                  Just named ->
                                    selectRepository processCheckoutResolver approvals (repositorySelectorText named) >>= \case
                                      Left problem -> pure (Left (WorkspaceUnavailable (renderApprovalsError problem)))
                                      Right other
                                        | other.identity == repo.identity -> pure (Right local)
                                        | Right owner <- checkWorkflowId parent ->
                                            resolveGrant asking approvals grants (recordGrantIn record principal (Just owner) decl.name) CentralSite decl other >>= \case
                                              Left refusal -> pure (Left (grantFailure refusal))
                                              Right otherGrant ->
                                                openLocalRun stateDirectory record decl (localRunAuthority record decl (Just owner) otherGrant) otherGrant other owner >>= \case
                                                  Left problem -> pure (Left (WorkspaceUnavailable problem))
                                                  Right (otherLocal, otherWorktree) -> do
                                                    atomicModifyIORef' elsewhere \held -> (otherWorktree : filter (/= otherWorktree) held, ())
                                                    pure (Right otherLocal)
                                        | otherwise -> pure (Left (Misconfigured "the step names no valid parent run"))
                                runners (input :: CodingAgentStepInput) = fmap (localCodingAgentRunner config') <$> workspaceFor (askingFor input.key) input.parent input.repository
                                toolRunners (input :: DeclaredToolStepInput) = either (Left . failureText) (Right . localDeclaredToolRunner gatePath) <$> workspaceFor interaction input.parent input.repository
                                -- A playbook's optional proposal never asks:
                                -- without a grant it is skipped.
                                askingFor key = case decl.behavior of
                                  Playbook {} | declarationCoordinateText key == "playbook-propose" -> Unattended
                                  _ -> interaction
                                failureText = \case
                                  TierRefused detail -> detail
                                  MissingGrant detail -> detail
                                  WorkspaceUnavailable detail -> detail
                                  other -> Text.pack (show other)
                            localCapabilityRuntime (worktreeRootPath worktree.root) local (toolsIn (worktreeRootPath worktree.root)) <&> \case
                              Left problem -> Left (CompositionFailed problem)
                              Right capabilities -> done capabilities (Just (localWorkspaceHost local capabilities)) runners toolRunners (releaseRunWorktree stateDirectory runId worktree >> readIORef elsewhere >>= mapM_ (releaseRunWorktree stateDirectory runId))

    -- The run's workspace lives at a pack site: the central host opens no
    -- worktree and reads nothing of the repository. The site's host admits
    -- and runs every workspace tool; coding agents and declared tools were
    -- refused above.
    siteRuntime stateDirectory decl principal run grant repo site = case (run, sites.appEnv) of
      (Nothing, _) -> pure (Left (CompositionFailed "a workspace on another site needs a durable run; use shikigami agent run"))
      (_, Nothing) -> pure (Left (CompositionFailed ("this command cannot host a workspace on site " <> workspaceSiteText site)))
      (Just runId, Just env) -> do
        let runAuthority = localRunAuthority record decl run grant
            context =
              SiteContext
                { root = LocalOperatorRoot LocalSiteRun {runId, agent = decl.name, principal, grant, repository = repo},
                  appEnv = env,
                  settings = config.packSettings,
                  authority = runAuthority,
                  record,
                  requested = grant.capabilities
                }
        selectSite sites.registrations context site <&> \case
          Left refusal -> Left (CompositionFailed (renderSiteRefusal refusal))
          Right Nothing -> Left (CompositionFailed "the central site has no site host")
          Right (Just hosted) ->
            Right
              TierRuntime
                { tier = LocalOperator,
                  authority = runAuthority,
                  record,
                  capabilities = hosted.host.capabilities,
                  workspace = Just hosted.host,
                  grant = Just grant,
                  codingAgents = fixedCodingAgentRunner (refusingCodingAgentRunner (renderSiteRefusal CodingAgentOffCentralSite)),
                  declaredTools = noDeclaredTools,
                  outputs = localOutputs stateDirectory,
                  release = pure ()
                }

-- | Where a light command can place a run's workspace beyond this host.
data LightSites = LightSites
  { -- | The composed packs' site registrations.
    registrations :: ![WorkspaceSiteRegistration],
    -- | The run's application environment, through which a site provider
    -- reaches its stores; a command without one serves only this host.
    appEnv :: !(Maybe AppEnv)
  }

-- | Only this host.
noLightSites :: LightSites
noLightSites = LightSites {registrations = [], appEnv = Nothing}

containedCodingAgents :: Text
containedCodingAgents = "coding agents run only under trust.tier=local-operator until the batch qualification of ADR-40 passes"

isCodingAgent :: AgentDecl -> Bool
isCodingAgent AgentDecl {behavior} = isJust (codingAgentAccessOf behavior)

-- | A flow with declared tools runs them as durable steps in the run's
-- worktree (EP-3 M4).
runsToolSteps :: AgentDecl -> Bool
runsToolSteps AgentDecl {behavior, tools} = case behavior of
  Flow {} -> not (null (cliTools tools))
  Playbook {} -> not (null (cliTools tools))
  _ -> False

-- | Whether a declaration asks for a mutating workspace tool.
requestsMutation :: AgentDecl -> Bool
requestsMutation AgentDecl {capabilityOverlays} =
  any ((`elem` ["workspace.edit", "workspace.exec", "workspace.git"]) . capabilityIdText) capabilityOverlays

-- | @workspace.read@ scoped to the run's worktree, plus the local durable
-- adapters. The catalog admits exactly these descriptors; the run's authority
-- decides each call.
localCapabilityRuntime :: FilePath -> LocalWorkspace -> [CapabilityProvider] -> IO (Either Text CapabilityRuntime)
localCapabilityRuntime root local tools =
  resolveWorkspaceScope (Just root) <&> \case
    Left problem -> Left (renderWorkspaceError problem)
    Right scope -> do
      let descriptors = workspaceReadDescriptor : localWorkspaceDescriptors <> ((.descriptor) <$> tools)
      catalog <- first (Text.pack . show) (mkCapabilityCatalog descriptors)
      generic <- first (Text.pack . show) (mkCapabilityProviderRegistry (workspaceReadProvider scope : tools))
      providers <- first (Text.pack . show) (installDurableAdapters (localWorkspaceAdapters local) generic)
      Right CapabilityRuntime {catalog, providers, authorize = installedOnly descriptors}

-- | @workspace.read@ of the checkout plus the declared CLI tools, for a
-- declaration that edits nothing.
readToolsRuntime :: FilePath -> [CapabilityProvider] -> IO (Either Text CapabilityRuntime)
readToolsRuntime root tools =
  resolveWorkspaceScope (Just root) <&> \case
    Left problem -> Left (renderWorkspaceError problem)
    Right scope -> do
      let descriptors = workspaceReadDescriptor : ((.descriptor) <$> tools)
      catalog <- first (Text.pack . show) (mkCapabilityCatalog descriptors)
      providers <- first (Text.pack . show) (mkCapabilityProviderRegistry (workspaceReadProvider scope : tools))
      Right CapabilityRuntime {catalog, providers, authorize = installedOnly descriptors}

installedOnly :: [CapabilityDescriptor] -> ResolutionSubject -> CapabilityDescriptor -> Either CapabilityResolutionError ()
installedOnly descriptors _ descriptor
  | descriptor `elem` descriptors = Right ()
  | otherwise = Left (CapabilityAuthorizationDenied descriptor.capability "only the local workspace capabilities and declared tools are installed")

-- | The declaration's CLI tools, checked against any operator ceiling and
-- located on this host, before anything is granted or run.
prepareDeclaredTools :: AgentDecl -> IO (Either ToolResolutionError ([LocatedCliTool], [(McpServerBinding, McpToolRequest)]))
prepareDeclaredTools decl@AgentDecl {behavior}
  | null decl.tools = pure (Right ([], []))
  | Skill {} <- behavior = checkedTools
  | CodingAgent {} <- behavior =
      -- Checked and located now, rendered into the agent by its runner,
      -- which starts only stdio servers.
      stdioOnly "a coding agent" <$> checkedTools
  | Flow {} <- behavior =
      -- Checked and located now, run as durable steps by the flow.
      stdioOnly "a Flow" <$> checkedTools
  | Playbook {} <- behavior = stdioOnly "a Playbook" <$> checkedTools
  | otherwise = pure (Left (ToolsUnsupportedForBehavior (behaviorName behavior)))
  where
    -- Remote MCP bindings run only in a Skill's overlay (plan 142).
    stdioOnly host checked = do
      (_, servers) <- checked
      _ <- stdioMcpOnly host servers
      pure ([], [])
    checkedTools = do
      catalog <- loadToolCatalog =<< defaultToolCatalogPath
      case catalog of
        Left problem -> pure (Left (ToolCatalogUnavailable problem))
        Right loaded -> case (checkDeclaredTools loaded (cliTools decl.tools), checkMcpRequests loaded (mcpRequests decl.tools)) of
          (Left problem, _) -> pure (Left problem)
          (_, Left problem) -> pure (Left problem)
          (Right (), Right servers) -> fmap (,servers) <$> locateCliTools (cliTools decl.tools)
    behaviorName = \case
      CodingAgent {} -> "CodingAgent"
      Flow {} -> "Flow"
      ShikumiProgram {} -> "ShikumiProgram"
      CoordinatingSkill {} -> "CoordinatingSkill"
      Skill {} -> "Skill"
      Playbook {} -> "Playbook"
