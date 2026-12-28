{-# LANGUAGE DataKinds #-}
{-# LANGUAGE TypeFamilies #-}
{-# LANGUAGE UndecidableInstances #-}
{-# OPTIONS_GHC -Wno-orphans #-}

module Shikigami.Inspection.Operations.Contract where

import Control.Lens (ix, (%~), (&), (.~), (?~))
import Data.Aeson ((.:))
import Data.Aeson qualified as A
import Data.Aeson.Encode.Pretty qualified as Pretty
import Data.Aeson.KeyMap qualified as Keys
import Data.ByteString.Lazy qualified as Lazy
import Data.HashMap.Strict.InsOrd.Compat qualified as Map
import Data.OpenApi qualified as O
import Data.Proxy (Proxy (..))
import Data.SOP (I (..), NP (..), NS (..))
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as Text
import Data.Time (UTCTime)
import Data.UUID qualified as UUID
import GHC.Generics (Generic)
import Network.HTTP.Media ((//))
import Network.HTTP.Types hiding (Header)
import Relay.Pagination (Connection)
import Relay.Pagination.Servant (RelayPage, RelayPageError (..))
import Relay.Pagination.Servant.OpenApi ()
import Servant.API
import Servant.API.MultiVerb
import Servant.OpenApi (HasOpenApi (..))
import Servant.Server.Experimental.Auth (AuthServerData)
import Shikigami.AgentRun.Explanation qualified as E
import Shikigami.AgentRun.Status (lifecycleText)
import Shikigami.AgentRun.TaskGraph qualified as Graph
import Shikigami.AgentRun.Usage qualified as Usage
import Shikigami.Inspection.Operations.Authority
import Shikigami.Inspection.Operations.Reference (RunReference, parseReference, referenceText)

data Problem = Problem
  {typeUri :: !Text, title :: !Text, status :: !Int, detail :: !Text, code :: !Text, retryable :: !Bool}
  deriving stock (Eq, Show, Generic)

options :: A.Options
options = A.defaultOptions {A.fieldLabelModifier = \case "typeUri" -> "type"; other -> other}

instance A.ToJSON Problem where toJSON = A.genericToJSON options

instance A.FromJSON Problem where parseJSON = A.genericParseJSON options

instance O.ToSchema Problem where declareNamedSchema = O.genericDeclareNamedSchema (O.fromAesonOptions options)

data ProblemJSON

instance Accept ProblemJSON where contentType _ = "application" // "problem+json"

instance MimeRender ProblemJSON Problem where mimeRender _ = A.encode

instance MimeUnrender ProblemJSON Problem where mimeUnrender _ = A.eitherDecode

problem :: Fault -> (Status, Problem)
problem fault =
  let (status, code, detail) = case fault of
        Invalid -> (status400, "invalid_request", "Check the request format.")
        Unauthorized -> (status401, "unauthorized", "A current operator credential is required.")
        Forbidden -> (status403, "forbidden", "This operation is not permitted.")
        Missing -> (status404, "not_found", "The resource is unavailable.")
        Conflict -> (status409, "conflict", "Refresh the resource before continuing.")
        TooLarge -> (status413, "too_large", "Reduce the request or selection size.")
        Busy -> (status429, "busy", "Retry after a delay.")
        Internal -> (status500, "internal_error", "The operation failed.")
        Unavailable -> (status503, "unavailable", "Retry after a delay.")
   in (status, Problem "about:blank" (Text.decodeUtf8 (statusMessage status)) (statusCode status) detail code (fault `elem` [Busy, Unavailable]))

type Responses a =
  Respond 200 "Success" a ': RespondAs ProblemJSON 400 "Invalid request" Problem ': Problems

type Problems =
  '[ RespondAs ProblemJSON 401 "Operator credential required" Problem,
     RespondAs ProblemJSON 403 "Forbidden" Problem,
     RespondAs ProblemJSON 404 "Not found" Problem,
     RespondAs ProblemJSON 409 "Conflict" Problem,
     RespondAs ProblemJSON 413 "Too large" Problem,
     RespondAs ProblemJSON 429 "Busy" Problem,
     RespondAs ProblemJSON 500 "Internal error" Problem,
     RespondAs ProblemJSON 503 "Unavailable" Problem
   ]

data Result a = Ok !a | Refused !Fault !Problem deriving stock (Eq, Show)

refuse :: Fault -> Result a
refuse fault = Refused fault (snd (problem fault))

instance AsUnion (Responses a) (Result a) where
  toUnion = \case
    Ok body -> Z (I body)
    Refused Invalid body -> S (Z (I body))
    Refused Unauthorized body -> S (S (Z (I body)))
    Refused Forbidden body -> S (S (S (Z (I body))))
    Refused Missing body -> S (S (S (S (Z (I body)))))
    Refused Conflict body -> S (S (S (S (S (Z (I body))))))
    Refused TooLarge body -> S (S (S (S (S (S (Z (I body)))))))
    Refused Busy body -> S (S (S (S (S (S (S (Z (I body))))))))
    Refused Internal body -> S (S (S (S (S (S (S (S (Z (I body)))))))))
    Refused Unavailable body -> S (S (S (S (S (S (S (S (S (Z (I body))))))))))
  fromUnion = \case
    Z (I body) -> Ok body
    S (Z (I body)) -> Refused Invalid body
    S (S (Z (I body))) -> Refused Unauthorized body
    S (S (S (Z (I body)))) -> Refused Forbidden body
    S (S (S (S (Z (I body))))) -> Refused Missing body
    S (S (S (S (S (Z (I body)))))) -> Refused Conflict body
    S (S (S (S (S (S (Z (I body))))))) -> Refused TooLarge body
    S (S (S (S (S (S (S (Z (I body)))))))) -> Refused Busy body
    S (S (S (S (S (S (S (S (Z (I body))))))))) -> Refused Internal body
    S (S (S (S (S (S (S (S (S (Z (I body)))))))))) -> Refused Unavailable body
    S (S (S (S (S (S (S (S (S (S impossible))))))))) -> case impossible of {}

data Limits = Limits {requestBytes :: !Int, responseBytes :: !Int, subscriptions :: !Int, frameBytes :: !Int}
  deriving stock (Eq, Show, Generic)
  deriving anyclass (A.ToJSON, A.FromJSON, O.ToSchema)

data Disabled = Disabled {operation :: !Text, reason :: !Text}
  deriving stock (Eq, Show, Generic)
  deriving anyclass (A.ToJSON, A.FromJSON, O.ToSchema)

data Capabilities = Capabilities
  { deployment :: !Text,
    major :: !Int,
    serverTime :: !UTCTime,
    operations :: ![Text],
    feeds :: ![Text],
    limits :: !Limits,
    disabled :: ![Disabled]
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (A.ToJSON, A.FromJSON, O.ToSchema)

type Operator = AuthProtect "operations"

type instance AuthServerData Operator = Scope

instance (HasOpenApi api) => HasOpenApi (Operator :> api) where
  toOpenApi _ =
    toOpenApi (Proxy @api)
      & O.components . O.securitySchemes .~ O.SecurityDefinitions (Map.singleton "operator" (O.SecurityScheme (O.SecuritySchemeHttp (O.HttpSchemeBearer Nothing)) Nothing))
      & O.allOperations . O.security .~ [O.SecurityRequirement (Map.singleton "operator" [])]

instance FromHttpApiData RunReference where
  parseUrlPiece = maybe (Left "invalid run reference") Right . parseReference

instance O.ToParamSchema RunReference where
  toParamSchema _ = O.toParamSchema (Proxy @Text) & O.pattern ?~ "^run_[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"

instance O.ToSchema E.Key

instance O.ToSchema E.Edge

instance O.ToSchema E.Coverage

data VisibleNode = VisibleNode
  {key :: !E.Key, state :: !Text, reason :: !Text, deadline :: !(Maybe UTCTime)}
  deriving stock (Generic)
  deriving anyclass (A.ToJSON, O.ToSchema)

data RunGraph = RunGraph
  { root :: !E.Key,
    observedAt :: !UTCTime,
    lifecycle :: !Text,
    coverage :: !E.Coverage,
    nodes :: ![VisibleNode],
    edges :: ![E.Edge]
  }
  deriving stock (Generic)
  deriving anyclass (A.ToJSON, O.ToSchema)

runGraph :: Graph.Graph -> RunGraph
runGraph graph =
  let e = Graph.view graph
   in RunGraph e.root e.observedAt (lifecycleText e.lifecycle) e.coverage [VisibleNode n.key n.state n.reason n.deadline | n <- e.nodes] e.edges

data Observed a = Observed !Text !Text !(Connection a)

instance AsHeaders '[Text, Text] (Connection a) (Observed a) where
  fromHeaders (I stamp :* I coverage :* Nil, body) = Observed stamp coverage body
  toHeaders (Observed stamp coverage body) = (I stamp :* I coverage :* Nil, body)

type PageResponses a =
  WithHeaders '[Header "X-Observed-At" Text, Header "X-Coverage" Text] (Observed a) (Respond 200 "Authorized selection" (Connection a))
    ': Respond 400 "Invalid pagination" RelayPageError
    ': Problems

data PageResult a = PageOk !(Observed a) | BadPage !RelayPageError | PageFault !Fault !Problem

instance AsUnion (PageResponses a) (PageResult a) where
  toUnion = \case
    PageOk body -> Z (I body)
    BadPage err -> S (Z (I err))
    PageFault Invalid _ -> S (Z (I (RelayPageError "invalid_request" "Invalid page request." False Nothing)))
    PageFault fault body -> case toUnion @(Responses ()) (Refused fault body :: Result ()) of
      S (S rest) -> S (S rest)
      _ -> S (Z (I (RelayPageError "invalid_request" "Invalid page request." False Nothing)))
  fromUnion = \case
    Z (I body) -> PageOk body
    S (Z (I err)) -> BadPage err
    S (S rest) -> case fromUnion @(Responses ()) (S (S rest)) :: Result () of
      Refused fault body -> PageFault fault body
      Ok () -> PageFault Internal (snd (problem Internal))

data CommandTarget = CommandTarget {operation :: !Text, reference :: !Text}
  deriving stock (Eq, Show, Generic)
  deriving anyclass (A.ToJSON, O.ToSchema)

instance A.FromJSON RunReference where
  parseJSON = A.withText "run reference" (maybe (fail "invalid run reference") pure . parseReference)

instance A.ToJSON RunReference where toJSON = A.String . referenceText

instance O.ToSchema RunReference where
  declareNamedSchema _ = pure (O.NamedSchema (Just "RunReference") (O.paramSchemaToSchema (Proxy @RunReference)))

data RunSummary = RunSummary
  { id :: !RunReference,
    agent :: !Text,
    since :: !UTCTime,
    retention :: !Text,
    disposition :: !(Maybe Text),
    lifecycle :: !(Maybe Text),
    trigger :: !(Maybe Text),
    activity :: !(Maybe Text)
  }
  deriving stock (Generic)
  deriving anyclass (A.ToJSON, O.ToSchema)

data DisabledCommand = DisabledCommand {operation :: !Text, reason :: !Text}
  deriving stock (Generic)
  deriving anyclass (A.ToJSON, O.ToSchema)

data RunDetail = RunDetail {run :: !RunSummary, graphAvailable :: !Bool, commands :: ![CommandTarget], disabled :: ![DisabledCommand]}
  deriving stock (Generic)
  deriving anyclass (A.ToJSON, O.ToSchema)

newtype RunIds = RunIds [RunReference] deriving stock (Generic)

instance A.FromJSON RunIds where
  parseJSON = A.withObject "batch" \fields -> do
    ids <- fields .: "ids"
    if Keys.size fields == 1 && not (null ids) && length ids <= 100 then pure (RunIds ids) else fail "expected 1 to 100 run ids"

instance O.ToSchema RunIds where
  declareNamedSchema _ = do
    item <- O.declareSchemaRef (Proxy @RunReference)
    pure (batchSchema "RunIds" item)

batchSchema :: Text -> O.Referenced O.Schema -> O.NamedSchema
batchSchema name item =
  let ids = mempty & O.type_ ?~ O.OpenApiTypeSingle O.OpenApiArray & O.items ?~ O.OpenApiItemsObject item & O.minItems ?~ 1 & O.maxItems ?~ 100
   in (O.NamedSchema (Just name) (mempty & O.type_ ?~ O.OpenApiTypeSingle O.OpenApiObject & O.required .~ ["ids"] & O.properties .~ Map.singleton "ids" (O.Inline ids) & O.additionalProperties ?~ O.AdditionalPropertiesAllowed False))

data RunBatch = RunBatch {runs :: ![RunDetail], missing :: ![RunReference]}
  deriving stock (Generic)
  deriving anyclass (A.ToJSON, O.ToSchema)

type FilterParams api =
  QueryParam "agent" Text
    :> QueryParam "trigger" Text
    :> QueryParam "objective" Text
    :> QueryParam "lifecycle" Text
    :> QueryParam "activity" Text
    :> QueryParam "from" Text
    :> QueryParam "until" Text
    :> api

type FilterResponses responses = RespondAs ProblemJSON 422 "Invalid selection" Problem ': responses

data FilterResult a = BadFilter !Problem | Selected !a

instance (AsUnion responses a) => AsUnion (RespondAs ProblemJSON 422 "Invalid selection" Problem ': responses) (FilterResult a) where
  toUnion (BadFilter value) = Z (I value)
  toUnion (Selected value) = S (toUnion @responses value)
  fromUnion (Z (I value)) = BadFilter value
  fromUnion (S values) = Selected (fromUnion @responses values)

data Overview = Overview
  { observedAt :: !UTCTime,
    coverage :: !Text,
    total :: !Int,
    active :: !Int,
    waiting :: !Int,
    failed :: !Int,
    terminal :: !Int,
    pending :: !Int,
    unknown :: !Int,
    visibleAgents :: !(Maybe Int),
    availableAgents :: !(Maybe Int)
  }
  deriving stock (Generic)
  deriving anyclass (A.ToJSON, O.ToSchema)

data FleetRoutes mode = FleetRoutes
  { listRuns :: mode :- Operator :> FilterParams (RelayPage 20 100 :> MultiVerb 'GET '[JSON] (FilterResponses (PageResponses RunSummary)) (FilterResult (PageResult RunSummary))),
    batchGetRuns :: mode :- "batch" :> Operator :> Description "Read only and retry safe. Partitions distinct visible and missing references." :> ReqBody '[JSON] RunIds :> MultiVerb 'POST '[JSON] (Responses RunBatch) (Result RunBatch),
    getRun :: mode :- Capture "run" RunReference :> Operator :> MultiVerb 'GET '[JSON] (Responses RunDetail) (Result RunDetail)
  }
  deriving stock (Generic)

newtype AgentReference = AgentReference UUID.UUID deriving stock (Eq, Ord)

instance ToHttpApiData AgentReference where
  toUrlPiece (AgentReference value) = "catalog_" <> UUID.toText value

instance FromHttpApiData AgentReference where
  parseUrlPiece raw = case T.stripPrefix "catalog_" raw >>= UUID.fromText of
    Just uuid | toUrlPiece (AgentReference uuid) == raw -> Right (AgentReference uuid)
    _ -> Left "invalid agent reference"

instance A.FromJSON AgentReference where
  parseJSON = A.withText "agent reference" (either (fail . T.unpack) pure . parseUrlPiece)

instance A.ToJSON AgentReference where toJSON = A.String . toUrlPiece

instance O.ToParamSchema AgentReference where
  toParamSchema _ = O.toParamSchema (Proxy @Text) & O.pattern ?~ "^catalog_[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"

instance O.ToSchema AgentReference where
  declareNamedSchema _ = pure (O.NamedSchema (Just "AgentReference") (O.paramSchemaToSchema (Proxy @AgentReference)))

data AgentDetail = AgentDetail
  { id :: !AgentReference,
    name :: !Text,
    enabled :: !Bool,
    trigger :: !Text,
    behavior :: !Text,
    lifecycle :: !Text,
    admissionAvailable :: !Bool,
    recentRuns :: !(Maybe Text),
    directory :: !Text
  }
  deriving stock (Generic)
  deriving anyclass (A.ToJSON, O.ToSchema)

newtype AgentIds = AgentIds [AgentReference] deriving stock (Generic)

instance A.FromJSON AgentIds where
  parseJSON = A.withObject "batch" \fields -> do
    ids <- fields .: "ids"
    if Keys.size fields == 1 && not (null ids) && length ids <= 100 then pure (AgentIds ids) else fail "expected 1 to 100 agent ids"

instance O.ToSchema AgentIds where
  declareNamedSchema _ = do
    item <- O.declareSchemaRef (Proxy @AgentReference)
    pure (batchSchema "AgentIds" item)

data AgentBatch = AgentBatch {agents :: ![AgentDetail], missing :: ![AgentReference]}
  deriving stock (Generic)
  deriving anyclass (A.ToJSON, O.ToSchema)

data AgentRoutes mode = AgentRoutes
  { listAgents :: mode :- Operator :> RelayPage 20 100 :> MultiVerb 'GET '[JSON] (PageResponses AgentDetail) (PageResult AgentDetail),
    batchGetAgents :: mode :- "batch" :> Operator :> Description "Read only and retry safe. Each batch observes a single directory snapshot." :> ReqBody '[JSON] AgentIds :> MultiVerb 'POST '[JSON] (Responses AgentBatch) (Result AgentBatch),
    getAgent :: mode :- Capture "agent" AgentReference :> Operator :> MultiVerb 'GET '[JSON] (Responses AgentDetail) (Result AgentDetail)
  }
  deriving stock (Generic)

newtype CommandReference = CommandReference UUID.UUID deriving stock (Eq, Ord)

instance ToHttpApiData CommandReference where
  toUrlPiece (CommandReference value) = "operation_" <> UUID.toText value

instance FromHttpApiData CommandReference where parseUrlPiece = parseCommandReference

parseCommandReference :: Text -> Either Text CommandReference
parseCommandReference raw = case T.stripPrefix "operation_" raw >>= UUID.fromText of
  Just uuid | toUrlPiece (CommandReference uuid) == raw -> Right (CommandReference uuid)
  _ -> Left "invalid operation reference"

instance A.FromJSON CommandReference where
  parseJSON = A.withText "operation reference" (either (fail . T.unpack) pure . parseCommandReference)

instance A.ToJSON CommandReference where toJSON = A.String . toUrlPiece

instance O.ToParamSchema CommandReference where
  toParamSchema _ = O.toParamSchema (Proxy @Text) & O.pattern ?~ "^operation_[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"

instance O.ToSchema CommandReference where
  declareNamedSchema _ = pure (O.NamedSchema (Just "CommandReference") (O.paramSchemaToSchema (Proxy @CommandReference)))

data CancellationTarget = CancellationTarget {position :: !Int, owner :: !Text, status :: !Text, delivery :: !Text, downstream :: !Text}
  deriving stock (Generic)
  deriving anyclass (A.FromJSON, A.ToJSON, O.ToSchema)

data CommandReceipt = CommandReceipt {id :: !CommandReference, kind :: !Text, outcome :: !Text, recordedAt :: !UTCTime, targets :: ![CancellationTarget]}
  deriving stock (Generic)
  deriving anyclass (A.ToJSON, O.ToSchema)

data AuditEntry = AuditEntry {operation :: !(Maybe CommandReference), subject :: !Text, policyRevision :: !Text, kind :: !Text, outcome :: !Text, recordedAt :: !UTCTime}
  deriving stock (Generic)
  deriving anyclass (A.ToJSON, O.ToSchema)

newtype CommandIds = CommandIds [CommandReference] deriving stock (Generic)

instance A.FromJSON CommandIds where
  parseJSON = A.withObject "batch" \fields -> do
    ids <- fields .: "ids"
    if Keys.size fields == 1 && not (null ids) && length ids <= 100 then pure (CommandIds ids) else fail "expected 1 to 100 operation ids"

instance O.ToSchema CommandIds where
  declareNamedSchema _ = do
    item <- O.declareSchemaRef (Proxy @CommandReference)
    pure (batchSchema "CommandIds" item)

data CommandBatch = CommandBatch {commands :: ![CommandReceipt], missing :: ![CommandReference]}
  deriving stock (Generic)
  deriving anyclass (A.ToJSON, O.ToSchema)

type HistoryPage a = Operator :> QueryParam "from" Text :> QueryParam "until" Text :> RelayPage 20 100 :> MultiVerb 'GET '[JSON] (FilterResponses (PageResponses a)) (FilterResult (PageResult a))

data CommandKind = StopRoot | CancelRun | CancelWorker | ResumeHandoff | ApproveReview | RejectReview deriving stock (Eq, Show, Generic)

commandOptions :: A.Options
commandOptions = A.defaultOptions {A.constructorTagModifier = A.camelTo2 '-', A.rejectUnknownFields = True, A.tagSingleConstructors = True}

instance A.FromJSON CommandKind where parseJSON = A.genericParseJSON commandOptions

instance A.ToJSON CommandKind where toJSON = A.genericToJSON commandOptions

instance O.ToSchema CommandKind where declareNamedSchema = O.genericDeclareNamedSchema (O.fromAesonOptions commandOptions)

data ControlReference = RootControl RootReference | RunControl RunReference | ReviewControl ReviewReference
  deriving stock (Eq)

instance A.FromJSON ControlReference where
  parseJSON = A.withText "command target" \raw -> case parseUrlPiece raw of
    Right root -> pure (RootControl root)
    Left _ | Just run <- parseReference raw -> pure (RunControl run)
    Left _ -> either (fail . T.unpack) (pure . ReviewControl) (parseReviewReference raw)

instance A.ToJSON ControlReference where
  toJSON (RunControl ref) = A.toJSON ref
  toJSON (RootControl ref) = A.toJSON ref
  toJSON (ReviewControl ref) = A.toJSON ref

instance O.ToSchema ControlReference where
  declareNamedSchema _ = do
    root <- O.declareSchemaRef (Proxy @RootReference)
    run <- O.declareSchemaRef (Proxy @RunReference)
    review <- O.declareSchemaRef (Proxy @ReviewReference)
    pure (O.NamedSchema (Just "ControlReference") (mempty & O.oneOf ?~ [root, run, review]))

data PreviewRequest = PreviewRequest {kind :: !CommandKind, target :: !ControlReference}
  deriving stock (Generic)
  deriving anyclass (O.ToSchema)

instance A.FromJSON PreviewRequest where parseJSON = A.genericParseJSON A.defaultOptions {A.rejectUnknownFields = True}

data Confirmation = Confirmation {preview :: !Text, confirm :: !Bool, reason :: !Text}
  deriving stock (Generic)
  deriving anyclass (O.ToSchema)

instance A.FromJSON Confirmation where parseJSON = A.genericParseJSON A.defaultOptions {A.rejectUnknownFields = True}

data CommandPreview = CommandPreview {preview :: !Text, operation :: !CommandReference, kind :: !CommandKind, target :: !ControlReference, expires :: !UTCTime, revision :: !Integer, affected :: !Int, consequence :: !Text}
  deriving stock (Generic)
  deriving anyclass (A.ToJSON, O.ToSchema)

data CommandRoutes mode = CommandRoutes
  { previewCommand :: mode :- "commands" :> "preview" :> Operator :> Description "Review the requested action without performing it. Requires an allowed Origin and an exact write grant. Expires within 60 seconds." :> ReqBody '[JSON] PreviewRequest :> MultiVerb 'POST '[JSON] (Responses CommandPreview) (Result CommandPreview),
    confirmCommand :: mode :- "commands" :> Operator :> Description "Confirm once with an allowed Origin, a key of 1-128 characters and a reason of 1-512 characters. Recover an uncertain reply with getCommand using the preview operation." :> Header' '[Required, Strict] "Idempotency-Key" Text :> ReqBody '[JSON] Confirmation :> MultiVerb 'POST '[JSON] (Responses CommandReceipt) (Result CommandReceipt),
    listCommands :: mode :- "commands" :> HistoryPage CommandReceipt,
    batchGetCommands :: mode :- "commands" :> "batch" :> Operator :> Description "Read only and retry safe. Looks up the caller's retained receipts without dispatch." :> ReqBody '[JSON] CommandIds :> MultiVerb 'POST '[JSON] (Responses CommandBatch) (Result CommandBatch),
    getCommand :: mode :- "commands" :> Capture "id" CommandReference :> Operator :> MultiVerb 'GET '[JSON] (Responses CommandReceipt) (Result CommandReceipt),
    listAudit :: mode :- "audit" :> HistoryPage AuditEntry
  }
  deriving stock (Generic)

data RelationKind = Delegation | Execution | Approval | Model | Tool | Summary | Repair | Decision | Assignment | WorkerSession | Checkpoint | Handoff | Resource | Process | ExecutionSite
  deriving stock (Eq, Generic)

instance A.ToJSON RelationKind where
  toJSON = A.genericToJSON A.defaultOptions {A.constructorTagModifier = A.camelTo2 '-'}

instance O.ToSchema RelationKind where
  declareNamedSchema = O.genericDeclareNamedSchema (O.fromAesonOptions A.defaultOptions {A.constructorTagModifier = A.camelTo2 '-'})

data Relation = Relation
  {kind :: !RelationKind, state :: !Text, source :: !Text, destination :: !Text, run :: !(Maybe RunReference), blocking :: !(Maybe Bool)}
  deriving stock (Eq, Generic)
  deriving anyclass (A.ToJSON, O.ToSchema)

data HistoryView = Timeline | Evidence

data ActivityEvent = ActivityEvent
  {eventId :: !Text, source :: !Text, kind :: !Text, at :: !(Maybe UTCTime), state :: !Text, uncertain :: !Bool}
  deriving stock (Eq, Generic)
  deriving anyclass (A.ToJSON, O.ToSchema)

type ActivityPage = Operator :> RelayPage 20 100 :> MultiVerb 'GET '[JSON] (PageResponses ActivityEvent) (PageResult ActivityEvent)

instance O.ToSchema Usage.Measurement

instance O.ToSchema Usage.CostGroup

instance O.ToSchema Usage.Summary

newtype RootReference = RootReference RunReference deriving stock (Eq)

instance FromHttpApiData RootReference where
  parseUrlPiece raw = maybe (Left "invalid root reference") (Right . RootReference) (T.stripPrefix "root_" raw >>= parseReference . ("run_" <>))

instance A.FromJSON RootReference where
  parseJSON = A.withText "root reference" (either (fail . T.unpack) pure . parseUrlPiece)

instance A.ToJSON RootReference where
  toJSON (RootReference ref) = A.String ("root_" <> T.drop 4 (referenceText ref))

instance O.ToParamSchema RootReference where
  toParamSchema _ = O.toParamSchema (Proxy @Text) & O.pattern ?~ "^root_[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"

instance O.ToSchema RootReference where
  declareNamedSchema _ = pure (O.NamedSchema (Just "RootReference") (O.paramSchemaToSchema (Proxy @RootReference)))

data UsageGroup = UsageGroup {provider :: !Text, model :: !Text, totals :: !Usage.Summary}
  deriving stock (Eq, Generic)
  deriving anyclass (A.ToJSON, O.ToSchema)

data ExecutionCapacity = ExecutionCapacity {maximum :: !Int, active :: !Int, waiting :: !Int, revision :: !Integer}
  deriving stock (Eq, Generic)
  deriving anyclass (A.ToJSON, O.ToSchema)

data UsageSnapshot = UsageSnapshot
  {observedAt :: !UTCTime, coverage :: !Text, runs :: !Int, totals :: !Usage.Summary, retries :: !Integer, root :: !(Maybe RootReference), capacity :: !(Maybe ExecutionCapacity)}
  deriving stock (Eq, Generic)
  deriving anyclass (A.ToJSON, O.ToSchema)

data DimensionBalance = DimensionBalance
  {dimension :: !Text, limit :: !Text, allocated :: !(Maybe Integer), reserved :: !Integer, settled :: !Integer, known :: !Integer, heldUnknown :: !(Maybe Integer), remaining :: !(Maybe Integer), exhausted :: !Bool, warning :: !Bool}
  deriving stock (Eq, Generic)
  deriving anyclass (A.ToJSON, O.ToSchema)

data RootBalance = RootBalance
  {observedAt :: !UTCTime, coverage :: !Text, revision :: !Integer, cutoff :: !UTCTime, cancelled :: !Bool, overage :: !Bool, active :: !Integer, unknown :: !Integer, warningPercent :: !Integer, warningBasis :: !Text, dimensions :: ![DimensionBalance]}
  deriving stock (Eq, Generic)
  deriving anyclass (A.ToJSON, O.ToSchema)

data AttentionItem = AttentionItem
  {episode :: !Text, source :: !Text, severity :: !Text, reason :: !Text, lastEvidence :: !(Maybe UTCTime), deadline :: !(Maybe UTCTime), coverage :: !Text, run :: !(Maybe RunReference), actions :: ![CommandTarget], latestAttempt :: !(Maybe UTCTime), lastCompleted :: !(Maybe UTCTime)}
  deriving stock (Eq, Generic)
  deriving anyclass (A.ToJSON, O.ToSchema)

newtype ReviewReference = ReviewReference UUID.UUID deriving stock (Eq, Ord)

instance ToHttpApiData ReviewReference where
  toUrlPiece (ReviewReference value) = "review_" <> UUID.toText value

instance FromHttpApiData ReviewReference where parseUrlPiece = parseReviewReference

parseReviewReference :: Text -> Either Text ReviewReference
parseReviewReference raw = case T.stripPrefix "review_" raw >>= UUID.fromText of
  Just uuid | toUrlPiece (ReviewReference uuid) == raw -> Right (ReviewReference uuid)
  _ -> Left "invalid review reference"

instance A.FromJSON ReviewReference where
  parseJSON = A.withText "review reference" (either (fail . T.unpack) pure . parseReviewReference)

instance A.ToJSON ReviewReference where toJSON = A.String . toUrlPiece

instance O.ToParamSchema ReviewReference where
  toParamSchema _ = O.toParamSchema (Proxy @Text) & O.pattern ?~ "^review_[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"

instance O.ToSchema ReviewReference where
  declareNamedSchema _ = pure (O.NamedSchema (Just "ReviewReference") (O.paramSchemaToSchema (Proxy @ReviewReference)))

newtype ReviewIds = ReviewIds [ReviewReference] deriving stock (Generic)

instance A.FromJSON ReviewIds where
  parseJSON = A.withObject "batch" \fields -> do
    ids <- fields .: "ids"
    if Keys.size fields == 1 && not (null ids) && length ids <= 100 then pure (ReviewIds ids) else fail "expected 1 to 100 review ids"

instance O.ToSchema ReviewIds where
  declareNamedSchema _ = do
    item <- O.declareSchemaRef (Proxy @ReviewReference)
    pure (batchSchema "ReviewIds" item)

data ApprovalItem = ApprovalItem
  {id :: !ReviewReference, run :: !RunReference, agent :: !Text, operation :: !Text, target :: !Text, consequence :: !Text, deadline :: !UTCTime, canDecide :: !Bool}
  deriving stock (Eq, Generic)
  deriving anyclass (A.ToJSON, O.ToSchema)

data ApprovalBatch = ApprovalBatch {approvals :: ![ApprovalItem], missing :: ![ReviewReference]}
  deriving stock (Generic)
  deriving anyclass (A.ToJSON, O.ToSchema)

data Routes mode = Routes
  { capabilities :: mode :- "capabilities" :> Operator :> MultiVerb 'GET '[JSON] (Responses Capabilities) (Result Capabilities),
    history :: mode :- NamedRoutes CommandRoutes,
    catalog :: mode :- "agents" :> NamedRoutes AgentRoutes,
    overview :: mode :- "overview" :> Operator :> FilterParams (MultiVerb 'GET '[JSON] (FilterResponses (Responses Overview)) (FilterResult (Result Overview))),
    fleet :: mode :- "runs" :> NamedRoutes FleetRoutes,
    listApprovals :: mode :- "approvals" :> Operator :> Description "Current entitled waits ordered by effective deadline and review reference. Restart the selection if membership changes." :> RelayPage 20 100 :> MultiVerb 'GET '[JSON] (PageResponses ApprovalItem) (PageResult ApprovalItem),
    batchGetApprovals :: mode :- "approvals" :> "batch" :> Operator :> Description "Read only. Missing includes inaccessible and expired waits." :> ReqBody '[JSON] ReviewIds :> MultiVerb 'POST '[JSON] (Responses ApprovalBatch) (Result ApprovalBatch),
    getApproval :: mode :- "approvals" :> Capture "review" ReviewReference :> Operator :> MultiVerb 'GET '[JSON] (Responses ApprovalItem) (Result ApprovalItem),
    listAttention :: mode :- "attention" :> Operator :> Description "First 20 recent admissions plus authorized advisory sources. Coverage rows describe absent or stale sources. Refresh after any change. A missing item does not establish resolution." :> RelayPage 20 100 :> MultiVerb 'GET '[JSON] (PageResponses AttentionItem) (PageResult AttentionItem),
    getUsage :: mode :- "runs" :> Capture "run" RunReference :> "usage" :> Operator :> Description "Operator-only single run projection exempt from batch lookup. Includes only this assignment. Costs and models each retain up to 100 keys. Refresh after terminal status for late receipts." :> MultiVerb 'GET '[JSON] (Responses UsageSnapshot) (Result UsageSnapshot),
    getResources :: mode :- "resources" :> Operator :> Description "Scoped usage across up to 20 recent admissions and 20 pages of 100 attempts. Capacity is deployment execution concurrency and requires a separate unrestricted grant." :> MultiVerb 'GET '[JSON] (Responses UsageSnapshot) (Result UsageSnapshot),
    getRootResources :: mode :- "roots" :> Capture "root" RootReference :> "resources" :> Operator :> Description "Operator-only single root projection exempt from batch lookup. Exactly six dimensions. Reserved includes exclusive allocations. Known includes descendants. Held unknown is a subset of reservations and may be unavailable." :> MultiVerb 'GET '[JSON] (Responses RootBalance) (Result RootBalance),
    listUsageGroups :: mode :- "resources" :> "groups" :> Operator :> QueryParam "run" RunReference :> RelayPage 20 100 :> MultiVerb 'GET '[JSON] (PageResponses UsageGroup) (PageResult UsageGroup),
    listTimeline :: mode :- "runs" :> Capture "run" RunReference :> "timeline" :> ActivityPage,
    listEvidence :: mode :- "runs" :> Capture "run" RunReference :> "evidence" :> ActivityPage,
    listRelations :: mode :- "runs" :> Capture "run" RunReference :> "relations" :> Operator :> RelayPage 20 99 :> MultiVerb 'GET '[JSON] (PageResponses Relation) (PageResult Relation),
    graph :: mode :- "runs" :> Capture "run" RunReference :> "graph" :> Operator :> Description "Operator-only live observation of one run. Exempt from entity batch lookup because this is a fresh graph snapshot." :> MultiVerb 'GET '[JSON] (Responses RunGraph) (Result RunGraph)
  }
  deriving stock (Generic)

type API = "v1" :> "shikigami" :> "ops" :> NamedRoutes Routes

renderContract :: Lazy.ByteString
renderContract = Pretty.encodePretty' Pretty.defConfig {Pretty.confCompare = compare, Pretty.confIndent = Pretty.Spaces 2} doc <> "\n"
  where
    doc =
      toOpenApi (Proxy @API)
        & O.info . O.title .~ "Shikigami Operations"
        & O.info . O.version .~ "1.0.0"
        & nullable "PageInfo" ["startCursor", "endCursor"]
        & nullable "RelayPageError" ["parameter"]
        & nullable "AuditEntry" ["operation"]
        & nullable "Overview" ["visibleAgents", "availableAgents"]
        & nullable "AgentDetail" ["recentRuns"]
        & nullable "VisibleNode" ["deadline"]
        & nullable "AttentionItem" ["lastEvidence", "deadline", "run", "latestAttempt", "lastCompleted"]
        & nullable "ActivityEvent" ["at"]
        & nullable "Measurement" ["known"]
        & nullable "Summary" ["sent"]
        & nullable "UsageSnapshot" ["capacity", "root"]
        & nullable "DimensionBalance" ["allocated", "heldUnknown", "remaining"]
        & nullable "Relation" ["run", "blocking"]
        & nullable "RunSummary" ["disposition", "lifecycle", "trigger", "activity"]
        & O.paths %~ Map.mapWithKey assign
    -- The wire codecs emit explicit nulls, including both cursors of an
    -- empty connection. Generic optional fields only permit omission.
    nullable name fields doc' = foldr allow doc' fields
      where
        allow field =
          O.components . O.schemas . ix name . O.properties . ix field %~ \schema ->
            O.Inline (mempty & O.anyOf ?~ [schema, O.Inline (mempty & O.type_ ?~ O.OpenApiTypeSingle O.OpenApiNull)])
    assign path item =
      item
        & O.post
          %~ fmap
            ( O.operationId ?~ case path of
                "/v1/shikigami/ops/commands" -> "confirmCommand"
                "/v1/shikigami/ops/commands/preview" -> "previewCommand"
                "/v1/shikigami/ops/approvals/batch" -> "batchGetApprovals"
                "/v1/shikigami/ops/commands/batch" -> "batchGetCommands"
                "/v1/shikigami/ops/agents/batch" -> "batchGetAgents"
                "/v1/shikigami/ops/runs/batch" -> "batchGetRuns"
                _ -> error "missing operations id"
            )
        & O.get
          %~ fmap
            ( O.operationId ?~ case path of
                "/v1/shikigami/ops/commands" -> "listCommands"
                "/v1/shikigami/ops/commands/{id}" -> "getCommand"
                "/v1/shikigami/ops/approvals" -> "listApprovals"
                "/v1/shikigami/ops/approvals/{review}" -> "getApproval"
                "/v1/shikigami/ops/attention" -> "listAttention"
                "/v1/shikigami/ops/audit" -> "listAudit"
                "/v1/shikigami/ops/runs/{run}/usage" -> "getUsage"
                "/v1/shikigami/ops/resources" -> "getResources"
                "/v1/shikigami/ops/roots/{root}/resources" -> "getRootResources"
                "/v1/shikigami/ops/resources/groups" -> "listUsageGroups"
                "/v1/shikigami/ops/overview" -> "getOverview"
                "/v1/shikigami/ops/agents" -> "listAgents"
                "/v1/shikigami/ops/agents/{agent}" -> "getAgent"
                "/v1/shikigami/ops/runs" -> "listRuns"
                "/v1/shikigami/ops/runs/{run}" -> "getRun"
                "/v1/shikigami/ops/capabilities" -> "getCapabilities"
                "/v1/shikigami/ops/runs/{run}/timeline" -> "listTimeline"
                "/v1/shikigami/ops/runs/{run}/evidence" -> "listEvidence"
                "/v1/shikigami/ops/runs/{run}/relations" -> "listRelations"
                "/v1/shikigami/ops/runs/{run}/graph" -> "getRunGraph"
                _ -> error "missing operations id"
            )
