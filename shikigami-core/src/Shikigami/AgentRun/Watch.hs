{-# LANGUAGE RankNTypes #-}

-- | One registry per store, display authority, evidence source and set of
-- options. Subscribers can only name a run inside that immutable scope.
module Shikigami.AgentRun.Watch
  ( Limits (..),
    localLimits,
    Source (..),
    storeSource,
    Budget (..),
    localBudget,
    Registry,
    withRegistry,
    counts,
    Event (..),
    Sink (..),
    Subscription,
    attach,
    release,
    withViewer,
    next,
    Viewer,
    QueueLimits (..),
    localQueue,
  )
where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Async
import Control.Concurrent.MVar
import Control.Concurrent.STM
import Control.Exception
import Control.Monad (forM_, forever, join, unless, when)
import Data.Aeson (encode)
import Data.ByteString.Lazy qualified as LBS
import Data.Map.Strict ((!))
import Data.Map.Strict qualified as M
import Data.Maybe (isJust)
import Data.Time
import Data.UUID qualified as UUID
import Data.UUID.V4 qualified as UUID
import Keiro.Wake qualified as Wake
import Keiro.Workflow (WorkflowId, unWorkflowId)
import Kiroku.Store.Connection (KirokuStore)
import Shikigami.AgentRun.Explanation qualified as E
import Shikigami.AgentRun.TaskGraph qualified as G
import Streamly.Data.Fold qualified as Fold
import Streamly.Data.Stream qualified as Stream
import System.Timeout (timeout)

data Limits = Limits {views :: !Int, subscribers :: !Int, interval :: !Int, fallback :: !Int}

data QueueLimits = QueueLimits {frames :: !Int, frameBytes :: !Int, queuedBytes :: !Int}

localLimits :: Limits
localLimits = Limits 1 1 100000 1000000

localQueue :: QueueLimits
localQueue = QueueLimits 16 262144 524288

data Source = Source
  { policy :: !G.Policy,
    observe :: !(WorkflowId -> IO (Either E.Failure E.Explanation)),
    clock :: !(IO UTCTime),
    wake :: !(IO Wake.WakeSignal),
    beforeSample :: !(IO ())
  }

storeSource :: KirokuStore -> Maybe E.LocalEvidence -> Source
storeSource store local =
  Source
    (maybe G.Inspection (const G.Local) local)
    (\wid -> E.explainRun store wid getCurrentTime local)
    getCurrentTime
    (Wake.wakeSignalFromStore store)
    (pure ())

newtype Budget = Budget (forall a. IO a -> IO (Maybe a))

-- One permitted view in the local host, hence at most one read.
localBudget :: Budget
localBudget = Budget (timeout 5000000)

data Event = Deliver !G.Frame !Bool !(Maybe UTCTime) | Stale | Refused !E.Failure | Resync | TooLarge
  deriving stock (Eq, Show)

-- Preparation runs inside admission. The returned transaction must never
-- wait for space. False asks the producer to detach this viewer.
data Sink = Sink {prepare :: !(Event -> IO (STM Bool)), invalidate :: !(Event -> STM ())}

data Phase = Pending | Live | Invalid deriving stock (Eq)

type Members = M.Map Integer (Phase, Sink)

data Worker = Worker {thread :: !(Async ()), members :: !(TVar Members)}

data Registry = Registry
  { limits :: !Limits,
    source :: !Source,
    budget :: !Budget,
    workers :: !(MVar (M.Map WorkflowId Worker)),
    active :: !(TVar Int),
    counter :: !(TVar Integer),
    tick :: !(TVar Integer)
  }

data Subscription = Subscription !Registry !WorkflowId !Worker !Integer

counts :: Registry -> IO (Int, Int)
counts r = withMVar r.workers \ws -> atomically do
  n <- readTVar r.active
  total <- sum <$> traverse (fmap M.size . readTVar . (.members)) ws
  pure (n, total)

withRegistry :: Limits -> Source -> Budget -> (Registry -> IO a) -> IO a
withRegistry limits source budget use = do
  when
    (minimum [limits.views, limits.subscribers, limits.interval, limits.fallback] <= 0 || limits.interval > limits.fallback)
    (fail "invalid watch limits")
  r <- Registry limits source budget <$> newMVar M.empty <*> newTVarIO 0 <*> newTVarIO 0 <*> newTVarIO 0
  let stop = modifyMVarMasked_ r.workers \ws -> mapM_ (cancel . (.thread)) ws >> pure M.empty
  withAsync (pump r) \a -> link a >> use r `finally` stop

pump :: Registry -> IO ()
pump r = forever do
  let untilCount f = atomically (readTVar r.active >>= check . f)
  untilCount (> 0)
  signal <- r.source.wake
  race_ (untilCount (== 0)) $ forever do
    why <- signal.waitForWake r.limits.fallback
    when (why == Wake.WokenByNotify) (atomically (modifyTVar' r.tick (+ 1)))

-- Serialize allocation and last-detach joins, never reads or delivery.
attach :: Registry -> WorkflowId -> Sink -> IO (Maybe Subscription)
attach r wid sink = modifyMVarMasked r.workers \allWorkers -> do
  ws <- M.traverseMaybeWithKey (\_ w -> poll w.thread >>= \case Nothing -> pure (Just w); Just _ -> pure Nothing) allWorkers
  total <- atomically (sum <$> traverse (fmap M.size . readTVar . (.members)) ws)
  i <- atomically (modifyTVar' r.counter (+ 1) >> readTVar r.counter)
  let add w = Just (Subscription r wid w i)
  if total >= r.limits.subscribers
    then pure (ws, Nothing)
    else case M.lookup wid ws of
      Just w -> do
        attached <- atomically do
          current <- readTVar w.members
          if M.null current
            then pure Nothing
            else do
              writeTVar w.members (M.insert i (Pending, sink) current)
              pure (add w)
        pure (ws, attached)
      Nothing | M.size ws >= r.limits.views -> pure (ws, Nothing)
      Nothing -> do
        members <- newTVarIO (M.singleton i (Pending, sink))
        atomically (modifyTVar' r.active (+ 1))
        let retire = atomically do
              remaining <- readTVar members
              forM_ remaining \(_, s) -> s.invalidate (Refused E.Unavailable)
              writeTVar members M.empty
              modifyTVar' r.active (subtract 1)
        thread <- asyncWithUnmask (\unmask -> unmask (produce r wid members) `finally` retire) `onException` retire
        let w = Worker thread members
        pure (M.insert wid w ws, add w)

release :: Subscription -> IO ()
release (Subscription r wid w i) = modifyMVarMasked_ r.workers \ws -> do
  empty <- atomically (modifyTVar' w.members (M.delete i) >> M.null <$> readTVar w.members)
  case M.lookup wid ws of
    Just current | current.members == w.members && empty -> cancel w.thread >> pure (M.delete wid ws)
    _ -> pure ws

data Cache = Cache !G.Aliases !G.Position !(Maybe G.Graph)

sample :: Registry -> WorkflowId -> Cache -> Members -> IO (Either E.Failure (Cache, Bool, M.Map Integer (STM Bool)))
sample r wid (Cache refs pos previous) batch = do
  readResult <- r.source.observe wid
  case readResult >>= project of
    Left err -> pure (Left err)
    Right (graph, refs') -> do
      let delta = previous >>= \a -> G.change (pos, a) graph
          position = if isJust previous && not (isJust delta) then pos else G.Position pos.stream (pos.serial + 1)
          full = G.Snapshot position graph
          end = G.terminal graph
          due = G.expiry graph
          prepare (phase, sink) = case if phase == Live then delta else Just full of
            Nothing -> pure (pure True)
            Just f -> sink.prepare (Deliver f end due)
      offers <- traverse prepare batch
      now <- r.source.clock
      if maybe False (<= now) due
        then pure (Left E.Unavailable)
        else pure (Right (Cache refs' position (Just graph), end, offers))
  where
    project e
      | e.root.identifier == unWorkflowId wid = G.project r.source.policy refs e
      | otherwise = Left E.InvalidHistory

produce :: Registry -> WorkflowId -> TVar Members -> IO ()
produce r wid members = do
  stream <- UUID.toText <$> UUID.nextRandom
  seen <- newTVarIO 0
  cache <- newTVarIO (Cache G.emptyAliases (G.Position stream 0) Nothing)
  let Budget run = r.budget
      step first = do
        done <- M.null <$> readTVarIO members
        if done then pure Nothing else refresh first
      refresh first = do
        unless first (threadDelay r.limits.interval)
        old <- readTVarIO cache
        timer <- registerDelay (r.limits.fallback - r.limits.interval)
        let pending (phase, _) = phase == Pending
        atomically do
          ms <- readTVar members
          changed <- (/=) <$> readTVar r.tick <*> readTVar seen
          elapsed <- readTVar timer
          check (first || elapsed || changed || any pending ms || M.null ms)
        r.source.beforeSample
        batch <- atomically do
          readTVar r.tick >>= writeTVar seen
          readTVar members
        if M.null batch
          then pure Nothing
          else do
            result <-
              try (run (sample r wid old batch)) >>= \case
                Left err
                  | Just (_ :: SomeAsyncException) <- fromException err -> throwIO err
                  | otherwise -> pure (Left E.Unavailable)
                Right answer -> pure (maybe (Left E.Unavailable) id answer)
            pure (Just ((batch, result), False))
      publish (batch, result) = atomically do
        current <- readTVar members
        let later = M.difference current batch
            present = M.intersection current batch
            refuse err (_, s) = s.invalidate (Refused err)
        case result of
          Left E.Unavailable -> do
            -- Keep the stream coordinate and alias allocator, never the
            -- invalidated graph. Recovery is a full replacement for everyone.
            modifyTVar' cache (\(Cache refs pos _) -> Cache refs pos Nothing)
            forM_ present \entry@(phase, s) -> case phase of
              Pending -> refuse E.Unavailable entry
              Live -> s.invalidate Stale
              Invalid -> pure ()
            writeTVar members (later <> M.map (\(_, s) -> (Invalid, s)) (M.filter ((/= Pending) . fst) present))
          Left err -> mapM_ (refuse err) present >> writeTVar members later
          Right (fresh, end, offers) -> do
            writeTVar cache fresh
            kept <-
              M.traverseMaybeWithKey
                ( \i (_, s) -> do
                    ok <- offers ! i
                    pure (if ok && not end then Just (Live, s) else Nothing)
                )
                present
            -- A join during a terminal read still needs its own fresh sample.
            -- Only the viewers in this batch have received a final verdict.
            writeTVar members (later <> kept)
  Stream.fold Fold.drain (Stream.mapM publish (Stream.unfoldrM step True))

-- A local queue has a separate control slot. Overflow makes it permanently
-- unusable, even if a concurrent dequeue would free enough space later.
data Viewer = Viewer (IO UTCTime) (TVar Mailbox) (TVar (Maybe UTCTime))

data Mailbox = Open !Integer ![(Event, Integer)] | Closed !(Maybe Event)

withViewer :: Registry -> QueueLimits -> WorkflowId -> (Viewer -> IO a) -> IO a
withViewer r limits wid use = do
  when (min limits.frames limits.frameBytes <= 0 || limits.queuedBytes < limits.frameBytes) (fail "invalid queue limits")
  box <- newTVarIO (Open 0 [])
  due <- newTVarIO Nothing
  let invalidate event =
        readTVar box >>= \case
          Closed _ -> pure ()
          Open _ _ -> writeTVar box (if event == Stale then Open 0 [(Stale, 0)] else Closed (Just event))
      prepare event@(Deliver frame _ _) = do
        size <- toInteger <$> evaluate (LBS.length (LBS.take (fromIntegral limits.frameBytes + 1) (encode frame)))
        pure $
          readTVar box >>= \case
            Closed _ -> pure False
            Open bytes queue
              | size > toInteger limits.frameBytes -> invalidate TooLarge >> pure False
              | bytes + size > toInteger limits.queuedBytes || length queue >= limits.frames -> invalidate Resync >> pure False
              | otherwise -> writeTVar box (Open (bytes + size) (queue <> [(event, size)])) >> pure True
      prepare event = pure (invalidate event >> pure False)
  bracket (attach r wid (Sink prepare invalidate)) (mapM_ release) \subscription -> do
    unless (isJust subscription) (atomically (invalidate (Refused E.Unavailable)))
    use (Viewer r.source.clock box due)

-- Keep the last displayed action on a timer independent of any in-flight
-- read. Reattach after expiry, also checking the deadline on queued frames.
next :: Viewer -> IO (Maybe Event)
next (Viewer clock box due) = do
  now <- clock
  deadline <- readTVarIO due
  alarm <- traverse (\d -> registerDelay (ceiling (max 0 (min 3600 (diffUTCTime d now)) * 1000000))) deadline
  result <-
    atomically $
      ( readTVar box >>= \case
          Closed event -> writeTVar box (Closed Nothing) >> pure (Just event)
          Open _ [] -> retry
          Open bytes ((event, size) : rest) -> do
            writeTVar box (case event of Deliver _ True _ -> Closed Nothing; _ -> Open (bytes - size) rest)
            pure (Just (Just event))
      )
        `orElse` (maybe retry (\t -> readTVar t >>= check >> pure Nothing) alarm)
  delivered <- clock
  let expired = maybe False (<= delivered)
      reset = atomically (writeTVar box (Closed Nothing) >> writeTVar due Nothing) >> pure (Just Resync)
  case result of
    Nothing
      | expired deadline -> reset
      | otherwise -> next (Viewer clock box due)
    Just (Just (Deliver _ _ d))
      | expired d || expired deadline -> reset
      | otherwise -> atomically (writeTVar due d) >> pure (join result)
    Just event -> atomically (writeTVar due Nothing) >> pure event
