-- | The configuration surface behaves the way operators are told it does.
--
-- Four things are worth proving mechanically, because each one fails silently if
-- it breaks.
--
-- /Precedence./ Sources are resolved low to high and a later source wins. Get
-- the order wrong and a process starts successfully with the wrong value; there
-- is no crash and no log line to notice.
--
-- /Strictness./ A misspelled key and a value that will not decode must both be
-- fatal. The tempting alternatives — warn and ignore, or fall back to a lower
-- candidate — turn an operator's mistake into a process running with settings
-- nobody chose.
--
-- /The accepted surface./ The declared keys and the environment bindings are the
-- deployment contract. Renaming either is invisible to the type checker and
-- silently ignores whatever a deployment already sets, so both are pinned here.
-- Forcing the bindings also turns an invalid binding list — a duplicate
-- variable, two variables aimed at one key, structurally overlapping keys — into
-- a test failure rather than a failure in every deployed process.
--
-- /Secrecy./ A connection string must not reach standard output, standard
-- error, a resolution report, or an error message, from any source. The planted
-- token test below is the one that would catch a future setting declared public
-- by mistake.
module Shikigami.AppConfigSpec (tests) where

import Baikai.Api (Api (..))
import Baikai.Model qualified as Model
import Baikai.Models.Generated (allModels)
import Baikai.Options qualified as Options
import Control.Monad (forM_)
import Data.Aeson qualified as Aeson
import Data.ByteString (ByteString)
import Data.ByteString.Char8 qualified as ByteString
import Data.List (sort)
import Data.Maybe (isJust, isNothing)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Time (secondsToNominalDiffTime)
import Pgmq (queueNameToText)
import Settei
  ( Key,
    ResolveResult (..),
    Source,
    renderKey,
    renderResolutionJson,
    renderResolutionText,
    renderSchemaJson,
    renderSchemaText,
  )
import Settei.Env (EnvName (..), EnvSnapshot, bindingKey, bindingName, bindingsList, envSnapshot, environmentSource)
import Settei.Key (parseKey)
import Settei.Optparse (CliOverride, cliOverride, cliSources)
import Settei.Yaml (decodeYamlSource, yamlSourceOptions)
import Shikigami.Agent.Approval (ApprovalChannel, mkApprovalChannel)
import Shikigami.Agent.Decl (delegationBudgetNatural)
import Shikigami.Agent.DeclarationValue
import Shikigami.Agent.Principal (principalText)
import Shikigami.App.Config
import Shikigami.App.Config.Load
import Shikigami.Authority (OutputKind)
import Shikigami.Duration (parseDuration)
import Shikigami.Execution.Capacity qualified as Capacity
import Shikigami.Execution.Policy.Limits (PolicyNumber (..))
import Shikigami.Execution.Policy.Types qualified as Harness
import Shikigami.Fixture.RawOutput (fixtureKind)
import Shikigami.Inspection.Settings qualified as Inspection
import Shikigami.Objective.Types (ObjectiveService (..), ObjectiveSettings (..), defaultObjectiveSettings, parseOperatorId)
import Shikigami.Pack.Setting (PackSetting (..), SettingDefault (..), SettingShape (..), noPackSettings, packSettingSecret, packSettingText, packSettingValue, revealPackSecret)
import Shikigami.RuntimePolicy (ManifestStrictness (..))
import Shikigami.Sink.Auth (TokenSource (..), credentialToken, matchesBearerHeader, staticTokenSource)
import Shikigami.Trigger.Schedule (CatchUpPolicy (..))
import Shikigami.Trigger.Stream (IncludeAgentActors (..))
import Shikigami.Workspace.Settings (WorkspaceSettings (..), WorkspaceSupervisorSettings (..))
import Shikigami.Workspace.Value
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "application configuration"
    [ objectiveConfigurationTests,
      httpAuthTests,
      surfaceTests,
      precedenceTests,
      strictnessTests,
      requirementTests,
      diagnosticTests,
      secrecyTests,
      responseConfigurationTests
    ]

-- ── The accepted surface ────────────────────────────────────────────────────

