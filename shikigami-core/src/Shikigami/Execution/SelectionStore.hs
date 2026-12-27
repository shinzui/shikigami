{-# LANGUAGE DataKinds #-}
{-# LANGUAGE PatternSynonyms #-}

-- | Assignment-local actual call facts. Root reservations and these facts
-- share one transaction; neither store claims to be the execution transcript.
module Shikigami.Execution.SelectionStore where

import Contravariant.Extras (contrazip2, contrazip5)
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as Keys
import Data.Functor.Contravariant ((>$<))
import Data.Generics.Labels ()
import Data.Int (Int64)
import Data.Map.Strict qualified as Map
import Data.Time (addUTCTime)
import Effectful (Eff, (:>))
import Hasql.Decoders qualified as D
import Hasql.Encoders qualified as E
import Hasql.Statement (Statement, preparable)
import Hasql.Transaction (Transaction)
import Hasql.Transaction qualified as Tx
import Kiroku.Store.Effect (Store)
import Kiroku.Store.Transaction (runTransaction)
import Shikigami.Attestation.CallFacts (CallComplianceFacts)
import Shikigami.Attestation.PolicyValue
import Shikigami.Attestation.Profile qualified as Profile
import Shikigami.Attestation.Resolve (ResolvedProfile, ResolvedProfileView (..), resolvedProfileView)
import Shikigami.Behavior.Provider.Coordinate
import Shikigami.Execution.AssignmentKey (AssignmentKey, assignmentKeyText)
import Shikigami.Execution.Coordinate
import Shikigami.Execution.Counter
import Shikigami.Execution.Identity
import Shikigami.Execution.Quantity
import Shikigami.Execution.Resources
import Shikigami.Execution.ResourcesStore qualified as Resources
import Shikigami.Execution.Selection (ExecutionSelection (..))
import Shikigami.Execution.Usage qualified as Reporting
import Shikigami.Prelude

data CallLimits = CallLimits
  { calls :: !(Maybe (AttemptLimit "selection-calls")),
    retries :: !(Maybe (AttemptLimit "selection-retries")),
    concurrency :: !(Maybe (AttemptLimit "selection-active")),
    cutoff :: !(Maybe UTCTime),
    tokens :: !(Maybe ResourceAmount)
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

callLimitsFor :: ExecutionSelection -> Maybe ResolvedProfile -> Either ResourceError CallLimits
callLimitsFor selection profile = do
  let wire = (\p -> (resolvedProfileView p).profile.limits) <$> profile
      refine parser = traverse (either (Left . InvalidResourceRequest) Right . parser . toInteger . ceilingValue)
  calls <- refine parseAttemptLimit (wire >>= (.maxCalls))
  retries <- refine parseAttemptLimit (wire >>= (.maxRetries))
  concurrency <- refine parseAttemptLimit (wire >>= (.maxConcurrency))
  tokens <- refine parseResourceAmount (wire >>= (.maxTokens))
  let duration = ceilingValue <$> (wire >>= (.maxDurationSeconds))
  when (maybe False (< 0) duration) (Left (InvalidResourceRequest "invalid assignment duration"))
  let cutoff = case maybe [] pure ((\seconds -> addUTCTime (fromIntegral seconds) selection.admittedAt) <$> duration) <> maybe [] pure (profile >>= (\p -> (resolvedProfileView p).profile.validUntil)) of [] -> Nothing; deadlines -> Just (minimum deadlines)
  pure (CallLimits calls retries concurrency cutoff tokens)

callLimitsWithin :: CallLimits -> CallLimits -> Bool
callLimitsWithin proposed admitted = and [within proposed.calls admitted.calls, within proposed.retries admitted.retries, within proposed.concurrency admitted.concurrency, within proposed.tokens admitted.tokens, within proposed.cutoff admitted.cutoff]
  where
    within wanted maximumValue = maybe True (\bound -> maybe False (<= bound) wanted) maximumValue

data Assignment = Assignment
  { selection :: !ExecutionSelection,
    limits :: !CallLimits,
    attempts :: !(AttemptCount "selection-calls"),
    active :: !(AttemptCount "selection-active"),
    usage :: !Usage,
    unknown :: !(AttemptCount "selection-unknown")
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

data CallReceipt = CallReceipt
  { assignmentId :: !AssignmentKey,
    rootId :: !(Maybe ExecutionRootId),
    request :: !AttemptRequest,
    fingerprint :: !(ExecutionDigest "input"),
    ordinal :: !CallOrdinal,
    startedAt :: !UTCTime
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

data CallPhase = CallTerminal | CallTransportUnknown | CallRefused
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

data CallOutcome = RecordedOutcome
  { phase :: !CallPhase,
    known :: !Quantities,
    missing :: ![Dimension],
    reportedModel :: !(Maybe (ProviderCoordinate "provider-model-id")),
    providerCallId :: !(Maybe (ProviderCoordinate "provider-call-id")),
    compliance :: !(Maybe CallComplianceFacts),
    observation :: !(Maybe Reporting.Observation)
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromJSON)

-- Keep legacy constructors and absent-field bytes for protected replay.
pattern CallOutcome :: CallPhase -> Quantities -> [Dimension] -> Maybe (ProviderCoordinate "provider-model-id") -> Maybe (ProviderCoordinate "provider-call-id") -> Maybe CallComplianceFacts -> CallOutcome
pattern CallOutcome phase known missing reportedModel providerCallId compliance <- RecordedOutcome phase known missing reportedModel providerCallId compliance _
  where
    CallOutcome phase known missing reportedModel providerCallId compliance = RecordedOutcome phase known missing reportedModel providerCallId compliance Nothing

{-# COMPLETE CallOutcome #-}

instance ToJSON CallOutcome where
  toJSON value = case Aeson.genericToJSON Aeson.defaultOptions value of
    Aeson.Object fields | isNothing value.observation -> Aeson.Object (Keys.delete "observation" fields)
    other -> other

data SelectionCall = SelectionCall
  { receipt :: !CallReceipt,
    outcome :: !(Maybe CallOutcome)
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

data CallReservation = NewCall !CallReceipt | ExistingCall !CallReceipt
  deriving stock (Eq, Show)

data CallAdmissionFailure
  = AssignmentConflict
  | AssignmentCallLimitExceeded
  | AssignmentConcurrencyExceeded
  | AssignmentCutoffReached
  | CallRetryLimitExceeded
  | CallResourcesRefused !ResourceError
  | CallIdentityConflict
  | CallMissing
  | CallStateCorrupt
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

reserveSelectionCall :: (Store :> es) => ExecutionSelection -> CallLimits -> AttemptRequest -> ExecutionDigest "input" -> UTCTime -> Eff es (Either CallAdmissionFailure CallReservation)
reserveSelectionCall selection limits request fingerprint now = runTransaction (reserveSelectionCallTx selection limits request fingerprint now)

reserveSelectionCallTx :: ExecutionSelection -> CallLimits -> AttemptRequest -> ExecutionDigest "input" -> UTCTime -> Transaction (Either CallAdmissionFailure CallReservation)
reserveSelectionCallTx selection limits request fingerprint now = do
  result <- reserve
  case result of Left _ -> Tx.condemn; Right _ -> pure ()
  pure result
  where
    assignmentId = selection.assignmentId
    reserve = case validate of
      Left err -> pure (Left (CallResourcesRefused err))
      Right () -> reserveValidated
    validate = do
      validateKey (executionDigestText fingerprint)
      validateOperation (OperationRequest request.operationId Nothing ModelOperation Map.empty (executionCoordinate (executionDigestText fingerprint)))
      validateAttempt (assignmentLimits limits) (OperationRequest request.operationId Nothing ModelOperation Map.empty (executionCoordinate (executionDigestText fingerprint))) request
    reserveValidated = do
      root <- traverse Resources.inspectRootTx selection.rootId
      case sequence root of
        Left err -> pure (Left (CallResourcesRefused err))
        Right state -> do
          Tx.statement (assignmentId, Assignment selection limits noAttempts noAttempts emptyUsage noAttempts) insertAssignment
          stored <- readRows assignmentId lockAssignment
          case stored of
            Left err -> pure (Left err)
            Right Nothing -> pure (Left AssignmentConflict)
            Right (Just assignment)
              | assignment.selection /= selection || assignment.limits /= limits -> pure (Left AssignmentConflict)
              | otherwise -> do
                  oldCall <- readCall request.attemptId
                  case oldCall of
                    Left err -> pure (Left err)
                    Right (Just old) | old.receipt.assignmentId == assignmentId && old.receipt.request == request && old.receipt.fingerprint == fingerprint -> pure (Right (ExistingCall old.receipt))
                    Right (Just _) -> pure (Left CallIdentityConflict)
                    Right Nothing
                      | maybe False (now >=) limits.cutoff -> pure (Left AssignmentCutoffReached)
                      | maybe False (attemptLimitReached assignment.active) limits.concurrency -> pure (Left AssignmentConcurrencyExceeded)
                      | maybe False (attemptLimitReached assignment.attempts) limits.calls -> pure (Left AssignmentCallLimitExceeded)
                      | Right ordinal <- nextCallOrdinal assignment.attempts -> do
                          previousNumber <- Tx.statement (assignmentId, operationKey request.operationId) countOperationCalls
                          let previous = parseAttemptCount previousNumber
                          admitted <- case admit (assignmentLimits limits) assignment.usage request.quantities of
                            Left err -> pure (Left (CallResourcesRefused err))
                            Right usage -> do
                              rootAdmission <- case previous of
                                Left err -> pure (Left (CallResourcesRefused (InvalidResourceRequest err)))
                                Right count | maybe False (attemptLimitExceeded count) limits.retries -> pure (Left CallRetryLimitExceeded)
                                Right _ -> case (selection.rootId, state) of
                                  (Just rootId, Just rootState) -> do
                                    let operation = OperationRequest request.operationId Nothing ModelOperation Map.empty (executionCoordinate (executionDigestText fingerprint))
                                    reserved <- Resources.reserveOperationsTx rootId rootState.revision [operation] now
                                    case reserved of
                                      Left err -> pure (Left (CallResourcesRefused err))
                                      Right _ ->
                                        Resources.beginAttemptTx rootId rootState.revision request now >>= \case
                                          Left err -> pure (Left (CallResourcesRefused err))
                                          Right Accepted -> pure (Right ())
                                          Right AlreadyAccepted -> pure (Left CallIdentityConflict)
                                  (Nothing, Nothing) -> pure (Right ())
                                  _ -> pure (Left AssignmentConflict)
                              pure (usage <$ rootAdmission)
                          case admitted of
                            Left err -> pure (Left err)
                            Right usage -> do
                              let receipt = CallReceipt assignmentId selection.rootId request fingerprint ordinal now
                              Tx.statement (assignmentId, assignment & #attempts .~ callOrdinalCount receipt.ordinal & #active .~ (nextAttempt assignment.active) & #usage .~ usage) updateAssignment
                              writeCall (SelectionCall receipt Nothing)
                              pure (Right (NewCall receipt))
                      | otherwise -> pure (Left AssignmentCallLimitExceeded)

finishSelectionCall :: (Store :> es) => CallReceipt -> CallOutcome -> Eff es (Either CallAdmissionFailure Admission)
finishSelectionCall receipt outcome = runTransaction (finishSelectionCallTx receipt outcome)

finishSelectionCallTx :: CallReceipt -> CallOutcome -> Transaction (Either CallAdmissionFailure Admission)
finishSelectionCallTx receipt outcome = do
  root <- traverse Resources.inspectRootTx receipt.rootId
  case sequence root of
    Left err -> pure (Left (CallResourcesRefused err))
    Right _ -> do
      checkedAssignment <- readRows receipt.assignmentId lockAssignment
      case checkedAssignment of
        Left err -> pure (Left err)
        Right assignment -> do
          checkedCall <- readCall receipt.request.attemptId
          case checkedCall of
            Left err -> pure (Left err)
            Right stored -> do
              case stored of
                Nothing -> pure (Left CallMissing)
                Just call
                  | isNothing assignment -> pure (Left CallMissing)
                  | call.receipt /= receipt -> pure (Left CallIdentityConflict)
                  | call.outcome == Just outcome -> pure (Right AlreadyAccepted)
                  | isJust call.outcome -> pure (Left CallIdentityConflict)
                  | otherwise -> do
                      let settlement = case outcome.phase of
                            CallTransportUnknown -> UnknownUsage "transport outcome unavailable"
                            CallRefused -> KnownUsage (Map.fromList [(Tokens, zeroAmount), (CostMicroUsd, zeroAmount)])
                            CallTerminal | null outcome.missing -> KnownUsage outcome.known
                            CallTerminal -> PartialUsage outcome.known outcome.missing "terminal billing facts unavailable"
                      let prepare current = do
                            usage <- settleAssignment receipt.request.quantities settlement current.usage
                            active <- if outcome.phase == CallTransportUnknown then Right current.active else either (Left . InvalidResourceRequest) Right (previousAttempt current.active)
                            let unknown = if outcome.phase == CallTransportUnknown || not (null outcome.missing) then nextAttempt current.unknown else current.unknown
                            pure (usage, active, unknown)
                      case maybe (Left (InvalidResourceRequest "assignment missing")) prepare assignment of
                        Left err -> pure (Left (CallResourcesRefused err))
                        Right (usage, active, unknown) -> do
                          settled <- case receipt.rootId of
                            Nothing -> pure (Right Accepted)
                            Just rootId -> Resources.settleAttemptTx rootId receipt.request.attemptId settlement
                          case settled of
                            Left err -> Tx.condemn >> pure (Left (CallResourcesRefused err))
                            Right _ -> do
                              forM_ assignment \current -> do
                                Tx.statement (receipt.assignmentId, current & #active .~ active & #usage .~ usage & #unknown .~ unknown) updateAssignment
                              writeCall (SelectionCall receipt (Just outcome))
                              pure (Right Accepted)

-- Reconcile retained terminal evidence without replacing any previously known
-- measurement or observed identity. Active work is released only once.
reconcileSelectionCallTx :: CallReceipt -> CallOutcome -> Transaction (Either CallAdmissionFailure Admission)
reconcileSelectionCallTx receipt outcome = do
  root <- traverse Resources.inspectRootTx receipt.rootId
  case sequence root of
    Left err -> pure (Left (CallResourcesRefused err))
    Right _ -> do
      checkedAssignment <- readRows receipt.assignmentId lockAssignment
      case checkedAssignment of
        Left err -> pure (Left err)
        Right assignment -> do
          checkedCall <- readCall receipt.request.attemptId
          case checkedCall of
            Left err -> pure (Left err)
            Right stored -> do
              case (assignment, stored) of
                (Just current, Just call)
                  | call.receipt /= receipt -> pure (Left CallIdentityConflict)
                  | Just previous <- call.outcome, previous == retainObservation previous -> pure (Right AlreadyAccepted)
                  | Just previous <- call.outcome -> case reconcileUsage current previous of
                      Left err -> pure (Left err)
                      Right (usage, active, unknown, settlement) -> do
                        reconciled <- case receipt.rootId of Nothing -> pure (Right Accepted); Just rootId -> Resources.reconcileSettlementTx rootId receipt.request.attemptId settlement
                        case reconciled of
                          Left err -> Tx.condemn >> pure (Left (CallResourcesRefused err))
                          Right _ -> do
                            Tx.statement (receipt.assignmentId, current & #usage .~ usage & #active .~ active & #unknown .~ unknown) updateAssignment
                            writeCall (SelectionCall receipt (Just (retainObservation previous)))
                            pure (Right Accepted)
                _ -> pure (Left CallMissing)
  where
    -- A budget-only reconciliation can lack the original observation.
    -- Preserve it in both the stored receipt and the replay comparison.
    retainObservation previous = case outcome.observation of
      Nothing -> outcome {observation = previous.observation}
      Just _ -> outcome
    reconcileUsage assignment previous = do
      let fromUnknown = previous.phase == CallTransportUnknown
          refused = outcome.phase == CallRefused
          measured = if refused then Map.fromList [(Tokens, zeroAmount), (CostMicroUsd, zeroAmount)] else outcome.known
      unless (outcome.phase /= CallTransportUnknown && previous.phase /= CallRefused && (fromUnknown || not (null previous.missing)) && (not refused || (fromUnknown && null outcome.missing && Map.null outcome.known))) (Left CallIdentityConflict)
      unless (all (\(dimension, amount) -> Map.lookup dimension measured == Just amount) (Map.toList previous.known) && preserves previous.reportedModel outcome.reportedModel && preserves previous.providerCallId outcome.providerCallId && preserves previous.compliance outcome.compliance) (Left CallIdentityConflict)
      let settlement = if null outcome.missing then KnownUsage measured else PartialUsage measured outcome.missing "terminal billing facts unavailable"
      unless (fromUnknown || null outcome.missing) (Left CallIdentityConflict)
      let reservation = if fromUnknown then receipt.request.quantities else Map.filterWithKey (\dimension _ -> dimension `elem` previous.missing) receipt.request.quantities
          newlyKnown = if fromUnknown then measured else Map.filterWithKey (\dimension _ -> dimension `elem` previous.missing) measured
      unless (fromUnknown || all (`Map.member` measured) previous.missing) (Left CallIdentityConflict)
      usage <- either (Left . CallResourcesRefused) Right (if fromUnknown then settleAssignment reservation settlement assignment.usage else settleUsage reservation newlyKnown assignment.usage)
      active <- if fromUnknown then either (Left . CallResourcesRefused . InvalidResourceRequest) Right (previousAttempt assignment.active) else Right assignment.active
      unknown <- if null outcome.missing then either (Left . CallResourcesRefused . InvalidResourceRequest) Right (previousAttempt assignment.unknown) else Right assignment.unknown
      pure (usage, active, unknown, settlement)
    preserves old new = maybe True (\value -> new == Just value) old

assignmentLimits :: CallLimits -> Limits
assignmentLimits limits =
  let unbounded = Map.fromList [(d, ExplicitlyUnbounded) | d <- [minBound .. maxBound]]
   in maybe unbounded (\n -> Map.insert Tokens (Limited n) unbounded) limits.tokens

settleAssignment :: Quantities -> Settlement -> Usage -> Either ResourceError Usage
settleAssignment reservation settlement usage = case settlement of
  UnknownUsage _ -> Right usage
  KnownUsage known -> settleUsage reservation known usage
  PartialUsage known missing _ -> do
    unless (not (null missing) && all (`elem` [Tokens, CostMicroUsd]) missing && all (`Map.notMember` known) missing) (Left (InvalidResourceRequest "invalid partial billing facts"))
    settleUsage (Map.filterWithKey (\d _ -> d `notElem` missing) reservation) known usage

-- | At most 100 facts; the aggregate count also exposes omitted history.
inspectSelection :: (Store :> es) => AssignmentKey -> Eff es (Either CallAdmissionFailure (Maybe (Assignment, [SelectionCall])))
inspectSelection key = runTransaction do
  assignment <- readRows key lockAssignment
  case assignment of
    Left err -> pure (Left err)
    Right Nothing -> pure (Right Nothing)
    Right (Just value) -> do
      calls <- readRows key listCalls
      pure ((Just . (value,)) <$> calls)

assignmentParam :: E.Params AssignmentKey
assignmentParam = assignmentKeyText >$< textParam

textParam :: E.Params Text
textParam = E.param (E.nonNullable E.text)

jsonParam :: (ToJSON a) => E.Params a
jsonParam = toJSON >$< E.param (E.nonNullable E.jsonb)

jsonRow :: (FromJSON a) => D.Row (Either () a)
jsonRow = decode <$> D.column (D.nonNullable D.jsonb)
  where
    decode value = case Aeson.fromJSON value of Aeson.Error _ -> Left (); Aeson.Success v -> Right v

-- Refuse the complete optional/list result inside the transaction. Inspection
-- may be coupled to earlier writes, so corruption must condemn even a reader.
readRows :: (Traversable rows) => parameters -> Statement parameters (rows (Either () a)) -> Transaction (Either CallAdmissionFailure (rows a))
readRows parameters statement = do
  rows <- Tx.statement parameters statement
  case traverse id rows of
    Left () -> Tx.condemn >> pure (Left CallStateCorrupt)
    Right values -> pure (Right values)

insertAssignment :: Statement (AssignmentKey, Assignment) ()
insertAssignment = preparable "INSERT INTO shikigami.execution_selections (assignment_id,state) VALUES ($1,$2) ON CONFLICT DO NOTHING" (contrazip2 assignmentParam jsonParam) D.noResult

lockAssignment :: Statement AssignmentKey (Maybe (Either () Assignment))
lockAssignment = preparable "SELECT state FROM shikigami.execution_selections WHERE assignment_id=$1 FOR UPDATE" assignmentParam (D.rowMaybe jsonRow)

updateAssignment :: Statement (AssignmentKey, Assignment) ()
updateAssignment = preparable "UPDATE shikigami.execution_selections SET state=$2 WHERE assignment_id=$1" (contrazip2 assignmentParam jsonParam) D.noResult

readCall :: AttemptId -> Transaction (Either CallAdmissionFailure (Maybe SelectionCall))
readCall identifier = readRows (attemptIdText identifier) getCall

getCall :: Statement Text (Maybe (Either () SelectionCall))
getCall = preparable "SELECT state FROM shikigami.execution_selection_calls WHERE attempt_id=$1 FOR UPDATE" textParam (D.rowMaybe jsonRow)

writeCall :: SelectionCall -> Transaction ()
writeCall call = do
  forM_ (call.outcome >>= (.observation)) (Reporting.publish "selection" (attemptIdText call.receipt.request.attemptId) (assignmentKeyText call.receipt.assignmentId))
  Tx.statement (call.receipt.assignmentId, attemptIdText call.receipt.request.attemptId, operationKey call.receipt.request.operationId, callOrdinalInt64 call.receipt.ordinal, call) putCall

putCall :: Statement (AssignmentKey, Text, Text, Int64, SelectionCall) ()
putCall = preparable "INSERT INTO shikigami.execution_selection_calls (assignment_id,attempt_id,operation_id,ordinal,state) VALUES ($1,$2,$3,$4,$5) ON CONFLICT (attempt_id) DO UPDATE SET state=EXCLUDED.state" (contrazip5 assignmentParam textParam textParam (E.param (E.nonNullable E.int8)) jsonParam) D.noResult

listCalls :: Statement AssignmentKey [Either () SelectionCall]
listCalls = preparable "SELECT state FROM shikigami.execution_selection_calls WHERE assignment_id=$1 ORDER BY ordinal LIMIT 100" assignmentParam (D.rowList jsonRow)

operationKey :: OperationId -> Text
operationKey = operationIdText

countOperationCalls :: Statement (AssignmentKey, Text) Integer
countOperationCalls = preparable "SELECT count(*) FROM shikigami.execution_selection_calls WHERE assignment_id=$1 AND operation_id=$2" (contrazip2 assignmentParam textParam) (D.singleRow (toInteger <$> D.column (D.nonNullable D.int8)))

-- Check against the assignment and root *after* reserving the optional
-- call. The foreground already holds its active slot. Future answer and
-- repair calls need its full pinned quantities, but can reuse that slot.
hasAnswerHeadroomTx :: ExecutionSelection -> Int -> AttemptRequest -> Transaction Bool
hasAnswerHeadroomTx selection remaining foreground = do
  assignment <- readRows selection.assignmentId lockAssignment
  root <- traverse Resources.inspectRootTx selection.rootId
  let future = refineAmounts (Map.map ((toInteger remaining *) . amountUnits) (Map.delete ActiveWork foreground.quantities))
      fits limits usage quantities = either (const False) (const True) (admit limits usage quantities)
  pure case (assignment, sequence root, future) of
    (Right (Just current), Right stored, Right amounts) ->
      let projected = iterate nextAttempt current.attempts !! remaining
       in remaining > 0
            && remaining <= 11
            && current.selection == selection
            && not (maybe False (attemptLimitExceeded projected) current.limits.calls)
            && fits (assignmentLimits current.limits) current.usage amounts
            && maybe True (\r -> fits r.envelope.limits r.usage amounts) stored
    _ -> False
