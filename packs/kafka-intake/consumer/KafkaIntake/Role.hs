-- | The two consumer roles a distribution can build: one matches declared
-- stream agents against the @activity.v1@ stream, the other matches declared
-- event agents against a public integration-event topic, such as Danwa's
-- addressed messages. Both enqueue run jobs that any worker drains.
--
-- A distribution names each executable through 'ConsumerName'. The stock role
-- set has no consumer: a stock composition still runs a stream or event agent
-- addressed by @enqueue-run@, but nothing there reads a broker.
module KafkaIntake.Role
  ( ConsumerName (..),
    consumeStreamRoleInfo,
    consumeEventsRoleInfo,
    runConsumeStream,
    runConsumeEvents,
  )
where

import Data.Aeson ((.=))
import Data.Maybe (catMaybes)
import Data.Text (Text)
import Data.Text qualified as Text
import KafkaIntake (OnSupervisor, StreamConfig (..), subscribeActivityStream, subscribeIntegrationEventStream)
import Kiroku.Store.Connection (KirokuStore (..))
import Options.Applicative
import Settei.Optparse (cliOverride, cliSources, namedOption)
import Settei.Source (Source)
import Shikigami.Agent.Loader (enabledAgentsFromReport, loadAgentsLoud)
import Shikigami.Agent.Name (agentNameText)
import Shikigami.App (AppEnv (..))
import Shikigami.App.Config
  ( AppConfig,
    Role (EventConsumerRole, StreamConsumerRole),
    agentsDirectoryKey,
    kafkaActivityTopicKey,
    kafkaBrokerKey,
    kafkaEventsGroupKey,
    kafkaEventsTopicKey,
    kafkaIncludeAgentActorsKey,
    kafkaStreamGroupKey,
  )
import Shikigami.App.Config qualified as Config
import Shikigami.App.Config.Load (requireDatabaseUrl, withConfigOptions)
import Shikigami.App.Role (RoleInfo (..))
import Shikigami.Directory (DirectoryRuntime (..))
import Shikigami.Flow.Builtin (builtinPack)
import Shikigami.Flow.Pack (FlowPack (..), composeFlowRegistryOrExit, packDirectorySources, streamIntakeOf)
import Shikigami.Health.Supervision (superviseLoops)
import Shikigami.Health.Worker
  ( Heartbeats,
    LoopName (ConsumerLoop, DirectoryLoop),
    beat,
    clearReport,
    loopStaleAfter,
    loopStalenessTime,
    newHeartbeatsWithStaleness,
    registerReport,
    serveProbesWith,
    supervisedLoopVerdict,
  )
import Shikigami.Inspection.Consumer (consumerInspection)
import Shikigami.Inspection.Store (withObservedStore)
import Shikigami.Log qualified as Log
import Shikigami.Migrations (verifyShikigamiMigrations)
import Shikigami.Runtime (registerRuntimeCatalog, runtimeConnectionSettings)
import Shikigami.Telemetry (withRunTelemetry)
import Shikigami.Trigger.Enqueue (ensureRunQueue)
import Shikigami.Trigger.Intake (EventHit (..), StreamHit (..), ensureDeadLetterQueue)
import Shikigami.Workers.Config (directoryLoopRegistration, persistAgentLoadReport, startConversationChannels, startProcessDirectory)

-- ── The roles ───────────────────────────────────────────────────────────────

-- | What a distribution calls one of its consumers.
data ConsumerName = ConsumerName
  { -- | The executable, as its help, its errors and its flow registry name it.
    binary :: !Text,
    -- | The telemetry service name of the process.
    telemetryService :: !Text
  }

-- | The activity-stream consumer, composed with the distribution's packs
-- so a pack's stream hook has its say over the records that match its flows.
consumeStreamRoleInfo :: ConsumerName -> [FlowPack] -> RoleInfo
consumeStreamRoleInfo name packs =
  RoleInfo
    { binaryName = Text.unpack name.binary,
      role = StreamConsumerRole,
      packSettings = concatMap (.settings) packs,
      parserInfo =
        withConfigOptions
          (Text.unpack name.binary)
          "Consume the activity.v1 stream, match declared stream agents, enqueue run jobs"
          (pure (runConsumeStream name packs))
          streamConsumerSources
    }