surfaceTests :: TestTree
surfaceTests =
  testGroup
    "accepted surface"
    [ testCase "the declaration accepts exactly these keys" $
        fmap renderKey declaredKeys
          @?= [ "agents.directory",
                "agents.strict",
                "approval.channel",
                "approval.deadline_seconds",
                "approval.require",
                "approval.require_outputs",
                "authorization.actions.mode",
                "behavior.base_url",
                "behavior.decisionModels",
                "behavior.executable",
                "behavior.harness",
                "behavior.model",
                "behavior.options.cache_retention",
                "behavior.options.frequency_penalty",
                "behavior.options.headers",
                "behavior.options.max_tokens",
                "behavior.options.metadata",
                "behavior.options.presence_penalty",
                "behavior.options.response_format",
                "behavior.options.seed",
                "behavior.options.speed",
                "behavior.options.stop_sequences",
                "behavior.options.temperature",
                "behavior.options.thinking",
                "behavior.options.timeout_ms",
                "behavior.options.tool_choice",
                "behavior.options.top_p",
                "behavior.provider",
                "conversation.idle_timeout_seconds",
                "credentials.providers.anthropic.api_key",
                "credentials.providers.openai.api_key",
                "credentials.providers.typesafe.api_key",
                "database.connection_string",
                "delegation.default_budget",
                "directory.file.path",
                "directory.max_snapshot_age_seconds",
                "directory.mode",
                "directory.refresh_interval_seconds",
                "health.port",
                "http.auth.caller",
                "http.auth.mode",
                "http.auth.token",
                "http.host",
                "http.port",
                "http.request_max_bytes",
                "http.response_max_bytes",
                "http.usage_grants",
                "inspection",
                "kafka.activity.topic",
                "kafka.broker",
                "kafka.dead_letter.queue",
                "kafka.events.topic",
                "kafka.groups.events",
                "kafka.groups.stream",
                "kafka.include_agent_actors",
                "objective_trackers",
                "objectives",
                "outputs.default",
                "repository_evidence",
                "scheduler.catch_up",
                "trust.local_operator.approval_deadline_seconds",
                "trust.local_operator.approvals_file",
                "trust.local_operator.state_dir",
                "trust.tier",
                "worker.capacity",
                "worker.run_timeout_seconds",
                "workspace.supervisor",
                "workspaces"
              ],
      -- Forcing the validated binding list here is the point: an invalid edit
      -- becomes a test failure instead of a failure in every deployed process.
      testCase "every environment variable is bound to exactly one declared key" $
        sort boundVariables
          @?= sort
            [ ("ANTHROPIC_API_KEY", "credentials.providers.anthropic.api_key"),
              ("OPENAI_API_KEY", "credentials.providers.openai.api_key"),
              ("TYPESAFE_API_KEY", "credentials.providers.typesafe.api_key"),
              ("SHIKIGAMI_BEHAVIOR_BASE_URL", "behavior.base_url"),
              ("SHIKIGAMI_BEHAVIOR_OPTIONS_THINKING", "behavior.options.thinking"),
              ("SHIKIGAMI_BEHAVIOR_OPTIONS_MAX_TOKENS", "behavior.options.max_tokens"),
              ("SHIKIGAMI_BEHAVIOR_OPTIONS_TEMPERATURE", "behavior.options.temperature"),
              ("SHIKIGAMI_BEHAVIOR_OPTIONS_TIMEOUT_MS", "behavior.options.timeout_ms"),
              ("SHIKIGAMI_BEHAVIOR_OPTIONS_TOP_P", "behavior.options.top_p"),
              ("SHIKIGAMI_BEHAVIOR_OPTIONS_STOP_SEQUENCES", "behavior.options.stop_sequences"),
              ("SHIKIGAMI_BEHAVIOR_OPTIONS_SEED", "behavior.options.seed"),
              ("SHIKIGAMI_BEHAVIOR_OPTIONS_FREQUENCY_PENALTY", "behavior.options.frequency_penalty"),
              ("SHIKIGAMI_BEHAVIOR_OPTIONS_PRESENCE_PENALTY", "behavior.options.presence_penalty"),
              ("SHIKIGAMI_BEHAVIOR_OPTIONS_CACHE_RETENTION", "behavior.options.cache_retention"),
              ("SHIKIGAMI_BEHAVIOR_OPTIONS_SPEED", "behavior.options.speed"),
              ("SHIKIGAMI_BEHAVIOR_OPTIONS_RESPONSE_FORMAT", "behavior.options.response_format"),
              ("SHIKIGAMI_BEHAVIOR_OPTIONS_TOOL_CHOICE", "behavior.options.tool_choice"),
              ("SHIKIGAMI_BEHAVIOR_OPTIONS_HEADERS", "behavior.options.headers"),
              ("SHIKIGAMI_BEHAVIOR_OPTIONS_METADATA", "behavior.options.metadata"),
              ("PG_CONNECTION_STRING", "database.connection_string"),
              ("SHIKIGAMI_ACTION_AUTHORIZATION_MODE", "authorization.actions.mode"),
              ("SHIKIGAMI_AGENTS_DIRECTORY", "agents.directory"),
              ("SHIKIGAMI_AGENTS_STRICT", "agents.strict"),
              ("SHIKIGAMI_APPROVAL_CHANNEL", "approval.channel"),
              ("SHIKIGAMI_APPROVAL_DEADLINE_SECONDS", "approval.deadline_seconds"),
              ("SHIKIGAMI_APPROVAL_REQUIRE", "approval.require"),
              ("SHIKIGAMI_APPROVAL_REQUIRE_OUTPUTS", "approval.require_outputs"),
              ("SHIKIGAMI_OUTPUTS_DEFAULT", "outputs.default"),
              ("SHIKIGAMI_REPOSITORY_EVIDENCE", "repository_evidence"),
              ("SHIKIGAMI_BEHAVIOR_DECISION_MODELS", "behavior.decisionModels"),
              ("SHIKIGAMI_BEHAVIOR_EXECUTABLE", "behavior.executable"),
              ("SHIKIGAMI_BEHAVIOR_HARNESS", "behavior.harness"),
              ("SHIKIGAMI_OBJECTIVES", "objectives"),
              ("SHIKIGAMI_OBJECTIVE_TRACKERS", "objective_trackers"),
              ("SHIKIGAMI_WORKSPACES", "workspaces"),
              ("SHIKIGAMI_WORKSPACE_SUPERVISOR", "workspace.supervisor"),
              ("SHIKIGAMI_BEHAVIOR_MODEL", "behavior.model"),
              ("SHIKIGAMI_BEHAVIOR_PROVIDER", "behavior.provider"),
              ("SHIKIGAMI_CONVERSATION_IDLE_TIMEOUT_SECONDS", "conversation.idle_timeout_seconds"),
              ("SHIKIGAMI_DELEGATION_DEFAULT_BUDGET", "delegation.default_budget"),
              ("SHIKIGAMI_DIRECTORY_FILE_PATH", "directory.file.path"),
              ("SHIKIGAMI_DIRECTORY_MODE", "directory.mode"),
              ("SHIKIGAMI_DIRECTORY_REFRESH_INTERVAL_SECONDS", "directory.refresh_interval_seconds"),
              ("SHIKIGAMI_DIRECTORY_MAX_SNAPSHOT_AGE_SECONDS", "directory.max_snapshot_age_seconds"),
              ("SHIKIGAMI_HEALTH_PORT", "health.port"),
              ("SHIKIGAMI_HTTP_AUTH_MODE", "http.auth.mode"),
              ("SHIKIGAMI_INSPECTION", "inspection"),
              ("SHIKIGAMI_HTTP_AUTH_CALLER", "http.auth.caller"),
              ("SHIKIGAMI_HTTP_USAGE_GRANTS", "http.usage_grants"),
              ("SHIKIGAMI_API_TOKEN", "http.auth.token"),
              ("SHIKIGAMI_HTTP_HOST", "http.host"),
              ("SHIKIGAMI_HTTP_PORT", "http.port"),
              ("SHIKIGAMI_HTTP_REQUEST_MAX_BYTES", "http.request_max_bytes"),
              ("SHIKIGAMI_HTTP_RESPONSE_MAX_BYTES", "http.response_max_bytes"),
              ("SHIKIGAMI_KAFKA_ACTIVITY_TOPIC", "kafka.activity.topic"),
              ("SHIKIGAMI_KAFKA_BROKER", "kafka.broker"),
              ("SHIKIGAMI_KAFKA_DEAD_LETTER_QUEUE", "kafka.dead_letter.queue"),
              ("SHIKIGAMI_KAFKA_EVENTS_GROUP", "kafka.groups.events"),
              ("SHIKIGAMI_KAFKA_EVENTS_TOPIC", "kafka.events.topic"),
              ("SHIKIGAMI_KAFKA_INCLUDE_AGENT_ACTORS", "kafka.include_agent_actors"),
              ("SHIKIGAMI_KAFKA_STREAM_GROUP", "kafka.groups.stream"),
              ("SHIKIGAMI_SCHEDULER_CATCH_UP", "scheduler.catch_up"),
              ("SHIKIGAMI_TRUST_TIER", "trust.tier"),
              ("SHIKIGAMI_TRUST_LOCAL_OPERATOR_APPROVALS_FILE", "trust.local_operator.approvals_file"),
              ("SHIKIGAMI_TRUST_LOCAL_OPERATOR_APPROVAL_DEADLINE_SECONDS", "trust.local_operator.approval_deadline_seconds"),
              ("SHIKIGAMI_TRUST_LOCAL_OPERATOR_STATE_DIR", "trust.local_operator.state_dir"),
              ("SHIKIGAMI_WORKER_CAPACITY", "worker.capacity"),
              ("SHIKIGAMI_RUN_TIMEOUT_SECONDS", "worker.run_timeout_seconds")
            ],
      testCase "every declared key can be set from the environment" $
        sort (fmap snd boundVariables) @?= sort (fmap renderKey declaredKeys),
      testCase "with no source at all, the declared defaults are what a process gets" do
        (.agentsDirectory) defaultAppConfig @?= "agents"
        -- Skip-missed is the deliberate behavior change on upgrade: waking late
        -- arms one future tick rather than replaying every minute of downtime.
        (.schedulerCatchUp) defaultAppConfig @?= SkipMissed
        -- Lenient by default: upgrading must not turn a tolerated broken
        -- manifest into a failed deploy without an explicit configuration change.
        (.agentsStrict) defaultAppConfig @?= LenientManifests
        (.directorySettings) defaultAppConfig @?= DirectoryDisabled
        delegationBudgetNatural ((.delegationBudget) defaultAppConfig) @?= 16
        portNumber ((.httpPort) defaultAppConfig) @?= 8080
        (.httpHost) defaultAppConfig @?= "127.0.0.1"
        byteLimitBytes ((.httpRequestMaxBytes) defaultAppConfig) @?= 8_388_608
        byteLimitBytes ((.httpResponseMaxBytes) defaultAppConfig) @?= 8_388_608
        (.runTimeout) defaultAppConfig @?= (either (error . show) id (parseDuration (secondsToNominalDiffTime 300)))
        (.approvalRequiredSinks) defaultAppConfig @?= Set.empty
        (.approvalChannel) defaultAppConfig @?= Nothing
        (.approvalDeadline) defaultAppConfig @?= (either (error . show) id (parseDuration (secondsToNominalDiffTime 900)))
        (.packSettings) defaultAppConfig @?= noPackSettings
        (.kafkaBroker) defaultAppConfig @?= "127.0.0.1:9092"
        (.kafkaActivityTopic) defaultAppConfig @?= "activity.v1"
        (.kafkaEventsTopic) defaultAppConfig @?= "danwa.message-addressed.v1"
        (.kafkaStreamGroup) defaultAppConfig @?= "shikigami-stream"
        (.kafkaEventsGroup) defaultAppConfig @?= "shikigami-events"
        (.kafkaIncludeAgentActors) defaultAppConfig @?= ExcludeAgentActors
        queueNameToText ((.kafkaDeadLetterQueue) defaultAppConfig) @?= "shikigami_stream_dead_letters"
        assertBool "workspace authority is opt-in" (isNothing defaultAppConfig.workspaceSettings)
        assertBool "repository evidence is opt-in" (isNothing defaultAppConfig.repositoryEvidenceSettings)
        case (.actionAuthorization) defaultAppConfig of
          ActionAuthorizationDisabled -> pure ()
          ActionAuthorizationBy {} -> assertFailure "action authorization must default to fail-closed disabled mode"
    ]

boundVariables :: [(Text, Text)]
boundVariables =
  [ (name, renderKey (bindingKey b))
  | b <- bindingsList environmentBindings,
    let EnvName name = bindingName b
  ]

-- ── Precedence ──────────────────────────────────────────────────────────────

