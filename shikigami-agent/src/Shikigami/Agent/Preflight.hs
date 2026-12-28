-- | What a local run needs from this machine before its first step, checked
-- before the run starts rather than discovered by the step that needs it
-- (FRIC-100, FRIC-101). @shikigami-local doctor@ prints these checks and
-- @shikigami agent run@ refuses to start a local run that fails one.
module Shikigami.Agent.Preflight
  ( -- * Checks
    Check (..),
    Problem (..),
    passed,
    renderCheck,

    -- * Local runs
    localRunChecks,
    grantCheck,
    claudeLogin,

    -- * Playbook runs
    PreflightHost (..),
    PlaybookReadiness (..),
    ProposalDisposition (..),
    renderProposal,
    playbookRunChecks,
    shellWord,
  )
where

import Baikai.Agent (AgentRunRequest (..), AgentSafety (..), CeilingViolation (TimeoutExceeded), ceilingViolations, parseAgentCapability, parseAgentProvider, renderCeilingViolation)
import Baikai.Agent.Config (AgentConfigPaths (..), AgentJob (..), agentJob, agentJobRequest, defaultAgentConfigPaths, emptyAgentConfigPaths, loadAgentCeiling, renderAgentConfigError)
import Baikai.ToolPolicy (AgentPolicyInput (ClaudeSettingsFile))
import Data.Aeson (Value (..))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString.Lazy qualified as LazyByteString
import Data.Char (isAsciiLower, isAsciiUpper, isDigit)
import Data.Functor ((<&>))
import Data.Maybe (isJust)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text.Encoding
import Keiro.Workflow (WorkflowId)
import Shikigami.Agent.Decl (AgentDecl (..), codingAgentAccessOf)
import Shikigami.Agent.Name (agentNameText)
import Shikigami.Capability.Declared (cliTools)
import Shikigami.CodingAgent.Types (CodingAgentProvider (..), WorkspaceAccess, accessText, providerText)
import Shikigami.Playbook (PinnedPlaybook (..), bundleReflects, bundleRepositories, renderPlaybookError)
import Shikigami.Repository (RepositoryId, repositoryIdText)
import Shikigami.Trust.LocalOperator.Approvals (LocalApprovals, LocalRepository, RepositorySelector (..), WorkspacePlacement (InPlace), placementText, renderApprovalsError, selectRepository, withPlacement)
import Shikigami.Trust.LocalOperator.Grant (GrantRefusal (..), GrantStore, renderGrantRefusal, resolveGrant)
import Shikigami.Trust.LocalOperator.Grant qualified as Grant
import Shikigami.Trust.LocalOperator.Host (codingAgentLauncher, gateExecutable, repositorySelectorText)
import Shikigami.Workspace.Local.Checkout (processCheckoutResolver)
import Shikigami.Workspace.Local.Worktree (WorktreeError (..), inspectInPlace, renderWorktreeError)
import Shikigami.Workspace.Site (WorkspaceSite (..))
import System.Directory (doesFileExist, findExecutable, getPermissions)
import System.Directory qualified as Directory
import System.Exit (ExitCode (..))
import System.Process (readProcessWithExitCode)

-- | One prerequisite: a label, and what is wrong with it, if anything.
data Check = Check {label :: !Text, problem :: !(Maybe Problem)}
  deriving stock (Eq, Show)

-- | What failed, and the command or edit that fixes it.
data Problem = Problem {detail :: !Text, fix :: !Text}
  deriving stock (Eq, Show)

passed :: Check -> Bool
passed check = case check.problem of
  Nothing -> True
  Just _ -> False

-- | @ok    label@, or @FAIL  label: detail@ followed by its fix.
renderCheck :: Check -> Text
renderCheck Check {label, problem} = case problem of
  Nothing -> "ok    " <> label
  Just Problem {detail, fix} -> "FAIL  " <> label <> ": " <> detail <> "\n      fix: " <> fix

