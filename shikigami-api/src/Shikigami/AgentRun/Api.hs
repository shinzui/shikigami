-- | Addressed runs: the public resource starts at durable acceptance.
module Shikigami.AgentRun.Api
  ( AgentRunApi (..),
    AgentRunRequest (..),
    RequestKey,
    parseRequestKey,
    requestKeyText,
    AgentRunAccepted (..),
    RunRequestResponses,
    RunRequestResult (..),
    validRunKey,
    AgentRunStatus (..),
    RepositoryEvidenceView (..),
    RunOutcomeView (..),
    ValidationView (..),
    ValidationCheckView (..),
    RunFailureView (..),
    RunRequestView (..),
    RunShowResponses,
    RunShowResult (..),
    RunListResponses,
    RunListResult (..),
  )
where

import Data.Aeson ((.:), (.:?), (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as Keys
import Data.Either (isRight)
import Data.HashMap.Strict.InsOrd.Compat qualified as Map
import Data.OpenApi (ToSchema (..), fromAesonOptions, genericDeclareNamedSchema)
import Data.OpenApi qualified as O
import Data.SOP (I (..), NS (..))
import Relay.Pagination (Connection)
import Relay.Pagination.Servant (RelayPage, RelayPageError)
import Servant.API
import Servant.API.MultiVerb
import Shikigami.AgentRun.RequestKey
import Shikigami.AgentRun.Usage qualified as Usage
import Shikigami.Api.Problem
import Shikigami.Objective.Reference (ObjectiveAssociation)
import Shikigami.Prelude hiding ((.=))

validRunKey :: Text -> Bool
validRunKey = isRight . parseRequestKey

data AgentRunRequest = AgentRunRequest {idempotencyKey :: !RequestKey, payload :: !Aeson.Value, objective :: !(Maybe ObjectiveAssociation)}
  deriving stock (Eq, Show, Generic)

instance ToJSON AgentRunRequest where
  toJSON request = Aeson.object (["idempotencyKey" .= request.idempotencyKey, "payload" .= request.payload] <> maybe [] (\value -> ["objective" .= value]) request.objective)

instance FromJSON AgentRunRequest where
  parseJSON = Aeson.withObject "AgentRunRequest" \object -> do
    key <- object .: "idempotencyKey"
    payload <- object .: "payload"
    objective <- object .:? "objective"
    case payload of
      Aeson.Object _ -> pure (AgentRunRequest key payload objective)
      _ -> fail "payload must be a JSON object"

instance ToSchema AgentRunRequest where
  declareNamedSchema _ =
    pure $
      O.NamedSchema
        (Just "AgentRunRequest")
        ( mempty
            & O.type_
            ?~ O.OpenApiTypeSingle O.OpenApiObject
            & O.required
            .~ ["idempotencyKey", "payload"]
            & O.properties
            .~ Map.fromList
              [ ("idempotencyKey", O.Inline (mempty & O.type_ ?~ O.OpenApiTypeSingle O.OpenApiString & O.minLength ?~ 1 & O.maxLength ?~ 200)),
                ("objective", O.Inline (mempty & O.type_ ?~ O.OpenApiTypeSingle O.OpenApiObject & O.required .~ ["objectiveId", "assignmentId"] & O.properties .~ Map.fromList [("objectiveId", O.Inline (mempty & O.type_ ?~ O.OpenApiTypeSingle O.OpenApiString)), ("assignmentId", O.Inline (mempty & O.type_ ?~ O.OpenApiTypeSingle O.OpenApiObject & O.required .~ ["value"] & O.properties .~ Map.singleton "value" (O.Inline (mempty & O.type_ ?~ O.OpenApiTypeSingle O.OpenApiString))))])),
                ("payload", O.Inline (mempty & O.type_ ?~ O.OpenApiTypeSingle O.OpenApiObject & O.additionalProperties ?~ O.AdditionalPropertiesAllowed True))
              ]
        )

data AgentRunAccepted = AgentRunAccepted
  { runId :: !Text,
    agentName :: !Text,
    idempotencyKey :: !Text,
    status :: !Text,
    acceptedAt :: !UTCTime
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

instance ToSchema AgentRunAccepted where
  declareNamedSchema = genericDeclareNamedSchema (fromAesonOptions defaultOptions)

type RunRequestResponses =
  '[ WithHeaders '[Header "Location" Text] (AgentRunAccepted, Text) (Respond 202 "Run accepted" AgentRunAccepted),
     WithHeaders '[Header "Location" Text] (AgentRunAccepted, Text) (Respond 200 "Run already accepted" AgentRunAccepted),
     RespondAs ProblemJSON 404 "Agent not found" ProblemDetails,
     RespondAs ProblemJSON 409 "Agent not runnable" ProblemDetails,
     RespondAs ProblemJSON 409 "Idempotency key conflict" ProblemDetails,
     RespondAs ProblemJSON 413 "Payload too large" ProblemDetails,
     RespondAs ProblemJSON 503 "Store or directory unavailable" ProblemDetails,
     RespondAs ProblemJSON 400 "Invalid request body" ProblemDetails
   ]

data RunRequestResult
  = RunAccepted !(AgentRunAccepted, Text)
  | RunReplayed !(AgentRunAccepted, Text)
  | RunAgentMissing !ProblemDetails
  | RunAgentNotRunnable !ProblemDetails
  | RunConflict !ProblemDetails
  | RunPayloadTooLarge !ProblemDetails
  | RunRequestUnavailable !ProblemDetails
  | RunRequestInvalid !ProblemDetails
  deriving stock (Eq, Show)

instance AsUnion RunRequestResponses RunRequestResult where
  toUnion = \case
    RunAccepted body -> Z (I body)
    RunReplayed body -> S (Z (I body))
    RunAgentMissing body -> S (S (Z (I body)))
    RunAgentNotRunnable body -> S (S (S (Z (I body))))
    RunConflict body -> S (S (S (S (Z (I body)))))
    RunPayloadTooLarge body -> S (S (S (S (S (Z (I body))))))
    RunRequestUnavailable body -> S (S (S (S (S (S (Z (I body)))))))
    RunRequestInvalid body -> S (S (S (S (S (S (S (Z (I body))))))))
  fromUnion = \case
    Z (I body) -> RunAccepted body
    S (Z (I body)) -> RunReplayed body
    S (S (Z (I body))) -> RunAgentMissing body
    S (S (S (Z (I body)))) -> RunAgentNotRunnable body
    S (S (S (S (Z (I body))))) -> RunConflict body
    S (S (S (S (S (Z (I body)))))) -> RunPayloadTooLarge body
    S (S (S (S (S (S (Z (I body))))))) -> RunRequestUnavailable body
    S (S (S (S (S (S (S (Z (I body)))))))) -> RunRequestInvalid body
    S (S (S (S (S (S (S (S impossible))))))) -> case impossible of {}

data AgentRunApi mode = AgentRunApi
  { show :: mode :- Capture "runId" Text :> MultiVerb 'GET '[JSON] RunShowResponses RunShowResult,
    list :: mode :- RelayPage 50 200 :> MultiVerb 'GET '[JSON] RunListResponses RunListResult,
    request :: mode :- ReqBody '[JSON] AgentRunRequest :> MultiVerb 'POST '[JSON] RunRequestResponses RunRequestResult
  }
  deriving stock (Generic)

data AgentRunStatus = AgentRunStatus
  { runId :: !Text,
    agentName :: !Text,
    status :: !Text,
    trigger :: !(Maybe Text),
    acceptedAt :: !(Maybe UTCTime),
    startedAt :: !(Maybe UTCTime),
    completedAt :: !(Maybe UTCTime),
    sessionId :: !(Maybe Text),
    summary :: !(Maybe Text),
    failure :: !(Maybe RunFailureView),
    repositoryEvidence :: !(Maybe RepositoryEvidenceView),
    outcome :: !(Maybe RunOutcomeView),
    usage :: !(Maybe Usage.Summary)
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromJSON)

instance ToJSON AgentRunStatus where
  toJSON view = case Aeson.genericToJSON Aeson.defaultOptions view of
    Aeson.Object fields -> Aeson.Object (foldr Keys.delete fields (["repositoryEvidence" | isNothing view.repositoryEvidence] <> ["outcome" | isNothing view.outcome] <> ["usage" | isNothing view.usage]))
    value -> value

data RunOutcomeView = RunOutcomeView
  { format :: !Int,
    mode :: !Text,
    stoppedBy :: !(Maybe Text),
    stoppingStep :: !(Maybe Text),
    passedGates :: !Int,
    overriddenGates :: !Int,
    workspace :: !(Maybe ValidationView)
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromJSON)

instance ToJSON RunOutcomeView where
  toJSON view = case Aeson.genericToJSON Aeson.defaultOptions view of
    Aeson.Object fields | isNothing view.workspace -> Aeson.Object (Keys.delete "workspace" fields)
    value -> value

data ValidationView = ValidationView
  {repository :: !Text, base :: !Text, commit :: !(Maybe Text), parent :: !(Maybe Text), tree :: !(Maybe Text), checks :: ![ValidationCheckView]}
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

instance ToSchema ValidationView where
  declareNamedSchema proxy = do
    O.NamedSchema name schema <- genericDeclareNamedSchema (fromAesonOptions defaultOptions) proxy
    let field key = O.properties . ix key . O._Inline
        objectId key current = current & field key . O.minLength ?~ 40 & field key . O.maxLength ?~ 64
        bounded = foldr objectId schema ["base", "commit", "parent", "tree"]
    pure (O.NamedSchema name (bounded & field "repository" . O.minLength ?~ 1 & field "repository" . O.maxLength ?~ 256 & field "checks" . O.minItems ?~ 1 & field "checks" . O.maxItems ?~ 16))

data ValidationCheckView = ValidationCheckView
  {rule :: !Text, exitCode :: !(Maybe Int), passed :: !Bool}
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

instance ToSchema ValidationCheckView where
  declareNamedSchema proxy = do
    O.NamedSchema name schema <- genericDeclareNamedSchema (fromAesonOptions defaultOptions) proxy
    let field key = O.properties . ix key . O._Inline
    pure (O.NamedSchema name (schema & field "rule" . O.minLength ?~ 1 & field "rule" . O.maxLength ?~ 64 & field "exitCode" . O.minimum_ ?~ 0 & field "exitCode" . O.maximum_ ?~ 255))

instance ToSchema RunOutcomeView where
  declareNamedSchema proxy = do
    O.NamedSchema name schema <- genericDeclareNamedSchema (fromAesonOptions defaultOptions) proxy
    let boundedCount field = O.properties . ix field . O._Inline
    pure
      ( O.NamedSchema
          name
          ( schema
              & O.properties
              . ix "format"
              . O._Inline
              . O.enum_
              ?~ [Aeson.Number 1]
              & O.properties
              . ix "mode"
              . O._Inline
              . O.enum_
              ?~ [Aeson.String "playbook", Aeson.String "validated_commit"]
              & O.properties
              . ix "stoppedBy"
              . O._Inline
              . O.enum_
              ?~ fmap Aeson.String ["work", "environment"]
              & O.properties
              . ix "stoppingStep"
              . O._Inline
              . O.maxLength
              ?~ 1024
              & boundedCount "passedGates"
              . O.minimum_
              ?~ 0
              & boundedCount "overriddenGates"
              . O.minimum_
              ?~ 0
              & boundedCount "passedGates"
              . O.maximum_
              ?~ 1000000
              & boundedCount "overriddenGates"
              . O.maximum_
              ?~ 1000000
          )
      )

-- | Metadata selected by the run evidence store. The underlying response
-- has a pin or refusal plus bounded counters and per-site references.
newtype RepositoryEvidenceView = RepositoryEvidenceView Aeson.Value
  deriving stock (Eq, Show)
  deriving newtype (ToJSON, FromJSON)

instance ToSchema RepositoryEvidenceView where
  declareNamedSchema _ =
    pure $
      O.NamedSchema
        (Just "RepositoryEvidenceView")
        (metadata & O.description ?~ "Repository pin, bounded read receipts and refusal codes for a durable run.")
    where
      metadata =
        objectSchema
          ["files", "bytes", "reads"]
          [ ("pin", pin),
            ("admissionRefusal", textSchema),
            ("terminalRefusal", textSchema),
            ("files", count 128),
            ("bytes", count 4194304),
            ("reads", readsSchema)
          ]
      pin = objectSchema ["repository", "policyDigest"] [("repository", repository), ("policyDigest", textSchema)]
      repository = objectSchema ["repository", "revision"] [("repository", textSchema), ("revision", textSchema)]
      reference = objectSchema ["repository", "path", "digest"] [("repository", repository), ("path", textSchema & O.maxLength ?~ 512), ("digest", textSchema)]
      readReceipt =
        objectSchema
          ["generation", "site", "outcome"]
          [ ("generation", count 2147483647),
            ("site", textSchema & O.maxLength ?~ 64),
            ("outcome", textSchema),
            ("bytes", count 65536),
            ("reference", reference)
          ]
      readsSchema =
        mempty
          & O.type_
          ?~ O.OpenApiTypeSingle O.OpenApiArray
          & O.maxItems
          ?~ 128
          & O.items
          ?~ O.OpenApiItemsObject (O.Inline readReceipt)
      objectSchema required fields =
        mempty
          & O.type_
          ?~ O.OpenApiTypeSingle O.OpenApiObject
          & O.required
          .~ required
          & O.properties
          .~ Map.fromList (fmap O.Inline <$> fields)
      textSchema = mempty & O.type_ ?~ O.OpenApiTypeSingle O.OpenApiString
      count maximumValue =
        mempty
          & O.type_
          ?~ O.OpenApiTypeSingle O.OpenApiInteger
          & O.minimum_
          ?~ 0
          & O.maximum_
          ?~ maximumValue

data RunFailureView = RunFailureView {kind :: !Text, reason :: !Text}
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

data RunRequestView = RunRequestView
  { runId :: !Text,
    idempotencyKey :: !Text,
    acceptedAt :: !UTCTime,
    requestedBy :: !Text,
    disposition :: !Text
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

instance ToSchema RunRequestView where
  declareNamedSchema = genericDeclareNamedSchema (fromAesonOptions defaultOptions)

instance ToSchema Usage.Measurement where
  declareNamedSchema = genericDeclareNamedSchema (fromAesonOptions defaultOptions)

instance ToSchema Usage.CostGroup where
  declareNamedSchema = genericDeclareNamedSchema (fromAesonOptions defaultOptions)

instance ToSchema Usage.Summary where
  declareNamedSchema proxy = do
    O.NamedSchema _ schema <- genericDeclareNamedSchema (fromAesonOptions defaultOptions) proxy
    pure (O.NamedSchema (Just "RunUsageSummary") schema)

instance ToSchema AgentRunStatus where
  declareNamedSchema proxy = do
    O.NamedSchema name schema <- genericDeclareNamedSchema (fromAesonOptions defaultOptions) proxy
    pure (O.NamedSchema name (schema & O.properties . ix "status" . O._Inline . O.enum_ ?~ fmap Aeson.String ["accepted", "running", "succeeded", "failed", "cancelled"]))

instance ToSchema RunFailureView where
  declareNamedSchema proxy = do
    O.NamedSchema name schema <- genericDeclareNamedSchema (fromAesonOptions defaultOptions) proxy
    pure (O.NamedSchema name (schema & O.properties . ix "kind" . O._Inline . O.enum_ ?~ fmap Aeson.String ["refused", "dead_lettered", "behavior_failed", "workflow_failed", "task_failed", "outcome_missing"]))

type RunShowResponses =
  '[ Respond 200 "The run lifecycle" (AgentRunStatus),
     RespondAs ProblemJSON 404 "Agent not found" ProblemDetails,
     RespondAs ProblemJSON 404 "Run not found" ProblemDetails,
     RespondAs ProblemJSON 503 "Store unavailable" ProblemDetails,
     RespondAs ProblemJSON 500 "Stored history invalid" ProblemDetails
   ]

data RunShowResult = RunFound !(AgentRunStatus) | RunShowAgentMissing !(ProblemDetails) | RunMissing !(ProblemDetails) | RunShowUnavailable !(ProblemDetails) | RunShowInternal !ProblemDetails
  deriving stock (Eq, Show)

instance AsUnion RunShowResponses RunShowResult where
  toUnion = \case
    RunFound body -> Z (I body)
    RunShowAgentMissing body -> S (Z (I body))
    RunMissing body -> S (S (Z (I body)))
    RunShowUnavailable body -> S (S (S (Z (I body))))
    RunShowInternal body -> S (S (S (S (Z (I body)))))
  fromUnion = \case
    Z (I body) -> RunFound body
    S (Z (I body)) -> RunShowAgentMissing body
    S (S (Z (I body))) -> RunMissing body
    S (S (S (Z (I body)))) -> RunShowUnavailable body
    S (S (S (S (Z (I body))))) -> RunShowInternal body
    S (S (S (S (S impossible)))) -> case impossible of {}

type RunListResponses =
  '[ Respond 200 "A page of accepted run requests" (Connection RunRequestView),
     Respond 400 "Invalid pagination cursor or size" RelayPageError,
     RespondAs ProblemJSON 404 "Agent not found" ProblemDetails,
     RespondAs ProblemJSON 503 "Store unavailable" ProblemDetails
   ]

data RunListResult = RunPage !(Connection RunRequestView) | RunPageInvalid !RelayPageError | RunListAgentMissing !(ProblemDetails) | RunListUnavailable !(ProblemDetails)
  deriving stock (Eq, Show)

instance AsUnion RunListResponses RunListResult where
  toUnion = \case
    RunPage body -> Z (I body)
    RunPageInvalid body -> S (Z (I body))
    RunListAgentMissing body -> S (S (Z (I body)))
    RunListUnavailable body -> S (S (S (Z (I body))))
  fromUnion = \case
    Z (I body) -> RunPage body
    S (Z (I body)) -> RunPageInvalid body
    S (S (Z (I body))) -> RunListAgentMissing body
    S (S (S (Z (I body)))) -> RunListUnavailable body
    S (S (S (S (impossible)))) -> case impossible of {}