precedenceTests :: TestTree
precedenceTests =
  testGroup
    "precedence"
    [ testCase "inspection resolves through Settei and redacts the complete credential profile" do
        let token = "inspection-private-012345678901234567890123456789"
            supplied = "{\"readToken\":\"" <> token <> "\"}"
        config <- resolveOrFail (optionsWith [] []) [] [("SHIKIGAMI_INSPECTION", supplied)]
        case config.inspection of
          Just selected -> do
            Inspection.inspectionHostText selected.host @?= "127.0.0.1"
            Inspection.inspectionPortInt selected.port @?= 9092
            selected.mutationsEnabled @?= Inspection.InspectionReadOnly
            Inspection.inspectionLimitInt selected.maxConcurrentReads @?= 4
          Nothing -> assertFailure "inspection profile absent"
        let report = runWith (diagnosticOptions ExplainJson) [] [("SHIKIGAMI_INSPECTION", supplied)]
        report.exitCode @?= 0
        assertBool "credential is absent from diagnostics" (not (token `Text.isInfixOf` (report.standardOutput <> report.standardError)))
        (runWith (diagnosticOptions CheckConfig) [] [("SHIKIGAMI_INSPECTION", "{\"readToken\":\"short\"}")]).exitCode @?= 4,
      testCase "workspace supervisor configuration bounds peers and hides its private socket" do
        let settings = "{\"socketPath\":\"/run/shikigami/private.sock\",\"users\":[1000],\"workers\":2,\"timeoutSeconds\":5}"
        config <- resolveOrFail (optionsWith [] []) [] [("SHIKIGAMI_WORKSPACE_SUPERVISOR", settings), ("PG_CONNECTION_STRING", "postgresql:///fixture")]
        case config.workspaceSupervisorSettings of
          Just selected -> do
            selected.socketPath @?= (workspaceLocator ("/run/shikigami/private.sock"))
            selected.users @?= [((either (error . show) id . parseRpcPeerUserId) (1000))]
          Nothing -> assertFailure "supervisor configuration absent"
        missingRequirements WorkspaceSupervisorRole config @?= []
        fmap renderKey (missingRequirements WorkspaceSupervisorRole defaultAppConfig) @?= ["database.connection_string", "workspace.supervisor"]
        let report = runWith (diagnosticOptions ExplainJson) [] [("SHIKIGAMI_WORKSPACE_SUPERVISOR", settings)]
        report.exitCode @?= 0
        assertBool "private socket omitted from diagnostics" (not ("private.sock" `Text.isInfixOf` (report.standardOutput <> report.standardError)))
        mapM_
          (\invalid -> assertBool "invalid supervisor setting refuses" ((runWith (diagnosticOptions CheckConfig) [] [("SHIKIGAMI_WORKSPACE_SUPERVISOR", invalid)]).exitCode /= 0))
          [Text.replace "[1000]" "[]" settings, Text.replace "[1000]" "[-1]" settings, Text.replace "[1000]" "[1000,1000]" settings, Text.replace "\"workers\":2" "\"workers\":17" settings, Text.replace "\"timeoutSeconds\":5" "\"timeoutSeconds\":121" settings, Text.replace "/run/shikigami/private.sock" "relative.sock" settings, Text.replace "\"workers\":2" "\"command\":\"/bin/sh\",\"workers\":2" settings],
      testCase "reviewed workspace configuration resolves from the environment and hides local paths" do
        let supplied = "{\"storageRoot\":\"/private/workspaces\",\"repositories\":[{\"identity\":\"mori://fixture/repo\",\"source\":\"/private/approved-source\",\"revisions\":[{\"base\":\"" <> Text.replicate 40 "a" <> "\",\"instructionDigest\":\"sha256:" <> Text.replicate 64 "b" <> "\"}],\"defaultRevision\":\"" <> Text.replicate 40 "a" <> "\",\"policyRevision\":\"reviewed-1\",\"readPaths\":[\"\"],\"writePaths\":[\"src\"]}],\"grants\":[{\"agent\":\"worker\",\"principal\":\"agent_fixture\",\"repository\":\"mori://fixture/repo\"}]}"
        config <- resolveOrFail (optionsWith [] []) [] [("SHIKIGAMI_WORKSPACES", supplied)]
        case config.workspaceSettings of
          Just settings -> settings.storageRoot @?= (workspaceLocator ("/private/workspaces"))
          Nothing -> assertFailure "workspace settings did not resolve"
        let report = runWith (diagnosticOptions ExplainJson) [] [("SHIKIGAMI_WORKSPACES", supplied)]
        report.exitCode @?= 0
        assertBool "source paths are operator-private diagnostics" (not ("approved-source" `Text.isInfixOf` (report.standardOutput <> report.standardError)))
        (runWith (diagnosticOptions CheckConfig) [] [("SHIKIGAMI_WORKSPACES", "{\"storageRoot\":\"/private/approved-source\",\"repositories\":[],\"grants\":[],\"unexpected\":true}")]).exitCode @?= 4,
      testCase "repository evidence config validates selectors, rules and bounds and redacts local sources" do
        let supplied = "{\"repositories\":[{\"identity\":\"mori://fixture/repo\",\"source\":\"/private/evidence-source\"}],\"policies\":{\"review\":{\"repository\":\"mori://fixture/repo\",\"ref\":\"refs/heads/main\",\"allow\":[\"reviews/\"],\"limits\":{\"files\":3,\"fileBytes\":6,\"totalBytes\":15}}},\"grants\":[]}"
            source value = [("SHIKIGAMI_REPOSITORY_EVIDENCE", value)]
        config <- resolveOrFail (optionsWith [] []) [] (source supplied)
        assertBool "evidence-only startup does not require workspace settings" (isJust config.repositoryEvidenceSettings && isNothing config.workspaceSettings)
        let report = runWith (diagnosticOptions ExplainJson) [] (source supplied)
        report.exitCode @?= 0
        assertBool "the source is omitted from config diagnostics" (not ("evidence-source" `Text.isInfixOf` (report.standardOutput <> report.standardError)))
        mapM_
          (\invalid -> (runWith (diagnosticOptions CheckConfig) [] (source invalid)).exitCode @?= 4)
          [ Text.replace "refs/heads/main" "main~1" supplied,
            Text.replace "refs/heads/main" "refs/tags/main" supplied,
            Text.replace "reviews/" "reviews/../" supplied,
            Text.replace "\"files\":3" "\"files\":0" supplied,
            Text.replace "\"fileBytes\":6" "\"fileBytes\":6,\"override\":true" supplied
          ],
      testCase "worker capacity has serial defaults and checked independent execution and advance limits" do
        defaultAppConfig.capacity @?= Capacity.defaultRuntimeLimits
        config <- resolveOrFail (optionsWith [] []) [] [("SHIKIGAMI_WORKER_CAPACITY", "{\"execution\":2,\"advances\":3}")]
        Capacity.capacityLimit config.capacity.execution @?= 2
        Capacity.capacityLimit config.capacity.advances @?= 3
        forM_ ["{\"execution\":0,\"advances\":1}", "{\"execution\":1,\"advances\":-1}", "{\"execution\":2,\"advances\":2,\"unexpected\":true}"] \invalid ->
          assertBool "invalid capacity refused" ((runWith (optionsWith [] []) [] [("SHIKIGAMI_WORKER_CAPACITY", invalid)]).exitCode /= 0),
      testCase "harness options resolve through file environment and CLI with bounded validation" do
        config <-
          resolveOrFail
            (optionsWith [] [cliOverride behaviorHarnessKey "{\"maxModelTurns\":3,\"outputRepairs\":1,\"output\":{\"tag\":\"NonemptyReply\"}}"])
            [yaml "file" "behavior:\n  harness:\n    maxModelTurns: 7\n"]
            [("SHIKIGAMI_BEHAVIOR_HARNESS", "{\"maxModelTurns\":5}")]
        config.harness.maxModelTurns @?= (fixturePolicy 3)
        config.harness.outputRepairs @?= (fixturePolicy 1)
        config.harness.output @?= Harness.NonemptyReply
        opted <- resolveOrFail (optionsWith [] [cliOverride behaviorHarnessKey "{\"toolDiscovery\":{\"initial\":[],\"maxMatches\":3},\"readToolResult\":true}"]) [] []
        config.harness.prefixSummaries @?= Nothing
        prefix <- resolveOrFail (optionsWith [] [cliOverride behaviorHarnessKey "{\"prefixSummaries\":true,\"summaryTokens\":128}"]) [] []
        assertBool "prefix mode frozen" (prefix.harness.prefixSummaries /= Nothing)
        prefix.harness.backgroundSummary @?= Nothing
        background <- resolveOrFail (optionsWith [] [cliOverride behaviorHarnessKey "{\"prefixSummaries\":true,\"summaryTokens\":128,\"backgroundSummary\":{\"leadBytes\":256,\"minSavedBytes\":64,\"waitSeconds\":3}}"]) [] []
        background.harness.backgroundSummary @?= Just (Harness.BackgroundSummary 256 64 3)
        opted.harness.discovery @?= Just (Harness.Discovery [] 3)
        assertBool "reader frozen" (opted.harness.resultReader /= Nothing)
        mapM_
          (\invalid -> assertBool "invalid harness configuration refused" ((runWith (optionsWith [] [cliOverride behaviorHarnessKey invalid]) [] []).exitCode /= 0))
          ["{\"prefixSummaries\":false,\"summaryTokens\":128,\"backgroundSummary\":{\"leadBytes\":256,\"minSavedBytes\":1,\"waitSeconds\":1}}", "{\"prefixSummaries\":true,\"summaryTokens\":128,\"backgroundSummary\":{\"leadBytes\":0,\"minSavedBytes\":1,\"waitSeconds\":1}}", "{\"prefixSummaries\":true,\"summaryTokens\":128,\"backgroundSummary\":{\"leadBytes\":256,\"minSavedBytes\":0,\"waitSeconds\":1}}", "{\"prefixSummaries\":true,\"summaryTokens\":128,\"backgroundSummary\":{\"leadBytes\":256,\"minSavedBytes\":1,\"waitSeconds\":0}}", "{\"prefixSummaries\":true,\"summaryTokens\":128,\"backgroundSummary\":{\"leadBytes\":99999999,\"minSavedBytes\":1,\"waitSeconds\":1}}", "{\"prefixSummaries\":true,\"summaryTokens\":128,\"backgroundSummary\":{\"leadBytes\":1,\"minSavedBytes\":99999999,\"waitSeconds\":1}}", "{\"prefixSummaries\":true,\"summaryTokens\":128,\"backgroundSummary\":{\"leadBytes\":1,\"minSavedBytes\":1,\"waitSeconds\":86401}}", "{\"prefixSummaries\":true}", "{\"prefixSummaries\":true,\"summaryTokens\":0}", "{\"toolDiscovery\":{\"initial\":[],\"maxMatches\":9}}", "{\"contextBytes\":10}", "{\"maxModelTurns\":0}", "{\"permissionSeconds\":999999}", "{\"grantTool\":true}"],
      testCase "the environment beats a configuration file" do
        config <-
          resolveOrFail
            (optionsWith [] [])
            [yaml "file" "kafka:\n  broker: from-file:9092\n"]
            [("SHIKIGAMI_KAFKA_BROKER", "from-env:9092")]
        (.kafkaBroker) config @?= "from-env:9092",
      testCase "a named command-line flag beats the environment" do
        config <-
          resolveOrFail
            (optionsWith [namedSource "--broker" kafkaBrokerKey "from-flag:9092"] [])
            []
            [("SHIKIGAMI_KAFKA_BROKER", "from-env:9092")]
        (.kafkaBroker) config @?= "from-flag:9092",
      testCase "a --set override beats a named flag" do
        config <-
          resolveOrFail
            ( optionsWith
                [namedSource "--broker" kafkaBrokerKey "from-flag:9092"]
                [cliOverride kafkaBrokerKey "from-set:9092"]
            )
            []
            []
        (.kafkaBroker) config @?= "from-set:9092",
      testCase "the last of several --config files wins" do
        config <-
          resolveOrFail
            (optionsWith [] [])
            [ yaml "first" "agents:\n  directory: first\n",
              yaml "second" "agents:\n  directory: second\n"
            ]
            []
        (.agentsDirectory) config @?= "second",
      testCase "the last of several --set overrides wins" do
        config <-
          resolveOrFail
            (optionsWith [] [cliOverride agentsDirectoryKey "first", cliOverride agentsDirectoryKey "second"])
            []
            []
        (.agentsDirectory) config @?= "second",
      testCase "an unset key keeps its declared default even when its neighbours are set" do
        config <- resolveOrFail (optionsWith [] []) [yaml "file" "kafka:\n  broker: only-this:9092\n"] []
        (.kafkaBroker) config @?= "only-this:9092"
        (.kafkaActivityTopic) config @?= "activity.v1",
      testCase "duration budgets resolve in YAML, environment, then CLI precedence" do
        config <-
          resolveOrFail
            ( optionsWith
                []
                [ cliOverride workerRunTimeoutSecondsKey "240",
                  cliOverride approvalDeadlineSecondsKey "840"
                ]
            )
            [ yaml
                "file"
                "worker:\n  run_timeout_seconds: 120\napproval:\n  deadline_seconds: 600\n"
            ]
            [ ("SHIKIGAMI_RUN_TIMEOUT_SECONDS", "180"),
              ("SHIKIGAMI_APPROVAL_DEADLINE_SECONDS", "720")
            ]
        (.runTimeout) config @?= (either (error . show) id (parseDuration (secondsToNominalDiffTime 240)))
        (.approvalDeadline) config @?= (either (error . show) id (parseDuration (secondsToNominalDiffTime 840))),
      testCase "approval policy resolves in YAML, environment, then CLI precedence" do
        config <-
          resolveOrFail
            ( optionsWith
                []
                [ cliOverride approvalRequireKey "KizashiSignal, DanwaConversation",
                  cliOverride approvalChannelKey "danwa"
                ]
            )
            [yaml "file" "approval:\n  require: KawaDigest\n  channel: danwa\n"]
            [ ("SHIKIGAMI_APPROVAL_REQUIRE", "ReiAction"),
              ("SHIKIGAMI_APPROVAL_CHANNEL", "kizashi")
            ]
        (.approvalRequiredSinks) config @?= Set.fromList [kizashiSignalKind, danwaConversationKind]
        (.approvalChannel) config @?= Just (channelNamed "danwa"),
      testCase "an empty approval requirement preserves auto-approval" do
        config <-
          resolveOrFail
            (optionsWith [] [])
            []
            [("SHIKIGAMI_APPROVAL_REQUIRE", ""), ("SHIKIGAMI_APPROVAL_CHANNEL", "kizashi")]
        (.approvalRequiredSinks) config @?= Set.empty
        (.approvalChannel) config @?= Just (channelNamed "kizashi"),
      testCase "file directory settings resolve as one conditional value" do
        config <-
          resolveOrFail
            (optionsWith [] [])
            [yaml "file" "directory:\n  mode: file\n  file:\n    path: /etc/shikigami/principals.json\n"]
            [("SHIKIGAMI_DIRECTORY_REFRESH_INTERVAL_SECONDS", "7")]
        (.directorySettings) config
          @?= DirectoryFile
            { path = "/etc/shikigami/principals.json",
              refreshInterval = (either (error . show) id (parseDuration (secondsToNominalDiffTime 7))),
              maxSnapshotAge = Nothing
            },
      testCase "file directory mode accepts an optional freshness bound" do
        config <-
          resolveOrFail
            (optionsWith [] [])
            [yaml "file" "directory:\n  mode: file\n  max_snapshot_age_seconds: 30\n  file:\n    path: /etc/shikigami/principals.json\n"]
            []
        (.directorySettings) config
          @?= DirectoryFile
            { path = "/etc/shikigami/principals.json",
              refreshInterval = (either (error . show) id (parseDuration (secondsToNominalDiffTime 5))),
              maxSnapshotAge = Just (either (error . show) id (parseDuration (secondsToNominalDiffTime 30)))
            },
      testCase "a registered directory mode defaults to a one-minute freshness bound" do
        config <- resolveOrFail (optionsWith [] []) [] [("SHIKIGAMI_DIRECTORY_MODE", "meibo")]
        (.directorySettings) config
          @?= DirectoryRegistered
            { mode = "meibo",
              refreshInterval = (either (error . show) id (parseDuration (secondsToNominalDiffTime 5))),
              maxSnapshotAge = Just (either (error . show) id (parseDuration (secondsToNominalDiffTime 60)))
            }
        bounded <-
          resolveOrFail
            (optionsWith [] [])
            []
            [("SHIKIGAMI_DIRECTORY_MODE", "meibo"), ("SHIKIGAMI_DIRECTORY_REFRESH_INTERVAL_SECONDS", "10"), ("SHIKIGAMI_DIRECTORY_MAX_SNAPSHOT_AGE_SECONDS", "45")]
        (.directorySettings) bounded
          @?= DirectoryRegistered
            { mode = "meibo",
              refreshInterval = (either (error . show) id (parseDuration (secondsToNominalDiffTime 10))),
              maxSnapshotAge = Just (either (error . show) id (parseDuration (secondsToNominalDiffTime 45)))
            },
      testCase "a directory mode is disabled, file or a lowercase source name" $
        mapM_
          (\bad -> (.exitCode) (runWith (optionsWith [] [cliOverride directoryModeKey bad]) [] []) @?= resolutionExitCode)
          ["Meibo", "", "meibo client", Text.replicate 33 "m"]
    ]

