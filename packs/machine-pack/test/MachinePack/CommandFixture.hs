-- | Fixture values and command scenarios shared by the admission and
-- ledger tests (plan 120). Everything is built through checked parsers and
-- public functions.
module MachinePack.CommandFixture
  ( Commit,
    Fixture (..),
    newFixture,
    revisionAt,
    exactE,
    exactE64,
    selector,
    launch,
    Scenario (..),
    baseScenario,
    plainShape,
    withExec,
    decide,
    envelopeOf,
  )
where

import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Time (UTCTime, addUTCTime)
import MachinePack.Admission
import MachinePack.Policy
import MachinePack.PolicyFixture
import MachinePack.Protocol
import MachinePack.Types
import Numeric.Natural (Natural)
import Shikigami.Agent.Name (AgentName, mkAgentName)
import Shikigami.Agent.Principal (AgentIdentity (..), mkAgentPrincipal)
import Shikigami.Execution.AssignmentKey (parseAssignmentKey)
import Shikigami.Execution.Claim (parseClaimOwner)
import Shikigami.Execution.Identity (OperationId, newAttemptId, newExecutionRootId, parseOperationId)
import Shikigami.FormatVersion (FormatVersion (V1))
import Shikigami.Repository (repositoryId)
import Shikigami.StateRevision (StateRevision, advanceRevision, initialRevision)
import Shikigami.Trust.LocalOperator.Approvals (RuleName, mkRuleName)
import Shikigami.WorkerSession.Checkpoint (ObjectiveVersion (..))
import Shikigami.WorkerSession.Input (ObjectiveActivity (..), workerCoordinate, workerSessionId)
import Shikigami.WorkerSession.Transfer (TransferIntent (..))
import Shikigami.WorkerSession.Types (ObjectiveRef (..))
import Shikigami.Workspace.Reference (WorkspaceRef (..))
import Shikigami.Workspace.Value (CapturedBytes, WorkspaceCoordinate, parseCapturedBytes, workspaceCoordinate)

-- Fixture values ------------------------------------------------------------------

type Commit = WorkspaceCoordinate "git-object"

data Fixture = Fixture
  { here :: !MachineId,
    elsewhere :: !MachineId,
    commandId :: !MachineCommandId,
    -- | Provisioned at C in the base state.
    first :: !WorkspaceRef,
    -- | Provisioned at C in the base state.
    second :: !WorkspaceRef,
    -- | Never provisioned.
    fresh :: !WorkspaceRef,
    commitC :: !Commit,
    commitD :: !Commit,
    agent :: !AgentName,
    stranger :: !AgentName,
    identity :: !AgentIdentity,
    dispatch :: !(StateRevision "execution-attempt" -> CommandOrigin),
    site :: !CommandOrigin,
    transferT :: !OperationId,
    transferOther :: !OperationId,
    transferNarrow :: !OperationId,
    intentT :: !TransferIntent,
    intentOther :: !TransferIntent,
    captured :: !CapturedBytes,
    build :: !RuleName,
    short :: !RuleName,
    unnamed :: !RuleName,
    clock :: !UTCTime
  }

newFixture :: IO Fixture
newFixture = do
  here <- newMachineId
  elsewhere <- newMachineId
  commandId <- newMachineCommandId
  agent <- orFail (mkAgentName fixtureAgent)
  stranger <- orFail (mkAgentName "other-agent")
  principal <- orFail (mkAgentPrincipal "agent_upgrade")
  operation <- orFail (parseOperationId "op-1")
  attempt <- newAttemptId
  claimOwner <- orFail (parseClaimOwner "worker-1")
  transferT <- orFail (parseOperationId "transfer-t")
  transferOther <- orFail (parseOperationId "transfer-other")
  transferNarrow <- orFail (parseOperationId "transfer-narrow")
  rootId <- newExecutionRootId
  captured <- orFail (parseCapturedBytes 4096)
  build <- orFail (mkRuleName "build")
  short <- orFail (mkRuleName "short")
  unnamed <- orFail (mkRuleName "unnamed")
  let first = WorkspaceRef {provider = workspaceCoordinate "machine", resource = workspaceCoordinate "w1"}
      identity = VerifiedIdentity principal
      clock = read "2026-12-01 10:00:00 UTC"
      intent transfer =
        TransferIntent
          { format = V1,
            sessionId = workerSessionId "session-1",
            objective = ObjectiveRef {provider = workerCoordinate "objectives", key = workerCoordinate "objective-1"},
            actor = identity,
            operationId = transfer,
            expected =
              ObjectiveVersion
                { revision = revisionAt 1,
                  assignmentRevision = revisionAt 1,
                  criteriaRevision = revisionAt 1,
                  ownerEpoch = revisionAt 3,
                  owner = identity,
                  active = ObjectiveActive,
                  rootId,
                  cutoff = clock
                },
            oldOwner = identity,
            newOwner = identity,
            newWorker = agent,
            oldEpoch = revisionAt 3,
            newEpoch = revisionAt 4,
            rootId,
            workspace = first
          }
  pure
    Fixture
      { here,
        elsewhere,
        commandId,
        first,
        second = WorkspaceRef {provider = workspaceCoordinate "machine", resource = workspaceCoordinate "w2"},
        fresh = WorkspaceRef {provider = workspaceCoordinate "machine", resource = workspaceCoordinate "w3"},
        commitC = workspaceCoordinate (Text.replicate 40 "c"),
        commitD = workspaceCoordinate (Text.replicate 40 "d"),
        agent,
        stranger,
        identity,
        dispatch = ToolDispatch operation attempt claimOwner,
        site = SiteControl operation,
        transferT,
        transferOther,
        transferNarrow,
        intentT = intent transferT,
        intentOther = intent transferOther,
        captured,
        build,
        short,
        unnamed,
        clock
      }
  where
    orFail :: Either Text a -> IO a
    orFail = either (fail . Text.unpack) pure

