-- | @shikigami-machine check-policy@ (plan 123, Milestone 1): load the
-- approvals file exactly as @run@ and @reload@ do, and summarize it without
-- its body: no program, argument, source path or budget is printed.
module MachinePack.Daemon.CheckPolicy
  ( PolicySummary (..),
    checkPolicy,
    policySummaryValue,
  )
where

import Data.Aeson (Value, object, (.=))
import Data.List (sortOn)
import Data.Text (Text)
import MachinePack.Daemon.Status (readRunningRevision)
import MachinePack.Policy (HostedRepository (..), MachinePolicy, approvedPrincipals, containmentProfile, loadMachinePolicy, policyRevision, renderPolicyError)
import MachinePack.Types (ContainmentProfile, PolicyRevision)
import Numeric.Natural (Natural)
import Shikigami.Repository (RepositoryId, repositoryIdText)
import Shikigami.Trust.LocalOperator.Approvals qualified as Approvals
import Shikigami.Workspace.Local.Checkout (processCheckoutResolver)
import Shikigami.Workspace.Value (processOutputBytesNumber, processSecondsNumber)

data PolicySummary = PolicySummary
  { policyRevision :: !PolicyRevision,
    repositories :: ![RepositoryId],
    principals :: !Natural,
    containment :: !ContainmentProfile,
    ceilings :: !Approvals.MachineCeilings,
    -- | What the running daemon loaded, when a state directory names one.
    runningRevision :: !(Maybe PolicyRevision)
  }
  deriving stock (Eq, Show)

-- | The approvals path, and the state directory whose running revision to
-- compare with, when there is one. A refusal is rendered as the daemon
-- renders it.
checkPolicy :: FilePath -> Maybe FilePath -> IO (Either Text PolicySummary)
checkPolicy approvals state =
  loadMachinePolicy processCheckoutResolver approvals >>= \case
    Left problem -> pure (Left (renderPolicyError problem))
    Right policy -> do
      running <- maybe (pure Nothing) readRunningRevision state
      pure (Right (summarize policy running))

summarize :: MachinePolicy -> Maybe PolicyRevision -> PolicySummary
summarize policy running =
  PolicySummary
    { policyRevision = policyRevision policy,
      repositories = map (.identity) (sortOn (repositoryIdText . (.identity)) policy.repositories),
      principals = fromIntegral (approvedPrincipals policy),
      containment = containmentProfile policy,
      ceilings = policy.ceilings,
      runningRevision = running
    }

-- | @{"valid": true, ...}@, with @reloadRequired@ when the running daemon
-- loaded another revision.
policySummaryValue :: PolicySummary -> Value
policySummaryValue summary =
  object
    ( [ "valid" .= True,
        "policyRevision" .= summary.policyRevision,
        "repositories" .= map repositoryIdText summary.repositories,
        "principals" .= summary.principals,
        "containment" .= summary.containment,
        "ceilings" .= ceilingsValue summary.ceilings,
        "runningRevision" .= summary.runningRevision
      ]
        <> ["reloadRequired" .= True | Just running <- [summary.runningRevision], running /= summary.policyRevision]
    )
  where
    ceilingsValue (ceilings :: Approvals.MachineCeilings) =
      object
        [ "concurrentCommands" .= Approvals.commandConcurrencyNumber ceilings.concurrentCommands,
          "processSeconds" .= processSecondsNumber ceilings.processSeconds,
          "outputBytes" .= processOutputBytesNumber ceilings.outputBytes,
          "diskBytes" .= Approvals.diskAllowanceBytes ceilings.diskBytes
        ]
