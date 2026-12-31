-- | Composing a vendor CLI as a process's model (plans 144 and 183).
--
-- A foreground @shikigami agent run@ opens the session bridge for its one
-- run, and a @local-operator@ worker opens one for all of its runs. Both do
-- it here: decide whether the tier may use a vendor login, find the relay,
-- open the bridge, which checks the vendor's version and login, and register
-- its provider for 'Shikigami.Behavior.CliSession.cliSessionApi'.
module Shikigami.Behavior.CliSession.Host
  ( admitCliSession,
    openSessionProvider,
    locateRelay,

    -- * A worker's bounds
    SessionBounds (..),
    workerSessionBounds,
    boundedBy,
  )
where

import Baikai.Provider.Registry (registerApiProvider)
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Time (NominalDiffTime)
import Shikigami.Behavior.CliSession (CliSessionSpec (..), cliVendorText)
import Shikigami.Behavior.CliSession.Bridge
import Shikigami.Trust.LocalOperator.Host (gateExecutable)
import Shikigami.Trust.Tier (TrustTier (LocalOperator), trustTierText)
import System.Directory (doesFileExist, findExecutable, getTemporaryDirectory)
import System.Environment (lookupEnv)
import System.FilePath ((</>))

-- | Whether a process may use a vendor login as its model, or why not. The
-- first argument names the process, as in @this run@. A login belongs to one
-- person, so only the tier in which that person owns the host and the
-- declarations may use it.
admitCliSession :: Text -> TrustTier -> CliSessionSpec -> Either Text ()
admitCliSession process tier spec
  | tier == LocalOperator = Right ()
  | otherwise = Left ("behavior.provider=" <> cliVendorText spec.vendor <> " runs only under the local-operator tier (" <> process <> " is " <> trustTierText tier <> ")")

-- | Find the relay, open a bridge and register it as the process's provider.
-- The result ends every session it started. The caller has already asked
-- 'admitCliSession'.
openSessionProvider :: (BridgeSettings -> BridgeSettings) -> (SessionEvent -> IO ()) -> CliSessionSpec -> IO (Either Text (SessionBridge, IO ()))
openSessionProvider adjust emit spec =
  locateRelay >>= \case
    Nothing -> pure (Left "cannot find shikigami-local (set SHIKIGAMI_LOCAL, or put it beside this executable or on PATH); it serves the CLI session its tools")
    Just relay -> do
      runtime <- sessionDirectory
      openCliSessionBridge (adjust (defaultBridgeSettings runtime Relay {program = relay, arguments = ["mcp-bridge"]})) {emit} spec >>= \case
        Left refusal -> pure (Left (renderBridgeRefusal refusal))
        Right (bridge, release) -> do
          registerApiProvider (cliSessionProvider bridge)
          pure (Right (bridge, release))

-- | What bounds the sessions of a process that serves many runs.
data SessionBounds = SessionBounds
  { turnMilliseconds :: !Int,
    silentMilliseconds :: !Int,
    sessionLimit :: !Int
  }
  deriving stock (Eq, Show)

-- | A worker's bounds from its run timeout and its execution capacity. A
-- turn must end before the worker's own timeout cancels the call, so that
-- the run learns why; a silent session is started again after half a turn,
-- which leaves the second start as long as the first.
workerSessionBounds :: NominalDiffTime -> Int -> CliSessionSpec -> Either Text SessionBounds
workerSessionBounds runTimeout execution spec
  | longest < margin =
      Left ("worker.run_timeout_seconds leaves a CLI session's turn less than " <> seconds margin <> "; set it to at least " <> seconds (2 * margin))
  | turnMilliseconds > longest =
      Left ("behavior.options.timeout_ms is " <> Text.pack (show turnMilliseconds) <> ", and worker.run_timeout_seconds allows a CLI session's turn at most " <> Text.pack (show longest))
  | otherwise = Right SessionBounds {turnMilliseconds, silentMilliseconds = turnMilliseconds `div` 2, sessionLimit = max 8 execution}
  where
    -- The executor never lets a model call run longer than 3500 seconds.
    longest = min 3500000 (floor (runTimeout * 1000)) - margin
    margin = 30000 :: Int
    turnMilliseconds = fromMaybe longest spec.turnDeadline
    seconds milliseconds = Text.pack (show (milliseconds `div` 1000)) <> " seconds"

boundedBy :: SessionBounds -> BridgeSettings -> BridgeSettings
boundedBy bounds settings =
  settings
    { turnMilliseconds = bounds.turnMilliseconds,
      silentMilliseconds = bounds.silentMilliseconds,
      sessionLimit = bounds.sessionLimit
    }

-- | Where session directories go: @XDG_RUNTIME_DIR@, else the per-user
-- temporary directory. Not the state directory: a socket path is at most
-- 104 bytes on macOS, and a state directory can be longer.
sessionDirectory :: IO FilePath
sessionDirectory = do
  runtime <- lookupEnv "XDG_RUNTIME_DIR"
  base <- maybe getTemporaryDirectory pure runtime
  pure (base </> "shikigami")

-- | The @shikigami-local@ the CLI runs as its MCP server, found as the
-- coding-agent gate finds it ('gateExecutable'), when it exists.
locateRelay :: IO (Maybe FilePath)
locateRelay = do
  candidate <- gateExecutable
  if '/' `elem` candidate
    then do
      exists <- doesFileExist candidate
      pure (if exists then Just candidate else Nothing)
    else findExecutable candidate
