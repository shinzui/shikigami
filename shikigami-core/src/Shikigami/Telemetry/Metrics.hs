-- | Provider-free metrics owned by Shikigami.
--
-- The process composition roots decide whether a real or no-op meter provider
-- backs these instruments. Recording code is therefore unconditional and does
-- not need a telemetry-enabled branch. Attribute sets are deliberately bounded:
-- no run ids, message ids, URLs, or error text belong on these instruments.
module Shikigami.Telemetry.Metrics
  ( ShikigamiMetrics (..),
    shikigamiInstrumentationLibrary,
    newShikigamiMetrics,
    recordRunStarted,
    recordRunCompleted,
    recordRunFailed,
    recordRunRetried,
    recordRunDeadLettered,
    recordQueueDepth,
    recordConsumerRecord,
    recordStreamDisposition,
    recordPackEvent,
    recordPackGauge,
    recordActionRecordEvent,
    recordPeerWakes,
    recordWakeDelay,
    recordCliSessionEnded,
  )
where

import Control.Monad.IO.Class (MonadIO, liftIO)
import Data.Int (Int64)
import Data.Text (Text)
import OpenTelemetry.Attributes
  ( Attributes,
    AttrsBuilder,
    addAttributesFromBuilder,
    attr,
    defaultAttributeLimits,
    emptyAttributes,
  )
import OpenTelemetry.Metric.Core
  ( Counter,
    Gauge,
    Histogram,
    Meter,
    counterAdd,
    defaultAdvisoryParameters,
    gaugeRecord,
    histogramRecord,
    meterCreateCounterInt64,
    meterCreateGaugeInt64,
    meterCreateHistogram,
  )
import OpenTelemetry.Trace.Core (InstrumentationLibrary (..))

-- | All Shikigami-owned instruments. Field names are direct and strict in
-- accordance with the repository record conventions.
data ShikigamiMetrics = ShikigamiMetrics
  { runsStarted :: !(Counter Int64),
    runsCompleted :: !(Counter Int64),
    runsFailed :: !(Counter Int64),
    runsRetried :: !(Counter Int64),
    runsDeadLettered :: !(Counter Int64),
    queueDepth :: !(Gauge Int64),
    consumerRecords :: !(Counter Int64),
    streamDispositions :: !(Counter Int64),
    packEvents :: !(Counter Int64),
    packGauges :: !(Gauge Int64),
    recordEvents :: !(Counter Int64),
    peerWakes :: !(Counter Int64),
    wakeDelay :: !Histogram,
    cliSessionsEnded :: !(Counter Int64)
  }

-- | Instrumentation scope shared by every process. Process identity belongs in
-- the OTel resource, while this scope identifies the library that records.
shikigamiInstrumentationLibrary :: InstrumentationLibrary
shikigamiInstrumentationLibrary =
  InstrumentationLibrary
    { libraryName = "shikigami",
      libraryVersion = "0.1.0.0",
      librarySchemaUrl = "",
      libraryAttributes = emptyAttributes
    }

-- | Construct all instruments once from the process meter.
newShikigamiMetrics :: (MonadIO m) => Meter -> m ShikigamiMetrics
newShikigamiMetrics meter = liftIO do
  runsStarted <- counter "shikigami.runs.started" "Run attempts admitted for dispatch."
  runsCompleted <- counter "shikigami.runs.completed" "Run attempts that completed successfully."
  runsFailed <- counter "shikigami.runs.failed" "Run attempts that failed."
  runsRetried <- counter "shikigami.runs.retried" "Failed run attempts scheduled for retry."
  runsDeadLettered <- counter "shikigami.runs.dead_lettered" "Failed run attempts sent to the dead-letter queue."
  queueDepth <- meterCreateGaugeInt64 meter "shikigami.queue.depth" (Just "{job}") (Just "Total run jobs queued or in flight.") defaultAdvisoryParameters
  consumerRecords <- counter "shikigami.consumer.records" "Kafka records delivered to a Shikigami processor."
  streamDispositions <- counter "shikigami.stream.dispositions" "Matched stream records a flow pack's hook evaluated or skipped, by pack and verdict."
  packEvents <- counter "shikigami.pack.events" "Events a flow pack's interpreter counted, by pack and event."
  recordEvents <- meterCreateCounterInt64 meter "shikigami.record.events" (Just "{event}") (Just "Action record events by kind and decision; append_failed counts refused unrecorded actions.") defaultAdvisoryParameters
  packGauges <- meterCreateGaugeInt64 meter "shikigami.pack.gauges" Nothing (Just "Levels a flow pack asked the worker to sample, by pack and gauge; absent until the pack has one to report.") defaultAdvisoryParameters
  peerWakes <- meterCreateCounterInt64 meter "shikigami.conversation.peer_wakes" (Just "{wake}") (Just "Peers that agents' replies asked to wake, by decision: granted or limit_reached.") defaultAdvisoryParameters
  wakeDelay <- meterCreateHistogram meter "shikigami.conversation.wake_delay_seconds" (Just "s") (Just "Time from the mention of an agent to the start of its turn, by whether a person or an agent wrote the message.") defaultAdvisoryParameters
  cliSessionsEnded <- meterCreateCounterInt64 meter "shikigami.cli_session.ended" (Just "{session}") (Just "Vendor CLI sessions that ended, by vendor and reason.") defaultAdvisoryParameters
  pure ShikigamiMetrics {cliSessionsEnded, peerWakes, wakeDelay, packGauges, runsStarted, runsCompleted, runsFailed, runsRetried, runsDeadLettered, queueDepth, consumerRecords, streamDispositions, packEvents, recordEvents}
  where
    counter name description =
      meterCreateCounterInt64 meter name (Just "{run}") (Just description) defaultAdvisoryParameters

