{-# LANGUAGE DataKinds #-}

-- | Application replay records. No decoder for Baikai Response, Context,
-- Options or ModelCallEvidence is implied by these codecs.
module Shikigami.Execution.Transcript (module Shikigami.Execution.Transcript, module Shikigami.Execution.Coordinate) where

import Baikai.Api (Api)
import Baikai.Content qualified as Content
import Baikai.Context qualified as Context
import Baikai.Error qualified as Error
import Baikai.Message qualified as Message
import Baikai.Response qualified as Response
import Baikai.StopReason (StopReason (..))
import Baikai.Tool qualified as BaikaiTool
import Baikai.Usage (zeroUsage)
import Data.Aeson ((.!=), (.:), (.:?), (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString.Lazy qualified as Lazy
import Data.Generics.Labels ()
import Data.Int (Int64)
import Data.List (nub, sort)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Maybe (listToMaybe)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text
import Data.UUID qualified as UUID
import Data.UUID.V5 qualified as UUID
import Data.Vector qualified as Vector
import Keiki.Shape (CanonicalTypeName (..))
import Keiro.Workflow.Types (WorkflowId, unWorkflowId)
import Kioku.Id (SessionId)
import Numeric.Natural (Natural)
import Shikigami.Agent.Approval (ReviewRequestId)
import Shikigami.Agent.Name (AgentName)
import Shikigami.Agent.Principal (AgentIdentity)
import Shikigami.Attestation.PolicyValue (Ceiling)
import Shikigami.Attestation.Profile qualified as Profile
import Shikigami.Attestation.Resolve (ResolvedProfile, ResolvedProfileView (..), resolvedProfileView)
import Shikigami.Behavior.Provider.Coordinate
import Shikigami.Capability.Overlay (ResolvedCapabilitySet)
import Shikigami.Decision.Contract (DecisionOutcome, DecisionTimeout, PreparedDecision, versionedDigest)
import Shikigami.Execution.AssignmentKey (AssignmentKey)
import Shikigami.Execution.Coordinate
import Shikigami.Execution.Identity (OperationId, operationIdWithPrefix)
import Shikigami.Execution.Payload (PayloadByteCount, PayloadDigest, PayloadId)
import Shikigami.Execution.Policy.Types
import Shikigami.Execution.Progress
import Shikigami.Execution.ResultPage qualified as Page
import Shikigami.Execution.Selection (ExecutionSelection (..))
import Shikigami.Execution.ToolPosition
import Shikigami.FormatVersion (FormatVersion (V1))
import Shikigami.Objective.Scope qualified as ObjectiveScope
import Shikigami.Prelude hiding (Options, (.=))
import Shikigami.StateRevision
import Shikigami.Workflow.Identity (knownWorkflowId, parseWorkflowId)
import Shikigami.Workspace.Instructions (WorkspaceAdmission (..), instructionPrompt)
import Shikigami.Workspace.Reference (WorkspaceRef (..))
import Shikigami.Workspace.SiteValue (WorkspaceSite (..))
import Shikigami.Workspace.Value (WorkspaceCoordinate, workspaceCoordinate, workspaceCoordinateText)
import Shikumi.Tool.Output qualified as Tool

executionIdFor :: AssignmentKey -> ExecutionId
executionIdFor assignment = executionIdentity ("execution:" <> versionedDigest "shikigami.execution/1" (toJSON assignment))

-- Technical journal identity is independent of resource keys, whose digest
-- prefixes contain separators reserved by Keiro's stream naming protocol.
executionWorkflowId :: ExecutionId -> WorkflowId
executionWorkflowId execution = knownWorkflowId (UUID.toText (UUID.generateNamed UUID.namespaceURL (nameBytes ("shikigami.execution:" <> execution.value))))

operationIdFor :: ExecutionId -> StateRevision "execution-operation" -> OperationId
operationIdFor execution cursor = operationIdWithPrefix ('o' :| "peration:") (versionedDigest "shikigami.execution-operation/1" (toJSON (execution, cursor)))

-- A trusted callback receives the logical key outside the model arguments.
-- Actual transport attempts and owner generations are separate coordinates.
data OperationContext = OperationContext
  { executionId :: !ExecutionId,
    operationId :: !OperationId,
    idempotencyKey :: !OperationId,
    fingerprint :: !(ExecutionDigest "input"),
    scopeDigest :: !(ExecutionDigest "tool-scope")
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

data PayloadRef = PayloadRef
  { payloadId :: !PayloadId,
    digest :: !PayloadDigest,
    bytes :: !PayloadByteCount
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

data ProviderReplay = ProviderReplay
  { api :: !Api,
    model :: !(ProviderCoordinate "provider-model-id"),
    items :: ![Aeson.Value]
  }
  deriving stock (Eq, Generic)
  deriving anyclass (ToJSON, FromJSON)

instance Show ProviderReplay where show _ = "ProviderReplay <protected>"

data ToolInvocation = ToolInvocation
  { callId :: !(ProviderCoordinate "provider-tool-call-id"),
    name :: !(ExecutionCoordinate "tool-name"),
    arguments :: !Aeson.Value
  }
  deriving stock (Eq, Generic)
  deriving anyclass (ToJSON, FromJSON)

instance Show ToolInvocation where show invocation = "ToolInvocation " <> show invocation.name <> " <protected>"

data ReplayBlock
  = TextBlock !Text
  | ThinkingBlock !Text !(Maybe Text) !Bool !(Maybe ProviderReplay)
  | ToolBlock !ToolInvocation
  | ImageBlock !Content.ImageContent
  | DataBlock !Content.DataContent
  | UserDataBlock !Aeson.Value
  deriving stock (Eq, Generic)
  deriving anyclass (ToJSON, FromJSON)

instance Show ReplayBlock where show _ = "ReplayBlock <protected>"

data ReplayAssistant = ReplayAssistant
  { format :: !ReplayAssistantFormat,
    blocks :: ![ReplayBlock],
    stopReason :: !StopReason,
    responseId :: !(Maybe (ProviderCoordinate "provider-response-id")),
    timestamp :: !(Maybe UTCTime),
    usage :: !Aeson.Value,
    failure :: !(Maybe (Retryability, Text))
  }
  deriving stock (Eq, Generic)
  deriving anyclass (ToJSON)

instance Show ReplayAssistant where show assistant = "ReplayAssistant " <> show assistant.format <> " <protected>"

instance FromJSON ReplayAssistant where
  parseJSON value = do
    assistant <- Aeson.genericParseJSON Aeson.defaultOptions value
    unless (validAssistantHeader assistant) (fail "unsupported assistant replay version or size")
    unless (length assistant.blocks <= 256 && all assistantBlock assistant.blocks) (fail "unsupported assistant replay blocks")
    pure assistant
    where
      assistantBlock ImageBlock {} = False
      assistantBlock UserDataBlock {} = False
      assistantBlock DataBlock {} = True
      assistantBlock _ = True

data ReplayMessage
  = UserTurn ![ReplayBlock] !(Maybe UTCTime)
  | ContinuationTurn ![Page.Cursor]
  | RequestTurn ![ReplayBlock] !(Maybe UTCTime)
  | AssistantTurn !ReplayAssistant
  | ToolTurn !(ProviderCoordinate "provider-tool-call-id") !(ExecutionCoordinate "tool-name") ![ReplayBlock] !ToolResultState !(Maybe UTCTime)
  deriving stock (Eq, Generic)
  deriving anyclass (ToJSON, FromJSON)

instance Show ReplayMessage where show _ = "ReplayMessage <protected>"

data ReplayContext = ReplayContext
  { format :: !ReplayContextFormat,
    systemPrompt :: !(Maybe Text),
    messages :: ![ReplayMessage]
  }
  deriving stock (Eq, Generic)
  deriving anyclass (ToJSON)

instance Show ReplayContext where show context = "ReplayContext " <> show context.format <> " <protected>"

instance FromJSON ReplayContext where
  parseJSON value = do
    context <- Aeson.genericParseJSON Aeson.defaultOptions value
    unless (validContextHeader context) (fail "unsupported context replay version or request anchor")
    either (const (fail "unsupported context replay content")) (const (pure context)) (restoreContext context)

-- Version 1 keeps its original first-user anchor. Version 2 marks the current
-- request explicitly, so earlier conversation turns can remain chronological
-- and compactable without losing that request on later model/tool turns.
contextRequest :: [ReplayMessage] -> Maybe ReplayMessage
contextRequest messages = listToMaybe [message | message@RequestTurn {} <- messages] <|> listToMaybe [message | message@UserTurn {} <- messages]

validContextHeader :: ReplayContext -> Bool
validContextHeader context =
  length context.messages <= 10000 && case context.format of
    LegacyContext -> requests == 0 && not userData
    RequestContext -> requests == 1 && not userData
    StructuredContext -> requests == 1
  where
    requests = length [() | RequestTurn {} <- context.messages]
    userData = any (\case UserTurn blocks _ -> any isDataBlock blocks; RequestTurn blocks _ -> any isDataBlock blocks; _ -> False) context.messages

isDataBlock :: ReplayBlock -> Bool
isDataBlock DataBlock {} = True
isDataBlock UserDataBlock {} = True
isDataBlock _ = False

validAssistantHeader :: ReplayAssistant -> Bool
validAssistantHeader assistant =
  length assistant.blocks <= 256
    && case assistant.format of
      LegacyAssistant -> not (any isDataBlock assistant.blocks)
      StructuredAssistant -> toInteger (Lazy.length (Aeson.encode assistant)) <= 1048576

data SkillInstructions = SkillInstructions
  { name :: !(ExecutionCoordinate "skill-name"),
    description :: !Text,
    body :: !Text
  }
  deriving stock (Eq, Generic)
  deriving anyclass (ToJSON, FromJSON)

instance Show SkillInstructions where show _ = "SkillInstructions <protected>"

data ToolBinding = ToolBinding
  { name :: !(ExecutionCoordinate "tool-name"),
    revision :: !(ExecutionCoordinate "tool-revision"),
    schemaDigest :: !(ExecutionDigest "tool-schema"),
    recovery :: !RecoveryClass,
    invoiceCost :: !ToolInvoiceCost
  }
  deriving stock (Eq, Show, Generic)

instance ToJSON ToolBinding where
  toJSON binding = case Aeson.genericToJSON Aeson.defaultOptions binding of
    Aeson.Object fields | binding.invoiceCost == UnreportedInvoiceCost -> Aeson.Object (KeyMap.delete "invoiceCost" fields)
    value -> value

instance FromJSON ToolBinding where
  parseJSON = Aeson.withObject "ToolBinding" \fields -> Aeson.genericParseJSON Aeson.defaultOptions (Aeson.Object (if KeyMap.member "invoiceCost" fields then fields else KeyMap.insert "invoiceCost" (toJSON UnreportedInvoiceCost) fields))

data ToolOperationInput = ToolOperationInput
  { response :: !PayloadRef,
    position :: !ToolPosition,
    invocation :: !ToolInvocation,
    binding :: !ToolBinding
  }
  deriving stock (Eq, Generic)
  deriving anyclass (ToJSON, FromJSON)

instance Show ToolOperationInput where show _ = "ToolOperationInput <protected>"

-- The accepted assistant owns the list bound; the position owns its scalar bound.
toolContinuation :: ToolOperationInput -> ReplayAssistant -> NextWork
toolContinuation input assistant = case nextToolPosition input.position of
  Just position | toolPositionNumber position < length (toolInvocations assistant) -> NeedTool input.response position
  _ -> NeedModel

toolScopeDigest :: ToolBinding -> ExecutionDigest "tool-scope"
toolScopeDigest = executionDigestFor "shikigami.execution-tool-scope/1" . toJSON

data PermissionResolution = PermissionApproved | PermissionDenied | PermissionExpired
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

data PermissionBinding = PermissionBinding
  { reviewRequestId :: !ReviewRequestId,
    fingerprint :: !(ExecutionDigest "input"),
    scopeDigest :: !(ExecutionDigest "tool-scope"),
    policyDigest :: !(ExecutionDigest "policy"),
    expiresAt :: !UTCTime,
    resolution :: !(Maybe PermissionResolution)
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

-- One token per encoded UTF-8 byte plus fixed request framing. No catalog
-- lookup is needed to reconstruct the budget for an accepted operation.
data InputEstimator = Utf8BytePerTokenV1
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

data InputBounds = InputBounds
  { format :: !(FormatVersion "context-selection"),
    estimator :: !InputEstimator,
    windowTokens :: !Int,
    outputTokens :: !Int
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON)

instance FromJSON InputBounds where
  parseJSON value = do
    bounds <- Aeson.genericParseJSON Aeson.defaultOptions value
    unless (bounds.outputTokens > 0 && bounds.windowTokens > bounds.outputTokens && bounds.windowTokens <= 2147483647) (fail "invalid model context limits")
    pure bounds

-- A supervised Skill may require one commit and a bounded set of rules.
-- Each digest identifies the exact immutable operator policy and rule.
data CompletionRequirement = CompletionRequirement
  { format :: !(FormatVersion "validated-commit"),
    rules :: ![(WorkspaceCoordinate "process-rule", WorkspaceCoordinate "rule-revision")]
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON)

instance FromJSON CompletionRequirement where
  parseJSON value = do
    requirement <- Aeson.genericParseJSON Aeson.defaultOptions value
    let names = map (workspaceCoordinateText . fst) requirement.rules
    unless (validValidationRules names && all ((== 71) . Text.length . workspaceCoordinateText . snd) requirement.rules) (fail "invalid validation rules")
    pure requirement

validValidationRules :: [Text] -> Bool
validValidationRules names = not (null names) && length names <= 16 && nub names == names && all valid names
  where
    valid name = not (Text.null name) && Text.length name <= 64 && Text.all (\c -> c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || elem c ("._-" :: String)) name

data ExecutionSnapshot = ExecutionSnapshot
  { format :: !(FormatVersion "execution-snapshot"),
    executionId :: !ExecutionId,
    runId :: !WorkflowId,
    agent :: !AgentName,
    identity :: !AgentIdentity,
    sessionId :: !SessionId,
    selection :: !ExecutionSelection,
    sanctionedProfile :: !(Maybe ResolvedProfile),
    instructions :: !SkillInstructions,
    initialContext :: !ReplayContext,
    capabilities :: !ResolvedCapabilitySet,
    offeredTools :: !Aeson.Value,
    policy :: !HarnessPolicy,
    toolBindings :: ![ToolBinding],
    workspace :: !(Maybe WorkspaceAdmission),
    objectiveScope :: !(Maybe ObjectiveScope.ObjectiveScope),
    inputBounds :: !(Maybe InputBounds),
    completion :: !(Maybe CompletionRequirement)
  }
  deriving stock (Eq, Generic)

instance ToJSON ExecutionSnapshot where
  toJSON snapshot =
    Aeson.object
      ( [ "format" .= snapshot.format,
          "executionId" .= snapshot.executionId,
          "runId" .= unWorkflowId snapshot.runId,
          "agent" .= snapshot.agent,
          "identity" .= snapshot.identity,
          "sessionId" .= snapshot.sessionId,
          "selection" .= snapshot.selection,
          "sanctionedProfile" .= snapshot.sanctionedProfile,
          "instructions" .= snapshot.instructions,
          "initialContext" .= snapshot.initialContext,
          "capabilities" .= snapshot.capabilities,
          "offeredTools" .= snapshot.offeredTools,
          "policy" .= snapshot.policy
        ]
          <> ["toolBindings" .= snapshot.toolBindings | not (null snapshot.toolBindings)]
          <> ["workspace" .= value | Just value <- [snapshot.workspace]]
          <> ["objectiveScope" .= value | Just value <- [snapshot.objectiveScope]]
          <> ["inputBounds" .= value | Just value <- [snapshot.inputBounds]]
          <> ["completion" .= value | Just value <- [snapshot.completion]]
      )

instance Show ExecutionSnapshot where show snapshot = "ExecutionSnapshot " <> show snapshot.executionId <> " <protected>"

instance FromJSON ExecutionSnapshot where
  parseJSON = Aeson.withObject "ExecutionSnapshot" \fields -> do
    snapshot <- ExecutionSnapshot <$> fields .: "format" <*> fields .: "executionId" <*> (fields .: "runId" >>= parseWorkflowId) <*> fields .: "agent" <*> fields .: "identity" <*> fields .: "sessionId" <*> fields .: "selection" <*> fields .:? "sanctionedProfile" <*> fields .: "instructions" <*> fields .: "initialContext" <*> fields .: "capabilities" <*> fields .: "offeredTools" <*> fields .: "policy" <*> (fields .:? "toolBindings" .!= []) <*> fields .:? "workspace" <*> fields .:? "objectiveScope" <*> fields .:? "inputBounds" <*> fields .:? "completion"
    when (any (\case ContinuationTurn {} -> True; _ -> False) snapshot.initialContext.messages) (fail "continuations require settled execution evidence")
    unless (snapshot.format == V1 && snapshot.executionId == executionIdFor snapshot.selection.assignmentId && snapshot.selection.profile == (((.ref) . resolvedProfileView) <$> snapshot.sanctionedProfile)) (fail "unsupported execution snapshot version or identity")
    case snapshot.selection.effectiveOptions of
      Aeson.Object options -> unless (all (\key -> case KeyMap.lookup key options of Nothing -> True; Just Aeson.Null -> True; Just (Aeson.Object fields) -> KeyMap.null fields; _ -> False) ["headers", "metadata", "apiKey"]) (fail "execution snapshot contains unsupported private model options")
      _ -> fail "execution snapshot options are unsupported"
    unless (length snapshot.toolBindings <= 128 && length (nub (map (\(binding :: ToolBinding) -> executionCoordinateText binding.name) snapshot.toolBindings)) == length snapshot.toolBindings && all validBinding snapshot.toolBindings) (fail "invalid immutable tool bindings")
    unless (null snapshot.toolBindings) $ case Aeson.fromJSON snapshot.offeredTools of
      Aeson.Success tools -> unless (sort (map (\(tool :: BaikaiTool.Tool) -> tool.name) tools) == sort (map (\(binding :: ToolBinding) -> executionCoordinateText binding.name) snapshot.toolBindings) && all (\(tool :: BaikaiTool.Tool) -> any (\(binding :: ToolBinding) -> executionCoordinateText binding.name == tool.name && binding.schemaDigest == executionDigestFor "shikigami.tool-schema/1" tool.parameters) snapshot.toolBindings) tools) (fail "execution tool bindings differ from the frozen menu")
      Aeson.Error _ -> fail "execution tool menu is unsupported"
    forM_ snapshot.workspace \admission -> do
      unless (admission.runId == snapshot.runId && admission.assignmentId == snapshot.selection.assignmentId && Just admission.rootId == snapshot.selection.rootId && admission.owner == snapshot.identity) (fail "workspace differs from its accepted execution")
      -- @shikigami.workspace.local/1@ is the local-operator host (ADR-124); its
      -- admissions carry the LocalHostFilesV1 policy and no other. A site a
      -- pack serves names its own provider (plan 122), bounded like a
      -- resource; the central site admits only the two kernel providers.
      let centralProviders = [workspaceCoordinate "shikigami.workspace/1", workspaceCoordinate "shikigami.workspace.local/1"]
          providerText = workspaceCoordinateText admission.workspace.provider
          providerAdmitted = case admission.site of
            CentralSite -> admission.workspace.provider `elem` centralProviders
            PackSite _ _ -> not (Text.null providerText) && Text.length providerText <= 128
      unless (providerAdmitted && not (Text.null (workspaceCoordinateText admission.workspace.resource)) && Text.length (workspaceCoordinateText admission.workspace.resource) <= 128 && Text.length (workspaceCoordinateText admission.bindingDigest) == 71 && "sha256:" `Text.isPrefixOf` workspaceCoordinateText admission.bindingDigest) (fail "unsupported workspace binding")
      unless (maybe False (instructionPrompt admission.instructions `Text.isSuffixOf`) snapshot.initialContext.systemPrompt) (fail "workspace instructions are absent from fixed context")
    when (isJust snapshot.policy.prefixSummaries && isNothing snapshot.inputBounds) (fail "prefix summaries require frozen input limits")
    when (isJust snapshot.completion && (isNothing snapshot.workspace || isNothing snapshot.inputBounds)) (fail "a validated commit requires durable workspace execution")
    forM_ snapshot.objectiveScope \scope -> unless (ObjectiveScope.matchesExecution scope snapshot.runId snapshot.identity snapshot.sessionId snapshot.selection.rootId snapshot.selection.permittedAliases snapshot.selection.assignmentId) (fail "objective scope differs from its accepted execution")
    pure snapshot
    where
      validBinding binding = all (\value -> not (Text.null value) && Text.length value <= 256) [executionCoordinateText binding.name, executionCoordinateText binding.revision, executionDigestText binding.schemaDigest]

validateSnapshot :: ExecutionSnapshot -> Either ExecutionError ()
validateSnapshot snapshot = case Aeson.fromJSON (toJSON snapshot) of
  Aeson.Success decoded | decoded == snapshot -> Right ()
  _ -> Left UnsupportedReplay

-- A command's terminal choice is distinct from resource-root cancellation.
data Termination = StopAsFailure | StopAsCancelled
  deriving stock (Eq, Show)

data ExecutionPhase = Active | Parked | Unresolved | Succeeded | Failed | Cancelled
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

data NextWork = NeedModel | NeedTool !PayloadRef !ToolPosition | NeedValidation !PayloadRef | WorkFinished
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

data RuleResult = RuleResult
  {rule :: !Text, exitCode :: !(Maybe Int), passed :: !Bool}
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

data ValidationDecision = ValidationDecision
  { repository :: !Text,
    base :: !Text,
    revision :: !Int64,
    commit :: !(Maybe (WorkspaceCoordinate "git-object")),
    parent :: !(Maybe (WorkspaceCoordinate "git-object")),
    tree :: !(Maybe (WorkspaceCoordinate "git-object")),
    checks :: ![RuleResult]
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

data ExecutionState = ExecutionState
  { format :: !(FormatVersion "execution-state"),
    executionId :: !ExecutionId,
    revision :: !(StateRevision "execution"),
    phase :: !ExecutionPhase,
    cursor :: !(StateRevision "execution-operation"),
    next :: !NextWork,
    snapshot :: !PayloadRef,
    activeOperation :: !(Maybe OperationId),
    result :: !(Maybe PayloadRef),
    repairs :: !RepairCount,
    modelTurns :: !ModelTurnCount,
    wake :: !(Maybe PayloadRef),
    failure :: !(Maybe ExecutionError),
    pendingReceipts :: !PendingReceiptCount,
    verdict :: !(Maybe ValidationDecision)
  }
  deriving stock (Eq, Show, Generic)

instance ToJSON ExecutionState where
  toJSON state = case Aeson.genericToJSON Aeson.defaultOptions state of
    Aeson.Object original ->
      Aeson.Object
        ( foldr
            KeyMap.delete
            original
            ( ["verdict" | isNothing state.verdict]
                <> ["pendingReceipts" | state.pendingReceipts == noPendingReceipts]
                <> ["failure" | isNothing state.failure]
                <> ["wake" | isNothing state.wake]
            )
        )
    value -> value

instance FromJSON ExecutionState where
  parseJSON = Aeson.withObject "ExecutionState" \fields -> do
    state <- Aeson.genericParseJSON Aeson.defaultOptions (Aeson.Object (foldr (\key current -> if KeyMap.member key current then current else KeyMap.insert key Aeson.Null current) (if KeyMap.member "pendingReceipts" fields then fields else KeyMap.insert "pendingReceipts" (toJSON (0 :: Int)) fields) ["wake", "failure"]))
    unless (state.format == V1 && revisionNumber state.cursor <= 10000) (fail "unsupported execution state version or cursor")
    pure state

-- A typed program is prepared before admission. Its provider calls retain
-- separate root receipts; the wrapper itself never bills a synthetic model call.
data DecisionWorkLimits = DecisionWorkLimits
  { timeout :: !DecisionTimeout,
    calls :: !(Ceiling "decision-calls" Natural)
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

data DecisionWork
  = DecisionWork
      { prepared :: !PreparedDecision,
        parameterState :: !Aeson.Value
      }
  | BoundedDecisionWork
      { prepared :: !PreparedDecision,
        parameterState :: !Aeson.Value,
        limits :: !DecisionWorkLimits
      }
  deriving stock (Eq, Show, Generic)

instance ToJSON DecisionWork where
  toJSON work =
    Aeson.object
      ( ["prepared" .= work.prepared, "parameterState" .= work.parameterState] <> case work of
          BoundedDecisionWork {limits} -> ["limits" .= limits]
          DecisionWork {} -> []
      )

instance FromJSON DecisionWork where
  parseJSON = Aeson.withObject "typed decision work" $ \fields -> do
    prepared <- fields .: "prepared"
    parameters <- fields .: "parameterState"
    limits <- fields .:? "limits"
    pure (maybe (DecisionWork prepared parameters) (BoundedDecisionWork prepared parameters) limits)

data OperationKind = ModelTurn | ToolOperation | ModelSummary | ModelRepair | TypedDecision
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

data OperationSpec = OperationSpec
  { operationId :: !OperationId,
    kind :: !OperationKind,
    recovery :: !RecoveryClass,
    name :: !(ExecutionCoordinate "tool-name"),
    policyDigest :: !(ExecutionDigest "policy"),
    scopeDigest :: !(ExecutionDigest "tool-scope"),
    responsePosition :: !(Maybe ToolPosition)
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

-- | Not marked uncertain includes reserved/in-flight work. It does not assert
-- successful completion; the separate outcome and attempt records own that fact.
data OperationUncertainty = NotMarkedUncertain | MarkedUncertain
  deriving stock (Eq, Show)

instance ToJSON OperationUncertainty where
  toJSON value = toJSON (value == MarkedUncertain)
  toEncoding value = toEncoding (value == MarkedUncertain)

instance FromJSON OperationUncertainty where
  parseJSON value = do
    marked <- parseJSON value
    pure (if marked then MarkedUncertain else NotMarkedUncertain)

data Operation = Operation
  { format :: !(FormatVersion "execution-operation"),
    executionId :: !ExecutionId,
    position :: !(StateRevision "execution-operation"),
    specification :: !OperationSpec,
    fingerprint :: !(ExecutionDigest "input"),
    input :: !PayloadRef,
    outcome :: !(Maybe PayloadRef),
    continuation :: !(Maybe NextWork),
    uncertain :: !OperationUncertainty,
    permission :: !(Maybe PermissionBinding)
  }
  deriving stock (Eq, Show, Generic)

instance ToJSON Operation where
  toJSON operation = case Aeson.genericToJSON Aeson.defaultOptions operation of
    Aeson.Object fields | isNothing operation.permission -> Aeson.Object (KeyMap.delete "permission" fields)
    value -> value

instance FromJSON Operation where
  parseJSON = Aeson.withObject "Operation" \fields -> do
    operation <- Aeson.genericParseJSON Aeson.defaultOptions (Aeson.Object (if KeyMap.member "permission" fields then fields else KeyMap.insert "permission" Aeson.Null fields))
    unless (operation.format == V1 && operation.specification.operationId == operationIdFor operation.executionId operation.position) (fail "unsupported operation version or identity")
    pure operation

data ReplayToolResult = ReplayToolResult
  { format :: !(FormatVersion "replay-tool-result"),
    blocks :: ![ReplayBlock],
    failed :: !ToolResultState,
    structuredContent :: !(Maybe Aeson.Value),
    extensionBlocks :: ![Aeson.Value]
  }
  deriving stock (Eq, Generic)
  deriving anyclass (ToJSON)

instance Show ReplayToolResult where show _ = "ReplayToolResult <protected>"

instance FromJSON ReplayToolResult where
  parseJSON value = do
    result <- Aeson.genericParseJSON Aeson.defaultOptions value
    unless (result.format == V1 && length result.blocks <= 256 && length result.extensionBlocks <= 128 && all valid result.blocks) (fail "unsupported tool observation")
    pure result
    where
      valid (TextBlock _) = True; valid ImageBlock {} = True; valid _ = False

captureToolOutput :: Tool.ToolOutput -> ReplayToolResult
captureToolOutput output = ReplayToolResult V1 (map capture (Vector.toList output.result.content)) (toolResultState output.result.isError) output.structuredContent output.extensionBlocks
  where
    capture (Content.ToolResultText text) = TextBlock text.text
    capture (Content.ToolResultImage image) = ImageBlock image

observationBlocks :: ReplayToolResult -> [ReplayBlock]
observationBlocks result = result.blocks <> maybe [] (\value -> [TextBlock ("Structured JSON: " <> render value)]) result.structuredContent <> map (TextBlock . ("Extension JSON: " <>) . render) result.extensionBlocks
  where
    render = Text.decodeUtf8 . Lazy.toStrict . Aeson.encode

data OperationOutcome
  = ModelReturned !ReplayAssistant !(Maybe Aeson.Value)
  | ToolReturned ![ReplayBlock] !ToolResultState
  | RichToolReturned !ReplayToolResult
  | RetainedResult !Page.Result
  | ReadPage !Page.Cursor !Page.Page
  | OperationDenied !Text
  | OperationUnresolved !Text
  | TerminalResult !Aeson.Value
  | DecisionReturned !DecisionOutcome
  deriving stock (Eq, Generic)
  deriving anyclass (ToJSON, FromJSON)

instance Show OperationOutcome where show _ = "OperationOutcome <protected>"

data ExecutionError
  = ExecutionMissing
  | ExecutionIdentityConflict
  | ExecutionRevisionConflict
  | ExecutionNotActive
  | OperationMissing
  | AttemptMissing
  | AttemptConflict
  | AttemptClaimLost
  | ExecutionCapacityUnavailable
  | OperationConflict
  | UnresolvedOperation
  | UnsupportedReplay
  | CorruptReplay
  | ReplayReadRefused
  | PayloadTooLarge
  | ResourceAdmissionRefused !Text
  | ProjectionUnavailable
  | ExecutionCommandRefused
  | ExecutionTaskFailed !PayloadRef !(ExecutionDigest "repair")
  | ExecutionOutputInvalid
  | ExecutionPolicyRefused !Text
  | ExecutionStorageUnavailable
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

captureAssistant :: Response.Response -> ReplayAssistant
captureAssistant response =
  ReplayAssistant
    { format = if any isDataBlock blocks then StructuredAssistant else LegacyAssistant,
      blocks,
      stopReason = response.message.stopReason,
      responseId = providerCoordinate <$> response.responseId,
      timestamp = response.message.timestamp,
      usage = toJSON response.message.usage,
      failure = (\err -> (retryability (Error.isRetryable err), Text.take 512 (Error.message err))) <$> Response.responseError response
    }
  where
    blocks = map assistantBlock (Vector.toList response.message.content)
    assistantBlock = \case
      Content.AssistantText text -> TextBlock text.text
      Content.AssistantToolCall call -> ToolBlock (ToolInvocation (providerCoordinate call.id_) (executionCoordinate call.name) call.arguments)
      Content.AssistantThinking thinking -> ThinkingBlock thinking.thinking thinking.signature thinking.redacted (replay <$> thinking.replayState)
      Content.AssistantData dat -> DataBlock dat
    replay value = ProviderReplay value.replayApi (providerCoordinate value.replayModel) (Vector.toList value.replayItems)

restoreAssistant :: ReplayAssistant -> Either ExecutionError Message.AssistantPayload
restoreAssistant assistant = do
  unless (validAssistantHeader assistant) (Left UnsupportedReplay)
  blocks <- traverse restore assistant.blocks
  pure
    Message.AssistantPayload
      { Message.content = Vector.fromList blocks,
        -- Provider request history does not consume measured usage. Preserve its
        -- original JSON above; policy/accounting use the durable normalized facts.
        Message.usage = zeroUsage,
        Message.stopReason = assistant.stopReason,
        Message.errorMessage = snd <$> assistant.failure,
        Message.timestamp = assistant.timestamp
      }
  where
    restore = \case
      TextBlock text -> Right (Content.AssistantText (Content.TextContent text))
      ThinkingBlock text signature redacted replay -> Right (Content.AssistantThinking (Content.ThinkingContent text signature redacted ((\value -> Content.ThinkingReplay value.api (providerCoordinateText value.model) (Vector.fromList value.items)) <$> replay)))
      ToolBlock call -> Right (Content.AssistantToolCall (Content.ToolCall (providerCoordinateText call.callId) (executionCoordinateText call.name) call.arguments))
      DataBlock dat -> Right (Content.AssistantData dat)
      ImageBlock {} -> Left UnsupportedReplay
      UserDataBlock {} -> Left UnsupportedReplay

restoreContext :: ReplayContext -> Either ExecutionError Context.Context
restoreContext context = do
  unless (validContextHeader context) (Left UnsupportedReplay)
  messages <- traverse restore context.messages
  pure (Context.emptyContext & #systemPrompt .~ context.systemPrompt & #messages .~ Vector.fromList messages)
  where
    restore = \case
      ContinuationTurn cursors -> restore (UserTurn [TextBlock (Page.notice cursors)] Nothing)
      RequestTurn blocks timestamp -> do
        content <- traverse user blocks
        pure (Message.UserMessage (Message.UserPayload (Vector.fromList content) timestamp))
      AssistantTurn assistant -> Message.AssistantMessage <$> restoreAssistant assistant
      UserTurn blocks timestamp -> do
        content <- traverse user blocks
        pure (Message.UserMessage (Message.UserPayload (Vector.fromList content) timestamp))
      ToolTurn callId name blocks failed timestamp -> do
        content <- traverse tool blocks
        pure (Message.ToolResultMessage (Message.ToolResultPayload (providerCoordinateText callId) (executionCoordinateText name) (Vector.fromList content) (toolFailed failed) Message.ToolFinished timestamp))
    user (TextBlock text) = Right (Content.UserText (Content.TextContent text))
    user (ImageBlock image) = Right (Content.UserImage image)
    user (UserDataBlock dat) | context.format == StructuredContext = Right (Content.UserData dat)
    user _ = Left UnsupportedReplay
    tool (TextBlock text) = Right (Content.ToolResultText (Content.TextContent text))
    tool (ImageBlock image) = Right (Content.ToolResultImage image)
    tool _ = Left UnsupportedReplay

toolInvocations :: ReplayAssistant -> [ToolInvocation]
toolInvocations assistant = [call | ToolBlock call <- assistant.blocks]

assistantText :: ReplayAssistant -> Text
assistantText assistant = Text.concat [text | TextBlock text <- assistant.blocks]

captureUserContent :: Content.UserContent -> ReplayBlock
captureUserContent = \case
  Content.UserText text -> TextBlock text.text
  Content.UserImage image -> ImageBlock image
  Content.UserData value -> UserDataBlock value