-- | The integration-event consumer, composed with the distribution's packs so
-- that an agent whose event type a pack's conversation channel serves (the
-- Danwa pack's, for one) takes a conversation turn.
consumeEventsRoleInfo :: ConsumerName -> [FlowPack] -> RoleInfo
consumeEventsRoleInfo name packs =
  RoleInfo
    { binaryName = Text.unpack name.binary,
      role = EventConsumerRole,
      packSettings = concatMap (.settings) packs,
      parserInfo =
        withConfigOptions
          (Text.unpack name.binary)
          "Consume public integration events, match Event triggers, and enqueue run jobs"
          (pure (runConsumeEvents name packs))
          (sourcesOf [agentsOption, brokerOption, eventsTopicOption, eventsGroupOption])
    }

-- | Run the @activity.v1@ stream consumer; for each declared stream agent that
-- matches an incoming envelope, log the match and enqueue a run job (the
-- stream→queue path).
--
-- Broker, topic, consumer group, manifest directory and the feedback guard all
-- come from the resolved configuration under @kafka.*@ and @agents.directory@;
-- the @--broker@, @--topic@, @--group@, @--agents@ and
-- @--include-agent-actors@ flags are command-line sources for those keys.
--
-- The packs are composed beside the builtin pack. A pack's stream hook has a
-- say over the records that match its flows' agents (docs/adr/0129).
runConsumeStream :: ConsumerName -> [FlowPack] -> AppConfig -> IO ()
runConsumeStream name packs config = do
  logger <- Log.newStderrLogger Log.Info
  let include = (.kafkaIncludeAgentActors) config
      broker = (.kafkaBroker) config
      topic = (.kafkaActivityTopic) config
  connStr <- Config.revealSecretText <$> requireDatabaseUrl name.binary config
  verifyShikigamiMigrations connStr
  withRunTelemetry name.telemetryService \tr keiroMetrics shikigamiMetrics -> do
    let settings = runtimeConnectionSettings logger keiroMetrics connStr
    withObservedStore tr settings $ \st storeMetrics -> do
      registerRuntimeCatalog st
      let manifestDirectory = (.agentsDirectory) config
          storePool = pool st
      report <-
        loadAgentsLoud
          logger
          manifestDirectory
          ((.agentsStrict) config)
          (persistAgentLoadReport logger storePool manifestDirectory)
      agents <- enabledAgentsFromReport logger report
      Log.logInfo
        logger
        "stream.consumer.started"
        ["count" .= length agents, "topic" .= topic, "broker" .= broker]
      queueResult <- ensureRunQueue storePool
      case queueResult of
        Left err -> fail ("run-job queue reconciliation failed: " <> show err)
        Right () -> pure ()
      deadLetterResult <- ensureDeadLetterQueue storePool ((.kafkaDeadLetterQueue) config)
      case deadLetterResult of
        Left err -> fail ("stream dead-letter queue reconciliation failed: " <> show err)
        Right () -> pure ()
      let appEnv = AppEnv {connectionSettings = settings, tracer = tr, metrics = keiroMetrics, store = Just st}
          cfg =
            StreamConfig
              { broker = broker,
                topic = topic,
                consumerGroupId = (.kafkaStreamGroup) config,
                deadLetterQueue = (.kafkaDeadLetterQueue) config,
                inspection = consumerInspection (loopStalenessTime (loopStaleAfter ConsumerLoop)) config.inspection logger settings st storeMetrics
              }
          onHit StreamHit {agentName} = do
            let matched = ["agent" .= agentName, "topic" .= topic]
            Log.logInfo logger "stream.record.matched" matched
      registry <-
        newHeartbeatsWithStaleness
          ((ConsumerLoop, loopStaleAfter ConsumerLoop) : directoryLoopRegistration ((.directorySettings) config))
      DirectoryRuntime {handle = directory, refresher = directoryRefresher} <-
        startProcessDirectory (packDirectorySources packs config.packSettings) logger registry ((.directorySettings) config)
      flows <- composeFlowRegistryOrExit logger name.binary (builtinPack : packs)
      let intake = streamIntakeOf flows config.packSettings
          consumerLoop = subscribeActivityStream logger (consumerSupervisor registry) shikigamiMetrics appEnv directory intake cfg include agents onHit
          directoryLoops = maybe [] (pure . (DirectoryLoop,)) directoryRefresher
      serveProbesWith
        logger
        ((.httpHost) config)
        (Config.healthPortFor StreamConsumerRole config)
        storePool
        registry
        (superviseLoops logger ((ConsumerLoop, consumerLoop) : directoryLoops))