recordRunStarted :: (MonadIO m) => ShikigamiMetrics -> Text -> Text -> m ()
recordRunStarted metrics agent trigger =
  recordRun ((.runsStarted) metrics) agent trigger Nothing

recordRunCompleted :: (MonadIO m) => ShikigamiMetrics -> Text -> Text -> m ()
recordRunCompleted metrics agent trigger =
  recordRun ((.runsCompleted) metrics) agent trigger (Just "completed")

recordRunFailed :: (MonadIO m) => ShikigamiMetrics -> Text -> Text -> m ()
recordRunFailed metrics agent trigger =
  recordRun ((.runsFailed) metrics) agent trigger (Just "failed")

recordRunRetried :: (MonadIO m) => ShikigamiMetrics -> Text -> Text -> m ()
recordRunRetried metrics agent trigger =
  recordRun ((.runsRetried) metrics) agent trigger (Just "retried")

recordRunDeadLettered :: (MonadIO m) => ShikigamiMetrics -> Text -> Text -> m ()
recordRunDeadLettered metrics agent trigger =
  recordRun ((.runsDeadLettered) metrics) agent trigger (Just "dead_lettered")

recordQueueDepth :: (MonadIO m) => ShikigamiMetrics -> Int64 -> m ()
recordQueueDepth metrics value = liftIO (gaugeRecord ((.queueDepth) metrics) value emptyAttributes)

recordConsumerRecord :: (MonadIO m) => ShikigamiMetrics -> Text -> m ()
recordConsumerRecord metrics topic =
  liftIO (counterAdd ((.consumerRecords) metrics) 1 (attributes (attr "topic" topic)))

-- | Closed tags only. No proposal, policy or activity identifier, excerpt or error
-- text belongs on these instruments.
-- | One matched stream record a pack's hook had a say over. Bounded tags
-- only: the pack's name, the verdict and the pack's own skip reason.
recordStreamDisposition :: (MonadIO m) => ShikigamiMetrics -> Text -> Text -> Maybe Text -> m ()
recordStreamDisposition metrics pack verdict reason =
  liftIO (counterAdd metrics.streamDispositions 1 (attributes (attr "pack" pack <> attr "verdict" verdict <> maybe mempty (attr "skip.reason") reason)))

-- | One event a pack's interpreter counted. The pack supplies the event name
-- and bounded attributes; the instrument and the @pack@ attribute are the
-- kernel's.
recordPackEvent :: (MonadIO m) => ShikigamiMetrics -> Text -> Text -> [(Text, Text)] -> m ()
recordPackEvent metrics pack event extra =
  liftIO (counterAdd metrics.packEvents 1 (attributes (attr "pack" pack <> attr "event" event <> foldMap (uncurry attr) extra)))

recordRun :: (MonadIO m) => Counter Int64 -> Text -> Text -> Maybe Text -> m ()
recordRun instrument agent trigger outcome =
  liftIO
    ( counterAdd
        instrument
        1
        ( attributes
            ( attr "agent.name" agent
                <> attr "trigger.kind" trigger
                <> maybe mempty (attr "outcome") outcome
            )
        )
    )

attributes :: AttrsBuilder -> Attributes
attributes = addAttributesFromBuilder defaultAttributeLimits emptyAttributes

-- | One sampled level of a pack's gauge. The pack names the gauge; the
-- instrument and the @pack@ attribute are the kernel's.
recordPackGauge :: (MonadIO m) => ShikigamiMetrics -> Text -> Text -> Int64 -> m ()
recordPackGauge metrics pack gauge level =
  liftIO (gaugeRecord metrics.packGauges level (attributes (attr "pack" pack <> attr "gauge" gauge)))

-- | Closed tags only: the record kind and the decision label (or @none@ for
-- an effect entry, @append_failed@ when the store refused the event).
recordActionRecordEvent :: (MonadIO m) => ShikigamiMetrics -> Text -> Text -> m ()
recordActionRecordEvent metrics kind decision =
  liftIO (counterAdd metrics.recordEvents 1 (attributes (attr "record.kind" kind <> attr "decision" decision)))

-- | Peers one reply asked to wake, all under one decision.
recordPeerWakes :: (MonadIO m) => ShikigamiMetrics -> Text -> Int64 -> m ()
recordPeerWakes metrics decision count =
  liftIO (counterAdd metrics.peerWakes count (attributes (attr "decision" decision)))

-- | How long a turn waited, from the mention to its start. The speaker is
-- @person@ or @agent@.
recordWakeDelay :: (MonadIO m) => ShikigamiMetrics -> Text -> Double -> m ()
recordWakeDelay metrics speaker seconds =
  liftIO (histogramRecord metrics.wakeDelay seconds (attributes (attr "speaker" speaker)))

-- | A vendor CLI session ended. The reason is one of the closed set of words
-- 'Shikigami.Behavior.CliSession.Bridge.sessionEndLabel' gives.
recordCliSessionEnded :: (MonadIO m) => ShikigamiMetrics -> Text -> Text -> m ()
recordCliSessionEnded metrics vendor reason =
  liftIO (counterAdd metrics.cliSessionsEnded 1 (attributes (attr "vendor" vendor <> attr "reason" reason)))