-- | The machine prerequisites of a local run of one declaration:
--
-- * the vendor CLI of a coding agent (@claude@ or @codex@) on @PATH@;
-- * @shikigami-agent-launch@, which mounts Baikai for each coding-agent step;
-- * @shikigami-local@, whose @gate@ runs declared tools and confines a coding
--   agent's shell calls;
-- * the operator's Baikai ceiling, which must admit the provider, its access
--   and, when the declaration has tools, the provider arguments that carry
--   them to the vendor CLI;
-- * a logged-in vendor CLI: an expired login fails a coding-agent step
--   with exit 1, after the run's probes and approvals (FRIC-124).
--
-- A declaration with no coding agent and no declared tools needs none of
-- these and gets no checks.
localRunChecks :: AgentDecl -> IO [Check]
localRunChecks decl = do
  let name = agentNameText decl.name
      tooled = not (null (cliTools decl.tools))
  coder <- case codingAgentAccessOf decl.behavior of
    Nothing -> pure []
    Just (provider, access) -> do
      let vendor = providerText provider
          vendorExecutable = case provider of ClaudeCode -> "claude"; Codex -> "codex"
      found <- findExecutable vendorExecutable
      launcher <- codingAgentLauncher
      launcherCheck <- helperCheck name "shikigami-agent-launch" "SHIKIGAMI_AGENT_LAUNCH" launcher
      ceiling' <- ceilingCheck name provider access (not (null decl.tools))
      login <- maybe (pure []) (fmap (: []) . loginCheck name provider) found
      pure
        ( [ Check (name <> ": " <> Text.pack vendorExecutable <> " on PATH") (if isJust found then Nothing else Just (Problem "not found" ("install " <> vendor <> " and log in"))),
            launcherCheck,
            ceiling'
          ]
            <> login
        )
  gate <-
    if tooled
      then (: []) <$> (gateExecutable >>= helperCheck name "shikigami-local" "SHIKIGAMI_LOCAL")
      else pure []
  pure (coder <> gate)

-- | The vendor CLI is logged in. @claude auth status@ exits 0 either way, so
-- its JSON decides; @codex login status@ exits nonzero when logged out. An
-- answer this check cannot read passes: the step reports it if it matters.
loginCheck :: Text -> CodingAgentProvider -> FilePath -> IO Check
loginCheck name provider executable = case provider of
  ClaudeCode -> do
    (_, out, _) <- readProcessWithExitCode executable ["auth", "status", "--json"] ""
    pure case claudeLogin (Text.pack out) of
      Just (False, _) -> Check (label "") (Just (Problem "not logged in" "run: claude auth login (or set CLAUDE_CODE_OAUTH_TOKEN from claude setup-token)"))
      Just (True, Just until') -> Check (label (", until " <> until')) Nothing
      _ -> Check (label "") Nothing
  Codex -> do
    (code, _, err) <- readProcessWithExitCode executable ["login", "status"] ""
    pure case code of
      ExitSuccess -> Check (label "") Nothing
      ExitFailure _ -> Check (label "") (Just (Problem (Text.take 200 (Text.strip (Text.pack err))) "run: codex login"))
  where
    label suffix = name <> ": " <> providerText provider <> " logged in" <> suffix

-- | Whether @claude auth status --json@ reports a login, and when it expires.
claudeLogin :: Text -> Maybe (Bool, Maybe Text)
claudeLogin out = case Aeson.decodeStrictText out of
  Just (Object fields)
    | Just (Bool loggedIn) <- KeyMap.lookup "loggedIn" fields ->
        Just (loggedIn, case KeyMap.lookup "loginExpiresAt" fields of Just (String at) -> Just at; _ -> Nothing)
  _ -> Nothing

-- | A helper executable resolves to a file this process may run. The
-- resolver returns the bare name when it found nothing beside this
-- executable or on @PATH@.
helperCheck :: Text -> Text -> Text -> FilePath -> IO Check
helperCheck name helper variable path = do
  runnable <-
    if '/' `elem` path
      then do
        exists <- doesFileExist path
        if exists then Directory.executable <$> getPermissions path else pure False
      else isJust <$> findExecutable path
  pure
    ( Check
        (name <> ": " <> helper <> " resolves")
        ( if runnable
            then Nothing
            else
              Just
                ( Problem
                    ("not beside this executable, not on PATH and " <> variable <> " is unset")
                    ("put the directory of `cabal list-bin " <> helper <> "` on PATH, or set " <> variable <> " to its path")
                )
        )
    )

