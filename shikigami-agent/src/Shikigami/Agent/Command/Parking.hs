-- | What a foreground run does while every pending step waits for the operator
-- (plan 154, M3): exit and name the command that resumes it, or wait for the
-- answer in place.
module Shikigami.Agent.Command.Parking
  ( ParkBehavior (..),
    parkProblem,

    -- * Waiting
    Waiting (..),
    WaitOutcome (..),
    awaitAnswer,

    -- * This run's asks
    runAsks,
    earliestOf,
    resumeCommand,
  )
where

import Data.List (sortOn)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Maybe (catMaybes, listToMaybe)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Time (UTCTime, diffUTCTime)
import Keiro.Workflow (WorkflowId (..))
import Kiroku.Store.Connection (KirokuStore)
import Kiroku.Store.Effect (runStoreIO)
import Kiroku.Store.Transaction (runTransaction)
import Shikigami.Agent.Approval (reviewRequestIdText)
import Shikigami.Agent.Approval.LocalInbox (PendingApproval (..), inspectPendingApproval)
import Shikigami.Agent.Workflow.Name (agentRunWorkflowName)
import Shikigami.Approval.Observation (ApprovalAssociation (..), observeApprovalAssociations)
import Shikigami.Trust.Tier (TrustTier (LocalOperator))

-- | What a foreground run does when every pending child waits for the operator.
data ParkBehavior
  = -- | Print the asks and the resume line, then exit.
    ExitWhenParked
  | -- | Print the asks once, then poll until one is answered or expires.
    WaitWhenParked
  deriving stock (Eq, Show)

-- | Why this invocation cannot wait, given its tier and whether it only
-- records an activity.
parkProblem :: ParkBehavior -> TrustTier -> Bool -> Maybe Text
parkProblem ExitWhenParked _ _ = Nothing
parkProblem WaitWhenParked tier recordsActivity
  | recordsActivity = Just "--wait requires a workflow run; it cannot be used with --from-activity"
  | tier /= LocalOperator = Just "--wait requires --set trust.tier=local-operator; other tiers answer approvals through a worker"
  | otherwise = Nothing

-- | What the waiting loop needs from the world.
data Waiting = Waiting
  { now :: !(IO UTCTime),
    -- | Sleep for this many seconds.
    pause :: !(Int -> IO ()),
    -- | This run's open ask with the earliest deadline, if any.
    earliestAsk :: !(IO (Either Text (Maybe (Text, UTCTime)))),
    -- | Drive the pending children once; whether any of them finished.
    drive :: !(IO (Either Text Bool))
  }

data WaitOutcome
  = -- | A child finished: run the parent again.
    Progressed
  | -- | The named ask passed its deadline unanswered.
    AskExpired !Text
  | WaitFailed !Text
  deriving stock (Eq, Show)

-- | Drive the pending children every two seconds for a minute and every ten
-- after that, until one finishes or the earliest ask expires. An ask whose
-- file is gone was answered, so the children are driven once more before a
-- run without any ask counts as stuck.
awaitAnswer :: Waiting -> IO WaitOutcome
awaitAnswer world = world.now >>= \started -> poll started False
  where
    poll started missed =
      world.earliestAsk >>= \case
        Left problem -> pure (WaitFailed problem)
        Right Nothing
          | missed -> pure (WaitFailed "the run still waits, but none of its asks is in the approval inbox")
          | otherwise -> driven (poll started True)
        Right (Just (review, deadline)) -> do
          checked <- world.now
          if checked >= deadline
            then pure (AskExpired review)
            else driven do
              at <- world.now
              let interval = if at `diffUTCTime` started < 60 then 2 else 10
              world.pause (max 1 (min interval (ceiling (deadline `diffUTCTime` at))))
              poll started False
    driven continue =
      world.drive >>= \case
        Left problem -> pure (WaitFailed problem)
        Right True -> pure Progressed
        Right False -> continue

-- | The open asks of one run, earliest deadline first: those of its pending
-- children whose recorded parent is this run. A missing file is an answered
-- ask and is left out; an inbox or a file that cannot be read is an error.
runAsks :: KirokuStore -> FilePath -> WorkflowId -> [Text] -> IO (Either Text [PendingApproval])
runAsks store inbox run pending =
  runStoreIO store (runTransaction (observeApprovalAssociations ((agentRunWorkflowName, run) :| []))) >>= \case
    Left problem -> pure (Left ("cannot read the run's approvals: " <> Text.pack (show problem)))
    Right (Left problem) -> pure (Left ("cannot read the run's approvals: " <> Text.pack (show problem)))
    Right (Right associations) -> do
      let asked = Set.fromList [reviewRequestIdText association.review | association <- associations]
      inspected <- traverse (inspectPendingApproval inbox) (filter (`Set.member` asked) pending)
      pure (sortOn (.deadline) . catMaybes <$> sequence inspected)

earliestOf :: [PendingApproval] -> Maybe (Text, UTCTime)
earliestOf asks = listToMaybe [(ask.reviewId, ask.deadline) | ask <- sortOn (.deadline) asks]

-- | The command that continues a parked run and waits at its next ask.
resumeCommand :: Text -> Text
resumeCommand run = "shikigami agent run --set trust.tier=local-operator --agent <the same declaration> --resume " <> run <> " --wait"
