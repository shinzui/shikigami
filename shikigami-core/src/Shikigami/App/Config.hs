{-# LANGUAGE DataKinds #-}

-- | The single process-level configuration declaration.
--
-- Every Shikigami executable that consumes application settings — the HTTP
-- server, each worker role, and the administrative commands — resolves them from
-- the one declaration in this module. Nothing else in this repository may call
-- @getEnv@ or @lookupEnv@ except the OpenTelemetry SDK, which owns the standard
-- @OTEL_*@ variables, the shared loader's environment snapshot for mounted
-- Baikai commands, and the dedicated pg-migrate wrapper, whose
-- application-owned @DATABASE_URL@ boundary is recorded in
-- @docs\/adr\/0032-the-migration-cli-keeps-a-dedicated-configuration-boundary.md@.
--
-- \"Settei\" is the configuration library this module is built on. Three of its
-- ideas are worth naming before you read further, because the rest of the module
-- assumes them.
--
-- A __setting__ is one stable hierarchical key (for example
-- @sinks.danwa.base_url@), a human description, a decoder that turns a raw
-- source value into a typed one, and a sensitivity: public values may be printed
-- in reports, secret values are redacted everywhere. 'Settei.Setting.Setting'
-- values are declared once, below, and nowhere else.
--
-- A __declaration__ ('Settei.Config.Config') is an applicative description of the
-- whole typed result: 'appConfig' says which settings exist, which are required,
-- which have defaults, and how they assemble into 'AppConfig'. Because it is a
-- description rather than an action, @--describe-config@ can print the complete
-- accepted surface without opening a file, a socket, or a database connection.
--
-- A __source__ ('Settei.Source.Source') is one place candidate values come from:
-- a YAML file, the process environment, a command-line option. Resolution is
-- positional — later sources win — and the resolution report keeps every
-- shadowed candidate with its provenance, which is what @--explain-config@
-- prints.
--
-- This module is deliberately pure: it declares, and it does not load. Loading,
-- source ordering, diagnostics, and exit codes belong to
-- "Shikigami.App.Config.Load".
--
-- Two rules bind everything added here, now and later. Secrets are credential
-- references ('CredentialRef') or redacted secret types ('SecretText'), and
-- never gain a 'Show', JSON, or logging rendering that would print their
-- plaintext. And a setting is declared here only when something in the tree
-- actually reads it: an accepted key that no code consults is a lie told by
-- @--describe-config@.
module Shikigami.App.Config
  ( -- * The resolved configuration
    AppConfig (..),
    HttpAuthSettings (..),
    InspectionSettings (..),
    inspectionKey,
    httpAuthModeKey,
    httpAuthTokenKey,
    httpAuthCallerKey,

    -- * Value types
    SecretText,
    opaqueSecretText,
    revealSecretText,
    CredentialRef (..),
    DirectorySettings (..),
    Port,
    mkPort,
    portNumber,
    ByteLimit,
    mkByteLimit,
    byteLimitBytes,

    -- * Which model runs a Skill behavior
    ProviderSelection (..),
    ActionAuthorizationConfig (..),
    anthropicModels,
    lookupAnthropicModel,

    -- * The declaration
    appConfig,
    appConfigWith,
    appConfigSchema,
    appConfigSchemaWith,
    defaultAppConfig,

    -- * Environment bindings
    environmentBindings,
    environmentBindingsWith,

    -- * Which binary needs what
    Role (..),
    roleBinary,
    roleRequiredKeys,
    missingRequirements,
    roleForbidsKey,
    roleForbiddenEnvironment,
    kernelEnvironmentName,
    defaultHealthPort,
    healthPortFor,

    -- * Stable keys
    databaseConnectionStringKey,
    machinesGatewaySettingKey,
    machinesDaemonSettingKey,
    agentsDirectoryKey,
    agentsStrictKey,
    directoryModeKey,
    directoryFilePathKey,
    directoryRefreshIntervalSecondsKey,
    directoryMaxSnapshotAgeSecondsKey,
    delegationBudgetKey,
    schedulerCatchUpKey,
    kafkaBrokerKey,
    kafkaActivityTopicKey,
    kafkaEventsTopicKey,
    kafkaStreamGroupKey,
    kafkaEventsGroupKey,
    kafkaIncludeAgentActorsKey,
    kafkaDeadLetterQueueKey,
    httpHostKey,
    httpPortKey,
    httpRequestMaxBytesKey,
    httpResponseMaxBytesKey,
    healthPortKey,
    workerRunTimeoutSecondsKey,
    approvalRequireKey,
    approvalChannelKey,
    approvalRequireOutputsKey,
    approvalDeadlineSecondsKey,
    conversationIdleTimeoutSecondsKey,
    behaviorProviderKey,
    behaviorModelKey,
    behaviorDecisionModelsKey,
    behaviorHarnessKey,
    workspacesKey,
    repositoryEvidenceKey,
    workspaceSupervisorKey,
    anthropicApiKeyKey,
    openaiApiKeyKey,
    typesafeApiKeyKey,
    actionAuthorizationModeKey,
    declaredKeys,
    declaredKeysWith,
    jsonDecoder,
  )
where

import Baikai.Api (Api (..))
import Baikai.CacheRetention (CacheRetention (..))
import Baikai.Model (Model, api, modelId, provider)
import Baikai.Model qualified as Model
import Baikai.Models.Generated (allModels, anthropic_claude_sonnet_4_6)
import Baikai.Options qualified as Options
import Baikai.Speed (Speed (..))
import Baikai.ThinkingLevel (ThinkingLevel, parseThinkingLevel, renderThinkingLevel)
import Baikai.Tool (ToolChoice (..))
import Control.Applicative ((<|>))
import Control.Lens ((&), (.~))
import Data.Aeson ((.:), (.:?))
import Data.Aeson qualified as Aeson
import Data.Aeson.Key qualified as AesonKey
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Aeson.Types qualified as AesonTypes
import Data.Bifunctor (bimap, first)
import Data.ByteString.Lazy qualified as LBS
import Data.Char (isAlphaNum, isSpace)
import Data.Generics.Labels ()
import Data.Map.Strict qualified as Map
import Data.Maybe (catMaybes, fromMaybe, isJust)
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as TE
import Data.Time (NominalDiffTime, nominalDiffTimeToSeconds, secondsToNominalDiffTime)
import Data.Vector qualified as Vector
import GHC.Generics (Generic)
import Pgmq (QueueName, parseQueueName, queueNameToText)
import Settei
import Settei.Env
import Shikigami.Activity.Coordinate
import Shikigami.Agent.Approval
  ( ApprovalChannel,
    parseApprovalChannel,
    parseRequiredOutputKinds,
    renderApprovalChannel,
    renderRequiredOutputKinds,
  )
import Shikigami.Agent.Decl
  ( DelegationBudget,
    defaultDelegationBudget,
    delegationBudgetNatural,
    mkDelegationBudget,
  )
import Shikigami.Agent.DeclarationValue
import Shikigami.Authority (OutputKind)
import Shikigami.Behavior.CliSession (CliSessionSpec (..), CliVendor (..), cliSessionSpec, cliVendorText)
import Shikigami.Behavior.StubProvider (stubModel)
import Shikigami.Decision.Contract (DecisionFailure, ModelAlias, modelAliasText)
import Shikigami.Decision.ModelCatalog qualified as Decision
import Shikigami.Directory (DirectorySettings (..))
import Shikigami.Duration
import Shikigami.Execution.Capacity qualified as Capacity
import Shikigami.Execution.Policy.Types qualified as Harness
import Shikigami.FormatVersion qualified as Reader
import Shikigami.Inspection.Settings (InspectionSettings (..))
import Shikigami.Objective.Tracker.Config (TrackerSettings, defaultTrackerSettings)
import Shikigami.Objective.Types (ObjectiveSettings, defaultObjectiveSettings)
import Shikigami.Output (DefaultOutputChoice (..), parseDefaultOutputChoice, renderDefaultOutputChoice)
import Shikigami.Pack.Setting (PackSetting (..), PackSettings, SettingDefault (..), SettingShape (..), noPackSettings, packSettingValue, packSettingsWithSecrets)
import Shikigami.Repository.Evidence.Settings (EvidenceSettings)
import Shikigami.RuntimePolicy
import Shikigami.Trigger.Schedule (CatchUpPolicy (..))
import Shikigami.Trigger.Stream (IncludeAgentActors (..), agentActorInclusion, agentActorsIncluded)
import Shikigami.Trust.Tier (TrustTier (..), trustTierText)
import Shikigami.Workspace.Settings (WorkspaceSettings, WorkspaceSupervisorSettings)

-- ── Value types ─────────────────────────────────────────────────────────────

-- | A resolved secret, kept away from every rendering that could print it.
--
-- The constructor is private and there is deliberately no 'Show', 'Read', or
-- JSON instance: the only way back to plaintext is 'revealSecretText', which is
-- greppable. Settei already redacts secret settings in schema output, resolution
-- reports, and decode failures; this type extends the same guarantee to whatever
-- the application does with the value afterwards.
newtype SecretText = SecretText Text
  deriving stock (Eq)

-- | Capture a process-owned secret lookup without making it serializable or
-- printable. Protocol-specific credential grammar is checked by its client.
opaqueSecretText :: Text -> SecretText
opaqueSecretText = SecretText

-- | Lower a secret to plaintext at the exact boundary that needs it.
--
-- Call this only where a library demands the raw string — a database connection
-- string handed to the store, an @Authorization@ header handed to an HTTP
-- client — and never to log, print, or serialize the result. Every call site is
-- meant to be reviewable by grepping for this function's name.
revealSecretText :: SecretText -> Text
revealSecretText (SecretText value) = value

-- | The stable name of a credential, which is not itself a credential.
--
-- Agent manifests and other declarations may name a credential (for example
-- @credentials.sinks.danwa.token@) so that the declaration stays checkable and
-- shareable while the secret value is resolved at composition time into a
-- 'SecretText'. Because a reference reveals nothing, it keeps 'Show'.
newtype CredentialRef = CredentialRef Text
  deriving stock (Generic, Eq, Ord, Show)

-- | A TCP port, checked at decode time rather than at bind time.
--
-- @0@ and anything above @65535@ are rejected during resolution, so
-- @--check-config@ catches a bad port without opening a listener.
newtype Port = Port Int
  deriving stock (Eq, Ord)

-- | Build a port, rejecting anything outside 1–65535.
mkPort :: Int -> Either Text Port
mkPort value
  | value >= 1 && value <= 65535 = Right (Port value)
  | otherwise = Left portExpectation

-- | The port as the plain number a listener wants.
portNumber :: Port -> Int
portNumber (Port value) = value

portExpectation :: Text
portExpectation = "a TCP port between 1 and 65535"

-- | A validated in-memory bound for an HTTP request or response body.
--
-- The lower bound keeps accidental zero-byte limits from disabling every sink,
-- while the upper bound prevents a configuration typo from defeating the
-- allocation guard. The constructor stays private so HTTP code can rely on the
-- invariant without checking it again.
newtype ByteLimit = ByteLimit Int
  deriving stock (Eq, Ord)

-- | Build a body-size limit between 1 KiB and 64 MiB, inclusive.
mkByteLimit :: Int -> Either Text ByteLimit
mkByteLimit value
  | value >= minByteLimit && value <= maxByteLimit = Right (ByteLimit value)
  | otherwise = Left byteLimitExpectation

-- | The body-size limit in bytes.
byteLimitBytes :: ByteLimit -> Int
byteLimitBytes (ByteLimit value) = value

minByteLimit :: Int
minByteLimit = 1_024

maxByteLimit :: Int
maxByteLimit = 67_108_864

byteLimitExpectation :: Text
byteLimitExpectation = "a whole number of bytes between 1024 and 67108864"

-- | Which model the @Skill@ behavior arm dispatches with, and what it
-- authenticates as.
--
-- The two branches carry different things, which is exactly why this is a sum
-- rather than three loose fields. A stub run needs nothing: it answers from a
-- fixed string and never opens a socket. A real run cannot proceed without both
-- a model and a credential, and a configuration that supplies one without the
-- other is a misconfiguration an operator wants to hear about at startup rather
-- than on the first job. Making the pair inseparable in the type means the
-- declaration below is the only place that check has to live, and
-- @--check-config@ performs it.
--
-- There is deliberately no 'Show', 'Read', or JSON instance: 'UseAnthropic'
-- holds a 'SecretText'. Use
-- 'Shikigami.Behavior.Provider.describeProviderSelection' to render it.
data ProviderSelection
  = -- | The deterministic, key-free stub. The default, and what every test runs.
    UseStub
  | -- | A real Anthropic Messages model and the credential to call it with.
    UseAnthropic !Model !SecretText
  | -- | A configured HTTP response, with an opaque matching credential.
    UseHttp !Model !Options.Options !SecretText
  | -- | A vendor CLI (Claude Code or Codex) as the model, under its own login
    -- (plan 144). Only a process that composes the session bridge can run it.
    UseCliSession !CliSessionSpec
  deriving stock (Generic, Eq)

-- | Which provider was asked for, before the branch's settings are resolved.
--
-- Private: it exists only as the scrutinee of the conditional declaration, and
-- the resolved answer callers care about is 'ProviderSelection'.
data ProviderChoice = ChooseStub | ChooseAnthropic | ChooseOpenAI | ChooseResponses | ChooseCli !CliVendor
  deriving stock (Generic, Eq, Show)

renderProviderChoice :: ProviderChoice -> Text
renderProviderChoice = \case
  ChooseStub -> "stub"
  ChooseAnthropic -> "anthropic"
  ChooseOpenAI -> "openai"
  ChooseResponses -> "openai-responses"
  ChooseCli vendor -> cliVendorText vendor

-- | Which authority decides protected actions under the deployment tiers.
-- @disabled@ fails every protected action closed. Any other value names an
-- authority a composed pack registers (the Kikan binding registers @kikan@);
-- the authority's own settings belong to that pack, and an executable that
-- composes no such pack refuses to start ('Shikigami.Authority.Configured').
data ActionAuthorizationConfig
  = ActionAuthorizationDisabled
  | ActionAuthorizationBy !Text
  deriving stock (Generic, Eq, Show)

renderActionAuthorizationConfig :: ActionAuthorizationConfig -> Text
renderActionAuthorizationConfig = \case
  ActionAuthorizationDisabled -> "disabled"
  ActionAuthorizationBy mode -> mode

-- | Every Anthropic Messages model in baikai's generated catalog.
--
-- The catalog is the only source of truth for which model ids exist, what they
-- cost, and which handler answers for them, so 'behavior.model' decodes against
-- it rather than against a list transcribed here. That makes a typo'd model id
-- an exit-4 configuration failure naming the accepted ids, instead of a request
-- rejected by Anthropic on the first job.
--
-- The @provider@ test excludes catalog entries that reach a Claude model through
-- somebody else's gateway; those need that gateway's credential, not this one.
anthropicModels :: [Model]
anthropicModels =
  [ model
  | model <- allModels,
    api model == AnthropicMessages,
    provider model == "anthropic"
  ]

-- | Find a catalog model by its upstream id, e.g. @claude-haiku-4-5@.
lookupAnthropicModel :: Text -> Maybe Model
lookupAnthropicModel wanted = lookup wanted [(modelId model, model) | model <- anthropicModels]

-- ── The resolved configuration ──────────────────────────────────────────────

-- | Everything any AppConfig-consuming Shikigami process is configured with.
--
-- One record for all such binaries, rather than one per binary, because a single
-- declaration is what lets one configuration file serve every role, lets
-- @--describe-config@ mean the same thing everywhere, and gives later plans one
-- place to extend. Which fields a given binary actually requires is expressed by
-- 'Role' and 'missingRequirements' instead of by a separate declaration.
--
-- The record is flat, and each field is named for the key it resolves — so
-- @kafka.broker@ is 'kafkaBroker'. Grouping the fields into nested @KafkaConfig@
-- and @SinksConfig@ records would put three @baseUrl@ fields in one module, and
-- an ambiguous field selector cannot be used as a plain function. Nothing in the
-- tree wants to pass \"just the sink settings\" around — the sink clients take
-- their own types from "Shikigami.Sink" — so the grouping bought nothing.
--
-- There is no 'Show' instance: 'databaseUrl' is a secret.
data AppConfig = AppConfig
  { -- | PostgreSQL connection string. Optional in the declaration because
    -- @shikigami agent behavior@ and most administrative commands never open a
    -- database; the roles that do require it are listed by 'roleRequiredKeys'.
    databaseUrl :: !(Maybe SecretText),
    -- | Directory holding the @.dhall@ agent manifests.
    agentsDirectory :: !FilePath,
    -- | Whether a manifest that fails to load refuses the process's startup.
    -- Off by default: upgrading must not turn a deployment that has been
    -- tolerating a broken manifest into a failed deploy on its own.
    agentsStrict :: !ManifestStrictness,
    -- | Principal lifecycle directory and its refresh policy. Disabled by
    -- default so existing deployments retain their pre-directory behavior.
    directorySettings :: !DirectorySettings,
    httpAuth :: !HttpAuthSettings,
    usageGrants :: !(Set (Text, Text)),
    inspection :: !(Maybe InspectionSettings),
    -- | Root-run-wide maximum number of distinct descendant workflows when an
    -- agent declaration does not choose its own limit.
    delegationBudget :: !DelegationBudget,
    -- | What the scheduler does about cron minutes that passed while it was
    -- down. Skip-missed by default: a cron agent's value is "run about now",
    -- not "run once for every minute I was offline".
    schedulerCatchUp :: !CatchUpPolicy,
    -- | Kafka bootstrap broker.
    kafkaBroker :: !Text,
    -- | Topic carrying @activity.v1@ envelopes.
    kafkaActivityTopic :: !Text,
    -- | Topic carrying public integration events.
    kafkaEventsTopic :: !Text,
    -- | Consumer group of the activity-stream consumer.
    kafkaStreamGroup :: !Text,
    -- | Consumer group of the integration-event consumer.
    kafkaEventsGroup :: !Text,
    -- | Whether the activity-stream consumer matches agent-produced activities.
    -- Off by default: leaving it off is the feedback guard that stops an agent's
    -- own output from triggering it again.
    kafkaIncludeAgentActors :: !IncludeAgentActors,
    -- | Durable PGMQ target for Kafka records that cannot be decoded.
    kafkaDeadLetterQueue :: !QueueName,
    -- | Interface the public HTTP API binds.
    httpHost :: !Text,
    -- | Port the public HTTP API binds.
    httpPort :: !Port,
    -- | Largest encoded body an outbound sink request may carry.
    httpRequestMaxBytes :: !ByteLimit,
    -- | Largest body an outbound sink response may return.
    httpResponseMaxBytes :: !ByteLimit,
    -- | Port a probe listener binds, when an operator names one.
    --
    -- 'Maybe' rather than a declared default because the sensible default is
    -- per-role — four worker processes on one host cannot share a port — and one
    -- declaration cannot carry four defaults. 'healthPortFor' applies the role's
    -- default when this is absent; 'defaultHealthPort' is the table.
    healthPort :: !(Maybe Port),
    -- | Maximum duration of one synchronous external behavior attempt.
    runTimeout :: !(Duration "agent-run"),
    -- | Maximum duration an approval or flow acknowledgement may remain open.
    approvalRequiredSinks :: !(Set OutputKind),
    -- | Output kinds whose delivery waits for an approval (EP-8 M2).
    approvalRequiredOutputs :: ![Text],
    -- | The output a worker gives a declaration that lists none
    -- (EP-8 M3): @Nothing@ keeps the result in the journal.
    defaultOutputKind :: !DefaultOutputChoice,
    -- | The channel approval asks go through; absent takes the
    -- composition's (a composed pack's preferred channel, else the local
    -- inbox).
    approvalChannel :: !(Maybe ApprovalChannel),
    approvalDeadline :: !(Duration "approval"),
    -- | How long a parked conversation waits for its next human message before
    -- ending its epoch and completing its kioku session.
    --
    -- This is the /between-turns/ window, not a bound on a turn: a turn is
    -- bounded by 'runTimeout'. A conversation that times out is not an error —
    -- the next message opens a fresh epoch chained to the one that closed.
    conversationIdleTimeout :: !(Duration "conversation-idle"),
    -- | The validated settings of the flow packs this executable composes
    -- ('appConfigWith'). Empty in a stock executable, which composes none and
    -- so refuses a pack's key as unknown.
    packSettings :: !PackSettings,
    -- | Which model the @Skill@ behavior arm dispatches with.
    --
    -- The one field that is not named for a single key, because it is not
    -- resolved from one: @behavior.provider@ chooses the branch, and the
    -- Anthropic branch additionally resolves @behavior.model@ and
    -- @credentials.providers.anthropic.api_key@. Keeping them one field is what
    -- makes \"a real provider without a credential\" unrepresentable rather
    -- than something every consumer has to re-check.
    behaviorProvider :: !ProviderSelection,
    decisionModelCatalog :: !(Either DecisionFailure Decision.ModelCatalog),
    harness :: !Harness.HarnessPolicy,
    capacity :: !Capacity.RuntimeLimits,
    actionAuthorization :: !ActionAuthorizationConfig,
    workspaceSettings :: !(Maybe WorkspaceSettings),
    repositoryEvidenceSettings :: !(Maybe EvidenceSettings),
    workspaceSupervisorSettings :: !(Maybe WorkspaceSupervisorSettings),
    objectiveSettings :: !ObjectiveSettings,
    trackerSettings :: !TrackerSettings,
    -- | @trust.tier@: who decides a run's actions and how its processes are
    -- contained (ADR-124). @contained@ keeps what each executable does today.
    trustTier :: !TrustTier,
    -- | @trust.local_operator.approvals_file@; absent means
    -- @$XDG_CONFIG_HOME/shikigami/local-operator.dhall@.
    localOperatorApprovalsFile :: !(Maybe FilePath),
    -- | @trust.local_operator.state_dir@; absent means
    -- @$XDG_STATE_HOME/shikigami@. Grants, worktrees and locks live here.
    localOperatorStateDirectory :: !(Maybe FilePath),
    -- | @trust.local_operator.approval_deadline_seconds@: how long a local
    -- run's approval ask waits in the operator's inbox. A human gate in a
    -- playbook is answered by a person at their own pace, so it defaults to
    -- a day rather than the deployed tier's fifteen minutes (FRIC-105).
    localOperatorApprovalDeadline :: !(Duration "approval")
  }
  deriving stock (Generic, Eq)