-- | The operator's Baikai ceiling admits a coding agent of this provider and
-- access, and admits provider arguments when the declaration has tools.
-- Only the operator's own file is read ('loadAgentCeiling'). A step's
-- timeout is its own deadline, checked when that step launches, so a
-- ceiling's @max-timeout@ is not judged here.
ceilingCheck :: Text -> CodingAgentProvider -> WorkspaceAccess -> Bool -> IO Check
ceilingCheck name provider access needsArguments = do
  paths <- defaultAgentConfigPaths
  loaded <- loadAgentCeiling emptyAgentConfigPaths {userConfig = paths.userConfig, repositoryRoot = paths.repositoryRoot}
  let label = name <> ": Baikai ceiling admits the coding agent"
      file = maybe "~/.config/baikai/agents.kdl (absent)" Text.pack paths.userConfig
  pure case (loaded, request) of
    (Left problem, _) -> Check label (Just (Problem (renderAgentConfigError problem) ("fix " <> file)))
    (_, Nothing) -> Check label (Just (Problem ("Baikai does not know provider " <> providerText provider <> " with access " <> accessText access) "upgrade baikai-agent"))
    (Right ceiling', Just admitted) -> case filter (not . isTimeout) (ceilingViolations ceiling' admitted) of
      [] -> Check label Nothing
      violations ->
        Check
          label
          ( Just
              ( Problem
                  (Text.intercalate "; " (renderCeilingViolation <$> violations))
                  ("widen the policy block of " <> file <> (if needsArguments then ", for example: policy { allow-provider-args #true; " <> (if provider == ClaudeCode then "allow-claude-settings #true " else "") <> "}" else ""))
              )
          )
  where
    request :: Maybe AgentRunRequest
    request = do
      baikaiProvider <- parseAgentProvider (providerText provider)
      capability <- parseAgentCapability (accessText access)
      let job = agentJob baikaiProvider "." capability
          -- The runner's job (Shikigami.CodingAgent.Local) captures up to
          -- 32 MiB and carries the declared tools as provider arguments.
          shaped =
            job
              { providerArgs = ["--strict-mcp-config" | needsArguments],
                outputLimit = Just 33554432
              }
          prepared = agentJobRequest shaped "preflight"
          -- The gate hook reaches Claude Code in a settings file.
          settings = if needsArguments && provider == ClaudeCode then Just (ClaudeSettingsFile "settings.json") else Nothing
      pure prepared {safety = prepared.safety {policyInput = settings}}
    isTimeout = \case
      TimeoutExceeded {} -> True
      _ -> False

-- | What the operator's approvals and stored grants say about one repository
-- a run names. Nothing is asked or recorded.
data Standing
  = Unselectable !Problem
  | -- | Selectable, but nothing grants the declaration there.
    Ungranted !LocalRepository
  | -- | Refused for a reason a confirmation does not fix.
    Refused !LocalRepository !Problem
  | -- | Granted, with the grant's placement.
    Granted !LocalRepository

standingOf :: LocalApprovals -> GrantStore -> AgentDecl -> RepositorySelector -> IO Standing
standingOf approvals store decl selector =
  selectRepository processCheckoutResolver approvals selector >>= \case
    Left problem -> pure (Unselectable (Problem (renderApprovalsError problem) "add the repository to ~/.config/shikigami/local-operator.dhall"))
    Right repository ->
      resolveGrant Grant.Unattended approvals store (\_ -> pure (Right ())) CentralSite decl repository <&> \case
        Right grant -> Granted (withPlacement grant.placement repository)
        Left NoStoredGrant {} -> Ungranted repository
        Left refusal -> Refused repository (Problem (renderGrantRefusal refusal) "correct the approvals file entry, or revoke and confirm again")