-- | Consume public integration events and enqueue matching @Trigger.Event@
-- agents. Use this for danwa's @danwa.message-addressed.v1@ topic, where the
-- Danwa pack's channel turns an addressed message into a conversation turn.
--
-- Broker, topic, consumer group and manifest directory come from
-- @kafka.broker@, @kafka.events.topic@, @kafka.groups.events@ and
-- @agents.directory@.
runConsumeEvents :: ConsumerName -> [FlowPack] -> AppConfig -> IO ()
runConsumeEvents name packs config = do
  logger <- Log.newStderrLogger Log.Info
  let broker = (.kafkaBroker) config
      topic = (.kafkaEventsTopic) config
  connStr <- Config.revealSecretText <$> requireDatabaseUrl name.binary config
  verifyShikigamiMigrations connStr
  withRunTelemetry name.telemetryService \tr keiroMetrics shikigamiMetrics -> do
    let settings = runtimeConnectionSettings logger keiroMetrics connStr
    withObservedStore tr settings $ \st storeMetrics -> do
      registerRuntimeCatalog st
      let manifestDirectory = (.agentsDirectory) config
          storePool = pool st
      report <-
        loadAgentsLoud
          logger
          manifestDirectory
          ((.agentsStrict) config)
          (persistAgentLoadReport logger storePool manifestDirectory)
      agents <- enabledAgentsFromReport logger report
      Log.logInfo
        logger
        "events.consumer.started"
        ["count" .= length agents, "topic" .= topic, "broker" .= broker]
      queueResult <- ensureRunQueue storePool
      case queueResult of
        Left err -> fail ("run-job queue reconciliation failed: " <> show err)
        Right () -> pure ()
      deadLetterResult <- ensureDeadLetterQueue storePool ((.kafkaDeadLetterQueue) config)
      case deadLetterResult of
        Left err -> fail ("stream dead-letter queue reconciliation failed: " <> show err)
        Right () -> pure ()
      let appEnv = AppEnv {connectionSettings = settings, tracer = tr, metrics = keiroMetrics, store = Just st}
          cfg =
            StreamConfig
              { broker = broker,
                topic = topic,
                consumerGroupId = (.kafkaEventsGroup) config,
                deadLetterQueue = (.kafkaDeadLetterQueue) config,
                inspection = consumerInspection (loopStalenessTime (loopStaleAfter ConsumerLoop)) config.inspection logger settings st storeMetrics
              }
          onHit EventHit {agentName, eventType, integrationMessageId} = do
            let matched =
                  [ "agent" .= agentName,
                    "event_type" .= eventType,
                    "topic" .= topic
                  ]
            Log.logInfo logger "events.record.matched" matched
            Log.logDebug logger "events.job.enqueued" (matched <> [Log.runIdKey .= (agentNameText agentName <> ":" <> integrationMessageId)])
      registry <-
        newHeartbeatsWithStaleness
          ((ConsumerLoop, loopStaleAfter ConsumerLoop) : directoryLoopRegistration ((.directorySettings) config))
      DirectoryRuntime {handle = directory, refresher = directoryRefresher} <-
        startProcessDirectory (packDirectorySources packs config.packSettings) logger registry ((.directorySettings) config)
      flows <- composeFlowRegistryOrExit logger name.binary (builtinPack : packs)
      channels <- startConversationChannels logger config.packSettings flows agents
      let consumerLoop = subscribeIntegrationEventStream logger (consumerSupervisor registry) shikigamiMetrics appEnv directory channels cfg agents onHit
          directoryLoops = maybe [] (pure . (DirectoryLoop,)) directoryRefresher
      serveProbesWith
        logger
        ((.httpHost) config)
        (Config.healthPortFor EventConsumerRole config)
        storePool
        registry
        (superviseLoops logger ((ConsumerLoop, consumerLoop) : directoryLoops))

