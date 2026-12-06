-- | @shikigami directory check@: load the configured principal directory once,
-- as a runtime does, and print what lifecycle admission decides.
--
-- It starts the directory through the same 'startDirectoryWith' path every
-- role uses, so the source, its validation, the freshness bound and the
-- decision are the runtime's own. A composed distribution offers its packs'
-- registered sources (the Kikan distribution's @meibo@); the stock command
-- offers only @disabled@ and @file@.
--
-- With @--watch@ it keeps refreshing at the configured interval and prints a
-- line whenever the snapshot, the source revision or the decision changes, or
-- a refresh fails. An operator uses it to observe a pause and a reactivation
-- arrive without restarting anything.
module Shikigami.Server.Command.Directory
  ( DirectoryCheckOptions (..),
    runDirectoryCheck,
    renderDecision,
  )
where

import Control.Concurrent (threadDelay)
import Control.Monad (forM_, unless, when)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.IO qualified as TIO
import Data.Time (NominalDiffTime, getCurrentTime, nominalDiffTimeToSeconds)
import Data.Time.Format.ISO8601 (iso8601Show)
import Shikigami.Agent.DeclarationValue (declarationCoordinate, declarationCoordinateText)
import Shikigami.App.Config (AppConfig (..))
import Shikigami.Directory
  ( DirectoryHandle,
    DirectoryRuntime (..),
    DirectorySnapshot (..),
    DirectorySourceRegistration,
    DirectorySources (..),
    DirectoryStatus (..),
    LifecycleDecision (..),
    PrincipalRecord (..),
    consultLifecycle,
    directoryPrincipals,
    directoryRefreshInterval,
    directorySnapshotVersionText,
    readDirectorySnapshot,
    readDirectoryStatus,
    refreshDirectory,
    renderDirectorySourceKind,
    startDirectoryWith,
  )
import Shikigami.Duration (durationTime)
import Shikigami.Log qualified as Log
import System.Exit (ExitCode (..), exitWith)
import System.IO (BufferMode (LineBuffering), hPutStrLn, hSetBuffering, stderr, stdout)

data DirectoryCheckOptions = DirectoryCheckOptions
  { -- | A declared principal id; authoritative, never resolved by handle.
    principal :: !(Maybe Text),
    -- | A handle, resolved as for a declaration without a principal id.
    handle :: !(Maybe Text),
    -- | Print every principal in the snapshot.
    list :: !Bool,
    -- | Keep refreshing and print changes until interrupted.
    watch :: !Bool
  }

-- | Exit 0 when the subject is admitted (or none was named), 3 when admission
-- refuses it, and 1 when the directory cannot start.
runDirectoryCheck :: [DirectorySourceRegistration] -> DirectoryCheckOptions -> AppConfig -> IO ()
runDirectoryCheck registrations options config = do
  hSetBuffering stdout LineBuffering
  let sources = DirectorySources {registrations, settings = config.packSettings}
  runtime <-
    startDirectoryWith sources Log.silentLogger (pure ()) config.directorySettings >>= \case
      Left problem -> do
        hPutStrLn stderr ("shikigami directory: the directory did not start: " <> Text.unpack problem)
        exitWith (ExitFailure 1)
      Right started -> pure started
  let directory = runtime.handle
  first <- observe directory
  TIO.putStrLn (renderSource first)
  TIO.putStrLn (renderSnapshot first)
  when options.list do
    principals <- directoryPrincipals directory
    forM_ principals \PrincipalRecord {principalId, handle, lifecycle} ->
      TIO.putStrLn ("principal " <> declarationCoordinateText principalId <> " handle=" <> declarationCoordinateText handle <> " lifecycle=" <> Text.toLower (Text.pack (show lifecycle)))
  forM_ first.decision (TIO.putStrLn . renderDecision)
  if options.watch
    then case directoryRefreshInterval config.directorySettings of
      Nothing -> TIO.putStrLn "watch: the directory is disabled; nothing refreshes"
      Just interval -> watchLoop directory (durationTime interval) first
    else forM_ first.decision \decision -> unless (admitted decision) (exitWith (ExitFailure 3))
  where
    subject = case (options.principal, options.handle) of
      (Just principalId, _) -> Just (Just (declarationCoordinate principalId), principalId)
      (Nothing, Just name) -> Just (Nothing, name)
      (Nothing, Nothing) -> Nothing

    observe directory = do
      status <- readDirectoryStatus directory
      snapshot <- readDirectorySnapshot directory
      decision <- traverse (uncurry (consultLifecycle directory)) subject
      pure Observation {status, snapshot, decision, refresh = Right ()}

    watchLoop :: DirectoryHandle -> NominalDiffTime -> Observation -> IO ()
    watchLoop directory interval previous = do
      threadDelay (ceiling (nominalDiffTimeToSeconds interval * 1_000_000))
      refreshed <- refreshDirectory directory
      current <- observe directory
      now <- getCurrentTime
      let stamp = Text.pack (iso8601Show now)
      -- A failure is printed when it starts or its reason changes, not on
      -- every retry; the retained snapshot keeps admitting until it is stale.
      case refreshed of
        Left problem | previous.refresh /= refreshed -> TIO.putStrLn (stamp <> " refresh failed: " <> problem)
        _ -> pure ()
      when (changed previous current) do
        TIO.putStrLn (stamp <> " " <> renderSnapshot current)
        forM_ current.decision (TIO.putStrLn . ((stamp <> " ") <>) . renderDecision)
      watchLoop directory interval current {refresh = refreshed}

data Observation = Observation
  { status :: !(Maybe DirectoryStatus),
    snapshot :: !DirectorySnapshot,
    decision :: !(Maybe LifecycleDecision),
    refresh :: !(Either Text ())
  }

changed :: Observation -> Observation -> Bool
changed previous current =
  previous.snapshot /= current.snapshot
    || fmap (.revision) previous.status /= fmap (.revision) current.status
    || previous.decision /= current.decision

admitted :: LifecycleDecision -> Bool
admitted = \case
  AllowRun _ -> True
  _ -> False

renderSource :: Observation -> Text
renderSource observation = case observation.status of
  Nothing -> "directory mode=disabled (compatibility: work is admitted without a verified principal)"
  Just status ->
    "directory source="
      <> renderDirectorySourceKind status.source
      <> maybe "" (\bound -> " max_snapshot_age=" <> seconds bound) status.maxSnapshotAge

renderSnapshot :: Observation -> Text
renderSnapshot observation =
  case observation.snapshot of
    DirectoryDisabledSnapshot {version} -> "snapshot disabled version=" <> directorySnapshotVersionText version
    DirectoryUnavailableSnapshot {version} ->
      "snapshot unavailable version="
        <> directorySnapshotVersionText version
        <> details
    DirectoryConfiguredSnapshot {version, principals} ->
      "snapshot principals="
        <> Text.pack (show (length principals))
        <> " version="
        <> directorySnapshotVersionText version
        <> details
  where
    details = case observation.status of
      Nothing -> ""
      Just status ->
        maybe "" (" revision=" <>) status.revision
          <> maybe "" ((" loaded_at=" <>) . Text.pack . iso8601Show) status.loadedAt
          <> maybe "" (" last_error=" <>) status.lastError

-- | One admission line: the decision, and why when it refuses.
renderDecision :: LifecycleDecision -> Text
renderDecision = \case
  AllowRun Nothing -> "admission admitted (directory disabled: compatibility identity, not verified)"
  AllowRun (Just record) -> "admission admitted " <> renderRecord record
  SkipRun record reason -> "admission refused " <> renderRecord record <> " reason=" <> quoted reason
  UnknownPrincipal identifier -> "admission refused principal=" <> identifier <> " reason=" <> quoted "unknown principal"
  DirectoryUnavailable problem -> "admission refused reason=" <> quoted ("directory unavailable: " <> problem)
  where
    renderRecord PrincipalRecord {principalId, handle, lifecycle} =
      "principal="
        <> declarationCoordinateText principalId
        <> " handle="
        <> declarationCoordinateText handle
        <> " lifecycle="
        <> Text.toLower (Text.pack (show lifecycle))
    quoted value = "\"" <> value <> "\""

seconds :: NominalDiffTime -> Text
seconds value = Text.pack (show (floor (nominalDiffTimeToSeconds value) :: Integer)) <> "s"