-- ── Strictness ──────────────────────────────────────────────────────────────

strictnessTests :: TestTree
strictnessTests =
  testGroup
    "strictness"
    [ testCase "an unknown key in a file is rejected rather than ignored" $
        (.exitCode) (runWith (optionsWith [] []) [yaml "file" "kafka:\n  brokers: typo:9092\n"] [])
          @?= resolutionExitCode,
      -- The tempting alternative is to fall back to the environment's valid
      -- 8080. That would start a listener on a port nobody asked for.
      testCase "a malformed winning value is fatal and does not fall back" do
        let run = runWith (optionsWith [] [cliOverride httpPortKey "not-a-port"]) [] [("SHIKIGAMI_HTTP_PORT", "8080")]
        (.exitCode) run @?= resolutionExitCode
        assertBool
          ("the failure should name the port key and the accepted range:\n" <> Text.unpack ((.standardError) run))
          ("http.port" `Text.isInfixOf` (.standardError) run && "65535" `Text.isInfixOf` (.standardError) run),
      testCase "a port outside 1-65535 is rejected at resolution time" $
        mapM_
          (\bad -> (.exitCode) (runWith (optionsWith [] [cliOverride httpPortKey bad]) [] []) @?= resolutionExitCode)
          ["0", "65536", "-1"],
      testCase "the boundary port is accepted" do
        config <- resolveOrFail (optionsWith [] [cliOverride httpPortKey "65535"]) [] []
        portNumber ((.httpPort) config) @?= 65535,
      testCase "HTTP body limits reject values outside 1 KiB through 64 MiB" $
        mapM_
          (\bad -> (.exitCode) (runWith (optionsWith [] [cliOverride httpRequestMaxBytesKey bad]) [] []) @?= resolutionExitCode)
          ["1023", "67108865", "-1", "1.5"],
      testCase "HTTP body-limit boundaries are accepted" do
        low <- resolveOrFail (optionsWith [] [cliOverride httpRequestMaxBytesKey "1024"]) [] []
        high <- resolveOrFail (optionsWith [] [cliOverride httpResponseMaxBytesKey "67108864"]) [] []
        byteLimitBytes ((.httpRequestMaxBytes) low) @?= 1_024
        byteLimitBytes ((.httpResponseMaxBytes) high) @?= 67_108_864,
      testCase "duration budgets reject non-positive and unsafe values" $
        mapM_
          (\bad -> (.exitCode) (runWith (optionsWith [] [cliOverride workerRunTimeoutSecondsKey bad]) [] []) @?= resolutionExitCode)
          ["0", "86401", "-1", "1.5"],
      testCase "duration budget boundaries are accepted" do
        low <- resolveOrFail (optionsWith [] [cliOverride workerRunTimeoutSecondsKey "1"]) [] []
        high <- resolveOrFail (optionsWith [] [cliOverride approvalDeadlineSecondsKey "86400"]) [] []
        (.runTimeout) low @?= (either (error . show) id (parseDuration (secondsToNominalDiffTime 1)))
        (.approvalDeadline) high @?= (either (error . show) id (parseDuration (secondsToNominalDiffTime 86_400))),
      -- Which channels exist is the composition's to say (plan 135, M3): the
      -- configuration refuses only a name no channel could have.
      testCase "approval policy rejects duplicates, malformed output kinds, and malformed channel names" do
        mapM_
          (\bad -> (.exitCode) (runWith (optionsWith [] [cliOverride approvalRequireKey bad]) [] []) @?= resolutionExitCode)
          ["KawaDigest,KawaDigest", "KawaDigest,kawa.digest", "KawaDigest,Unknown", ","]
        mapM_
          (\bad -> (.exitCode) (runWith (optionsWith [] [cliOverride approvalChannelKey bad]) [] []) @?= resolutionExitCode)
          ["Email", "e mail", "-danwa"],
      -- A flow pack owns its settings (docs/adr/0129). The kernel accepts a
      -- pack's key only in an executable composed with that pack.
      testCase "a stock executable refuses a pack's key as unknown" do
        let run = runWith (optionsWith [] [cliOverride probeKey "even"]) [] []
        run.exitCode @?= resolutionExitCode
        assertBool (Text.unpack run.standardError) ("probe.parity" `Text.isInfixOf` run.standardError),
      testCase "a composed executable accepts a pack setting from a flag and from its variable" do
        fromFlag <- composedOrFail (optionsWith [] [cliOverride probeKey "even"]) []
        packSettingText "probe.parity" fromFlag.packSettings @?= Just "even"
        fromEnvironment <- composedOrFail (optionsWith [] []) [("SHIKIGAMI_PROBE_PARITY", "odd")]
        packSettingText "probe.parity" fromEnvironment.packSettings @?= Just "odd",
      testCase "a pack setting no source supplies takes its declared default" do
        unset <- composedOrFail (optionsWith [] []) []
        packSettingText "probe.parity" unset.packSettings @?= Just "even",
      testCase "a structured pack setting is read from a file mapping or from JSON text, and is absent when unset" do
        let structured =
              probeSetting
                { key = "probe.limits",
                  environment = "SHIKIGAMI_PROBE_LIMITS",
                  shape = JsonSetting,
                  whenAbsent = Nothing,
                  validate = \case Aeson.Object _ -> Right (); _ -> Left "not an object"
                }
            bindingsFor = either (error . Text.unpack) id (environmentBindingsWith [structured])
            attempt options environment = appConfigRunWith [structured] AdminRole options (Right []) (environmentSource bindingsFor (snapshot environment))
            valueOf run = maybe (assertFailure (Text.unpack run.standardError)) (pure . packSettingValue "probe.limits" . (.packSettings)) run.resolved
        fromEnvironment <- valueOf (attempt (optionsWith [] []) [("SHIKIGAMI_PROBE_LIMITS", "{\"calls\":3}")])
        fromEnvironment @?= Just (Aeson.object [("calls", Aeson.Number 3)])
        unset <- valueOf (attempt (optionsWith [] []) [])
        unset @?= Nothing
        (attempt (optionsWith [] []) [("SHIKIGAMI_PROBE_LIMITS", "[1,2]")]).exitCode @?= resolutionExitCode,
      testCase "a pack's validator refuses a value at start, naming the expectation and not the value" do
        let run = composedRun (optionsWith [] [cliOverride probeKey "sideways"]) []
        run.exitCode @?= resolutionExitCode
        assertBool (Text.unpack run.standardError) ("the word even or odd" `Text.isInfixOf` run.standardError),
      testCase "a pack setting appears in the described schema of a composed executable only" do
        let keysOf settings = fmap renderKey (declaredKeysWith settings)
        assertBool "composed" ("probe.parity" `elem` keysOf [probeSetting])
        assertBool "stock" ("probe.parity" `notElem` keysOf []),
      testCase "two pack settings that claim one key or one variable are refused as text" do
        either (const (pure ())) (const (assertFailure "a repeated pack key must be refused")) (environmentBindingsWith [probeSetting, probeSetting])
        either (const (pure ())) (const (assertFailure "a repeated variable must be refused")) (environmentBindingsWith [probeSetting, probeSetting {key = "probe.other"}])
        either (const (pure ())) (const (assertFailure "a kernel key must be refused")) (environmentBindingsWith [probeSetting {key = "agents.directory"}])
        either (assertFailure . Text.unpack) (const (pure ())) (environmentBindingsWith [probeSetting]),
      testCase "a malformed winning approval policy does not fall back" do
        let run =
              runWith
                (optionsWith [] [cliOverride approvalRequireKey "Unknown"])
                []
                [("SHIKIGAMI_APPROVAL_REQUIRE", "KawaDigest")]
        (.exitCode) run @?= resolutionExitCode
        assertBool
          ("the failure should name the key and what an output kind looks like:\n" <> Text.unpack ((.standardError) run))
          ( all
              (`Text.isInfixOf` (.standardError) run)
              [ "approval.require",
                "output kinds",
                "kizashi.signal"
              ]
          ),
      testCase "file directory mode requires a path" do
        let run = runWith (optionsWith [] [cliOverride directoryModeKey "file"]) [] []
        (.exitCode) run @?= resolutionExitCode
        assertBool
          ("the failure should name the missing file path:\n" <> Text.unpack ((.standardError) run))
          ("directory.file.path" `Text.isInfixOf` (.standardError) run),
      testCase "directory refresh interval uses the bounded duration decoder" $
        mapM_
          ( \bad ->
              (.exitCode)
                ( runWith
                    ( optionsWith
                        []
                        [ cliOverride directoryModeKey "file",
                          cliOverride directoryFilePathKey "/tmp/principals.json",
                          cliOverride directoryRefreshIntervalSecondsKey bad
                        ]
                    )
                    []
                    []
                )
                @?= resolutionExitCode
          )
          ["0", "86401", "-1", "1.5"],
      testCase "delegation budgets are bounded before runtime" do
        low <- resolveOrFail (optionsWith [] [cliOverride delegationBudgetKey "0"]) [] []
        high <- resolveOrFail (optionsWith [] [cliOverride delegationBudgetKey "1000"]) [] []
        delegationBudgetNatural ((.delegationBudget) low) @?= 0
        delegationBudgetNatural ((.delegationBudget) high) @?= 1000
        mapM_
          (\bad -> (.exitCode) (runWith (optionsWith [] [cliOverride delegationBudgetKey bad]) [] []) @?= resolutionExitCode)
          ["1001", "-1", "1.5"],
      testCase "a source that could not be read exits with the source status" do
        let run = appConfigRun AdminRole (optionsWith [] []) (Left "config.yaml: does not exist") (emptyEnvironment [])
        (.exitCode) run @?= sourceExitCode
        (.standardError) run @?= "config.yaml: does not exist",
      testCase "a textual boolean from the environment decodes" do
        config <- resolveOrFail (optionsWith [] []) [] [("SHIKIGAMI_KAFKA_INCLUDE_AGENT_ACTORS", "true")]
        (.kafkaIncludeAgentActors) config @?= IncludeAgentActors,
      -- The mode names an authority a composed pack registers; the
      -- authority's own settings belong to that pack (plan 135, M2).
      testCase "a named authorization mode resolves without any authority setting" do
        config <- resolveOrFail (optionsWith [] []) [] [("SHIKIGAMI_ACTION_AUTHORIZATION_MODE", "kikan")]
        (.actionAuthorization) config @?= ActionAuthorizationBy "kikan"
        let run = runWith (optionsWith [] []) [] [("SHIKIGAMI_ACTION_AUTHORIZATION_MODE", "Kikan En")]
        (.exitCode) run @?= resolutionExitCode
        assertBool (Text.unpack run.standardError) ("authorization.actions.mode" `Text.isInfixOf` run.standardError),
      testCase "a stock executable refuses a Kikan-En authority setting as unknown" do
        let run = runWith (optionsWith [] []) [yaml "config.yaml" "authorization:\n  actions:\n    kikan_en:\n      base_url: https://kikan.example.test\n"] []
        (.exitCode) run @?= resolutionExitCode
        assertBool (Text.unpack run.standardError) ("authorization.actions.kikan_en.base_url" `Text.isInfixOf` run.standardError),
      testCase "a secret pack setting is readable by its pack and never displayed" do
        let bindings = either (error . Text.unpack) id (environmentBindingsWith [secretProbe])
            secretRun mode = appConfigRunWith [secretProbe] AdminRole (optionsWith [] []) {diagnosticMode = mode} (Right []) (environmentSource bindings (snapshot [("SHIKIGAMI_PROBE_SECRET", "s3cr3t-planted-token-42")]))
        config <- maybe (assertFailure (Text.unpack (secretRun NoDiagnostic).standardError)) pure (secretRun NoDiagnostic).resolved
        fmap revealPackSecret (packSettingSecret "credentials.probe.secret" config.packSettings) @?= Just "s3cr3t-planted-token-42"
        packSettingValue "credentials.probe.secret" config.packSettings @?= Nothing
        assertAbsent "PackSettings show" (Text.pack (show config.packSettings))
        mapM_
          ( \mode -> do
              assertAbsent (show mode <> " stdout") (secretRun mode).standardOutput
              assertAbsent (show mode <> " stderr") (secretRun mode).standardError
          )
          [DescribeConfigText, DescribeConfigJson, ExplainText, ExplainJson, CheckConfig],
      testCase "an invalid dead-letter queue name is rejected at resolution time" do
        let run = runWith (optionsWith [] [cliOverride kafkaDeadLetterQueueKey "Not-A-PGMQ-Queue"]) [] []
        (.exitCode) run @?= resolutionExitCode
        assertBool
          ("the failure should name the queue key and grammar:\n" <> Text.unpack ((.standardError) run))
          ("kafka.dead_letter.queue" `Text.isInfixOf` (.standardError) run && "lowercase" `Text.isInfixOf` (.standardError) run)
    ]

