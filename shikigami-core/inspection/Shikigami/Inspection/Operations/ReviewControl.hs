-- | A preview selects a fixed answer for one privately retained wait.
-- Neither the command body nor the browser supplies the wake payload.
module Shikigami.Inspection.Operations.ReviewControl (enabled, actionable, preview, confirm) where

import Data.Aeson (Value, object, toJSON, (.=))
import Data.Text (Text)
import Data.Text qualified as T
import Data.Time (getCurrentTime)
import Data.UUID qualified as UUID
import Hasql.Transaction qualified as Tx
import Keiro.Workflow (WorkflowExpectation (..), unWorkflowId)
import Keiro.Workflow.Awakeable (ReviewedAwakeable (..))
import Kiroku.Store.Connection (KirokuStore)
import Kiroku.Store.Effect (runStoreIO)
import Shikigami.Agent.Approval (ApprovalDecision (..))
import Shikigami.AgentRun.Fleet qualified as Fleet
import Shikigami.Approval.Binding qualified as B
import Shikigami.Approval.Decision qualified as Owner
import Shikigami.Approval.Review qualified as R
import Shikigami.Inspection.Operations.Authority
import Shikigami.Inspection.Operations.Contract
import Shikigami.Inspection.Operations.Reference
import Shikigami.Inspection.Operations.Supervision qualified as S

enabled :: Scope -> Bool
enabled scope = eligible scope && granted scope ReadReview && granted scope DecideReview

-- The local report sink and the observe operation have bounded, named
-- effects. Do not infer other destinations or argument safety from a prompt.
actionable :: R.Subject -> Bool
actionable (R.Output label) = "output-local.report-" `T.isPrefixOf` label
actionable (R.Permission name _) = name == "observe"
actionable R.Other = False

type Selection = (B.Stored, R.Pending)

select :: KirokuStore -> Scope -> ReviewReference -> IO (Either Fault Selection)
select store scope (ReviewReference key)
  | enabled scope =
      S.submit store (R.candidates (Just [key])) >>= \case
        Right (Just [(_, wid)]) ->
          Fleet.lookupRows store (accessFor scope ReadReview) [wid] >>= \case
            Right [row]
              | Just run <- verified row,
                all (\op -> permits scope op (ownerTarget run)) [ReadRun, Command, DecideReview] ->
                  R.current store wid getCurrentTime >>= \case
                    Right (Just wait)
                      | wait.reference == key,
                        actionable wait.subject -> do
                          entry <- S.submit store (B.lookupTx (unWorkflowId (snd wait.reviewed.owner.key)))
                          pure $ case entry of
                            Right (Just saved) | saved.reference == key && saved.binding.child == wait.reviewed.owner -> Right (saved, wait)
                            Left err -> Left err
                            _ -> Left Missing
                    Left _ -> pure (Left Unavailable)
                    _ -> pure (Left Missing)
            Left _ -> pure (Left Unavailable)
            _ -> pure (Left Missing)
        Left err -> pure (Left err)
        _ -> pure (Left Missing)
select _ _ _ = pure (Left Missing)

evidence :: Selection -> Value
evidence (saved, wait) = object ["binding" .= saved.binding, "target" .= wait.reviewed, "deadline" .= wait.deadline]

preview :: KirokuStore -> Scope -> CommandKind -> ReviewReference -> IO (Result CommandPreview)
preview store scope kind ref@(ReviewReference key)
  | kind `elem` [ApproveReview, RejectReview] =
      select store scope ref >>= \case
        Left err -> pure (refuse err)
        Right selection@(saved, wait) -> do
          refs <- S.ticketReference
          let (label, effect) =
                if kind == ApproveReview
                  then ("approve-review", "Approve this request. Execution still requires current downstream authority.")
                  else ("reject-review", "Reject this request and suppress its protected action.")
          result <- S.submit store do
            authorized <- S.grantTx scope "reviews.decide" ""
            held <- if authorized then Owner.retainTx saved wait.reviewed wait.deadline else pure False
            if held
              then S.issueTx scope refs label ("review_" <> UUID.toText key) (evidence selection) wait.deadline
              else Tx.condemn >> pure Nothing
          pure $ case result of
            Right (Just ticket)
              | Right op <- parseCommandReference ticket.operation ->
                  Ok (CommandPreview ticket.ref op kind (ReviewControl ref) ticket.expires (fromIntegral wait.reviewed.owner.generation) 1 effect)
            Left err -> refuse err
            _ -> refuse Missing
preview _ _ _ _ = pure (refuse Invalid)

confirm :: KirokuStore -> Scope -> S.Submission -> S.Ticket -> IO (Result CommandReceipt)
confirm store scope submission ticket
  | Right ref <- parseReviewReference ticket.target,
    ticket.kind `elem` ["approve-review", "reject-review"] = do
      selected <- select store scope ref
      let authorize =
            S.lockTx submission ticket >>= \case
              True -> S.grantTx scope "reviews.decide" ""
              False -> pure False
          stillValid = (&&) <$> S.validTx submission <*> S.grantedTx scope "reviews.decide" ""
          (answer, payload) =
            if ticket.kind == "approve-review"
              then ("approved", Approved (object ["source" .= ("operator" :: Text)]))
              else ("rejected", Rejected "operator rejection")
          failed err =
            S.submit store (S.denyTx scope ticket.kind) >>= \case
              Left problem -> pure (refuse problem)
              Right () -> pure (refuse err)
      outcome <- case selected of
        Right pair@(saved, wait) | evidence pair == ticket.reviewed -> do
          let request =
                Owner.Call
                  ticket.operation
                  scope.subject
                  answer
                  (toJSON payload)
                  saved
                  wait.reviewed
                  wait.deadline
                  authorize
                  (S.publishTx submission "final")
                  stillValid
                  (pure (granted scope ReadReceipt))
          result <- runStoreIO store (Owner.deliver request)
          pure (either (const Unavailable) (const Conflict) result)
        Left err -> pure err
        _ -> pure Conflict
      -- A competing identical submission may have completed during selection.
      S.submit store (S.existingTx submission) >>= \case
        Right (Right (Just receipt)) -> pure (Ok receipt)
        Right (Left err) -> failed err
        Left err -> pure (refuse err)
        _ -> failed outcome
confirm _ _ _ _ = pure (refuse Missing)