-- | Turn the consumer's report of its own supervisor into a liveness verdict.
--
-- While a supervisor is running, its processor state is the honest answer, and
-- it is the only one that distinguishes a consumer idling on a quiet topic from
-- one wedged on a record it will never finish. A heartbeat cannot: there is
-- nothing to beat about when no record arrives, so an idle consumer would look
-- dead.
--
-- Between connections there is no supervisor to ask, so the loop falls back to
-- its heartbeat. Beating on each attempt is what keeps a broker outage looking
-- like a loop retrying rather than a loop wedged — and Kafka being unreachable
-- is deliberately not a reason to fail this process's probes, since restarting
-- it would not bring the broker back.
consumerSupervisor :: Heartbeats -> OnSupervisor
consumerSupervisor registry = \case
  Nothing -> do
    beat registry ConsumerLoop
    clearReport registry ConsumerLoop
  Just (master, processorId) ->
    registerReport registry ConsumerLoop (supervisedLoopVerdict ConsumerLoop master processorId)

-- ── Command-line configuration sources ──────────────────────────────────────

-- | Collect the flags that were actually given. An absent flag contributes no
-- source, which leaves a configuration file, the environment, or the declared
-- default in place.
sourcesOf :: [Parser (Maybe Source)] -> Parser [Source]
sourcesOf parsers = catMaybes <$> sequenceA parsers

-- | The stream consumer's flags.
streamConsumerSources :: Parser [Source]
streamConsumerSources =
  (<>)
    <$> sourcesOf [agentsOption, brokerOption, activityTopicOption, streamGroupOption]
    <*> includeAgentActorsSwitch

-- | @--include-agent-actors@ takes no value, so it cannot be a 'namedOption'.
-- Passing it contributes the same source a @--set@ override would, carrying the
-- literal @true@; not passing it contributes nothing, which leaves the
-- feedback-guard default in place.
includeAgentActorsSwitch :: Parser [Source]
includeAgentActorsSwitch =
  toSources
    <$> switch
      ( long "include-agent-actors"
          <> help "Match agent-produced activities too (meta-detectors; sets kafka.include_agent_actors)"
      )
  where
    toSources False = []
    toSources True = cliSources "--include-agent-actors" [cliOverride kafkaIncludeAgentActorsKey "true"]

agentsOption :: Parser (Maybe Source)
agentsOption =
  namedOption
    "--agents"
    agentsDirectoryKey
    (long "agents" <> metavar "DIR" <> help "Agents manifest directory (sets agents.directory)")

brokerOption :: Parser (Maybe Source)
brokerOption =
  namedOption
    "--broker"
    kafkaBrokerKey
    (long "broker" <> metavar "HOST:PORT" <> help "Kafka broker (sets kafka.broker)")

activityTopicOption :: Parser (Maybe Source)
activityTopicOption =
  namedOption
    "--topic"
    kafkaActivityTopicKey
    (long "topic" <> metavar "TOPIC" <> help "Activity topic (sets kafka.activity.topic)")

eventsTopicOption :: Parser (Maybe Source)
eventsTopicOption =
  namedOption
    "--topic"
    kafkaEventsTopicKey
    (long "topic" <> metavar "TOPIC" <> help "Integration-event topic (sets kafka.events.topic)")

streamGroupOption :: Parser (Maybe Source)
streamGroupOption =
  namedOption
    "--group"
    kafkaStreamGroupKey
    (long "group" <> metavar "GROUP" <> help "Consumer group id (sets kafka.groups.stream)")

eventsGroupOption :: Parser (Maybe Source)
eventsGroupOption =
  namedOption
    "--group"
    kafkaEventsGroupKey
    (long "group" <> metavar "GROUP" <> help "Consumer group id (sets kafka.groups.events)")