-- ── The declaration ─────────────────────────────────────────────────────────

-- | The complete accepted configuration surface.
--
-- Every unconditional setting except 'databaseUrl' has a declared default, so
-- a process starts with no configuration at all and behaves the way the
-- development shell expects. File directory mode conditionally requires its
-- path. Defaults are declared through Settei rather than baked into a built-in
-- source so that @--explain-config@ can say which rule supplied a value and why.
appConfig :: Config AppConfig
appConfig = appConfigWith []

-- | The kernel's own settings. 'appConfig' adds the core's use-case settings.
kernelAppConfig :: Config AppConfig
kernelAppConfig =
  AppConfig
    <$> optional databaseConnectionStringSetting
    <*> withDefault agentsDirectorySetting (constant "agents-directory" "Manifests live in ./agents relative to the working directory" "agents")
    <*> withDefault agentsStrictSetting (constant "lenient-agents" "Report a manifest that fails to load, but start anyway" LenientManifests)
    <*> directorySettingsConfig
    <*> httpAuthConfig
    <*> withDefault
      (secretSetting (stableKey "http.usage_grants") "Caller and agent pairs permitted to inspect model usage for their own requests" jsonDecoder)
      (constant "usage-denied" "Run usage requires an explicit grant" Set.empty)
    <*> optional (secretSetting inspectionKey "Isolated administrative listener, distinct read/write credentials and bounded inspection profile" jsonDecoder)
    <*> withDefault delegationBudgetSetting (constant "delegation-budget" "Bound the complete descendant tree of a root run" defaultDelegationBudget)
    <*> withDefault schedulerCatchUpSetting (constant "skip-missed" "Waking late arms the next future tick instead of replaying every missed minute" SkipMissed)
    <*> withDefault kafkaBrokerSetting (constant "kafka-broker" "Use the development shell's local broker" "127.0.0.1:9092")
    <*> withDefault kafkaActivityTopicSetting (constant "activity-topic" "The canonical activity stream topic" "activity.v1")
    <*> withDefault kafkaEventsTopicSetting (constant "events-topic" "danwa's addressed-message integration event" "danwa.message-addressed.v1")
    <*> withDefault kafkaStreamGroupSetting (constant "stream-group" "One consumer group per stream role" "shikigami-stream")
    <*> withDefault kafkaEventsGroupSetting (constant "events-group" "One consumer group per stream role" "shikigami-events")
    <*> withDefault kafkaIncludeAgentActorsSetting (constant "feedback-guard" "Ignore agent-produced activities so an agent cannot trigger itself" ExcludeAgentActors)
    <*> withDefault kafkaDeadLetterQueueSetting (constant "stream-dead-letter-queue" "Keep poison Kafka records in Postgres before advancing their offsets" defaultKafkaDeadLetterQueue)
    <*> withDefault httpHostSetting (constant "loopback" "Keep a development server off the network" "127.0.0.1")
    <*> withDefault httpPortSetting (constant "http-port" "The conventional Shikigami API port" (Port 8080))
    <*> withDefault httpRequestMaxBytesSetting (constant "http-request-limit" "Bound encoded sink request bodies to 8 MiB" (ByteLimit 8_388_608))
    <*> withDefault httpResponseMaxBytesSetting (constant "http-response-limit" "Bound sink response bodies to 8 MiB" (ByteLimit 8_388_608))
    <*> optional healthPortSetting
    <*> withDefault workerRunTimeoutSecondsSetting (constant "worker-run-timeout" "Bound one synchronous behavior attempt" (knownDuration (secondsToNominalDiffTime 300)))
    <*> withDefault approvalRequireSetting (constant "approval-auto-approve" "Ordinary sinks do not require approval" mempty)
    <*> withDefault approvalRequireOutputsSetting (constant "approval-outputs-auto-approve" "Outputs do not require approval" [])
    <*> withDefault outputsDefaultSetting (constant "outputs-composition" "A declaration with no outputs takes the output a composed pack prefers, or stays in the journal" CompositionPreferred)
    <*> optional approvalChannelSetting
    <*> withDefault approvalDeadlineSecondsSetting (constant "approval-deadline" "Bound approval and acknowledgement waits" (knownDuration (secondsToNominalDiffTime 900)))
    <*> withDefault conversationIdleTimeoutSecondsSetting (constant "conversation-idle-timeout" "End a conversation epoch after half an hour of silence" (knownDuration (secondsToNominalDiffTime 1800)))
    <*> pure noPackSettings
    <*> behaviorProviderConfig
    <*> decisionModelsConfig
    <*> withDefault harnessSetting (constant "default-harness" "Bound Skill execution policy" Harness.defaultHarnessPolicy)
    <*> withDefault (publicSettingWithRenderer (stableKey "worker.capacity") "Shared execution capacity and bounded workflow advances" jsonDecoder renderJson) (constant "serial-capacity" "Keep one execution and one workflow advance until qualified" Capacity.defaultRuntimeLimits)
    <*> actionAuthorizationConfig
    <*> optional (secretSetting workspacesKey "Approved workspace repositories, reviewed instruction digests, path restrictions and exact agent/principal grants" jsonDecoder)
    <*> optional (secretSetting repositoryEvidenceKey "Approved local repository evidence sources, policy bounds and exact grants" jsonDecoder)
    <*> optional (secretSetting workspaceSupervisorKey "Private systemd socket and bounded peer-checked workspace supervisor intake" jsonDecoder)
    <*> withDefault (secretSetting (stableKey "objectives") "Objective enablement, local operator and default-deny recorded agent creation grants" jsonDecoder) (constant "objectives-disabled" "Objective tracking requires explicit enablement" defaultObjectiveSettings)
    <*> withDefault (secretSetting (stableKey "objective_trackers") "Provider-neutral objective tracker connections and explicit use/export grants" jsonDecoder) (constant "trackers-disabled" "External objective tracking requires explicit enablement" defaultTrackerSettings)
    <*> withDefault trustTierSetting (constant "contained-tier" "Each executable keeps its configured authority and containment" Contained)
    <*> optional (publicSettingWithRenderer trustApprovalsFileKey "The local operator's explicit approvals file (schema/LocalOperator.dhall)" (Text.unpack <$> textDecoder) Text.pack)
    <*> optional (publicSettingWithRenderer trustStateDirectoryKey "The local operator's state directory for grants, worktrees and locks" (Text.unpack <$> textDecoder) Text.pack)
    <*> withDefault localApprovalDeadlineSecondsSetting (constant "local-approval-deadline" "A local operator answers a human gate at their own pace" (knownDuration (secondsToNominalDiffTime 86400)))

