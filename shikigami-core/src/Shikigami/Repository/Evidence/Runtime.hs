{-# LANGUAGE DataKinds #-}

-- | Run-scoped authorization and replay-safe repository evidence operations.
module Shikigami.Repository.Evidence.Runtime
  ( EvidenceHost (..),
    EvidenceRun (..),
    evidenceCapability,
    admitEvidence,
    evidenceReader,
  )
where

import Control.Exception (throwIO)
import Control.Monad.Trans.Class (lift)
import Control.Monad.Trans.Except (ExceptT (..), runExceptT, throwE, withExceptT)
import Data.ByteString qualified as BS
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as UTF8
import Hasql.Pool (Pool)
import Keiro.Workflow (WorkflowId (..), WorkflowName (..))
import Shikigami.Agent.DeclarationValue (declarationCoordinate)
import Shikigami.Agent.Name (AgentName)
import Shikigami.Agent.Principal (AgentIdentity, AgentPrincipal, meiboPrincipal, principalText)
import Shikigami.Authority qualified as Authority
import Shikigami.Behavior.Error (TransientBehaviorFailure (..))
import Shikigami.Decision.Contract (versionedDigest)
import Shikigami.Directory (DirectoryHandle, LifecycleDecision (..), consultIdentityLifecycle)
import Shikigami.Flow.RepositoryEvidence (EvidenceReader (..), ReadRequest (..))
import Shikigami.Repository (RepoRef (..))
import Shikigami.Repository.Evidence
import Shikigami.Repository.Evidence.Settings
import Shikigami.Repository.Evidence.Store
import Shikigami.Workspace.Value (WorkspaceLocator)

data EvidenceHost = EvidenceHost
  { settings :: !EvidenceSettings,
    acquire :: !(WorkspaceLocator "repository-source" -> IO (Either EvidenceRefusal EvidenceProvider))
  }

data EvidenceRun = EvidenceRun
  { fence :: !RunFence,
    identity :: !AgentIdentity,
    agent :: !AgentName,
    policy :: !Text,
    directory :: !DirectoryHandle,
    authority :: !Authority.Authority
  }

-- | Exact connection and invocation are separately authorized at this target.
evidenceCapability :: Text
evidenceCapability = "shikigami.repository-evidence"

admitEvidence :: Pool -> Maybe EvidenceHost -> EvidenceRun -> IO Admission
admitEvidence pool host run = do
  let binding = bindingDigest run
  lookupAdmission pool run.fence.runId binding >>= \case
    Just outcome -> pure outcome
    Nothing -> do
      outcome <- runExceptT do
        (configured, principal, policy, source) <- currentPolicy host run
        provider <- authorizedProvider run configured principal policy source "resolve"
        revision <- ExceptT (provider.resolve policy.selector)
        pure EvidencePin {policyDigest = policy.digest, repository = RepoRef policy.repository revision}
      commitAdmission pool run.fence binding outcome

evidenceReader :: Pool -> Maybe EvidenceHost -> EvidenceRun -> EvidencePin -> EvidenceReader
evidenceReader pool host run pin =
  EvidenceReader {pin, read = readAtSite}
  where
    binding = bindingDigest run
    readAtSite request =
      startRead pool run.fence binding pin request >>= \case
        Replay outcome -> pure outcome
        Fresh files bytes -> do
          result <- runExceptT do
            path <- check (evidencePath request.rawPath)
            (configured, principal, policy, source) <- currentPolicy host run
            if policy.repository == pin.repository.repository && policy.digest == pin.policyDigest
              then pure ()
              else throwE PolicyDenied
            if allowedPath policy.rules path then pure () else throwE PathDenied
            if files >= policy.limits.files then throwE FileCountExceeded else pure ()
            provider <- authorizedProvider run configured principal policy source "read"
            file <- ExceptT (provider.readFile pin.repository path policy.limits.fileBytes (policy.limits.totalBytes - bytes))
            if file.reference.repository == pin.repository
              && file.reference.path == path
              && file.bytes == BS.length (UTF8.encodeUtf8 file.content)
              then pure (policy.limits, file)
              else throwE PinnedSourceUnavailable
          case result of
            Left refusal -> commitRead pool run.fence binding pin request Nothing (Left refusal)
            Right (limits, file) -> commitRead pool run.fence binding pin request (Just limits) (Right file)

bindingDigest :: EvidenceRun -> Text
bindingDigest run = versionedDigest "shikigami.repository-evidence-admission/1" (run.fence.workflow.unWorkflowName, run.fence.runId.unWorkflowId, run.agent, run.identity, run.policy)

currentPolicy ::
  Maybe EvidenceHost ->
  EvidenceRun ->
  ExceptT EvidenceRefusal IO (EvidenceHost, AgentPrincipal, EvidencePolicy, WorkspaceLocator "repository-source")
currentPolicy host run = do
  configured <- maybe (throwE EvidenceDisabled) pure host
  principal <- maybe (throwE PolicyDenied) pure (meiboPrincipal run.identity)
  (policy, source) <- maybe (throwE PolicyDenied) pure (grantedEvidencePolicy configured.settings run.agent principal run.policy)
  lift (consultIdentityLifecycle run.directory run.identity) >>= \case
    AllowRun (Just _) -> pure (configured, principal, policy, source)
    DirectoryUnavailable _ -> lift (throwIO (TransientBehaviorFailure "repository evidence principal lifecycle unavailable"))
    _ -> throwE PolicyDenied

authorizedProvider ::
  EvidenceRun ->
  EvidenceHost ->
  AgentPrincipal ->
  EvidencePolicy ->
  WorkspaceLocator "repository-source" ->
  Text ->
  ExceptT EvidenceRefusal IO EvidenceProvider
authorizedProvider run host principal policy source tool = do
  let revision = Text.replace ":" "-" policy.digest
      decide action = case action of
        Left _ -> throwE PolicyDenied
        Right exact ->
          lift (run.authority.decide (declarationCoordinate (principalText principal)) exact) >>= \case
            Right _ -> pure ()
            Left (Authority.PolicyDenied _) -> throwE AuthorityDenied
            Left (Authority.AuthorityUnavailable detail)
              | run.authority.source == Authority.NoAuthority
                  && detail == "per-action authorization is not configured" ->
                  throwE AuthorityDenied
            Left _ -> lift (throwIO (TransientBehaviorFailure "repository evidence authority unavailable"))
  decide (Authority.connectProviderAction evidenceCapability revision)
  provider <-
    withExceptT
      (\refusal -> if tool == "read" && refusal == SourceUnavailable then PinnedSourceUnavailable else refusal)
      (ExceptT (host.acquire source))
  decide (Authority.invokeToolAction evidenceCapability revision tool)
  pure provider

check :: (Monad m) => Either EvidenceRefusal a -> ExceptT EvidenceRefusal m a
check = either throwE pure
