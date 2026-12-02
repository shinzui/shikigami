{-# LANGUAGE DataKinds #-}

-- | Publish an independently retained tool receipt to the execution that
-- dispatched it (plan 122, Milestone 2).
--
-- The supervisor's process receipts, the file provider's edit receipts, the
-- Git provider's commit receipts and the machine relay's receipts all end
-- the same way: check the provider's retained routing against the executor's
-- immutable record of the execution, the operation and the actual attempt,
-- then act by the attempt's phase. That shared part lives here, so no
-- provider repeats or weakens it. Each provider reads and checks its own
-- record first, and maps 'PublicationError' to its own error.
module Shikigami.Workspace.Publication
  ( ToolRouting (..),
    Publication (..),
    PublicationError (..),
    publishToolResult,
  )
where

import Control.Exception (Exception, catch, throwIO)
import Control.Monad (unless)
import Data.Maybe (isNothing)
import Data.Time (getCurrentTime)
import Effectful (Eff)
import Shikigami.Agent.Principal (AgentIdentity)
import Shikigami.App (AppEffects, AppEnv, runAppIO)
import Shikigami.Execution.Attempt qualified as Attempt
import Shikigami.Execution.Claim (ClaimOwner)
import Shikigami.Execution.Identity (AttemptId, ExecutionRootId, OperationId)
import Shikigami.Execution.Payload (PayloadDigest)
import Shikigami.Execution.Runner (OperationContext (..))
import Shikigami.Execution.Store qualified as Execution
import Shikigami.Execution.Transcript
import Shikigami.FormatVersion (FormatVersion (V1))
import Shikigami.StateRevision (StateRevision)

-- | The provider's retained facts for one dispatched tool attempt.
data ToolRouting = ToolRouting
  { executionId :: !ExecutionId,
    identity :: !AgentIdentity,
    inputDigest :: !PayloadDigest,
    next :: !NextWork,
    -- | The root of the binding the attempt ran in.
    rootId :: !ExecutionRootId,
    operationId :: !OperationId,
    attemptId :: !AttemptId,
    claimOwner :: !ClaimOwner,
    generation :: !(StateRevision "execution-attempt"),
    -- | The tool this provider serves: its name, scope and recovery class.
    -- The operation's kind and input digest are checked here.
    accepts :: !(OperationSpec -> Bool),
    -- | The provider's own retained context for the operation.
    matchesContext :: !(OperationContext -> Bool)
  }

data Publication
  = -- | The attempt is still dispatched and has not expired; try again later.
    AwaitingExecutionExpiry
  | -- | The receipt settled an uncertain attempt, and the execution was woken.
    ReceiptPublished
  | -- | The attempt was superseded or committed; the receipt is retained for
    -- accounting only.
    AccountingOnly
  deriving stock (Eq, Show)

data PublicationError
  = -- | A retained fact does not match the executor's record.
    PublicationUnresolved
  | -- | The store could not be reached.
    PublicationUnavailable
  | -- | The executor refused.
    PublicationRefused !ExecutionError
  deriving stock (Eq, Show)

newtype PublicationAbort = PublicationAbort PublicationError
  deriving stock (Show)

instance Exception PublicationAbort

-- | Check the routing against the execution, the operation and the actual
-- attempt, then publish the outcome by the attempt's phase. An expired
-- dispatched attempt is first marked uncertain.
publishToolResult :: AppEnv -> ToolRouting -> OperationOutcome -> IO (Either PublicationError Publication)
publishToolResult env routing outcome = catch (Right <$> publish) \(PublicationAbort err) -> pure (Left err)
  where
    publish = do
      (state, retained, _) <- execute (Execution.inspectExecution routing.executionId) >>= maybe (abort PublicationUnresolved) pure
      operation <- execute (Execution.inspectOperation routing.operationId) >>= maybe (abort PublicationUnresolved) pure
      let context = OperationContext routing.executionId routing.operationId routing.operationId operation.fingerprint operation.specification.scopeDigest
      unless
        ( routing.identity == retained.identity
            && retained.rootId == Just routing.rootId
            && operation.executionId == routing.executionId
            && operation.specification.kind == ToolOperation
            && routing.accepts operation.specification
            && operation.input.digest == routing.inputDigest
            && routing.matchesContext context
        )
        (abort PublicationUnresolved)
      actual <- execute (Execution.inspectExecutionAttempt routing.attemptId) >>= maybe (abort PublicationUnresolved) pure
      unless (actual.executionId == routing.executionId && actual.operationId == routing.operationId && actual.owner == Just routing.claimOwner && actual.generation == routing.generation && isNothing actual.call) (abort PublicationUnresolved)
      let reference = Attempt.JobReference V1 routing.executionId routing.operationId routing.attemptId
          claim = Attempt.AttemptClaim reference routing.claimOwner routing.generation
          receipt = Attempt.AttemptResult outcome routing.next Nothing
          wake = execute (Execution.publishExecutionWake reference)
      case actual.phase of
        Attempt.DispatchStarted -> do
          now <- getCurrentTime
          if maybe False (now >=) actual.expiresAt
            then do
              _ <- execute (Execution.markExpiredExecutionAttemptUncertain routing.identity state.revision reference)
              publishToolResult env routing outcome >>= either abort pure
            else pure AwaitingExecutionExpiry
        Attempt.AttemptUncertain -> do
          _ <- execute (Execution.recordIndependentToolReceipt routing.identity state.revision claim receipt)
          (changed, _, _) <- execute (Execution.inspectExecution routing.executionId) >>= maybe (abort PublicationUnresolved) pure
          _ <- execute (Execution.reconcileExecutionControlAttempt routing.identity routing.executionId changed.revision routing.attemptId)
          wake >> pure ReceiptPublished
        Attempt.AttemptSuperseded -> execute (Execution.recordIndependentToolReceipt routing.identity state.revision claim receipt) >> wake >> pure AccountingOnly
        Attempt.AttemptCommitted -> execute (Execution.recordIndependentToolReceipt routing.identity state.revision claim receipt) >> wake >> pure AccountingOnly
        _ -> abort PublicationUnresolved
    execute :: Eff AppEffects (Either ExecutionError a) -> IO a
    execute action =
      runAppIO env action >>= \case
        Left _ -> abort PublicationUnavailable
        Right (Left err) -> abort (PublicationRefused err)
        Right (Right value) -> pure value
    abort :: PublicationError -> IO a
    abort = throwIO . PublicationAbort