-- ── Per-role requirements ───────────────────────────────────────────────────

requirementTests :: TestTree
requirementTests =
  testGroup
    "role requirements"
    [ testCase "roles that open a database report the connection string as missing" $
        mapM_
          (\role -> fmap renderKey (missingRequirements role defaultAppConfig) @?= ["database.connection_string"])
          [ServerRole, WorkerRole, SchedulerRole, StreamConsumerRole, EventConsumerRole, AgentRunRole, MigrateRole],
      testCase "the machine gateway also requires its pack's key" $
        fmap renderKey (missingRequirements MachineGatewayRole defaultAppConfig) @?= ["database.connection_string", "machines.gateway"],
      testCase "roles that open no database require nothing" $
        mapM_
          (\role -> missingRequirements role defaultAppConfig @?= [])
          [AdminRole, RunBehaviorRole, LocalRole],
      testCase "a supplied connection string satisfies the requirement" do
        config <- resolveOrFail (optionsWith [] []) [] [("PG_CONNECTION_STRING", "postgresql:///shikigami")]
        missingRequirements WorkerRole config @?= [],
      -- An empty string resolves successfully but cannot open anything, so it is
      -- treated as absent rather than as a value.
      testCase "an empty connection string does not satisfy the requirement" do
        config <- resolveOrFail (optionsWith [] []) [] [("PG_CONNECTION_STRING", "")]
        fmap renderKey (missingRequirements WorkerRole config) @?= ["database.connection_string"],
      testCase "a worker started without a connection string fails at configuration time" do
        let run = appConfigRun WorkerRole (optionsWith [] []) (Right []) (emptyEnvironment [])
        (.exitCode) run @?= resolutionExitCode
        assertBool
          ("the failure should name the binary and the key:\n" <> Text.unpack ((.standardError) run))
          ( "shikigami-worker" `Text.isInfixOf` (.standardError) run
              && "database.connection_string" `Text.isInfixOf` (.standardError) run
          ),
      -- The server joined the database list when its readiness probe started
      -- pinging PostgreSQL. Without this, a server started with no connection
      -- string binds its socket and then fails every readiness probe forever,
      -- which reads as a broken deploy rather than a missing setting.
      testCase "a server started without a connection string fails at configuration time" do
        let run = appConfigRun ServerRole (optionsWith [] []) (Right []) (emptyEnvironment [])
        (.exitCode) run @?= resolutionExitCode
        assertBool
          ("the failure should name the binary and the key:\n" <> Text.unpack ((.standardError) run))
          ( "shikigami-server" `Text.isInfixOf` (.standardError) run
              && "database.connection_string" `Text.isInfixOf` (.standardError) run
          ),
      -- The four worker processes routinely run on one host, so a shared probe
      -- default would make three of them fail to bind. Pinning the distinctness
      -- rather than the numbers alone is what keeps a future role from being
      -- given a port that is already taken.
      testCase "every probe-serving role gets its own default port" do
        fmap portNumber (defaultHealthPort WorkerRole) @?= Just 8091
        fmap portNumber (defaultHealthPort SchedulerRole) @?= Just 8092
        fmap portNumber (defaultHealthPort StreamConsumerRole) @?= Just 8093
        fmap portNumber (defaultHealthPort EventConsumerRole) @?= Just 8094
        fmap portNumber (defaultHealthPort MachineGatewayRole) @?= Just 8095
        let assigned = [portNumber port | role <- [minBound .. maxBound], Just port <- [defaultHealthPort role]]
        -- Distinctness is the property that matters; the numbers above are just
        -- which distinct ones. @nub@ is not imported, so compare against the
        -- sorted list with adjacent duplicates dropped.
        sort assigned @?= [8091, 8092, 8093, 8094, 8095]
        dedupe (sort assigned) @?= sort assigned,
      testCase "roles with no listener of their own get no probe port" $
        mapM_
          (\role -> fmap portNumber (defaultHealthPort role) @?= Nothing)
          [ServerRole, AdminRole, RunBehaviorRole, AgentRunRole, LocalRole, MigrateRole, WorkspaceSupervisorRole, MachineDaemonRole],
      testCase "an unset health.port leaves each role on its own default" $
        fmap portNumber (healthPortFor WorkerRole defaultAppConfig) @?= Just 8091,
      testCase "a configured health.port overrides the role default" do
        config <- resolveOrFail (optionsWith [] []) [] [("SHIKIGAMI_HEALTH_PORT", "9100")]
        fmap portNumber (healthPortFor WorkerRole config) @?= Just 9100,
      -- Resolving fine and then being ignored is the same thing that happens to
      -- kafka.broker on the scheduler: one declaration serves every binary.
      testCase "a configured health.port does not give a listener to a role without one" do
        config <- resolveOrFail (optionsWith [] []) [] [("SHIKIGAMI_HEALTH_PORT", "9100")]
        fmap portNumber (healthPortFor ServerRole config) @?= Nothing,
      testCase "a required pack key is missing until a composed pack supplies it" do
        let missing = daemonRun NoDiagnostic [] []
        missing.exitCode @?= resolutionExitCode
        assertBool (Text.unpack missing.standardError) ("shikigami-machine: machines.daemon is required" `Text.isInfixOf` missing.standardError)
        let supplied = daemonRun NoDiagnostic [daemonDocument] []
        assertBool (Text.unpack supplied.standardError) (hasConfig supplied),
      testCase "the daemon refuses each forbidden family from the environment, under --check-config too" $
        mapM_
          ( \(variable, value, key) -> do
              let run = daemonRun CheckConfig [daemonDocument, (variable, value)] []
              run.exitCode @?= resolutionExitCode
              assertBool (Text.unpack run.standardError) ((key <> " (from " <> variable <> ") is forbidden") `Text.isInfixOf` run.standardError)
              assertBool "the value never appears" (not (value `Text.isInfixOf` run.standardError))
          )
          [ ("PG_CONNECTION_STRING", "postgresql://central/planted", "database.connection_string"),
            ("SHIKIGAMI_KAFKA_BROKER", "broker.planted:9092", "kafka.broker"),
            ("ANTHROPIC_API_KEY", "sk-planted", "credentials.providers.anthropic.api_key")
          ],
      testCase "the daemon refuses a forbidden key from a configuration file" do
        let run = daemonRun NoDiagnostic [daemonDocument] [yaml "machine.yaml" "database:\n  connection_string: postgresql://central/planted\n"]
        run.exitCode @?= resolutionExitCode
        assertBool (Text.unpack run.standardError) ("database.connection_string is forbidden" `Text.isInfixOf` run.standardError),
      testCase "a forbidden key left at its default is not supplied" do
        let run = daemonRun NoDiagnostic [daemonDocument] []
        assertBool (Text.unpack run.standardError) (hasConfig run)
        roleForbidsKey MachineDaemonRole kafkaDeadLetterQueueKey @?= True
        roleForbidsKey WorkerRole databaseConnectionStringKey @?= False,
      testCase "the daemon's forbidden environment is exactly the eleven variables" $
        sort (roleForbiddenEnvironment MachineDaemonRole)
          @?= sort
            [ "PG_CONNECTION_STRING",
              "SHIKIGAMI_KAFKA_BROKER",
              "SHIKIGAMI_KAFKA_ACTIVITY_TOPIC",
              "SHIKIGAMI_KAFKA_EVENTS_TOPIC",
              "SHIKIGAMI_KAFKA_STREAM_GROUP",
              "SHIKIGAMI_KAFKA_EVENTS_GROUP",
              "SHIKIGAMI_KAFKA_INCLUDE_AGENT_ACTORS",
              "SHIKIGAMI_KAFKA_DEAD_LETTER_QUEUE",
              "ANTHROPIC_API_KEY",
              "OPENAI_API_KEY",
              "TYPESAFE_API_KEY"
            ]
    ]
  where
    daemonDocument = ("SHIKIGAMI_MACHINES_DAEMON", "{\"stateDirectory\":\"/var/lib/machine\"}")
    daemonRun mode environment files =
      appConfigRunWith
        [daemonProbeSetting]
        MachineDaemonRole
        (optionsWith [] []) {diagnosticMode = mode}
        (Right files)
        (environmentSource (either (error . Text.unpack) id (environmentBindingsWith [daemonProbeSetting])) (snapshot environment))