revisionAt :: Int -> StateRevision scope
revisionAt n = iterate advanceRevision initialRevision !! n

exactE :: Text
exactE = Text.replicate 40 "e"

exactE64 :: Text
exactE64 = Text.replicate 64 "e"

selector :: Text -> BaseSelector
selector = either (error . Text.unpack) id . parseBaseSelector

launch :: RuleName -> Natural -> Natural -> MachineOperation
launch rule seconds bytes = LaunchProcess rule (either (error . Text.unpack) id (mkLaunchInput (Just seconds) (Just bytes)))

-- Scenarios -----------------------------------------------------------------------

-- | One command and what it is decided against, in a form a property can
-- change field by field.
data Scenario = Scenario
  { shape :: !Shape,
    fenceList :: ![FenceEnvelope],
    flight :: !Natural,
    provisionedAt :: !(Map WorkspaceRef Commit),
    -- | Seconds after the fixture clock.
    nowOffset :: !Integer,
    target :: !MachineId,
    space :: !WorkspaceRef,
    commit :: !(Maybe Commit),
    who :: !AgentName,
    at :: !(StateRevision "worker-owner"),
    via :: !CommandOrigin,
    does :: !MachineOperation,
    -- | Seconds after the fixture clock.
    expiresOffset :: !Integer,
    sentOffset :: !Integer,
    bindingDigest :: !(WorkspaceCoordinate "binding-digest")
  }
  deriving stock (Show)

-- | The enumerated cases' base: an edit in the first workspace at epoch 3,
-- provisioned at C, one hour before its deadline.
baseScenario :: Fixture -> Shape -> MachineOperation -> Scenario
baseScenario fixture shape' operation =
  Scenario
    { shape = shape',
      fenceList = [],
      flight = 0,
      provisionedAt = Map.fromList [(fixture.first, fixture.commitC), (fixture.second, fixture.commitC)],
      nowOffset = 0,
      target = fixture.here,
      space = case operation of
        Provision _ -> fixture.fresh
        _ -> fixture.first,
      commit = case operation of
        Provision _ -> Nothing
        _ -> Just fixture.commitC,
      who = fixture.agent,
      at = revisionAt 3,
      via = fixture.site,
      does = operation,
      expiresOffset = 3600,
      sentOffset = 0,
      bindingDigest = workspaceCoordinate ("sha256:" <> Text.replicate 64 "b")
    }

-- | The enumerated cases' policy: read, edit and git, both rules, no process
-- profile, the default ceilings.
plainShape :: Shape
plainShape =
  Shape
    { hosted = True,
      entry = Just Entry {capabilities = Set.fromList ["workspace.read", "workspace.edit", "workspace.git"], rules = Set.fromList [BuildRule, ShortRule]},
      systemd = False,
      lowered = False
    }

withExec :: Shape -> Shape
withExec shape' = shape' {entry = fmap (\e -> e {capabilities = Set.insert "workspace.exec" e.capabilities}) shape'.entry}

decide :: PolicyFixture -> Fixture -> Scenario -> IO (MachinePolicy, AdmissionState, UTCTime, CommandEnvelope, Either MachineRefusal AdmittedCommand)
decide policies fixture scenario = do
  policy <- loadShape policies scenario.shape
  let state =
        AdmissionState
          { machine = fixture.here,
            fences = foldr raiseFence emptyFences scenario.fenceList,
            inFlight = scenario.flight,
            provisioned = scenario.provisionedAt
          }
      now = addUTCTime (fromInteger scenario.nowOffset) fixture.clock
      envelope = envelopeOf fixture scenario
  pure (policy, state, now, envelope, admitCommand policy state now envelope)

envelopeOf :: Fixture -> Scenario -> CommandEnvelope
envelopeOf fixture scenario =
  CommandEnvelope
    { commandId = fixture.commandId,
      binding =
        CommandBinding
          { machine = scenario.target,
            workspace = scenario.space,
            bindingDigest = scenario.bindingDigest,
            repository = repositoryId fixtureRepository,
            base = scenario.commit,
            assignment = either (error . Text.unpack) id (parseAssignmentKey "assignment-1"),
            principal = scenario.who,
            owner = fixture.identity,
            epoch = scenario.at,
            origin = scenario.via
          },
      operation = scenario.does,
      deadline = addUTCTime (fromInteger scenario.expiresOffset) fixture.clock,
      issuedAt = addUTCTime (fromInteger scenario.sentOffset) fixture.clock
    }
