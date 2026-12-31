-- | Composing a vendor CLI as a foreground run's model (plan 144).
--
-- When @behavior.provider@ names @claude-code@ or @codex@, the run opens the
-- session bridge before any reservation, registers its provider for
-- 'Shikigami.Behavior.CliSession.cliSessionApi', and releases it when the
-- run ends. Only the @local-operator@ tier composes it: a shared tier
-- refuses, naming the tier (ADR 0126). Every session event is logged, and
-- the start, a restart and the end of each session are appended to the
-- run's action record without any prompt or output text.
module Shikigami.Agent.CliSession
  ( RunProvider (..),
    noRunProvider,
    openRunProvider,
    locateRelay,
  )
where

import Baikai.Provider.Registry (registerApiProvider)
import Data.Aeson (Value, object, (.=))
import Data.IORef (atomicModifyIORef', newIORef, readIORef)
import Data.Text (Text)
import Data.Text qualified as Text
import Shikigami.App.Config (ProviderSelection (..))
import Shikigami.Behavior.CliSession (CliSessionSpec (..), cliVendorText)
import Shikigami.Behavior.CliSession.Bridge
import Shikigami.Log qualified as Log
import Shikigami.Trust.LocalOperator.Host (gateExecutable)
import Shikigami.Trust.Tier (TrustTier (LocalOperator), trustTierText)
import System.Directory (doesFileExist, findExecutable, getTemporaryDirectory)
import System.Environment (lookupEnv)
import System.FilePath ((</>))

-- | What a run's provider composed besides its behavior environment.
data RunProvider = RunProvider
  { -- | Ends every live session; runs when the run ends.
    release :: !(IO ()),
    -- | The run summary's line, when a CLI session served the run.
    summary :: !(IO (Maybe Text))
  }

noRunProvider :: RunProvider
noRunProvider = RunProvider {release = pure (), summary = pure Nothing}

-- | Open the session bridge when the selection is a vendor CLI; any other
-- selection needs nothing. @note@ appends one action-record entry.
openRunProvider :: Log.Logger -> TrustTier -> (Text -> Value -> IO ()) -> ProviderSelection -> IO (Either Text RunProvider)
openRunProvider logger tier note = \case
  UseCliSession spec
    | tier /= LocalOperator ->
        pure (Left ("behavior.provider=" <> cliVendorText spec.vendor <> " runs only under the local-operator tier (this run is " <> trustTierText tier <> ")"))
    | otherwise ->
        locateRelay >>= \case
          Nothing -> pure (Left "cannot find shikigami-local (set SHIKIGAMI_LOCAL, or put it beside this executable or on PATH); it serves the CLI session its tools")
          Just relay -> do
            runtime <- sessionDirectory
            -- Turns and calls, for the summary: each yield is one turn, and
            -- a session's final answer is one more.
            counts <- newIORef (0 :: Int, 0 :: Int)
            let emit event = do
                  logSessionEvent logger event
                  case event of
                    SessionStarted ref vendor version model -> note "cli-session.started" (object ["session" .= ref.session, "vendor" .= cliVendorText vendor, "version" .= version, "model" .= model])
                    SessionRestarted ref reason -> note "cli-session.restarted" (object ["session" .= ref.session, "reason" .= reason])
                    TurnYielded _ count -> atomicModifyIORef' counts (\(turns, seen) -> ((turns + 1, seen + count), ()))
                    SessionEnded ref end bytes _ -> do
                      case end of
                        Finished -> atomicModifyIORef' counts (\(turns, seen) -> ((turns + 1, seen), ()))
                        _ -> pure ()
                      note "cli-session.ended" (object ["session" .= ref.session, "reason" .= renderSessionEnd end, "bytes" .= bytes])
            opened <- openCliSessionBridge (defaultBridgeSettings runtime Relay {program = relay, arguments = ["mcp-bridge"]}) {emit} spec
            case opened of
              Left refusal -> pure (Left (renderBridgeRefusal refusal))
              Right (bridge, release) -> do
                registerApiProvider (cliSessionProvider bridge)
                pure
                  ( Right
                      RunProvider
                        { release,
                          summary = do
                            (turns, seen) <- readIORef counts
                            pure (Just ("cli-session: " <> cliVendorText spec.vendor <> " " <> bridgeVersion bridge <> ", " <> Text.pack (show turns) <> " turns, " <> Text.pack (show seen) <> " tool calls, usage reported once per session"))
                        }
                  )
  _ -> pure (Right noRunProvider)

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