-- | The machine pack's daemon setting as the kernel sees it: a JSON key the
-- daemon role requires. The pack's own validation is tested in the pack.
daemonProbeSetting :: PackSetting
daemonProbeSetting =
  PackSetting
    { key = "machines.daemon",
      environment = "SHIKIGAMI_MACHINES_DAEMON",
      description = "The machine daemon",
      expectation = "a JSON object",
      shape = JsonSetting,
      whenAbsent = Nothing,
      validate = \case
        Aeson.Object _ -> Right ()
        _ -> Left "not an object"
    }

-- | Drop adjacent duplicates from a sorted list.
dedupe :: (Eq a) => [a] -> [a]
dedupe (x : y : rest) | x == y = dedupe (y : rest)
dedupe (x : rest) = x : dedupe rest
dedupe [] = []

-- ── Diagnostics ─────────────────────────────────────────────────────────────

diagnosticTests :: TestTree
diagnosticTests =
  testGroup
    "diagnostics"
    [ -- Schema diagnostics must not need a source to exist, which is what makes
      -- --describe-config answerable in a container with nothing mounted.
      testCase "the schema diagnostics answer even when a source could not be read" $
        mapM_
          ( \mode -> do
              let run = appConfigRun AdminRole (diagnosticOptions mode) (Left "unreadable") (emptyEnvironment [])
              (.exitCode) run @?= 0
              assertBool "schema output should not be empty" (not (Text.null ((.standardOutput) run)))
          )
          [DescribeConfigText, DescribeConfigJson],
      testCase "every diagnostic mode exits zero and returns no configuration to run with" $
        mapM_
          ( \mode -> do
              let run = runWith (diagnosticOptions mode) [] []
              (.exitCode) run @?= 0
              assertBool ("mode " <> show mode <> " printed nothing") (not (Text.null ((.standardOutput) run)))
              assertBool ("mode " <> show mode <> " must not let the process continue") (not (hasConfig run))
          )
          [DescribeConfigText, DescribeConfigJson, ExplainText, ExplainJson, CheckConfig],
      testCase "--check-config says so plainly" $
        (.standardOutput) (runWith (diagnosticOptions CheckConfig) [] []) @?= "configuration valid\n",
      testCase "a check of an invalid configuration fails with the resolution status" $
        (.exitCode) (runWith (diagnosticOptions CheckConfig) [] [("SHIKIGAMI_HTTP_PORT", "no")])
          @?= resolutionExitCode,
      testCase "--explain-config names where a value came from" do
        let run = runWith (diagnosticOptions ExplainText) [] [("SHIKIGAMI_KAFKA_BROKER", "explained:9092")]
        assertBool
          ("the explanation should name the variable:\n" <> Text.unpack ((.standardOutput) run))
          ("SHIKIGAMI_KAFKA_BROKER" `Text.isInfixOf` (.standardOutput) run),
      testCase "schema and explanation expose the duration policies" do
        let schema = renderSchemaText appConfigSchema
            explained = (.standardOutput) (runWith (diagnosticOptions ExplainText) [] [])
        mapM_
          ( \key -> do
              assertBool (Text.unpack key <> " missing from schema") (key `Text.isInfixOf` schema)
              assertBool (Text.unpack key <> " missing from explanation") (key `Text.isInfixOf` explained)
          )
          ["worker.run_timeout_seconds", "approval.require", "approval.channel", "approval.deadline_seconds", "directory.refresh_interval_seconds"],
      testCase "with no diagnostic, a valid configuration lets the process continue" do
        let run = runWith (optionsWith [] []) [] []
        (.exitCode) run @?= 0
        (.standardOutput) run @?= ""
        assertBool "a valid run must produce a configuration" (hasConfig run)
    ]

