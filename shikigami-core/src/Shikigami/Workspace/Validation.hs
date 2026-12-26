{-# LANGUAGE DataKinds #-}

-- | Evidence reads run under the same workspace control lock used by effect
-- reservation. No model output or mutable worktree is consulted.
module Shikigami.Workspace.Validation where

import Contravariant.Extras (contrazip3)
import Data.Aeson qualified as Aeson
import Data.Bifunctor (first)
import Data.Generics.Labels ()
import Data.Int (Int64)
import Hasql.Decoders qualified as D
import Hasql.Encoders qualified as E
import Hasql.Statement (Statement, preparable)
import Hasql.Transaction (Transaction)
import Hasql.Transaction qualified as Tx
import Shikigami.Decision.Contract (versionedDigest)
import Shikigami.Execution.Transcript
import Shikigami.FormatVersion (FormatVersion (V1))
import Shikigami.Prelude
import Shikigami.Repository (repositoryIdText)
import Shikigami.StateRevision
import Shikigami.Workspace.GitTypes
import Shikigami.Workspace.Instructions
import Shikigami.Workspace.Process
import Shikigami.Workspace.ProcessPolicy
import Shikigami.Workspace.Reference
import Shikigami.Workspace.SiteValue
import Shikigami.Workspace.Types
import Shikigami.Workspace.Value

satisfied :: ValidationDecision -> Bool
satisfied decision = isJust decision.commit && not (null decision.checks) && all (.passed) decision.checks

resolveRequirement :: WorkspaceBinding -> ProcessProfile -> [Text] -> Either ExecutionError CompletionRequirement
resolveRequirement binding profile names = do
  let policy = profile.policy
  unless (validValidationRules names && binding.site == CentralSite && profile.bindingDigest == workspaceBindingDigest binding && validProcessProfile profile && processPolicyIdentity policy == binding.policyRevision && elem (workspaceCoordinate "") policy.readPaths) (Left (ExecutionPolicyRefused "validation requires a supervised workspace with whole-tree read scope"))
  let resolve name = case filter (\r -> workspaceCoordinateText r.rule == name) policy.rules of
        [rule] -> Right (rule.rule, workspaceCoordinate (versionedDigest "shikigami.workspace-validation-rule/1" (toJSON (binding.policyRevision, rule))))
        _ -> Left (ExecutionPolicyRefused "unknown validation rule")
  CompletionRequirement V1 <$> traverse resolve names

-- Admission and completion share this read. Profile substitution, a frozen
-- owner or an unresolved operation can never grant a repair.
lockProfile :: WorkspaceAdmission -> Transaction (Either ExecutionError (WorkspaceBinding, ProcessProfile))
lockProfile admission = do
  row <- Tx.statement (workspaceCoordinateText admission.workspace.resource) profileSql
  pure do
    (rawBinding, rawProfile, owner, epoch) <- maybe (Left (ExecutionPolicyRefused "supervised validation is unavailable")) Right row
    binding <- decode rawBinding
    profile <- decode rawProfile
    unless (matchesWorkspaceAdmission binding admission && elem admission.filePolicy [Just supervisedFilePolicy, Just transferableFilePolicy] && admission.runId == binding.request.runId && owner == toJSON admission.owner && toInteger epoch == revisionNumber admission.epoch && profile.instructionDigest == bundleDigest admission.instructions) (Left (ExecutionPolicyRefused "validation ownership changed"))
    pure (binding, profile)

profileSql :: Statement Text (Maybe (Aeson.Value, Aeson.Value, Aeson.Value, Int64))
profileSql = preparable "SELECT b.binding,p.profile,c.owner,c.epoch FROM shikigami.workspace_controls c JOIN shikigami.workspace_bindings b USING(resource) JOIN shikigami.workspace_process_profiles p USING(resource) WHERE c.resource=$1 AND b.state='ready' AND p.ready AND NOT c.frozen FOR UPDATE OF c" textParam (D.rowMaybe ((,,,) <$> json <*> json <*> json <*> D.column (D.nonNullable D.int8)))

decode :: (FromJSON a) => Aeson.Value -> Either ExecutionError a
decode v = case Aeson.fromJSON v of Aeson.Success a -> Right a; _ -> Left CorruptReplay

textParam :: E.Params Text
textParam = E.param (E.nonNullable E.text)

json :: D.Row Aeson.Value
json = D.column (D.nonNullable D.jsonb)

-- The order is allocated only after the control row is locked. File writes
-- and writable process reservations invalidate earlier checks even if their
-- final bytes are identical. Publication and read-only checks do not.
revisionSql :: Statement Text (Bool, Int64, Int64)
revisionSql = preparable "WITH actions AS (SELECT registration_order AS n, settled, kind <> 'git' AS mutation FROM shikigami.workspace_effects WHERE resource=$1 UNION ALL SELECT registration_order, settled, (record#>>'{command,validation,tree}') IS NULL FROM shikigami.workspace_processes WHERE resource=$1) SELECT coalesce(bool_and(settled),true),coalesce(max(n) FILTER (WHERE mutation),0),coalesce(max(n),0) FROM actions" textParam (D.singleRow ((,,) <$> D.column (D.nonNullable D.bool) <*> D.column (D.nonNullable D.int8) <*> D.column (D.nonNullable D.int8)))

revisions :: WorkspaceBinding -> Transaction (Either ExecutionError (StateRevision "workspace-content", Int64))
revisions binding = do
  (settled, mutation, latest) <- Tx.statement (workspaceCoordinateText binding.workspace.resource) revisionSql
  pure do
    unless settled (Left UnresolvedOperation)
    revision <- first (const CorruptReplay) (parseRevision (toInteger mutation))
    pure (revision, latest)

-- A prepared or refused publication never supplies a tip.
tipSql :: Statement Text (Maybe (Aeson.Value, Int64))
tipSql = preparable "SELECT receipt,registration_order FROM shikigami.workspace_effects WHERE resource=$1 AND kind='git' AND settled AND receipt->>'phase'='GitApplied' AND registration_order IS NOT NULL ORDER BY registration_order DESC LIMIT 1" textParam (D.rowMaybe ((,) <$> json <*> D.column (D.nonNullable D.int8)))

-- Match the original logical operation as well as the actual settled receipt.
checkSql :: Statement (Text, Text, Text) (Maybe (Aeson.Value, Aeson.Value, Int64))
checkSql = preparable "SELECT p.record,o.state,p.registration_order FROM shikigami.workspace_processes p JOIN shikigami.execution_transcript_operations o ON o.operation_id=p.operation_id WHERE p.resource=$1 AND o.execution_id=$2 AND p.record#>>'{command,rule}'=$3 AND p.registration_order IS NOT NULL AND p.settled ORDER BY p.registration_order DESC LIMIT 1" (contrazip3 textParam textParam textParam) (D.rowMaybe ((,,) <$> json <*> json <*> D.column (D.nonNullable D.int8)))

readDecision :: ExecutionSnapshot -> CompletionRequirement -> Transaction (Either ExecutionError ValidationDecision)
readDecision snapshot requirement = case snapshot.workspace of
  Nothing -> pure (Left CorruptReplay)
  Just admission ->
    lockProfile admission >>= \case
      Left err -> pure (Left err)
      Right (binding, profile) -> do
        clock <- revisions binding
        let resource = workspaceCoordinateText admission.workspace.resource
        tip <- Tx.statement resource tipSql
        rows <- forM requirement.rules \(name, _) -> Tx.statement (resource, executionIdText snapshot.executionId, workspaceCoordinateText name) checkSql
        pure do
          (content, revision) <- clock
          resolved <- resolveRequirement binding profile (map (workspaceCoordinateText . fst) requirement.rules)
          unless (resolved == requirement && snapshot.completion == Just resolved) (Left CorruptReplay)
          published <- case tip of
            Nothing -> Right Nothing
            Just (v, order) -> do
              record <- decode @GitRecord v
              unless (validGitRecord record && record.phase == GitApplied && record.bindingDigest == admission.bindingDigest && record.fingerprint == gitFingerprint binding record) (Left CorruptReplay)
              pure (if record.operation.executionId == snapshot.executionId && record.instructionDigest == bundleDigest admission.instructions && record.profileDigest == gitProfileDigest profile && record.routing.identity == snapshot.identity && toInteger order > revisionNumber content then record.candidate else Nothing)
          results <- forM (zip requirement.rules rows) \((name, ruleRevision), row) -> do
            let result = RuleResult (workspaceCoordinateText name)
            case row of
              Nothing -> Right (result Nothing False)
              Just (raw, rawOp, order) -> do
                record <- decode @ProcessRecord raw
                op <- decode @Operation rawOp
                let context = OperationContext snapshot.executionId op.specification.operationId op.specification.operationId op.fingerprint op.specification.scopeDigest
                unless (op.executionId == snapshot.executionId && op.specification.kind == ToolOperation && isJust op.outcome && (record.routing <&> (.inputDigest)) == Just op.input.digest && record.operationId == op.specification.operationId && record.bindingDigest == admission.bindingDigest && record.instructionDigest == bundleDigest admission.instructions && record.fingerprint == processFingerprint binding record.instructionDigest context record.command && record.unit == processUnit record.operationId record.fingerprint && record.command.rule == name && (record.routing <&> (.identity)) == Just snapshot.identity && (record.routing <&> (.executionId)) == Just snapshot.executionId) (Left CorruptReplay)
                case (record.phase, record.receipt, record.command.validation) of
                  (ProcessRefused, Nothing, _) -> Left (ExecutionPolicyRefused "workspace validation refused")
                  (ProcessSettled, Just receipt, Just capture) -> do
                    unless (validProcessReceipt record receipt && capture.ruleRevision == ruleRevision && processPolicyCommand profile.policy record.command.profile name == Just (record.command & #validation .~ Nothing)) (Left CorruptReplay)
                    let matches (candidate :: GitCandidate) = capture.parent == candidate.parent && capture.tree == candidate.tree && capture.contentRevision == content && toInteger order > revisionNumber content
                    pure (result (fromIntegral . processExitStatusNumber <$> receipt.exitCode) (processSucceeded receipt && maybe False matches published))
                  _ -> Left CorruptReplay
          pure (ValidationDecision (repositoryIdText binding.repository) (workspaceCoordinateText binding.base) revision ((.result) <$> published) ((.parent) <$> published) ((.tree) <$> published) results)
