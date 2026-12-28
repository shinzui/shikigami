{-# LANGUAGE ViewPatterns #-}

-- | Transaction barriers for an isolated migrated test store only. An interrupted
-- writer is discarded before its caller can observe the transaction result.
module Shikigami.RecoveryBoundary where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (poll, wait, withAsync)
import Control.Exception
import Control.Monad (unless, void, when)
import Data.Aeson (Value)
import Data.Aeson qualified as A
import Data.IORef
import Data.Maybe (isJust)
import Data.Text (Text)
import Data.Time (UTCTime)
import Effectful (Eff, liftIO)
import Effectful.Dispatch.Dynamic (interpose, passthrough)
import Hasql.Transaction qualified as Tx
import Keiro.Workflow (WorkflowId, WorkflowName, unWorkflowId, unWorkflowName)
import Keiro.Workflow.Schema (lookupStepResultTx)
import Kiroku.Store.Effect (Store (..))
import Kiroku.Store.Transaction (runTransaction)
import Shikigami.App (AppEffects, AppEnv (..), runAppIO)
import Shikigami.Process.Attempt (AttemptResult)
import Shikigami.Process.Local
import Shikigami.Workflow.Identity (knownWorkflowId)
import System.Directory (doesFileExist, getFileSize)
import System.FilePath ((</>))
import Test.Tasty.HUnit (assertFailure, (@?=))

data Side = Before | After deriving stock (Eq, Show)

data Point = Journal WorkflowName WorkflowId Text | External FilePath | Intent WorkflowId | Effect WorkflowId | Commit WorkflowId | Answer WorkflowId deriving stock (Eq, Show)

data Cut = Cut Side Point deriving stock (Eq, Show)

newtype Interrupted = Interrupted Cut deriving stock (Show)

instance Exception Interrupted where
  toException = asyncExceptionToException
  fromException = asyncExceptionFromException

type Schedule = IORef [Cut]

next :: Schedule -> IO (Maybe Cut)
next schedule = do
  remaining <- readIORef schedule
  pure case remaining of [] -> Nothing; cut : _ -> Just cut

interrupt :: Schedule -> Cut -> IO a
interrupt schedule cut = do
  removed <- atomicModifyIORef' schedule \case
    actual : rest -> (rest, Just actual)
    [] -> ([], Nothing)
  removed @?= Just cut
  throwIO (Interrupted cut)

-- Only observe the chosen projection. Before rolls the actual write back
-- with its coupled facts, after loses the acknowledgement of a real commit.
-- The witness uses a fresh pool outside the intercepted interpreter.
observe :: AppEnv -> Schedule -> Eff AppEffects a -> Eff AppEffects a
observe env schedule = interpose @Store \local op -> do
  selected <- liftIO (next schedule)
  case (selected, op) of
    (Just cut@(Cut side (Journal (unWorkflowName -> name) (unWorkflowId -> wid) key)), RunTransaction action) -> do
      let present = isJust <$> lookupStepResultTx wid name 0 key
      (result, crossed) <-
        passthrough
          local
          ( RunTransaction do
              old <- present
              value <- action
              changed <- if old then pure False else present
              when (changed && side == Before) Tx.condemn
              pure (value, changed)
          )
      when crossed $ liftIO do
        committed <- runAppIO env {store = Nothing} (runTransaction present)
        either (fail . show) (@?= (side == After)) committed
        interrupt schedule cut
      pure result
    _ -> passthrough local op

-- A test launcher acknowledges a barrier immediately before or after its
-- effect. A private reaper retains the real process handle. On loss of the
-- driver, it lets the command finish but never journals the return value.
aroundAttempt :: Schedule -> Text -> FilePath -> UTCTime -> IO (AttemptResult Value) -> IO (AttemptResult Value)
aroundAttempt schedule child dir deadline action = do
  let wid = knownWorkflowId child
      files = attemptFiles dir
      ready = dir </> "blocked"
      release = dir </> "release"
      awaitBarrier worker = do
        blocked <- doesFileExist ready
        launched <- doesFileExist files.launch
        unless (blocked && launched) do
          poll worker >>= \case
            Just _ -> assertFailure "launcher passed the barrier"
            Nothing -> threadDelay 10000 >> awaitBarrier worker
  next schedule >>= \case
    Just cut@(Cut side (Intent target)) | target == wid -> do
      doesFileExist files.intent >>= (@?= False)
      case side of
        Before -> interrupt schedule cut
        After -> runAttempt dir deadline A.decodeStrict quietHooks do
          doesFileExist files.intent >>= (@?= True)
          doesFileExist files.launch >>= (@?= False)
          interrupt schedule cut
    Just cut@(Cut side (Effect target)) | target == wid -> do
      writeFile (dir </> "stop") (show side <> "\n")
      withAsync action \worker -> flip finally (writeFile release "" >> void (wait worker)) do
        awaitBarrier worker
        doesFileExist (dir </> "effect") >>= (@?= (side == After))
        getFileSize files.result >>= (@?= 0)
        interrupt schedule cut
    _ -> action

-- The public decision write includes its wake step. Bind the selected
-- review to its private token only in memory after durable allocation.
armAnswer :: Schedule -> WorkflowName -> WorkflowId -> Text -> IO ()
armAnswer schedule name wid key =
  atomicModifyIORef' schedule \case
    Cut side (Answer target) : rest | target == wid -> (Cut side (Journal name wid key) : rest, ())
    rest -> (rest, ())

at :: Schedule -> Side -> Point -> IO () -> IO ()
at schedule side point proof = do
  let cut = Cut side point
  selected <- next schedule
  when (selected == Just cut) (proof >> interrupt schedule cut)