-- ── Secrecy ─────────────────────────────────────────────────────────────────

secrecyTests :: TestTree
secrecyTests =
  testGroup
    "secrecy"
    [ testCase "a planted connection string appears in no rendering, whatever supplied it" $
        mapM_
          assertNoLeak
          [ ("a configuration file", [yaml "file" ("database:\n  connection_string: " <> plantedBytes <> "\n")], [], []),
            ("the environment", [], [("PG_CONNECTION_STRING", planted)], []),
            ("a --set override", [], [], [cliOverride databaseConnectionStringKey planted])
          ],
      testCase "a planted sink token appears in no rendering, even where its key is unknown" $
        mapM_
          assertNoLeak
          [ ("a sink token in a configuration file", [yaml "file" ("credentials:\n  sinks:\n    kawa:\n      token: " <> plantedTokenBytes <> "\n")], [], []),
            ("a sink token in the environment", [], [("SHIKIGAMI_KAWA_TOKEN", plantedToken)], []),
            ("a sink token in a --set override", [], [], [cliOverride (either (error . show) id (parseKey "credentials.sinks.kawa.token")) plantedToken]),
            ("the Kanmon token in a configuration file", [yaml "file" ("credentials:\n  sinks:\n    kanmon:\n      token: " <> plantedTokenBytes <> "\n")], [], []),
            ("the Kanmon token in the environment", [], [("SHIKIGAMI_KANMON_TOKEN", plantedToken)], []),
            ("the Kanmon token in a --set override", [], [], [cliOverride (either (error . show) id (parseKey "credentials.sinks.kanmon.token")) plantedToken])
          ],
      testCase "a planted Shomei client secret appears in no rendering, even where its key is unknown" $
        mapM_
          assertNoLeak
          [ ("the Shomei secret in a configuration file", [yaml "file" ("credentials:\n  authorization:\n    actions:\n      shomei:\n        client_secret: " <> plantedTokenBytes <> "\n")], [], []),
            ("the Shomei secret in the environment", [], [("SHIKIGAMI_ACTION_SHOMEI_CLIENT_SECRET", plantedToken)], []),
            ("the Shomei secret in a --set override", [], [], [cliOverride (either (error . show) id (parseKey "credentials.authorization.actions.shomei.client_secret")) plantedToken])
          ],
      testCase "an opaque token source renders and compares no plaintext at its public boundary" do
        config <- resolveOrFail (optionsWith [] []) [] [("PG_CONNECTION_STRING", plantedToken)]
        case (.databaseUrl) config of
          Nothing -> assertFailure "the configured connection string did not resolve"
          Just secret -> do
            let token = credentialToken secret
            assertBool "the exact bearer header should match" (matchesBearerHeader token ("Bearer " <> ByteString.pack (Text.unpack plantedToken)))
            assertBool "a different bearer header must not match" (not (matchesBearerHeader token "Bearer wrong"))
            fetched <- (.fetchToken) (staticTokenSource token)
            case fetched of
              Left _ -> assertFailure "a static token source failed"
              Right fetchedToken -> assertBool "the fetched token should remain usable without rendering" (matchesBearerHeader fetchedToken ("Bearer " <> ByteString.pack (Text.unpack plantedToken))),
      -- A failing resolution is the dangerous case: error renderings are where a
      -- raw value most easily escapes.
      testCase "a planted secret does not leak through a failing resolution" do
        let run =
              runWith
                (optionsWith [] [cliOverride databaseConnectionStringKey planted, cliOverride httpPortKey "not-a-port"])
                []
                []
        (.exitCode) run @?= resolutionExitCode
        assertAbsent "the failure message" ((.standardError) run),
      testCase "the schema itself never carries a value" do
        assertAbsent "the text schema" (renderSchemaText appConfigSchema)
        assertAbsent "the JSON schema" (renderSchemaJson appConfigSchema)
    ]

-- | A token no default, description, or key contains, so finding it anywhere is
-- unambiguous evidence of a leak.
planted :: Text
planted = "postgresql://user:s3cr3t-planted-token-42@db/shikigami"

plantedBytes :: ByteString
plantedBytes = "postgresql://user:s3cr3t-planted-token-42@db/shikigami"

plantedToken :: Text
plantedToken = "sink-s3cr3t-planted-token-42"

plantedTokenBytes :: ByteString
plantedTokenBytes = "sink-s3cr3t-planted-token-42"

-- | Resolve one source combination in every mode and prove the token is absent
-- from output, errors, and both resolution reports.
assertNoLeak :: (String, [Source], [(Text, Text)], [CliOverride]) -> IO ()
assertNoLeak (label, files, environment, sets) = do
  mapM_
    ( \mode -> do
        let run = runWith (optionsWith [] sets) {diagnosticMode = mode} files environment
        assertAbsent (label <> ", " <> show mode <> " stdout") ((.standardOutput) run)
        assertAbsent (label <> ", " <> show mode <> " stderr") ((.standardError) run)
    )
    [DescribeConfigText, DescribeConfigJson, ExplainText, ExplainJson, CheckConfig]
  let ResolveResult {report} = resolveAppConfig (optionsWith [] sets) files (emptyEnvironment environment)
  assertAbsent (label <> ", text report") (renderResolutionText report)
  assertAbsent (label <> ", JSON report") (renderResolutionJson report)

assertAbsent :: String -> Text -> IO ()
assertAbsent label rendered =
  assertBool
    (label <> " leaked the planted secret:\n" <> Text.unpack rendered)
    (not ("s3cr3t-planted-token-42" `Text.isInfixOf` rendered))

-- ── Helpers ─────────────────────────────────────────────────────────────────

-- | Resolve under the admin role — one of the two roles with no required keys —
-- so a precedence test is not also a requirement test. This was the server role
-- until @shikigami-server@'s readiness probe started pinging PostgreSQL and the
-- server acquired a required connection string.
resolveOrFail :: ConfigOptions -> [Source] -> [(Text, Text)] -> IO AppConfig
resolveOrFail options files environment =
  case configOf run of
    Just config -> pure config
    Nothing ->
      assertFailure
        ("expected a resolved configuration, got exit " <> show ((.exitCode) run) <> ":\n" <> Text.unpack ((.standardError) run))
  where
    run = runWith options files environment

runWith :: ConfigOptions -> [Source] -> [(Text, Text)] -> ConfigRun
runWith options files environment =
  appConfigRun AdminRole options (Right files) (emptyEnvironment environment)

-- | The environment source, built from an injected snapshot rather than the
-- real process environment, so a test never depends on the developer's shell.
emptyEnvironment :: [(Text, Text)] -> Source
emptyEnvironment values = environmentSource environmentBindings (snapshot values)

snapshot :: [(Text, Text)] -> EnvSnapshot
snapshot = envSnapshot

optionsWith :: [Source] -> [CliOverride] -> ConfigOptions
optionsWith sources sets =
  ConfigOptions
    { configPaths = [],
      namedSources = sources,
      overrides = sets,
      diagnosticMode = NoDiagnostic
    }

diagnosticOptions :: DiagnosticMode -> ConfigOptions
diagnosticOptions mode = (optionsWith [] []) {diagnosticMode = mode}