-- | Which provider runs a Skill behavior, and what the real branch needs.
--
-- This is the declaration's one conditional path. @behavior.model@ and
-- @credentials.providers.anthropic.api_key@ are consulted only when
-- @behavior.provider@ selected @anthropic@, so a stub deployment is never asked
-- for a credential it has no use for, and an Anthropic deployment cannot start
-- without one: the key is 'required' inside the branch, which makes a missing
-- credential an ordinary resolution failure with the reserved exit code, named
-- by key, and caught by @--check-config@ before the worker opens anything.
--
-- Expressed with 'whenEq' rather than a post-resolution check so that the
-- requirement appears in @--describe-config@ as a condition on the schema, and
-- so it cannot be forgotten by a caller that resolves configuration and then
-- builds a behavior environment its own way.
behaviorProviderConfig :: Config ProviderSelection
behaviorProviderConfig =
  choose
    <$> branch ChooseAnthropic AnthropicMessages "anthropic" anthropicApiKeySetting
    <*> branch ChooseOpenAI OpenAIChatCompletions "openai" openaiApiKeySetting
    <*> branch ChooseResponses OpenAIResponses "openai" openaiApiKeySetting
    <*> cliBranch ClaudeCode
    <*> cliBranch Codex
  where
    -- A CLI session needs no credential: the vendor uses its own login.
    cliBranch vendor =
      whenEq
        selection
        (ChooseCli vendor)
        ( (\model executable turnDeadline -> UseCliSession ((cliSessionSpec vendor model) {executable = fromMaybe (cliSessionSpec vendor model).executable executable, turnDeadline}))
            <$> optional cliModelSetting
            <*> optional cliExecutableSetting
            <*> optional timeoutSetting
        )
    selection = withDefault behaviorProviderSetting (constant "stub-provider" "No model is called until an operator asks for one" ChooseStub)
    branch choice apiTag vendor credential =
      whenEq
        selection
        choice
        (assemble <$> modelConfig apiTag vendor <*> optional baseUrlSetting <*> responseOptionsConfig <*> required credential)
    modelConfig AnthropicMessages _ = withDefault behaviorModelSetting (constant "default-model" "The current general-purpose Claude model" anthropic_claude_sonnet_4_6)
    modelConfig apiTag vendor = required (httpModelSetting apiTag vendor)
    assemble model endpoint options credential =
      let selected = (model & #baseUrl .~ (fromMaybe (Model.baseUrl model) endpoint))
       in if Model.api selected == AnthropicMessages && options == Options.emptyOptions
            then UseAnthropic selected credential
            else UseHttp selected options credential
    choose anthropic openai responses claude codex = fromMaybe UseStub (anthropic <|> openai <|> responses <|> claude <|> codex)

-- | Finite metadata, decoded with the same generated per-API catalogs as the
-- response selection. Credentials remain separate secret Settei settings.
data DecisionModelSpec = DecisionModelSpec
  { alias :: !ModelAlias,
    version :: !Text,
    bindingId :: !Text,
    bindingVersion :: !Text,
    model :: !Model,
    options :: !Options.Options
  }
  deriving stock (Eq)

instance Aeson.FromJSON DecisionModelSpec where
  parseJSON = Aeson.withObject "decision model" \o -> do
    let accepted = ["alias", "version", "bindingId", "bindingVersion", "provider", "model", "thinking", "max_tokens", "timeout_ms", "cache_retention", "base_url"]
    if any (`notElem` accepted) (KeyMap.keys o) then fail "unknown decision model setting" else pure ()
    alias <- o .: "alias"
    version <- o .: "version"
    bindingId <- o .: "bindingId"
    bindingVersion <- o .: "bindingVersion"
    vendor <- (o .: "provider" :: AesonTypes.Parser Text)
    exact <- o .: "model"
    preference <- o .: "thinking"
    thinking <-
      if preference == "default"
        then pure Nothing
        else maybe (fail "unsupported thinking preference") (pure . Just) (parseThinkingLevel preference)
    let surface = case vendor of
          "anthropic" -> Just (AnthropicMessages, "anthropic")
          "openai" -> Just (OpenAIChatCompletions, "openai")
          "openai-responses" -> Just (OpenAIResponses, "openai")
          "typesafe" -> Just (TypeSafeSystemOne, "typesafe")
          _ -> Nothing
        candidates = case surface of
          Just (apiTag, providerName) -> [m | m <- allModels, api m == apiTag, provider m == providerName]
          Nothing | vendor == "stub" -> [(stubModel & #modelId .~ ("stub-triage")), (stubModel & #modelId .~ ("stub-investigate"))]
          _ -> []
    catalogModel <- maybe (fail "unknown exact catalog model") pure (lookup exact [(modelId m, m) | m <- candidates])
    endpoint <- o .:? "base_url"
    model <- case endpoint of
      Nothing -> pure catalogModel
      Just value
        | vendor /= "stub", validHttpEndpoint value -> pure (catalogModel & #baseUrl .~ value)
        | otherwise -> fail "base_url requires an HTTP binding and an HTTP(S) URL without credentials, query or fragment"
    retention <- o .:? "cache_retention"
    cacheRetention <- traverse (maybe (fail "unsupported cache_retention") pure . (`lookup` cacheRetentions)) retention
    maxTokens <- o .:? "max_tokens"
    timeoutMs <- o .:? "timeout_ms"
    let options = (Options.emptyOptions & #thinking .~ (thinking) & #maxTokens .~ (maxTokens) & #timeoutMs .~ (timeoutMs) & #cacheRetention .~ cacheRetention)
        validWord text = not (Text.null text) && Text.length text <= 128 && Text.all (\c -> isAlphaNum c || c `elem` ("-_." :: String)) text
    if all validWord [modelAliasText alias, version, bindingId, bindingVersion]
      then pure DecisionModelSpec {alias, version, bindingId, bindingVersion, model, options}
      else fail "invalid decision model identity"

harnessSetting :: Setting Harness.HarnessPolicy
harnessSetting = publicSettingWithRenderer behaviorHarnessKey "Skill harness ceilings and restrictions" checked renderJson
  where
    checked = decoder \key raw -> do
      value <- runDecoder jsonDecoder key raw
      let parse = Aeson.withObject "operator harness" \fields -> do
            discovery <- fields .:? "toolDiscovery"
            reader <- fields .:? "readToolResult"
            background <- fields .:? "backgroundSummary"
            prefix <- fields .:? "prefixSummaries"
            options <- Aeson.parseJSON (Aeson.Object (foldr KeyMap.delete fields ["backgroundSummary", "prefixSummaries", "readToolResult", "toolDiscovery"]))
            pure do
              base <- Harness.applyHarnessOptions (Harness.defaultHarnessPolicy {Harness.discovery = discovery, Harness.resultReader = if reader == Just True then Just Reader.V1 else Nothing}) options
              let configured = base {Harness.backgroundSummary = background, Harness.prefixSummaries = if prefix == Just True then Just Reader.V1 else Nothing}
              Harness.validateHarnessPolicy configured
              pure configured
      case AesonTypes.parseMaybe parse value of
        Nothing -> Left (decodeFailure key "invalid operator harness")
        Just result -> either (Left . decodeFailure key) Right result

decisionModelsConfig :: Config (Either DecisionFailure Decision.ModelCatalog)
decisionModelsConfig =
  assemble
    <$> specs
    <*> whenConfig (needs AnthropicMessages <$> specs) (required anthropicApiKeySetting)
    <*> whenConfig (needs OpenAIChatCompletions <$> specs) (required openaiApiKeySetting)
    <*> whenConfig (needs OpenAIResponses <$> specs) (required openaiApiKeySetting)
    <*> whenConfig (needs TypeSafeSystemOne <$> specs) (required typesafeApiKeySetting)
  where
    -- Redact raw source candidates too: malformed nested input must not expose
    -- a mistakenly embedded credential in an explain-config failure.
    specs :: Config [DecisionModelSpec]
    specs =
      withDefault
        (secretSetting behaviorDecisionModelsKey "Finite decision model aliases; credentials use credentials.providers settings" jsonDecoder)
        (constant "no-decision-models" "No decision authority by default" [])
    needs apiTag = any (\spec -> Model.api spec.model == apiTag)
    assemble entries anthropic openai responses typesafe = do
      bindings <- traverse (bind anthropic openai responses typesafe) entries
      Decision.modelCatalog bindings
    bind anthropic openai responses typesafe spec =
      let key = case Model.api spec.model of
            AnthropicMessages -> anthropic
            OpenAIChatCompletions -> openai
            OpenAIResponses -> responses
            TypeSafeSystemOne -> typesafe
            _ -> Nothing
       in Decision.modelBinding
            spec.alias
            spec.version
            spec.bindingId
            spec.bindingVersion
            spec.model
            spec.options
            (Decision.opaqueCredential . revealSecretText <$> key)

-- All response knobs remain typed and visible to Settei. Capability validation
-- occurs after resolution, before diagnostics or construction of any runtime.
responseOptionsConfig :: Config Options.Options
responseOptionsConfig =
  assemble
    <$> optional (option "thinking" "Reasoning effort" thinkingDecoder renderThinkingLevel)
    <*> optional (option "max_tokens" "Positive output-token cap" positiveIntDecoder (Text.pack . show))
    <*> optional (option "temperature" "Sampling temperature (0-2)" (rangeDecoder 0 2) (Text.pack . show))
    <*> optional timeoutSetting
    <*> optional (option "top_p" "Nucleus sampling (0-1)" (rangeDecoder 0 1) (Text.pack . show))
    <*> optional (option "stop_sequences" "Stop strings, as an array" jsonDecoder renderJson)
    <*> optional (option "seed" "OpenAI Chat Completions seed" (boundedIntegralDecoder @Int) (Text.pack . show))
    <*> optional (option "frequency_penalty" "Frequency penalty (-2 to 2)" (rangeDecoder (-2) 2) (Text.pack . show))
    <*> optional (option "presence_penalty" "Presence penalty (-2 to 2)" (rangeDecoder (-2) 2) (Text.pack . show))
    <*> optional (option "cache_retention" "Prompt cache retention" (enumDecoder cacheRetentions) (Text.pack . show))
    <*> optional (option "speed" "Anthropic inference speed" (enumDecoder [("standard", SpeedStandard), ("fast", SpeedFast)]) (Text.pack . show))
    <*> optional (option "response_format" "Baikai JSON output format object" jsonDecoder renderJson)
    <*> optional (option "tool_choice" "auto, none, required, or a named function" toolChoiceDecoder renderJson)
    <*> optional (secretSetting (optionKey "headers") "HTTP header map (always redacted)" jsonDecoder)
    <*> optional (secretSetting (optionKey "metadata") "Provider metadata object (always redacted)" jsonDecoder)
  where
    option suffix description decode render = publicSettingWithRenderer (optionKey suffix) description decode render
    assemble thinking maxTokens temperature timeoutMs topP stopSequences seed frequencyPenalty presencePenalty cacheRetention speed responseFormat toolChoice headers metadata =
      (Options.emptyOptions & #thinking .~ (thinking) & #maxTokens .~ (fromIntegral <$> maxTokens) & #temperature .~ (temperature) & #timeoutMs .~ (timeoutMs) & #topP .~ (topP) & #stopSequences .~ (fromMaybe [] stopSequences) & #seed .~ (seed) & #frequencyPenalty .~ (frequencyPenalty) & #presencePenalty .~ (presencePenalty) & #cacheRetention .~ (cacheRetention) & #speed .~ (speed) & #responseFormat .~ (responseFormat) & #toolChoice .~ (toolChoice) & #headers .~ (fromMaybe Map.empty headers) & #metadata .~ (fromMaybe Map.empty metadata))

-- | One declaration for the HTTP and the CLI branches.
timeoutSetting :: Setting Int
timeoutSetting = publicSettingWithRenderer (optionKey "timeout_ms") "Whole-call deadline in milliseconds (1-86400000)" positiveIntDecoder (Text.pack . show)

optionKey :: Text -> Key
optionKey suffix = stableKey ("behavior.options." <> suffix)

baseUrlSetting :: Setting Text
baseUrlSetting = publicSettingWithRenderer (stableKey "behavior.base_url") "Explicit HTTP endpoint base URL without credentials or query" endpointDecoder id
  where
    endpointDecoder = decoder \key raw -> do
      value <- runDecoder textDecoder key raw
      if validHttpEndpoint value
        then Right value
        else Left (decodeFailure key "an HTTP(S) base URL without credentials, query or fragment")

validHttpEndpoint :: Text -> Bool
validHttpEndpoint value =
  let authority = Text.takeWhile (/= '/') (Text.drop 3 (snd (Text.breakOn "://" value)))
   in not (Text.null authority)
        && not (Text.any isSpace value)
        && ("https://" `Text.isPrefixOf` value || "http://" `Text.isPrefixOf` value)
        && not (Text.any (`elem` ("@?#\r\n" :: String)) value)

cacheRetentions :: [(Text, CacheRetention)]
cacheRetentions = [("none", CacheRetentionNone), ("short", CacheRetentionShort), ("long", CacheRetentionLong)]

thinkingDecoder :: Decoder ThinkingLevel
thinkingDecoder = decoder \key raw -> do
  value <- runDecoder textDecoder key raw
  maybe (Left (decodeFailure key "none, minimal, low, medium, high, xhigh or max")) Right (parseThinkingLevel value)

positiveIntDecoder :: Decoder Int
positiveIntDecoder = decoder \key raw -> do
  value <- runDecoder (boundedIntegralDecoder @Int) key raw
  if value > 0 && value <= 86_400_000 then Right value else Left (decodeFailure key "an integer between 1 and 86400000")

rangeDecoder :: Double -> Double -> Decoder Double
rangeDecoder lo hi = decoder \key raw -> do
  value <- runDecoder doubleDecoder key raw
  if not (isNaN value || isInfinite value) && value >= lo && value <= hi
    then Right value
    else Left (decodeFailure key ("a finite number between " <> Text.pack (show lo) <> " and " <> Text.pack (show hi)))

toolChoiceDecoder :: Decoder ToolChoice
toolChoiceDecoder = decoder \key raw -> do
  value <- runDecoder textDecoder key raw
  case value of
    "auto" -> Right ToolChoiceAuto
    "none" -> Right ToolChoiceNone
    "required" -> Right ToolChoiceRequired
    _
      | not (Text.null (Text.strip value)) -> Right (ToolChoiceSpecific value)
      | otherwise -> Left (decodeFailure key "auto, none, required, or a nonblank function name")

-- Structural YAML and JSON --set values share one decoder; diagnostics never
-- echo the rejected input or Aeson's parser error (which may include secrets).
jsonDecoder :: (Aeson.FromJSON a) => Decoder a
jsonDecoder = decoder \key raw -> do
  value <- case raw of
    RawText text -> maybe (failure key) Right (Aeson.decodeStrict (TE.encodeUtf8 text))
    _ -> Right (rawJson raw)
  case Aeson.fromJSON value of
    Aeson.Success decoded -> Right decoded
    Aeson.Error _ -> failure key
  where
    failure key = Left (decodeFailure key "a structurally valid JSON value of the declared type")
    rawJson = \case
      RawNull -> Aeson.Null
      RawText text -> Aeson.String text
      RawBool value -> Aeson.Bool value
      RawNumber value -> Aeson.Number (fromRational value)
      RawArray values -> Aeson.Array (Vector.fromList (map rawJson values))
      RawObject values -> Aeson.Object (KeyMap.fromList [(AesonKey.fromText k, rawJson v) | (k, v) <- Map.toList values])

renderJson :: (Aeson.ToJSON a) => a -> Text
renderJson = TE.decodeUtf8 . LBS.toStrict . Aeson.encode

actionAuthorizationConfig :: Config ActionAuthorizationConfig
actionAuthorizationConfig =
  withDefault actionAuthorizationModeSetting (constant "action-authorization-disabled" "Protected external IO fails closed until an authority is configured" ActionAuthorizationDisabled)

-- | Directory mode is conditional so file mode cannot resolve without a path,
-- while disabled deployments are not asked for a meaningless one. Any other
-- mode names a live source a composed pack registers (ADR-0142); it always
-- has a freshness bound, one minute unless the operator sets another.
directorySettingsConfig :: Config DirectorySettings
directorySettingsConfig =
  choose
    <$> whenEq
      mode
      ReadDirectoryFile
      ((,,) <$> required directoryFilePathSetting <*> refresh <*> optional directoryMaxSnapshotAgeSecondsSetting)
    <*> whenConfig
      (isRegistered <$> mode)
      ( (,,)
          <$> mode
          <*> refresh
          <*> withDefault directoryMaxSnapshotAgeSecondsSetting (constant "directory-freshness" "A live directory source admits no new work from a snapshot older than one minute" (knownDuration (secondsToNominalDiffTime 60)))
      )
  where
    mode = withDefault directoryModeSetting (constant "directory-disabled" "Preserve lifecycle behavior until a directory source is configured" DisableDirectory)
    refresh = withDefault directoryRefreshIntervalSecondsSetting (constant "directory-refresh" "Refresh the principal directory every five seconds" (knownDuration (secondsToNominalDiffTime 5)))
    isRegistered = \case
      RegisteredDirectory _ -> True
      _ -> False
    choose (Just (path, refreshInterval, maxSnapshotAge)) _ = DirectoryFile {path, refreshInterval, maxSnapshotAge}
    choose Nothing (Just (RegisteredDirectory name, refreshInterval, bound)) = DirectoryRegistered {mode = name, refreshInterval, maxSnapshotAge = Just bound}
    choose _ _ = DirectoryDisabled

-- | The declaration of an executable composed with flow packs: 'appConfig'
-- plus each pack setting, decoded as text and validated by its pack. A pack
-- setting always has a default, so composing a pack never makes a key
-- required. With no setting this is 'appConfig'.
appConfigWith :: [PackSetting] -> Config AppConfig
appConfigWith settings =
  (\config values -> config & #packSettings .~ toPackSettings (catMaybes values))
    <$> kernelAppConfig
    <*> traverse packSettingConfig (coreUseCaseSettings <> settings)

-- | The settings of the use cases still compiled into the core, declared the
-- way a pack declares its own so that they move with their use case
-- (docs/adr/0129). Every executable accepts them until then.
coreUseCaseSettings :: [PackSetting]
coreUseCaseSettings = []

-- | A pack setting's validated value: shown, or a secret that never is.
data PackValue = PublicPackValue !Aeson.Value | SecretPackValue !Text

toPackSettings :: [(Text, PackValue)] -> PackSettings
toPackSettings entries =
  packSettingsWithSecrets [(key, value) | (key, PublicPackValue value) <- entries] [(key, value) | (key, SecretPackValue value) <- entries]

-- | One pack setting: its raw value read by shape, then validated by the
-- pack. A refusal names the pack's expectation and never the value. A secret
-- has no default and no renderer, so no command prints it.
packSettingConfig :: PackSetting -> Config (Maybe (Text, PackValue))
packSettingConfig setting =
  fmap (setting.key,) <$> case setting.shape of
    SecretTextSetting -> optional (secretSetting (stableKey setting.key) setting.description (decoder decodeSecret))
    _ ->
      fmap PublicPackValue <$> case setting.whenAbsent of
        Nothing -> optional declared
        Just absent -> Just <$> withDefault declared (constant absent.rule absent.reason absent.value)
  where
    declared = publicSettingWithRenderer (stableKey setting.key) setting.description (decoder decodeValue) renderValue
    refusal key = decodeFailure key setting.expectation
    decodeValue key raw = do
      value <- first (const (refusal key)) case setting.shape of
        JsonSetting -> runDecoder jsonDecoder key raw
        _ -> Aeson.String <$> runDecoder textDecoder key raw
      bimap (const (refusal key)) (const value) (setting.validate value)
    decodeSecret key raw = do
      value <- first (const (refusal key)) (runDecoder textDecoder key raw)
      bimap (const (refusal key)) (const (SecretPackValue value)) (setting.validate (Aeson.String value))
    renderValue = \case
      Aeson.String text -> text
      other -> renderJson other

-- | The static schema, for @--describe-config@ and for tests.
appConfigSchema :: Schema
appConfigSchema = appConfigSchemaWith []

appConfigSchemaWith :: [PackSetting] -> Schema
appConfigSchemaWith = describe . appConfigWith

-- | What 'appConfig' resolves to when no source supplies anything.
--
-- Computed by resolving the declaration against an empty source list rather than
-- written out by hand, so it cannot drift from the declared defaults. Tests and
-- in-process fixtures that need an 'AppConfig' without running a command line
-- use this; it is the same value a process gets with no configuration file, no
-- bound environment variable, and no flag.
--
-- Resolution cannot fail here: every unconditional setting except 'databaseUrl'
-- has a declared default, 'databaseUrl' is optional, and file directory mode is
-- not selected. A failure would mean the declaration itself is broken, which is
-- a programming error rather than an operator error.
defaultAppConfig :: AppConfig
defaultAppConfig =
  case answer (resolve defaultResolveOptions [] appConfig) of
    Right value -> value
    Left problems -> error (Text.unpack ("the configuration declaration has no defaults: " <> renderErrorsText problems))

-- | A named constant default. Every default carries a rule name and an
-- explanation so @--explain-config@ says where an unset value came from.
constant :: Text -> Text -> a -> Default a
constant rule explanation = constantDefault (RuleName rule) explanation

-- ── Settings ────────────────────────────────────────────────────────────────
--
-- Every public setting carries a renderer, even the textual ones where the
-- renderer is 'id'. Without it @--explain-config@ prints @\<derived\>@ for a
-- value that came from a default rule, which tells an operator the rule fired
-- but not what it chose. A secret setting deliberately has no renderer: its
-- value is redacted whatever its source.

databaseConnectionStringSetting :: Setting SecretText
databaseConnectionStringSetting =
  secretSetting
    databaseConnectionStringKey
    "PostgreSQL connection string (libpq URI or key/value form)"
    (SecretText <$> textDecoder)

agentsDirectorySetting :: Setting FilePath
agentsDirectorySetting =
  publicSettingWithRenderer
    agentsDirectoryKey
    "Directory containing agent manifests (.dhall)"
    (Text.unpack <$> textDecoder)
    Text.pack

agentsStrictSetting :: Setting ManifestStrictness
agentsStrictSetting =
  publicSettingWithRenderer
    agentsStrictKey
    "Refuse to start when any agent manifest fails to load (off reports the failure and starts)"
    (manifestStrictness <$> boolDecoder)
    (Text.pack . show . manifestsStrict)

data DirectoryMode = DisableDirectory | ReadDirectoryFile | RegisteredDirectory !Text
  deriving stock (Generic, Eq, Show)

directoryModeSetting :: Setting DirectoryMode
directoryModeSetting =
  publicSettingWithRenderer
    directoryModeKey
    "Principal lifecycle directory mode: disabled preserves compatibility, file reads a JSON projection, any other value names a live source a composed pack registers (meibo: the Kikan distribution)"
    (decoder decodeMode)
    \case
      DisableDirectory -> "disabled"
      ReadDirectoryFile -> "file"
      RegisteredDirectory name -> name
  where
    decodeMode key raw = do
      value <- runDecoder textDecoder key raw
      case value of
        "disabled" -> Right DisableDirectory
        "file" -> Right ReadDirectoryFile
        name
          | not (Text.null name),
            Text.length name <= 32,
            Text.all (\c -> isAlphaNum c || c == '-') name,
            Text.toLower name == name ->
              Right (RegisteredDirectory name)
        _ -> Left (decodeFailure key "disabled, file, or the lowercase name of a directory source a composed pack registers")

directoryFilePathSetting :: Setting FilePath
directoryFilePathSetting =
  publicSettingWithRenderer
    directoryFilePathKey
    "Path to the JSON principal projection, required in file mode"
    (Text.unpack <$> textDecoder)
    Text.pack

directoryRefreshIntervalSecondsSetting :: Setting (Duration "directory-refresh")
directoryRefreshIntervalSecondsSetting =
  publicSettingWithRenderer
    directoryRefreshIntervalSecondsKey
    "Seconds between principal directory refresh attempts (1-86400)"
    positiveDurationDecoder
    renderDurationSeconds

directoryMaxSnapshotAgeSecondsSetting :: Setting (Duration "directory-freshness")
directoryMaxSnapshotAgeSecondsSetting =
  publicSettingWithRenderer
    directoryMaxSnapshotAgeSecondsKey
    "Seconds a principal directory snapshot may age before lifecycle admission refuses new work; must exceed the refresh interval (1-86400)"
    positiveDurationDecoder
    renderDurationSeconds

delegationBudgetSetting :: Setting DelegationBudget
delegationBudgetSetting =
  publicSettingWithRenderer
    delegationBudgetKey
    "Maximum distinct descendants per root agent run when its manifest does not override the limit (0-1000)"
    delegationBudgetDecoder
    (Text.pack . show . delegationBudgetNatural)

delegationBudgetDecoder :: Decoder DelegationBudget
delegationBudgetDecoder =
  decoder
    ( \key raw ->
        case runDecoder (boundedIntegralDecoder @Int) key raw of
          Left _ -> Left (decodeFailure key delegationBudgetExpectation)
          Right value
            | value >= 0 -> either (const (Left (decodeFailure key delegationBudgetExpectation))) Right (mkDelegationBudget (fromIntegral value))
          Right _ -> Left (decodeFailure key delegationBudgetExpectation)
    )

delegationBudgetExpectation :: Text
delegationBudgetExpectation = "a whole number between 0 and 1000 inclusive"

schedulerCatchUpSetting :: Setting CatchUpPolicy
schedulerCatchUpSetting =
  publicSettingWithRenderer
    schedulerCatchUpKey
    "What the scheduler does about cron minutes that passed while it was down: skip_missed arms the next future tick, fire_all replays every missed minute"
    (enumDecoder [("skip_missed", SkipMissed), ("fire_all", FireAll)])
    renderCatchUpPolicy

renderCatchUpPolicy :: CatchUpPolicy -> Text
renderCatchUpPolicy = \case
  SkipMissed -> "skip_missed"
  FireAll -> "fire_all"

kafkaBrokerSetting :: Setting Text
kafkaBrokerSetting = publicSettingWithRenderer kafkaBrokerKey "Kafka bootstrap broker, HOST:PORT" textDecoder id

kafkaActivityTopicSetting :: Setting Text
kafkaActivityTopicSetting = publicSettingWithRenderer kafkaActivityTopicKey "Topic carrying activity.v1 envelopes" textDecoder id

kafkaEventsTopicSetting :: Setting Text
kafkaEventsTopicSetting = publicSettingWithRenderer kafkaEventsTopicKey "Topic carrying public integration events" textDecoder id

kafkaStreamGroupSetting :: Setting Text
kafkaStreamGroupSetting = publicSettingWithRenderer kafkaStreamGroupKey "Consumer group id for the activity stream consumer" textDecoder id

kafkaEventsGroupSetting :: Setting Text
kafkaEventsGroupSetting = publicSettingWithRenderer kafkaEventsGroupKey "Consumer group id for the integration event consumer" textDecoder id

kafkaIncludeAgentActorsSetting :: Setting IncludeAgentActors
kafkaIncludeAgentActorsSetting =
  publicSettingWithRenderer
    kafkaIncludeAgentActorsKey
    "Match agent-produced activities too (meta-detectors; off is the feedback guard)"
    (agentActorInclusion <$> boolDecoder)
    (Text.pack . show . agentActorsIncluded)

kafkaDeadLetterQueueSetting :: Setting QueueName
kafkaDeadLetterQueueSetting =
  publicSettingWithRenderer
    kafkaDeadLetterQueueKey
    "PGMQ queue that durably stores undecodable Kafka records before their offsets advance"
    queueNameDecoder
    queueNameToText

queueNameDecoder :: Decoder QueueName
queueNameDecoder =
  decoder
    ( \key raw ->
        case runDecoder textDecoder key raw of
          Right value -> either (const (Left (decodeFailure key queueNameExpectation))) Right (parseQueueName value)
          Left _ -> Left (decodeFailure key queueNameExpectation)
    )

queueNameExpectation :: Text
queueNameExpectation = "a non-empty PGMQ queue name of at most 47 lowercase letters, digits, and underscores"

defaultKafkaDeadLetterQueue :: QueueName
defaultKafkaDeadLetterQueue =
  either (error . show) id (parseQueueName "shikigami_stream_dead_letters")

httpHostSetting :: Setting Text
httpHostSetting =
  publicSettingWithRenderer
    httpHostKey
    "Interface the API binds; 127.0.0.1 stays local, * binds every interface"
    textDecoder
    id

httpPortSetting :: Setting Port
httpPortSetting =
  publicSettingWithRenderer
    httpPortKey
    "TCP port the public HTTP API binds"
    portDecoder
    (Text.pack . show . portNumber)

httpRequestMaxBytesSetting :: Setting ByteLimit
httpRequestMaxBytesSetting =
  publicSettingWithRenderer
    httpRequestMaxBytesKey
    "Maximum encoded request body sent to an outbound sink, in bytes (1024-67108864)"
    byteLimitDecoder
    (Text.pack . show . byteLimitBytes)

httpResponseMaxBytesSetting :: Setting ByteLimit
httpResponseMaxBytesSetting =
  publicSettingWithRenderer
    httpResponseMaxBytesKey
    "Maximum response body accepted from an outbound sink, in bytes (1024-67108864)"
    byteLimitDecoder
    (Text.pack . show . byteLimitBytes)

healthPortSetting :: Setting Port
healthPortSetting =
  publicSettingWithRenderer
    healthPortKey
    "TCP port the probe listener binds; defaults per role (8091 worker, 8092 scheduler, 8093 stream, 8094 events)"
    portDecoder
    (Text.pack . show . portNumber)

-- | Decode a port through the bounded integer decoder, then range-check it.
--
-- Built from the public decoder combinators so that both a native YAML number
-- and a textual environment value are accepted, and so that a rejected value
-- reports the accepted range without echoing what was supplied.
portDecoder :: Decoder Port
portDecoder =
  decoder
    ( \key raw ->
        case runDecoder (boundedIntegralDecoder @Int) key raw of
          Left _ -> Left (decodeFailure key portExpectation)
          Right value -> either (const (Left (decodeFailure key portExpectation))) Right (mkPort value)
    )

byteLimitDecoder :: Decoder ByteLimit
byteLimitDecoder =
  decoder
    ( \key raw ->
        case runDecoder (boundedIntegralDecoder @Int) key raw of
          Left _ -> Left (decodeFailure key byteLimitExpectation)
          Right value -> either (const (Left (decodeFailure key byteLimitExpectation))) Right (mkByteLimit value)
    )

workerRunTimeoutSecondsSetting :: Setting (Duration "agent-run")
workerRunTimeoutSecondsSetting =
  publicSettingWithRenderer
    workerRunTimeoutSecondsKey
    "Maximum seconds for one synchronous external behavior attempt (1-86400)"
    positiveDurationDecoder
    renderDurationSeconds

approvalDeadlineSecondsSetting :: Setting (Duration "approval")
approvalDeadlineSecondsSetting =
  publicSettingWithRenderer
    approvalDeadlineSecondsKey
    "Maximum seconds to wait for an approval or flow acknowledgement (1-86400)"
    positiveDurationDecoder
    renderDurationSeconds

localApprovalDeadlineSecondsSetting :: Setting (Duration "approval")
localApprovalDeadlineSecondsSetting =
  publicSettingWithRenderer
    trustLocalApprovalDeadlineSecondsKey
    "Maximum seconds a local-operator approval ask waits for the operator (1-86400)"
    positiveDurationDecoder
    renderDurationSeconds

approvalRequireSetting :: Setting (Set OutputKind)
approvalRequireSetting =
  publicSettingWithRenderer
    approvalRequireKey
    "Comma-separated output kinds requiring approval; empty means auto-approve"
    (decoder decodeRequiredSinks)
    renderRequiredOutputKinds
  where
    decodeRequiredSinks key raw =
      case runDecoder textDecoder key raw of
        Left _ -> Left (decodeFailure key approvalRequireExpectation)
        Right value -> first (const (decodeFailure key approvalRequireExpectation)) (parseRequiredOutputKinds value)

approvalRequireOutputsSetting :: Setting [Text]
approvalRequireOutputsSetting =
  publicSettingWithRenderer
    approvalRequireOutputsKey
    "Comma-separated output kinds whose delivery requires approval, such as local.report"
    textListDecoder
    (Text.intercalate ",")
  where
    textListDecoder = decoder \key raw -> case runDecoder textDecoder key raw of
      Left problem -> Left problem
      Right value -> Right (filter (not . Text.null) (Text.strip <$> Text.splitOn "," value))

outputsDefaultSetting :: Setting DefaultOutputChoice
outputsDefaultSetting =
  publicSettingWithRenderer
    outputsDefaultKey
    "The default output of a declaration that lists none: composition (a composed pack's preference), none, or a registered output kind"
    defaultDecoder
    renderDefaultOutputChoice
  where
    defaultDecoder = decoder \key raw -> case runDecoder textDecoder key raw of
      Left problem -> Left problem
      Right value -> first (const (decodeFailure key "composition, none or an output kind such as kawa.digest")) (parseDefaultOutputChoice value)

approvalChannelSetting :: Setting ApprovalChannel
approvalChannelSetting =
  publicSettingWithRenderer
    approvalChannelKey
    "Channel used for human approval asks: local-inbox or a channel a composed pack registers (the Kikan binding's danwa or kizashi)"
    (decoder decodeChannel)
    renderApprovalChannel
  where
    decodeChannel key raw =
      case runDecoder textDecoder key raw of
        Left _ -> Left (decodeFailure key approvalChannelExpectation)
        Right value -> first (const (decodeFailure key approvalChannelExpectation)) (parseApprovalChannel value)

approvalRequireExpectation :: Text
approvalRequireExpectation =
  "an empty value or a comma-separated unique set of output kinds, such as kizashi.signal,danwa.conversation"

approvalChannelExpectation :: Text
approvalChannelExpectation = "an approval channel name, such as local-inbox or danwa"

conversationIdleTimeoutSecondsSetting :: Setting (Duration "conversation-idle")
conversationIdleTimeoutSecondsSetting =
  publicSettingWithRenderer
    conversationIdleTimeoutSecondsKey
    "Maximum seconds a parked conversation waits for its next message before completing (1-86400)"
    positiveDurationDecoder
    renderDurationSeconds

-- | One day is well below @maxBound :: Int@ after conversion to microseconds on
-- every 64-bit platform supported by this repository's deployment flake, while
-- still allowing operational budgets far above the defaults.
positiveDurationDecoder :: Decoder (Duration scope)
positiveDurationDecoder =
  decoder
    ( \key raw ->
        case runDecoder (boundedIntegralDecoder @Int) key raw of
          Right seconds
            | seconds >= 1 && seconds <= maxDurationSeconds -> first (const (decodeFailure key durationExpectation)) (parseDuration (secondsToNominalDiffTime (fromIntegral seconds)))
          _ -> Left (decodeFailure key durationExpectation)
    )

knownDuration :: NominalDiffTime -> Duration scope
knownDuration = either (error . Text.unpack) id . parseDuration

maxDurationSeconds :: Int
maxDurationSeconds = 86_400

durationExpectation :: Text
durationExpectation = "a whole number of seconds between 1 and 86400"

renderDurationSeconds :: Duration scope -> Text
renderDurationSeconds duration =
  Text.pack (show (floor (nominalDiffTimeToSeconds (durationTime duration)) :: Integer))

behaviorProviderSetting :: Setting ProviderChoice
behaviorProviderSetting =
  publicSettingWithRenderer
    behaviorProviderKey
    "Response provider: stub, anthropic, openai, openai-responses, claude-code or codex (a vendor CLI under its own login, local-operator only); batch CLI requires enforced deadlines, bounded output and descendant confinement"
    ( decoder \key raw -> do
        choice <- runDecoder textDecoder key raw
        if choice `elem` ["claude-cli", "codex-cli"]
          then Left (decodeFailure key "a batch adapter with enforced deadlines, bounded retained output and descendant confinement; CLI response promotion is blocked")
          else runDecoder (enumDecoder [("stub", ChooseStub), ("anthropic", ChooseAnthropic), ("openai", ChooseOpenAI), ("openai-responses", ChooseResponses), ("claude-code", ChooseCli ClaudeCode), ("codex", ChooseCli Codex)]) key raw
    )
    renderProviderChoice

-- | The vendor CLI's model name, passed to it as it is; the vendor rejects
-- one it does not know at the session's start.
cliModelSetting :: Setting Text
cliModelSetting =
  publicSettingWithRenderer
    behaviorModelKey
    "The vendor CLI's model name (its default when unset)"
    ( decoder \key raw -> do
        name <- runDecoder textDecoder key raw
        if Text.null name || Text.length name > 128 || Text.any (\c -> c == ' ' || c == '\n' || c == '\t') name
          then Left (decodeFailure key "a model name of 1 to 128 characters without spaces")
          else Right name
    )
    id

-- | The vendor CLI's executable, @claude@ or @codex@ on @PATH@ when unset.
cliExecutableSetting :: Setting FilePath
cliExecutableSetting =
  publicSettingWithRenderer
    behaviorExecutableKey
    "The vendor CLI executable for behavior.provider=claude-code or codex"
    (Text.unpack <$> textDecoder)
    Text.pack

-- | Decoded against baikai's catalog, so an unknown id is rejected at
-- resolution with the accepted ids in the message rather than by Anthropic on
-- the first job.
behaviorModelSetting :: Setting Model
behaviorModelSetting = httpModelSetting AnthropicMessages "anthropic"

httpModelSetting :: Api -> Text -> Setting Model
httpModelSetting apiTag vendor =
  publicSettingWithRenderer
    behaviorModelKey
    "Exact upstream model from the selected API catalog"
    (enumDecoder [(modelId model, model) | model <- allModels, api model == apiTag, provider model == vendor])
    modelId

openaiApiKeySetting :: Setting SecretText
openaiApiKeySetting = secretSetting openaiApiKeyKey "OpenAI API key, required only for OpenAI HTTP" (SecretText <$> textDecoder)

typesafeApiKeySetting :: Setting SecretText
typesafeApiKeySetting = secretSetting typesafeApiKeyKey "TypeSafe API key, required only for configured judgment bindings" (SecretText <$> textDecoder)

anthropicApiKeySetting :: Setting SecretText
anthropicApiKeySetting =
  secretSetting
    anthropicApiKeyKey
    "Anthropic API key, required when behavior.provider is anthropic"
    (SecretText <$> textDecoder)

trustTierSetting :: Setting TrustTier
trustTierSetting =
  publicSettingWithRenderer
    trustTierKey
    "Trust tier: local-operator makes the operator the authority on this machine; contained and multi-tenant keep the configured authority"
    (enumDecoder [("local-operator", LocalOperator), ("contained", Contained), ("multi-tenant", MultiTenant)])
    trustTierText

trustTierKey, trustApprovalsFileKey, trustStateDirectoryKey, trustLocalApprovalDeadlineSecondsKey :: Key
trustTierKey = stableKey "trust.tier"
trustApprovalsFileKey = stableKey "trust.local_operator.approvals_file"
trustStateDirectoryKey = stableKey "trust.local_operator.state_dir"
trustLocalApprovalDeadlineSecondsKey = stableKey "trust.local_operator.approval_deadline_seconds"

actionAuthorizationModeSetting :: Setting ActionAuthorizationConfig
actionAuthorizationModeSetting =
  publicSettingWithRenderer
    actionAuthorizationModeKey
    "Per-action authorization: disabled fails protected IO closed; any other value names an authority a composed pack registers (kikan: the Kikan distribution)"
    (decoder decodeMode)
    renderActionAuthorizationConfig
  where
    decodeMode key raw = do
      value <- runDecoder textDecoder key raw
      case value of
        "disabled" -> Right ActionAuthorizationDisabled
        mode
          | not (Text.null mode),
            Text.length mode <= 32,
            Text.all (\c -> isAlphaNum c || c == '-') mode,
            Text.toLower mode == mode ->
              Right (ActionAuthorizationBy mode)
        _ -> Left (decodeFailure key "disabled, or the lowercase name of an authority a composed pack registers")

-- ── Stable keys ─────────────────────────────────────────────────────────────

-- Keys are the deployment contract: renaming one silently ignores an operator's
-- configured value, so they are written once here and referenced everywhere
-- else.

databaseConnectionStringKey :: Key
databaseConnectionStringKey = stableKey "database.connection_string"

agentsDirectoryKey :: Key
agentsDirectoryKey = stableKey "agents.directory"

agentsStrictKey :: Key
agentsStrictKey = stableKey "agents.strict"

directoryModeKey :: Key
directoryModeKey = stableKey "directory.mode"

directoryFilePathKey :: Key
directoryFilePathKey = stableKey "directory.file.path"

directoryRefreshIntervalSecondsKey :: Key
directoryRefreshIntervalSecondsKey = stableKey "directory.refresh_interval_seconds"

directoryMaxSnapshotAgeSecondsKey :: Key
directoryMaxSnapshotAgeSecondsKey = stableKey "directory.max_snapshot_age_seconds"

delegationBudgetKey :: Key
delegationBudgetKey = stableKey "delegation.default_budget"

schedulerCatchUpKey :: Key
schedulerCatchUpKey = stableKey "scheduler.catch_up"

kafkaBrokerKey :: Key
kafkaBrokerKey = stableKey "kafka.broker"

kafkaActivityTopicKey :: Key
kafkaActivityTopicKey = stableKey "kafka.activity.topic"

kafkaEventsTopicKey :: Key
kafkaEventsTopicKey = stableKey "kafka.events.topic"

kafkaStreamGroupKey :: Key
kafkaStreamGroupKey = stableKey "kafka.groups.stream"

kafkaEventsGroupKey :: Key
kafkaEventsGroupKey = stableKey "kafka.groups.events"

kafkaIncludeAgentActorsKey :: Key
kafkaIncludeAgentActorsKey = stableKey "kafka.include_agent_actors"

kafkaDeadLetterQueueKey :: Key
kafkaDeadLetterQueueKey = stableKey "kafka.dead_letter.queue"

httpHostKey :: Key
httpHostKey = stableKey "http.host"

httpPortKey :: Key
httpPortKey = stableKey "http.port"

httpRequestMaxBytesKey :: Key
httpRequestMaxBytesKey = stableKey "http.request_max_bytes"

httpResponseMaxBytesKey :: Key
httpResponseMaxBytesKey = stableKey "http.response_max_bytes"

healthPortKey :: Key
healthPortKey = stableKey "health.port"

workerRunTimeoutSecondsKey :: Key
workerRunTimeoutSecondsKey = stableKey "worker.run_timeout_seconds"

approvalRequireKey :: Key
approvalRequireKey = stableKey "approval.require"

approvalRequireOutputsKey :: Key
approvalRequireOutputsKey = stableKey "approval.require_outputs"

approvalChannelKey :: Key
approvalChannelKey = stableKey "approval.channel"

outputsDefaultKey :: Key
outputsDefaultKey = stableKey "outputs.default"

approvalDeadlineSecondsKey :: Key
approvalDeadlineSecondsKey = stableKey "approval.deadline_seconds"

conversationIdleTimeoutSecondsKey :: Key
conversationIdleTimeoutSecondsKey = stableKey "conversation.idle_timeout_seconds"

behaviorProviderKey :: Key
behaviorProviderKey = stableKey "behavior.provider"

behaviorExecutableKey :: Key
behaviorExecutableKey = stableKey "behavior.executable"

behaviorHarnessKey :: Key
behaviorHarnessKey = stableKey "behavior.harness"

workspacesKey :: Key
workspacesKey = stableKey "workspaces"

repositoryEvidenceKey :: Key
repositoryEvidenceKey = stableKey "repository_evidence"

workspaceSupervisorKey :: Key
workspaceSupervisorKey = stableKey "workspace.supervisor"

-- | The machine pack's settings (ADR 0135). The kernel names the key text
-- only, as it names the Kikan consumers' binaries; the pack declares and
-- validates the settings.
machinesGatewaySettingKey :: Key
machinesGatewaySettingKey = stableKey "machines.gateway"

machinesDaemonSettingKey :: Key
machinesDaemonSettingKey = stableKey "machines.daemon"

behaviorDecisionModelsKey :: Key
behaviorDecisionModelsKey = stableKey "behavior.decisionModels"

behaviorModelKey :: Key
behaviorModelKey = stableKey "behavior.model"

anthropicApiKeyKey :: Key
anthropicApiKeyKey = stableKey "credentials.providers.anthropic.api_key"

openaiApiKeyKey :: Key
openaiApiKeyKey = stableKey "credentials.providers.openai.api_key"

typesafeApiKeyKey :: Key
typesafeApiKeyKey = stableKey "credentials.providers.typesafe.api_key"

actionAuthorizationModeKey :: Key
actionAuthorizationModeKey = stableKey "authorization.actions.mode"

-- | Every key this declaration accepts, in schema order.
--
-- Exists so a test can assert the accepted surface has not drifted, and so
-- documentation can be generated from the declaration rather than transcribed
-- from it.
declaredKeys :: [Key]
declaredKeys = declaredKeysWith []

-- | The accepted surface of an executable composed with flow packs.
declaredKeysWith :: [PackSetting] -> [Key]
declaredKeysWith = fmap schemaSettingKey . schemaPossible . appConfigSchemaWith

-- | Parse a key that is a compile-time constant of this module.
--
-- A malformed key here is a programming error, not an operator error, so it
-- fails loudly rather than becoming a runtime branch. The test suite forces
-- 'declaredKeys', which forces every one of them.
stableKey :: Text -> Key
stableKey value = either (\problem -> error (Text.unpack value <> ": invalid configuration key: " <> show problem)) id (parseKey value)

-- ── Environment bindings ────────────────────────────────────────────────────

-- | Every environment variable this repository accepts, bound explicitly.
--
-- Explicit, not prefix-scanned: a typo in a variable name must be a variable
-- that does nothing rather than a value that silently lands on the wrong key.
-- Two variables keep an unprefixed spelling. @PG_CONNECTION_STRING@ is what the
-- development shell in @nix\/haskell.nix@ exports and what deployments already
-- set. @ANTHROPIC_API_KEY@ is the name the whole ecosystem uses for that
-- credential — baikai's own fallback reads it, developers already have it
-- exported, and secret stores already publish it under that name — so binding it
-- here is what keeps the value flowing through Settei's precedence and redaction
-- instead of being read behind Settei's back. Everything else uses the
-- @SHIKIGAMI_@ prefix and mirrors its key.
--
-- Validated once at module level. The test suite forces this value so that an
-- invalid edit — a duplicate variable, two variables aimed at the same key, or
-- keys that structurally overlap — fails in tests rather than at process
-- startup.
environmentBindings :: Bindings
environmentBindings = either (error . Text.unpack) id (environmentBindingsWith [])

-- | The kernel's bindings plus one per pack setting. A pack variable or key
-- that collides with another is reported as text, because it is a composition
-- error an operator of a distribution can meet, not a kernel programming error.
environmentBindingsWith :: [PackSetting] -> Either Text Bindings
environmentBindingsWith settings = do
  packBindings <- traverse packBinding (coreUseCaseSettings <> settings)
  first renderEnvErrorsText (bindings (kernelEnvironmentBindings <> packBindings))
  where
    packBinding setting =
      bimap
        (\problem -> "pack setting " <> setting.key <> ": invalid configuration key: " <> Text.pack (show problem))
        (binding (EnvName setting.environment))
        (parseKey setting.key)

kernelEnvironmentBindings :: [EnvBinding]
kernelEnvironmentBindings =
  [ binding (EnvName "PG_CONNECTION_STRING") databaseConnectionStringKey,
    binding (EnvName "SHIKIGAMI_AGENTS_DIRECTORY") agentsDirectoryKey,
    binding (EnvName "SHIKIGAMI_AGENTS_STRICT") agentsStrictKey,
    binding (EnvName "SHIKIGAMI_DIRECTORY_MODE") directoryModeKey,
    binding (EnvName "SHIKIGAMI_DIRECTORY_FILE_PATH") directoryFilePathKey,
    binding (EnvName "SHIKIGAMI_DIRECTORY_REFRESH_INTERVAL_SECONDS") directoryRefreshIntervalSecondsKey,
    binding (EnvName "SHIKIGAMI_DIRECTORY_MAX_SNAPSHOT_AGE_SECONDS") directoryMaxSnapshotAgeSecondsKey,
    binding (EnvName "SHIKIGAMI_DELEGATION_DEFAULT_BUDGET") delegationBudgetKey,
    binding (EnvName "SHIKIGAMI_SCHEDULER_CATCH_UP") schedulerCatchUpKey,
    binding (EnvName "SHIKIGAMI_KAFKA_BROKER") kafkaBrokerKey,
    binding (EnvName "SHIKIGAMI_KAFKA_ACTIVITY_TOPIC") kafkaActivityTopicKey,
    binding (EnvName "SHIKIGAMI_KAFKA_EVENTS_TOPIC") kafkaEventsTopicKey,
    binding (EnvName "SHIKIGAMI_KAFKA_STREAM_GROUP") kafkaStreamGroupKey,
    binding (EnvName "SHIKIGAMI_KAFKA_EVENTS_GROUP") kafkaEventsGroupKey,
    binding (EnvName "SHIKIGAMI_KAFKA_INCLUDE_AGENT_ACTORS") kafkaIncludeAgentActorsKey,
    binding (EnvName "SHIKIGAMI_KAFKA_DEAD_LETTER_QUEUE") kafkaDeadLetterQueueKey,
    binding (EnvName "SHIKIGAMI_HTTP_USAGE_GRANTS") (stableKey "http.usage_grants"),
    binding (EnvName "SHIKIGAMI_HTTP_AUTH_MODE") httpAuthModeKey,
    binding (EnvName "SHIKIGAMI_HTTP_AUTH_CALLER") httpAuthCallerKey,
    binding (EnvName "SHIKIGAMI_API_TOKEN") httpAuthTokenKey,
    binding (EnvName "SHIKIGAMI_INSPECTION") inspectionKey,
    binding (EnvName "SHIKIGAMI_HTTP_HOST") httpHostKey,
    binding (EnvName "SHIKIGAMI_HTTP_PORT") httpPortKey,
    binding (EnvName "SHIKIGAMI_HTTP_REQUEST_MAX_BYTES") httpRequestMaxBytesKey,
    binding (EnvName "SHIKIGAMI_HTTP_RESPONSE_MAX_BYTES") httpResponseMaxBytesKey,
    binding (EnvName "SHIKIGAMI_HEALTH_PORT") healthPortKey,
    binding (EnvName "SHIKIGAMI_RUN_TIMEOUT_SECONDS") workerRunTimeoutSecondsKey,
    binding (EnvName "SHIKIGAMI_WORKER_CAPACITY") (stableKey "worker.capacity"),
    binding (EnvName "SHIKIGAMI_APPROVAL_REQUIRE") approvalRequireKey,
    binding (EnvName "SHIKIGAMI_APPROVAL_CHANNEL") approvalChannelKey,
    binding (EnvName "SHIKIGAMI_APPROVAL_REQUIRE_OUTPUTS") approvalRequireOutputsKey,
    binding (EnvName "SHIKIGAMI_OUTPUTS_DEFAULT") outputsDefaultKey,
    binding (EnvName "SHIKIGAMI_APPROVAL_DEADLINE_SECONDS") approvalDeadlineSecondsKey,
    binding (EnvName "SHIKIGAMI_CONVERSATION_IDLE_TIMEOUT_SECONDS") conversationIdleTimeoutSecondsKey,
    binding (EnvName "SHIKIGAMI_BEHAVIOR_PROVIDER") behaviorProviderKey,
    binding (EnvName "SHIKIGAMI_BEHAVIOR_DECISION_MODELS") behaviorDecisionModelsKey,
    binding (EnvName "SHIKIGAMI_BEHAVIOR_HARNESS") behaviorHarnessKey,
    binding (EnvName "SHIKIGAMI_OBJECTIVES") (stableKey "objectives"),
    binding (EnvName "SHIKIGAMI_OBJECTIVE_TRACKERS") (stableKey "objective_trackers"),
    binding (EnvName "SHIKIGAMI_WORKSPACES") workspacesKey,
    binding (EnvName "SHIKIGAMI_REPOSITORY_EVIDENCE") repositoryEvidenceKey,
    binding (EnvName "SHIKIGAMI_WORKSPACE_SUPERVISOR") workspaceSupervisorKey,
    binding (EnvName "SHIKIGAMI_BEHAVIOR_MODEL") behaviorModelKey,
    binding (EnvName "SHIKIGAMI_BEHAVIOR_EXECUTABLE") behaviorExecutableKey,
    binding (EnvName "ANTHROPIC_API_KEY") anthropicApiKeyKey,
    binding (EnvName "OPENAI_API_KEY") openaiApiKeyKey,
    binding (EnvName "TYPESAFE_API_KEY") typesafeApiKeyKey,
    binding (EnvName "SHIKIGAMI_BEHAVIOR_BASE_URL") (stableKey "behavior.base_url"),
    binding (EnvName "SHIKIGAMI_BEHAVIOR_OPTIONS_THINKING") (optionKey "thinking"),
    binding (EnvName "SHIKIGAMI_BEHAVIOR_OPTIONS_MAX_TOKENS") (optionKey "max_tokens"),
    binding (EnvName "SHIKIGAMI_BEHAVIOR_OPTIONS_TEMPERATURE") (optionKey "temperature"),
    binding (EnvName "SHIKIGAMI_BEHAVIOR_OPTIONS_TIMEOUT_MS") (optionKey "timeout_ms"),
    binding (EnvName "SHIKIGAMI_BEHAVIOR_OPTIONS_TOP_P") (optionKey "top_p"),
    binding (EnvName "SHIKIGAMI_BEHAVIOR_OPTIONS_STOP_SEQUENCES") (optionKey "stop_sequences"),
    binding (EnvName "SHIKIGAMI_BEHAVIOR_OPTIONS_SEED") (optionKey "seed"),
    binding (EnvName "SHIKIGAMI_BEHAVIOR_OPTIONS_FREQUENCY_PENALTY") (optionKey "frequency_penalty"),
    binding (EnvName "SHIKIGAMI_BEHAVIOR_OPTIONS_PRESENCE_PENALTY") (optionKey "presence_penalty"),
    binding (EnvName "SHIKIGAMI_BEHAVIOR_OPTIONS_CACHE_RETENTION") (optionKey "cache_retention"),
    binding (EnvName "SHIKIGAMI_BEHAVIOR_OPTIONS_SPEED") (optionKey "speed"),
    binding (EnvName "SHIKIGAMI_BEHAVIOR_OPTIONS_RESPONSE_FORMAT") (optionKey "response_format"),
    binding (EnvName "SHIKIGAMI_BEHAVIOR_OPTIONS_TOOL_CHOICE") (optionKey "tool_choice"),
    binding (EnvName "SHIKIGAMI_BEHAVIOR_OPTIONS_HEADERS") (optionKey "headers"),
    binding (EnvName "SHIKIGAMI_BEHAVIOR_OPTIONS_METADATA") (optionKey "metadata"),
    binding (EnvName "SHIKIGAMI_TRUST_TIER") trustTierKey,
    binding (EnvName "SHIKIGAMI_TRUST_LOCAL_OPERATOR_APPROVALS_FILE") trustApprovalsFileKey,
    binding (EnvName "SHIKIGAMI_TRUST_LOCAL_OPERATOR_STATE_DIR") trustStateDirectoryKey,
    binding (EnvName "SHIKIGAMI_TRUST_LOCAL_OPERATOR_APPROVAL_DEADLINE_SECONDS") trustLocalApprovalDeadlineSecondsKey,
    binding (EnvName "SHIKIGAMI_ACTION_AUTHORIZATION_MODE") actionAuthorizationModeKey
  ]

-- ── Which binary needs what ─────────────────────────────────────────────────

-- | One Shikigami process role in the shared application declaration.
--
-- A role exists so that a single declaration can still express per-binary
-- requirements: @shikigami-worker@ cannot start without a database, while
-- @shikigami agent behavior@ never opens one, and @--check-config@ should say so
-- for the binary it was invoked on rather than for Shikigami in general.
-- 'MigrateRole' retains the database requirement in the shared schema vocabulary;
-- the @shikigami-migrate@ executable itself uses the dedicated @DATABASE_URL@
-- boundary recorded in
-- @docs\/adr\/0032-the-migration-cli-keeps-a-dedicated-configuration-boundary.md@.
data Role
  = ServerRole
  | AdminRole
  | WorkerRole
  | WorkspaceSupervisorRole
  | SchedulerRole
  | StreamConsumerRole
  | EventConsumerRole
  | -- | The machine pack's gateway (MasterPlan 21).
    MachineGatewayRole
  | -- | The machine pack's daemon, which runs on an enrolled machine and holds
    -- no central credential (MasterPlan 21).
    MachineDaemonRole
  | RunBehaviorRole
  | AgentRunRole
  | LocalRole
  | MigrateRole
  deriving stock (Generic, Eq, Ord, Show, Bounded, Enum)

-- | The installed name of the binary that plays a role, for diagnostics.
roleBinary :: Role -> Text
roleBinary = \case
  ServerRole -> "shikigami-server"
  AdminRole -> "shikigami"
  WorkerRole -> "shikigami-worker"
  WorkspaceSupervisorRole -> "shikigami-workspace-supervisor"
  SchedulerRole -> "shikigami-scheduler"
  StreamConsumerRole -> "kikan-shikigami-consume-stream"
  EventConsumerRole -> "kikan-shikigami-consume-events"
  MachineGatewayRole -> "shikigami-machine-gateway"
  MachineDaemonRole -> "shikigami-machine"
  RunBehaviorRole -> "shikigami agent behavior"
  AgentRunRole -> "shikigami agent run"
  LocalRole -> "shikigami-local"
  MigrateRole -> "shikigami-migrate"

-- | The probe port a role binds when @health.port@ names none.
--
-- Four worker processes routinely run on one host, so they cannot share a
-- default; 8091-8094 keeps the whole local stack probeable without an operator
-- configuring anything. @Nothing@ means the role serves no probe listener of its
-- own: @shikigami-server@ answers the same two routes on its @http.port@
-- listener rather than opening a second socket, and the one-off commands
-- (@shikigami agent behavior@, @shikigami agent run@, @shikigami-migrate@,
-- @shikigami@) run to completion instead of staying up to be probed.
defaultHealthPort :: Role -> Maybe Port
defaultHealthPort = \case
  WorkerRole -> Just (Port 8091)
  WorkspaceSupervisorRole -> Nothing
  SchedulerRole -> Just (Port 8092)
  StreamConsumerRole -> Just (Port 8093)
  EventConsumerRole -> Just (Port 8094)
  MachineGatewayRole -> Just (Port 8095)
  MachineDaemonRole -> Nothing
  ServerRole -> Nothing
  AdminRole -> Nothing
  RunBehaviorRole -> Nothing
  AgentRunRole -> Nothing
  LocalRole -> Nothing
  MigrateRole -> Nothing

-- | Which port this role's probe listener binds, if it has one.
--
-- A configured @health.port@ wins for every role that serves probes. Setting it
-- on a role with no listener resolves fine and is then ignored, which is the
-- same thing that happens to @kafka.broker@ on the scheduler: one declaration
-- serves every AppConfig consumer, and a key a given role does not read is not an error.
healthPortFor :: Role -> AppConfig -> Maybe Port
healthPortFor role config =
  case defaultHealthPort role of
    Nothing -> Nothing
    roleDefault -> maybe roleDefault Just ((.healthPort) config)

-- | Keys a role cannot start without.
--
-- Only the database connection string is conditional today. @shikigami@ is
-- absent from the database list on purpose: @shikigami validate@ and
-- @shikigami render-lifecycle@ read a manifest and never connect, so requiring a
-- connection string for the whole command line would make an offline command
-- fail. Its database-using subcommands ask for the value at the point of use.
--
-- @shikigami-server@ joined the list when its readiness probe started pinging
-- PostgreSQL: a server that cannot reach its database can never report ready, so
-- starting one without a connection string produces a process that binds a
-- socket and then fails every probe. Failing at configuration time, naming the
-- key, is the better outcome.
roleRequiredKeys :: Role -> [Key]
roleRequiredKeys = \case
  ServerRole -> [databaseConnectionStringKey]
  WorkerRole -> [databaseConnectionStringKey]
  WorkspaceSupervisorRole -> [databaseConnectionStringKey, workspaceSupervisorKey]
  SchedulerRole -> [databaseConnectionStringKey]
  StreamConsumerRole -> [databaseConnectionStringKey]
  EventConsumerRole -> [databaseConnectionStringKey]
  MachineGatewayRole -> [databaseConnectionStringKey, machinesGatewaySettingKey]
  MachineDaemonRole -> [machinesDaemonSettingKey]
  AgentRunRole -> [databaseConnectionStringKey]
  MigrateRole -> [databaseConnectionStringKey]
  AdminRole -> []
  RunBehaviorRole -> []
  LocalRole -> []

-- | Which of a role's required keys resolution did not supply.
--
-- Run after resolution succeeds, including under @--check-config@, so that a
-- worker started without a connection string fails at configuration time with a
-- named key rather than later inside the store connection.
missingRequirements :: Role -> AppConfig -> [Key]
missingRequirements role config =
  [ key
  | key <- roleRequiredKeys role,
    not (satisfied key)
  ]
  where
    satisfied key
      | key == databaseConnectionStringKey = maybe False (not . Text.null . revealSecretText) ((.databaseUrl) config)
      | key == workspaceSupervisorKey = isJust config.workspaceSupervisorSettings
      -- A pack's key is satisfied exactly when a composed pack supplied it.
      | otherwise = isJust (packSettingValue (renderKey key) config.packSettings)

-- | Keys a role refuses to be given at all.
--
-- The machine daemon runs on a machine central does not control and holds no
-- central credential (MasterPlan 21): it refuses the database connection
-- string, every Kafka key and every model-provider credential. The test is a
-- prefix test on the rendered key, so a key added later under @kafka.@ or
-- @credentials.providers.@ is refused without an edit here.
roleForbidsKey :: Role -> Key -> Bool
roleForbidsKey role key = case role of
  MachineDaemonRole ->
    key == databaseConnectionStringKey
      || "kafka." `Text.isPrefixOf` rendered
      || "credentials.providers." `Text.isPrefixOf` rendered
  _ -> False
  where
    rendered = renderKey key

-- | The kernel environment variable bound to a key, if any.
kernelEnvironmentName :: Key -> Maybe Text
kernelEnvironmentName key = case [name | entry <- kernelEnvironmentBindings, bindingKey entry == key, let EnvName name = bindingName entry] of
  (name : _) -> Just name
  [] -> Nothing

-- | The kernel environment variables bound to a key the role forbids, which
-- a launcher must remove from the role's environment.
roleForbiddenEnvironment :: Role -> [Text]
roleForbiddenEnvironment role =
  [name | entry <- kernelEnvironmentBindings, roleForbidsKey role (bindingKey entry), let EnvName name = bindingName entry]

-- | Inbound authentication; credentials retain SecretText's opaque rendering.
data HttpAuthSettings = AuthDisabled | AuthBearer {token :: !SecretText, caller :: !(DeclarationCoordinate "api-caller")}
  deriving stock (Generic, Eq)

httpAuthConfig :: Config HttpAuthSettings
httpAuthConfig =
  maybe AuthDisabled (uncurry AuthBearer)
    <$> whenEq
      (withDefault httpAuthModeSetting (constant "http-auth-disabled" "Local development requires no credential" False))
      True
      ((,) <$> required httpAuthTokenSetting <*> withDefault httpAuthCallerSetting (constant "http-api-caller" "Label the configured API credential" (declarationCoordinate "api-caller")))

httpAuthModeKey, httpAuthTokenKey, httpAuthCallerKey :: Key
httpAuthModeKey = stableKey "http.auth.mode"
httpAuthTokenKey = stableKey "http.auth.token"
httpAuthCallerKey = stableKey "http.auth.caller"

inspectionKey :: Key
inspectionKey = stableKey "inspection"

httpAuthModeSetting :: Setting Bool
httpAuthModeSetting =
  publicSettingWithRenderer
    httpAuthModeKey
    "Inbound API authentication: disabled or bearer"
    (enumDecoder [("disabled", False), ("bearer", True)])
    (\enabled -> if enabled then "bearer" else "disabled")

httpAuthCallerSetting :: Setting (DeclarationCoordinate "api-caller")
httpAuthCallerSetting = publicSettingWithRenderer httpAuthCallerKey "Principal label for the configured API credential" (declarationCoordinate <$> textDecoder) declarationCoordinateText

httpAuthTokenSetting :: Setting SecretText
httpAuthTokenSetting = secretSetting httpAuthTokenKey "Inbound API bearer token (at least sixteen characters)" $
  decoder \key raw -> case runDecoder textDecoder key raw of
    Right value | Text.length value >= 16 -> Right (SecretText value)
    _ -> Left (decodeFailure key "a bearer token of at least sixteen characters")