-- | Whether the operator already granted this declaration on a repository,
-- through the approvals file or a stored terminal confirmation. Nothing is
-- asked or recorded.
grantCheck :: LocalApprovals -> GrantStore -> FilePath -> AgentDecl -> RepositorySelector -> IO Check
grantCheck approvals store path decl selector = standingCheck path decl selector <$> standingOf approvals store decl selector

standingCheck :: FilePath -> AgentDecl -> RepositorySelector -> Standing -> Check
standingCheck path decl selector = \case
  Unselectable problem -> Check (name <> ": repository selectable: " <> selectorText selector) (Just problem)
  Ungranted repository -> Check (granted repository) (Just (Problem "no stored grant" ("in a terminal, run: shikigami local grants add " <> Text.pack path <> " --in " <> repositoryIdText repository.identity <> " [--placement in-place]")))
  Refused repository problem -> Check (granted repository) (Just problem)
  Granted repository -> Check (granted repository <> ", " <> placementText repository.placement) Nothing
  where
    name = agentNameText decl.name
    granted repository = name <> ": granted on " <> repositoryIdText repository.identity

selectorText :: RepositorySelector -> Text
selectorText = \case
  SelectByIdentity identity -> repositoryIdText identity
  SelectByPath path -> Text.pack path

-- | The operator's files a playbook preflight reads.
data PreflightHost = PreflightHost
  { approvals :: !LocalApprovals,
    store :: !GrantStore,
    -- | Where the locks of in-place checkouts live.
    stateDirectory :: !FilePath,
    -- | The declaration as the operator named it, for the commands a failed
    -- check prints.
    declaration :: !FilePath
  }

-- | What will happen to a Reflect suggestion at the end of a run.
data ProposalDisposition
  = ProposedOnRunBranch !RepositoryId
  | CommittedInPlace !RepositoryId
  | KeptInReportOnly !Text
  | ProposalUnavailable !Text
  deriving stock (Eq, Show)

-- | The one line that tells the operator what becomes of a suggestion.
renderProposal :: ProposalDisposition -> Text
renderProposal disposition =
  "proposals: " <> case disposition of
    ProposedOnRunBranch repository -> "a suggested playbook change is committed on this run's branch in " <> repositoryIdText repository
    CommittedInPlace repository -> "a suggested playbook change is committed on the current branch of " <> repositoryIdText repository
    KeptInReportOnly reason -> "suggestions are kept in the report only: " <> reason
    ProposalUnavailable problem -> "a suggested playbook change cannot be made: " <> problem

data PlaybookReadiness = PlaybookReadiness
  { -- | Every check, in first-use order, the run's own repository first.
    checks :: ![Check],
    -- | The repositories only a confirmation is missing for.
    missing :: ![LocalRepository],
    -- | Failed checks a confirmation does not fix.
    blockers :: ![Check],
    -- | The command that confirms everything missing with one answer.
    repair :: !(Maybe Text),
    -- | What becomes of a suggestion, when the bundle can make one.
    proposal :: !(Maybe ProposalDisposition)
  }

