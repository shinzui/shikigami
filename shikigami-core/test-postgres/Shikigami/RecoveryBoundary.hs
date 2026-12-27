-- | Transaction barriers for an isolated migrated test store only. An interrupted
-- writer is discarded before its caller can observe the transaction result.
module Shikigami.RecoveryBoundary where

import Control.Exception
import Control.Monad (when)
import Data.IORef
import Data.Maybe (isJust)
import Data.Text (Text)
import Effectful (Eff, liftIO)
import Effectful.Dispatch.Dynamic (interpose, passthrough)
import Hasql.Transaction qualified as Tx
import Keiro.Workflow (WorkflowId (..), WorkflowName (..))
import Keiro.Workflow.Schema (lookupStepResultTx)
import Kiroku.Store.Effect (Store (..))
import Kiroku.Store.Transaction (runTransaction)
import Shikigami.App (AppEffects, AppEnv (..), runAppIO)
import Test.Tasty.HUnit ((@?=))

data Side = Before | After deriving stock (Eq, Show)

data Point = Journal WorkflowName WorkflowId Text | External FilePath deriving stock (Eq, Show)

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
    (Just cut@(Cut side (Journal (WorkflowName name) (WorkflowId wid) key)), RunTransaction action) -> do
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