-- | The source a named flag such as @--broker@ contributes.
namedSource :: Text -> Key -> Text -> Source
namedSource spelling key value =
  case cliSources spelling [cliOverride key value] of
    [built] -> built
    other -> error ("one override should yield one source, got " <> show (length other))

-- | Parse YAML the way @--config PATH@ does, from bytes rather than a file.
yaml :: Text -> ByteString -> Source
yaml name bytes =
  either
    (\problems -> error ("test fixture " <> Text.unpack name <> " is not valid YAML: " <> show problems))
    id
    (decodeYamlSource (yamlSourceOptions name) bytes)

hasConfig :: ConfigRun -> Bool
hasConfig = maybe False (const True) . configOf

configOf :: ConfigRun -> Maybe AppConfig
configOf ConfigRun {resolved} = resolved

responseConfigurationTests :: TestTree
responseConfigurationTests =
  testGroup
    "response configuration admission"
    [ testCase "OpenAI requires its own matching credential" do
        let run = configRun [("behavior.provider", "openai"), ("behavior.model", chatModel)] NoDiagnostic
        run.exitCode @?= 4
        assertBool "missing OpenAI key named" ("credentials.providers.openai.api_key" `Text.isInfixOf` run.standardError),
      testCase "CLI promotion refuses without reading a login or requiring an HTTP key" do
        let run = configRun [("behavior.provider", "codex-cli")] CheckConfig
        run.exitCode @?= 4
        assertBool "remaining batch requirement named" ("bounded retained output" `Text.isInfixOf` run.standardError),
      testCase "HTTP options arrive typed at the shared builder boundary" do
        let run = configRun [("behavior.provider", "openai"), ("behavior.model", chatModel), ("credentials.providers.openai.api_key", "planted-api-secret"), ("behavior.options.timeout_ms", "1234"), ("behavior.options.seed", "42")] NoDiagnostic
        case run.resolved of
          Just AppConfig {behaviorProvider = UseHttp _ options _} -> do
            Options.timeoutMs options @?= Just 1234
            Options.seed options @?= Just 42
          _ -> assertFailure (Text.unpack run.standardError),
      testCase "unsupported Anthropic OpenAI-only option names its key" do
        let run = configRun [("behavior.provider", "anthropic"), ("credentials.providers.anthropic.api_key", "planted-api-secret"), ("behavior.options.seed", "42")] CheckConfig
        run.exitCode @?= 4
        assertBool "unsupported key named" ("behavior.options.seed" `Text.isInfixOf` run.standardError),
      testCase "headers and keys remain redacted in effective JSON reports" do
        let run = configRun [("behavior.provider", "anthropic"), ("credentials.providers.anthropic.api_key", "planted-api-secret"), ("behavior.options.headers", "{\"Authorization\":\"planted-header-secret\"}")] ExplainJson
        run.exitCode @?= 0
        assertBool "secrets leaked" (not ("planted-api-secret" `Text.isInfixOf` run.standardOutput) && not ("planted-header-secret" `Text.isInfixOf` run.standardOutput)),
      testCase "invalid deadlines and numeric ranges refuse" do
        mapM_
          (\(key, value) -> (configRun [("behavior.provider", "anthropic"), ("credentials.providers.anthropic.api_key", "fake"), (key, value)] CheckConfig).exitCode @?= 4)
          [("behavior.options.timeout_ms", "0"), ("behavior.options.timeout_ms", "-1"), ("behavior.options.temperature", "3"), ("behavior.options.top_p", "NaN")],
      testCase "unknown HTTP model refuses instead of substituting an alias" do
        (configRun [("behavior.provider", "openai"), ("behavior.model", "invented-model"), ("credentials.providers.openai.api_key", "fake")] CheckConfig).exitCode @?= 4
    ]
  where
    chatModel = case [Model.modelId m | m <- allModels, Model.api m == OpenAIChatCompletions, Model.provider m == "openai"] of
      m : _ -> m
      [] -> error "released Chat Completions catalog has no OpenAI model"
    configRun values diagnosticMode =
      appConfigRun
        RunBehaviorRole
        ConfigOptions {configPaths = [], namedSources = [], overrides = [cliOverride (either (error . show) id (parseKey key)) value | (key, value) <- values], diagnosticMode}
        (Right [])
        (environmentSource environmentBindings (envSnapshot []))

httpAuthTests :: TestTree
httpAuthTests =
  testGroup
    "HTTP authentication configuration"
    [ testCase "bearer mode requires a token" do
        let result = runWith (optionsWith [] [cliOverride httpAuthModeKey "bearer"]) [] []
        result.exitCode @?= resolutionExitCode
        assertBool "missing token key" ("http.auth.token" `Text.isInfixOf` result.standardError),
      testCase "short tokens fail without exposing their value" do
        let secret = "short-secret"
            result = runWith (optionsWith [] [cliOverride httpAuthModeKey "bearer"]) [] [("SHIKIGAMI_API_TOKEN", secret)]
        result.exitCode @?= resolutionExitCode
        assertBool "secret absent" (not (secret `Text.isInfixOf` (result.standardError <> result.standardOutput))),
      testCase "bearer mode resolves and diagnostics redact the token" do
        let secret = "0123456789abcdefXYZ"
            options = optionsWith [] [cliOverride httpAuthModeKey "bearer"]
        config <- resolveOrFail options [] [("SHIKIGAMI_API_TOKEN", secret)]
        case config.httpAuth of
          AuthBearer {caller} -> caller @?= (declarationCoordinate ("api-caller"))
          _ -> assertFailure "bearer mode missing"
        let result = runWith ((optionsWith [] [cliOverride httpAuthModeKey "bearer"]) {diagnosticMode = ExplainText}) [] [("SHIKIGAMI_API_TOKEN", secret)]
        assertBool "secret absent from explanation" (not (secret `Text.isInfixOf` (result.standardError <> result.standardOutput)))
    ]

objectiveConfigurationTests :: TestTree
objectiveConfigurationTests =
  testGroup
    "objective configuration"
    [ testCase "defaults disable tracking and deny agent creation" do
        defaultAppConfig.objectiveSettings @?= defaultObjectiveSettings,
      testCase "explicit recorded creation grants resolve without providers" do
        config <- resolveOrFail (optionsWith [] []) [] [("SHIKIGAMI_OBJECTIVES", "{\"enabled\":true,\"operator\":\"local-admin\",\"agentCreation\":[\"agent_worker\"]}")]
        config.objectiveSettings.enabled @?= ObjectivesEnabled
        fmap (\v -> either (error . show) id (parseOperatorId v)) (Just "local-admin") @?= config.objectiveSettings.operator
        map principalText config.objectiveSettings.agentCreation @?= ["agent_worker"],
      testCase "disabled tracking remains disabled with grants" do
        config <- resolveOrFail (optionsWith [] []) [] [("SHIKIGAMI_OBJECTIVES", "{\"enabled\":false,\"agentCreation\":[\"agent_worker\"]}")]
        config.objectiveSettings.enabled @?= ObjectivesDisabled,
      testCase "invalid operator and unrecorded creation identities fail loader" do
        forM_ ["{\"enabled\":true,\"operator\":\"\"}", "{\"agentCreation\":[\"worker\"]}", "{\"administration\":\"AdministerAll\"}"] \value ->
          (runWith (diagnosticOptions CheckConfig) [] [("SHIKIGAMI_OBJECTIVES", value)]).exitCode @?= resolutionExitCode
    ]

fixturePolicy :: (PolicyNumber a) => Integer -> a
fixturePolicy number = either (error . show) id (parsePolicyNumber number)

-- ── A pack setting, as a composed executable sees it ────────────────────────

probeSetting :: PackSetting
probeSetting =
  PackSetting
    { key = "probe.parity",
      environment = "SHIKIGAMI_PROBE_PARITY",
      description = "Which parity the probe pack prefers",
      expectation = "the word even or odd",
      shape = TextSetting,
      whenAbsent = Just SettingDefault {rule = "probe-even", reason = "Even unless an operator says otherwise", value = Aeson.String "even"},
      validate = \value -> if value `elem` [Aeson.String "even", Aeson.String "odd"] then Right () else Left "neither even nor odd"
    }

-- | A secret pack setting, as the Kikan binding's Shomei client secret is.
secretProbe :: PackSetting
secretProbe =
  PackSetting
    { key = "credentials.probe.secret",
      environment = "SHIKIGAMI_PROBE_SECRET",
      description = "A secret the probe pack reads",
      expectation = "a non-empty secret",
      shape = SecretTextSetting,
      whenAbsent = Nothing,
      validate = \value -> if value == Aeson.String "" then Left "empty" else Right ()
    }

probeKey :: Key
probeKey = either (error . show) id (parseKey "probe.parity")

composedRun :: ConfigOptions -> [(Text, Text)] -> ConfigRun
composedRun options environment =
  appConfigRunWith [probeSetting] AdminRole options (Right []) (environmentSource composedBindings (snapshot environment))
  where
    composedBindings = either (error . Text.unpack) id (environmentBindingsWith [probeSetting])

composedOrFail :: ConfigOptions -> [(Text, Text)] -> IO AppConfig
composedOrFail options environment =
  let run = composedRun options environment
   in maybe (assertFailure (Text.unpack run.standardError)) pure run.resolved

kizashiSignalKind, danwaConversationKind :: OutputKind
kizashiSignalKind = fixtureKind "kizashi.signal"
danwaConversationKind = fixtureKind "danwa.conversation"

channelNamed :: Text -> ApprovalChannel
channelNamed = either (error . Text.unpack) id . mkApprovalChannel