-- | The checks of every repository a playbook run will touch: selectable,
-- granted, and for an in-place grant a clean tree that no other run holds.
--
-- It asks, records and locks nothing, so a step still checks its own grant and
-- checkout. The run's repository is the named one or the current checkout; a
-- run id lets that run find the in-place checkouts it already holds.
playbookRunChecks :: PreflightHost -> AgentDecl -> PinnedPlaybook -> Value -> Maybe RepositorySelector -> Maybe WorkflowId -> IO PlaybookReadiness
playbookRunChecks host decl pinned payload own run = case bundleRepositories pinned.bundle payload of
  Left problems ->
    let unresolved = [Check (name <> ": the playbook's repositories resolve") (Just (Problem (renderPlaybookError problem) "correct the payload or the bundle")) | problem <- problems]
     in pure PlaybookReadiness {checks = unresolved, missing = [], blockers = unresolved, repair = Nothing, proposal = Nothing}
  Right named -> do
    let selectors = maybe (SelectByPath ".") id own : (repositorySelectorText <$> named)
    resolved <- traverse (\selector -> (selector,) <$> standingOf host.approvals host.store decl selector) selectors
    let standings = distinct resolved
        -- The payload names its own repositories; the run's needs --in beside it.
        byPayload = [repository.identity | (_, standing) <- drop 1 resolved, Just repository <- [repositoryOf standing]]
    inspected <- concat <$> traverse (\(selector, standing) -> (standingCheck host.declaration decl selector standing, isUngranted standing) `followedBy` checkoutChecks standing) standings
    let missing = [repository | (_, Ungranted repository) <- standings]
    proposal <- if bundleReflects pinned.bundle then Just <$> proposalOf else pure Nothing
    pure
      PlaybookReadiness
        { checks = fst <$> inspected,
          missing,
          blockers = [check | (check, False) <- inspected, not (passed check)],
          repair = if null missing then Nothing else Just (repairCommand [repository | repository <- missing, repository.identity `notElem` byPayload] (null named)),
          proposal
        }
  where
    name = agentNameText decl.name
    followedBy check more = (check :) . fmap (,False) <$> more
    isUngranted = \case Ungranted {} -> True; _ -> False
    repositoryOf = \case
      Unselectable _ -> Nothing
      Ungranted repository -> Just repository
      Refused repository _ -> Just repository
      Granted repository -> Just repository
    -- One entry per repository, whatever names reached it.
    distinct = go []
      where
        go _ [] = []
        go seen (entry@(_, standing) : rest) = case repositoryOf standing of
          Just repository
            | repository.identity `elem` seen -> go seen rest
            | otherwise -> entry : go (repository.identity : seen) rest
          Nothing -> entry : go seen rest
    checkoutChecks = \case
      Granted repository | repository.placement == InPlace -> do
        state <- inspectInPlace host.stateDirectory run repository
        pure [Check (name <> ": " <> repositoryIdText repository.identity <> " is free and clean") (either (Just . inPlaceProblem repository) (const Nothing) state)]
      _ -> pure []
    inPlaceProblem repository problem =
      Problem (renderWorktreeError problem) case problem of
        CheckoutDirty -> "commit or stash the changes in " <> Text.pack repository.source
        DetachedHead -> "check out a branch in " <> Text.pack repository.source
        CheckoutLocked holder -> "finish or resume run " <> holder <> " first"
        _ -> "make git -C " <> Text.pack repository.source <> " rev-parse HEAD succeed"
    proposalOf = case pinned.repository of
      Nothing -> pure (KeptInReportOnly "the bundle is not in a Git repository")
      Just source ->
        standingOf host.approvals host.store decl (SelectByPath source) <&> \case
          Unselectable problem -> ProposalUnavailable problem.detail
          Refused _ problem -> ProposalUnavailable problem.detail
          Ungranted repository -> KeptInReportOnly ("the declaration has no grant on " <> repositoryIdText repository.identity <> "; to have them proposed there, run in a terminal: shikigami local grants add " <> shellWord (Text.pack host.declaration) <> " --in " <> shellWord (repositoryIdText repository.identity) <> " --placement separate-worktree")
          Granted repository
            | repository.placement == InPlace -> CommittedInPlace repository.identity
            | otherwise -> ProposedOnRunBranch repository.identity
    repairCommand extra withoutPayload =
      Text.unwords
        ( ["shikigami local grants add", shellWord (Text.pack host.declaration)]
            <> (if withoutPayload then [] else ["--payload", shellWord (Text.Encoding.decodeUtf8Lenient (LazyByteString.toStrict (Aeson.encode payload)))])
            <> concat [["--in", shellWord (selectable repository)] | repository <- extra]
        )
    -- A checkout without a Mori identity is named by its path.
    selectable repository = if "mori://" `Text.isPrefixOf` repositoryIdText repository.identity then repositoryIdText repository.identity else Text.pack repository.source

-- | One word of a POSIX shell command.
shellWord :: Text -> Text
shellWord word
  | not (Text.null word) && Text.all safe word = word
  | otherwise = "'" <> Text.replace "'" "'\\''" word <> "'"
  where
    safe c = isAsciiLower c || isAsciiUpper c || isDigit c || c `elem` ("/._-:@%+," :: String)
