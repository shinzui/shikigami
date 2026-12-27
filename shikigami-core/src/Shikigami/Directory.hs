{-# LANGUAGE DataKinds #-}

-- | A small, atomically refreshed view of Meibo principals.
--
-- The runtime deliberately consumes a narrow projection rather than Meibo's
-- complete wire type.  That keeps lifecycle enforcement independent of fields
-- Shikigami does not use and gives the file-backed development source the same
-- semantics as a live source.  The kernel owns the port: the file source, the
-- freshness bound and atomic publication.  A live source, such as the Meibo
-- HTTP client of the Kikan binding, is a 'DirectorySourceRegistration' a
-- composed pack contributes under the @directory.mode@ value that selects it
-- (ADR-0131, ADR-0142).
module Shikigami.Directory
  ( Lifecycle (..),
    PrincipalRecord (..),
    DirectorySettings (..),
    DirectoryView,
    DirectorySource,
    DirectoryHandle,
    DirectorySnapshotVersion,
    parseDirectorySnapshotVersion,
    directorySnapshotVersionText,
    DirectorySourceKind (..),
    DirectorySnapshot (..),
    LifecycleDecision (..),
    DirectoryRuntime (..),
    DirectoryStatus (..),
    DirectorySourceRegistration (..),
    DirectorySourceContext (..),
    DirectorySources (..),
    noDirectorySources,
    fileDirectorySource,
    staticDirectorySource,
    directoryViewAt,
    newDirectoryHandle,
    newDirectoryHandleWith,
    disabledDirectoryHandle,
    refreshDirectory,
    startDirectory,
    startDirectoryWithHeartbeat,
    startDirectoryWith,
    directoryRefreshInterval,
    consultLifecycle,
    lifecycleAdmission,
    identityAdmission,
    consultIdentityLifecycle,
    identityLifecycleAdmission,
    principalAttribution,
    lookupPrincipal,
    directoryPrincipals,
    readDirectorySnapshot,
    snapshotPrincipal,
    readDirectoryStatus,
    renderDirectorySourceKind,
  )
where

import Control.Concurrent (threadDelay)
import Control.Lens ((&), (.~))
import Control.Monad (forever)
import Data.Aeson (FromJSON (..), withObject, withText, (.:), (.=))
import Data.Aeson qualified as Aeson
import Data.Bits ((.&.))
import Data.ByteString qualified as BS
import Data.Generics.Labels ()
import Data.IORef (IORef, atomicModifyIORef', newIORef, readIORef)
import Data.List (sortOn)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Time (NominalDiffTime, UTCTime, diffUTCTime, getCurrentTime, nominalDiffTimeToSeconds)
import Data.UUID qualified as UUID
import Data.UUID.V5 qualified as UUID.V5
import GHC.Generics (Generic)
import Shikigami.Agent.DeclarationValue (DeclarationCoordinate, declarationCoordinate, declarationCoordinateText)
import Shikigami.Agent.Name (AgentName, agentNameText)
import Shikigami.Agent.Principal
  ( AgentIdentity (..),
    compatibilityIdentity,
    mkAgentPrincipal,
    principalText,
  )
import Shikigami.Duration
import Shikigami.Log qualified as Log
import Shikigami.Pack.Setting (PackSettings, noPackSettings)
import Shikigami.Prelude (nameBytes)
import System.IO.Error (tryIOError)

-- | The lifecycle values Shikigami enforces from Meibo.
data Lifecycle = Active | Paused | Deactivated
  deriving stock (Generic, Eq, Ord, Show)

instance FromJSON Lifecycle where
  parseJSON = withText "principal lifecycle" \case
    "active" -> pure Active
    "paused" -> pure Paused
    "deactivated" -> pure Deactivated
    other -> fail ("unknown principal lifecycle: " <> Text.unpack other)

-- | The exact principal projection needed by lifecycle gates and attribution.
data PrincipalRecord = PrincipalRecord
  { principalId :: !(DeclarationCoordinate "principal"),
    handle :: !(DeclarationCoordinate "directory-handle"),
    lifecycle :: !Lifecycle
  }
  deriving stock (Generic, Eq, Show)

instance FromJSON PrincipalRecord where
  parseJSON = withObject "principal" \object ->
    PrincipalRecord
      <$> object .: "principal_id"
      <*> object .: "handle"
      <*> object .: "lifecycle"

-- | Operator choice for the lifecycle directory.
--
-- @maxSnapshotAge@ is the freshness bound (ADR-0142): a configured snapshot
-- older than it admits no new work.  File mode leaves it unset unless the
-- operator sets one; a registered live source always has one.
data DirectorySettings
  = DirectoryDisabled
  | DirectoryFile
      { path :: !FilePath,
        refreshInterval :: !(Duration "directory-refresh"),
        maxSnapshotAge :: !(Maybe (Duration "directory-freshness"))
      }
  | -- | A source a composed pack registers under this @directory.mode@ value.
    DirectoryRegistered
      { mode :: !Text,
        refreshInterval :: !(Duration "directory-refresh"),
        maxSnapshotAge :: !(Maybe (Duration "directory-freshness"))
      }
  deriving stock (Generic, Eq, Show)

-- | The refresh cadence of a configured directory.
directoryRefreshInterval :: DirectorySettings -> Maybe (Duration "directory-refresh")
directoryRefreshInterval = \case
  DirectoryDisabled -> Nothing
  DirectoryFile {refreshInterval} -> Just refreshInterval
  DirectoryRegistered {refreshInterval} -> Just refreshInterval

-- | One immutable, fully validated directory snapshot.
data DirectoryView = DirectoryView
  { byPrincipalId :: !(Map (DeclarationCoordinate "principal") PrincipalRecord),
    byHandle :: !(Map (DeclarationCoordinate "normalized-directory-handle") PrincipalRecord),
    -- | When the source began reading this snapshot. Freshness is measured
    -- from here, so a slow fetch never makes old data look new.
    loadedAt :: !UTCTime,
    -- | The source's own revision label, for operators. It is not part of the
    -- semantic 'DirectorySnapshotVersion'.
    revision :: !(Maybe Text)
  }

-- | Fetch and validate the next candidate snapshot.
type DirectorySource = IO (Either Text DirectoryView)

data DirectoryState = DirectoryState
  { snapshot :: !(Maybe DirectoryView),
    lastError :: !(Maybe Text)
  }
  deriving stock (Generic)

-- | Mutable publication point for immutable snapshots.
--
-- Disabled mode is represented explicitly, so it cannot be confused with a
-- configured source that has not produced a valid snapshot yet.
data DirectoryHandle
  = DisabledDirectory
  | ConfiguredDirectory !DirectorySourceKind !(Maybe NominalDiffTime) !DirectorySource !(IORef DirectoryState)

-- | A stable identifier for the semantic contents of one directory snapshot.
-- Refresh timestamps and source errors are deliberately excluded.
newtype DirectorySnapshotVersion = DirectorySnapshotVersion Text
  deriving stock (Eq, Ord, Show)

instance Aeson.ToJSON DirectorySnapshotVersion where
  toJSON (DirectorySnapshotVersion version) = Aeson.String version

instance FromJSON DirectorySnapshotVersion where
  parseJSON = withText "directory snapshot version" (either (fail . Text.unpack) pure . parseDirectorySnapshotVersion)

directorySnapshotVersionText :: DirectorySnapshotVersion -> Text
directorySnapshotVersionText (DirectorySnapshotVersion value) = value

parseDirectorySnapshotVersion :: Text -> Either Text DirectorySnapshotVersion
parseDirectorySnapshotVersion raw = case UUID.fromText raw of
  Just value
    | let (_, version, variant, _) = UUID.toWords value,
      raw == UUID.toText value,
      version .&. 0xf000 == 0x5000,
      variant .&. 0xc0000000 == 0x80000000 ->
        Right (DirectorySnapshotVersion raw)
  _ -> Left "directory snapshot version requires a canonical RFC 4122 UUIDv5"

-- | Honest attribution for the lifecycle policy consulted by a catalog.
data DirectorySourceKind
  = DirectoryDisabledSource
  | DirectoryFileSource
  | MeiboClientSource
  deriving stock (Generic, Eq, Ord, Show)

instance Aeson.ToJSON DirectorySourceKind where
  toJSON = Aeson.String . renderDirectorySourceKind

instance FromJSON DirectorySourceKind where
  parseJSON = withText "directory source kind" \case
    "local-enabled" -> pure DirectoryDisabledSource
    "directory-file" -> pure DirectoryFileSource
    "meibo-client" -> pure MeiboClientSource
    other -> fail ("unknown directory source kind: " <> Text.unpack other)

-- | One read-only projection of the handle. Callers can retain this value while
-- the mutable handle advances to a newer complete generation.
data DirectorySnapshot
  = DirectoryDisabledSnapshot
      { version :: !DirectorySnapshotVersion
      }
  | DirectoryConfiguredSnapshot
      { source :: !DirectorySourceKind,
        version :: !DirectorySnapshotVersion,
        principals :: ![PrincipalRecord]
      }
  | DirectoryUnavailableSnapshot
      { source :: !DirectorySourceKind,
        version :: !DirectorySnapshotVersion
      }
  deriving stock (Generic, Eq, Show)

-- | Result of consulting lifecycle immediately before a side effect.
data LifecycleDecision
  = AllowRun !(Maybe PrincipalRecord)
  | SkipRun !PrincipalRecord !Text
  | UnknownPrincipal !Text
  | DirectoryUnavailable !Text
  deriving stock (Generic, Eq, Show)

-- | What an operator can learn about a configured handle without changing it.
data DirectoryStatus = DirectoryStatus
  { source :: !DirectorySourceKind,
    -- | When the published snapshot was read, if one has been.
    loadedAt :: !(Maybe UTCTime),
    -- | The published snapshot's source revision label, if the source has one.
    revision :: !(Maybe Text),
    -- | The number of principals in the published snapshot.
    size :: !Int,
    -- | The last refresh failure since the last success.
    lastError :: !(Maybe Text),
    maxSnapshotAge :: !(Maybe NominalDiffTime)
  }
  deriving stock (Generic, Eq, Show)

-- | What a pack's directory source is built from.
data DirectorySourceContext = DirectorySourceContext
  { logger :: !Log.Logger,
    -- | The validated settings of every composed pack, including the
    -- source's own.
    settings :: !PackSettings
  }

-- | A live directory source a pack registers (ADR-0142). The kernel keeps the
-- refresh loop, validation, atomic publication and the freshness bound; the
-- source only fetches one complete candidate.
data DirectorySourceRegistration = DirectorySourceRegistration
  { -- | The value of @directory.mode@ that selects this source.
    mode :: !Text,
    -- | How snapshots from this source are attributed.
    kind :: !DirectorySourceKind,
    -- | Build the source once, at start. A 'Left' refuses to start and names
    -- what is missing or invalid, never a secret.
    build :: !(DirectorySourceContext -> IO (Either Text DirectorySource))
  }

-- | The registered sources a composition root offers, with the pack settings
-- they are built from.
data DirectorySources = DirectorySources
  { registrations :: ![DirectorySourceRegistration],
    settings :: !PackSettings
  }

-- | A composition with no registered source: a registered mode refuses.
noDirectorySources :: DirectorySources
noDirectorySources = DirectorySources {registrations = [], settings = noPackSettings}

-- | Resources returned to an executable's composition root.
--
-- The optional action is a long-running refresh loop.  Supervision belongs to
-- the executable, alongside its other durable worker loops.
data DirectoryRuntime = DirectoryRuntime
  { handle :: !DirectoryHandle,
    refresher :: !(Maybe (IO ()))
  }

-- | Read a JSON array from disk and turn it into a validated snapshot.
--
-- Unknown object fields are ignored by Aeson.  A malformed candidate never
-- reaches the handle: validation happens before 'Right' is returned.
fileDirectorySource :: FilePath -> DirectorySource
fileDirectorySource filePath = do
  contentsResult <- tryIOError (BS.readFile filePath)
  case contentsResult of
    Left problem -> pure (Left ("could not read directory file " <> Text.pack filePath <> ": " <> Text.pack (show problem)))
    Right contents ->
      case Aeson.eitherDecodeStrict' contents of
        Left problem -> pure (Left ("could not decode directory file " <> Text.pack filePath <> ": " <> Text.pack problem))
        Right principals -> do
          now <- getCurrentTime
          pure (buildDirectoryView now Nothing principals)

-- | Build an in-memory source with the same validation as the file source.
--
-- Useful for deterministic tests and for adapters that have already projected
-- an upstream response into 'PrincipalRecord's.
staticDirectorySource :: [PrincipalRecord] -> DirectorySource
staticDirectorySource principals = do
  now <- getCurrentTime
  pure (buildDirectoryView now Nothing principals)

-- | Validate one complete candidate read at the given time, with the source's
-- own revision label. A live source calls this once it holds every record;
-- it never publishes a part.
directoryViewAt :: UTCTime -> Maybe Text -> [PrincipalRecord] -> Either Text DirectoryView
directoryViewAt = buildDirectoryView

-- | Make a configured handle with no initial snapshot and no freshness bound.
newDirectoryHandle :: DirectorySource -> IO DirectoryHandle
newDirectoryHandle = newDirectoryHandleWith DirectoryFileSource Nothing

-- | Make a configured handle with an attribution and an optional freshness
-- bound: a published snapshot older than the bound admits no new work.
newDirectoryHandleWith :: DirectorySourceKind -> Maybe NominalDiffTime -> DirectorySource -> IO DirectoryHandle
newDirectoryHandleWith sourceKind bound source = do
  state <- newIORef DirectoryState {snapshot = Nothing, lastError = Nothing}
  pure (ConfiguredDirectory sourceKind bound source state)

-- | Compatibility mode: lifecycle checks allow work and attach no principal.
disabledDirectoryHandle :: DirectoryHandle
disabledDirectoryHandle = DisabledDirectory

-- | Fetch and atomically publish one candidate snapshot.
--
-- Failure records its diagnostic but preserves the last valid snapshot.  This
-- is the central last-known-valid invariant: readers see the old complete view
-- or the new complete view, never an invalid or partially-built candidate.
refreshDirectory :: DirectoryHandle -> IO (Either Text ())
refreshDirectory DisabledDirectory = pure (Right ())
refreshDirectory (ConfiguredDirectory _ _ source stateRef) = do
  candidate <- source
  atomicModifyIORef' stateRef \state ->
    case candidate of
      Left problem ->
        (state & #lastError .~ Just problem, Left problem)
      Right newSnapshot ->
        (DirectoryState {snapshot = Just newSnapshot, lastError = Nothing}, Right ())

-- | Construct a directory handle and its supervised refresh action.
--
-- Configured startup requires one valid snapshot.  Once startup succeeds, a
-- later refresh failure is logged and the last valid snapshot remains live
-- until it is older than the freshness bound.  A registered mode needs
-- 'startDirectoryWith'; here it refuses to start.
startDirectory :: Log.Logger -> DirectorySettings -> IO (Either Text DirectoryRuntime)
startDirectory logger = startDirectoryWithHeartbeat logger (pure ())

-- | 'startDirectory' with a callback after every background refresh attempt.
--
-- Composition roots use the callback to heartbeat the supervised directory
-- loop.  It runs after both successes and failures because a failed fetch is a
-- dependency condition while a missing callback means the loop itself wedged.
startDirectoryWithHeartbeat :: Log.Logger -> IO () -> DirectorySettings -> IO (Either Text DirectoryRuntime)
startDirectoryWithHeartbeat = startDirectoryWith noDirectorySources

-- | Start the configured directory, resolving a registered mode against the
-- sources the composed packs offer.
startDirectoryWith :: DirectorySources -> Log.Logger -> IO () -> DirectorySettings -> IO (Either Text DirectoryRuntime)
startDirectoryWith _ _ _ DirectoryDisabled =
  pure (Right DirectoryRuntime {handle = disabledDirectoryHandle, refresher = Nothing})
startDirectoryWith _ logger heartbeat (DirectoryFile filePath interval bound) =
  startConfigured logger heartbeat DirectoryFileSource (Text.pack filePath) interval bound (pure (Right (fileDirectorySource filePath)))
startDirectoryWith sources logger heartbeat (DirectoryRegistered selected interval bound) =
  case [registration | registration@DirectorySourceRegistration {mode} <- sources.registrations, mode == selected] of
    [] -> pure (Left ("directory.mode " <> selected <> " names a source no composed pack registers"))
    DirectorySourceRegistration {kind, build} : _ ->
      startConfigured logger heartbeat kind selected interval bound (build DirectorySourceContext {logger, settings = sources.settings})

startConfigured ::
  Log.Logger ->
  IO () ->
  DirectorySourceKind ->
  Text ->
  Duration "directory-refresh" ->
  Maybe (Duration "directory-freshness") ->
  IO (Either Text DirectorySource) ->
  IO (Either Text DirectoryRuntime)
startConfigured logger heartbeat sourceKind label interval bound buildSource
  | durationTime interval <= 0 = pure (Left "directory.refresh_interval_seconds must be positive")
  | Just limit <- bound,
    durationTime limit <= durationTime interval =
      pure (Left "directory.max_snapshot_age_seconds must exceed directory.refresh_interval_seconds")
  | otherwise =
      buildSource >>= \case
        Left problem -> pure (Left problem)
        Right source -> do
          directoryHandle <- newDirectoryHandleWith sourceKind (durationTime <$> bound) source
          refreshDirectory directoryHandle >>= \case
            Left problem -> pure (Left problem)
            Right () ->
              pure
                ( Right
                    DirectoryRuntime
                      { handle = directoryHandle,
                        refresher = Just (refreshLoop logger heartbeat directoryHandle label interval)
                      }
                )

-- | Resolve a principal and translate its lifecycle into an enforcement result.
--
-- A declared principal id is authoritative.  Handle fallback is used only when
-- the declaration has no principal id, so a typo cannot accidentally bind to a
-- different principal with a matching human-readable handle.
consultLifecycle :: DirectoryHandle -> Maybe (DeclarationCoordinate "principal") -> Text -> IO LifecycleDecision
consultLifecycle DisabledDirectory _ _ = pure (AllowRun Nothing)
consultLifecycle (ConfiguredDirectory _ bound _ stateRef) declaredPrincipalId agentHandle = do
  state <- readIORef stateRef
  now <- getCurrentTime
  pure case (.snapshot) state of
    Nothing -> DirectoryUnavailable (maybe "directory has no valid snapshot" id ((.lastError) state))
    Just view
      | Just problem <- staleness bound now state view -> DirectoryUnavailable problem
      | otherwise -> case lookupIn view declaredPrincipalId agentHandle of
          Nothing -> UnknownPrincipal (maybe agentHandle declarationCoordinateText declaredPrincipalId)
          Just principal -> case (.lifecycle) principal of
            Active -> AllowRun (Just principal)
            Paused -> SkipRun principal "principal lifecycle is paused"
            Deactivated -> SkipRun principal "principal lifecycle is deactivated"

-- | Why a published snapshot may no longer admit work: it is older than the
-- freshness bound. Retaining it still preserves the exact last valid view for
-- inspection; only admission stops.
staleness :: Maybe NominalDiffTime -> UTCTime -> DirectoryState -> DirectoryView -> Maybe Text
staleness bound now state view = do
  limit <- bound
  let age = diffUTCTime now ((.loadedAt) view)
  if age > limit
    then
      Just
        ( "directory snapshot is stale: read "
            <> renderSeconds age
            <> " ago, bound "
            <> renderSeconds limit
            <> maybe "" ("; last refresh failed: " <>) ((.lastError) state)
        )
    else Nothing
  where
    renderSeconds value = Text.pack (show (floor (nominalDiffTimeToSeconds value) :: Integer)) <> "s"

-- | Collapse a lifecycle decision into the shape side-effect gates need.
-- The successful value is the principal id to carry into durable work.
lifecycleAdmission :: DirectoryHandle -> Maybe (DeclarationCoordinate "principal") -> Text -> IO (Either Text (Maybe Text))
lifecycleAdmission directoryHandle declaredPrincipalId agentHandle =
  fmap
    ( \case
        AllowRun Nothing -> Right (declarationCoordinateText <$> declaredPrincipalId)
        AllowRun (Just principal) -> Right (Just (declarationCoordinateText ((.principalId) principal)))
        SkipRun _ reason -> Left reason
        UnknownPrincipal identifier -> Left ("unknown principal: " <> identifier)
        DirectoryUnavailable problem -> Left ("directory unavailable: " <> problem)
    )
    (consultLifecycle directoryHandle declaredPrincipalId agentHandle)

-- | Admit fresh work and return the identity it must persist.
--
-- Disabled mode never upgrades a declaration's unverified text into a Meibo
-- assertion. Configured mode records the exact active principal returned by the
-- validated snapshot.
identityAdmission :: DirectoryHandle -> Maybe (DeclarationCoordinate "principal") -> AgentName -> IO (Either Text AgentIdentity)
identityAdmission directoryHandle declaredPrincipalId agentHandle =
  fmap
    ( \case
        AllowRun Nothing -> Right (compatibilityIdentity agentHandle)
        AllowRun (Just principal) -> VerifiedIdentity <$> mkAgentPrincipal (declarationCoordinateText ((.principalId) principal))
        SkipRun _ reason -> Left reason
        UnknownPrincipal identifier -> Left ("unknown principal: " <> identifier)
        DirectoryUnavailable problem -> Left ("directory unavailable: " <> problem)
    )
    (consultLifecycle directoryHandle declaredPrincipalId (agentNameText agentHandle))

-- | Recheck the lifecycle of a previously recorded identity without resolving
-- through a mutable name or handle.
consultIdentityLifecycle :: DirectoryHandle -> AgentIdentity -> IO LifecycleDecision
consultIdentityLifecycle DisabledDirectory (CompatibilityIdentity _) = pure (AllowRun Nothing)
consultIdentityLifecycle DisabledDirectory (VerifiedIdentity principal) =
  pure (DirectoryUnavailable ("directory is disabled; cannot verify principal " <> principalText principal))
consultIdentityLifecycle DisabledDirectory UnresolvedLegacyIdentity =
  pure (UnknownPrincipal "unresolved legacy identity")
consultIdentityLifecycle directoryHandle@(ConfiguredDirectory {}) recordedIdentity =
  case recordedIdentity of
    VerifiedIdentity principal -> consultLifecycle directoryHandle (Just (declarationCoordinate (principalText principal))) (principalText principal)
    CompatibilityIdentity agentName -> pure (UnknownPrincipal ("compatibility identity " <> agentNameText agentName))
    UnresolvedLegacyIdentity -> pure (UnknownPrincipal "unresolved legacy identity")

-- | Require an already-recorded identity to remain active. This is the exact
-- principal recheck used immediately before an effect.
identityLifecycleAdmission :: DirectoryHandle -> AgentIdentity -> IO (Either Text ())
identityLifecycleAdmission directoryHandle recordedIdentity =
  fmap
    ( \case
        AllowRun _ -> Right ()
        SkipRun _ reason -> Left reason
        UnknownPrincipal identifier -> Left ("unknown principal: " <> identifier)
        DirectoryUnavailable problem -> Left ("directory unavailable: " <> problem)
    )
    (consultIdentityLifecycle directoryHandle recordedIdentity)

-- | Resolve the principal stored on a newly opened Kioku session.
--
-- The drain gate has already admitted configured work, so a configured lookup
-- succeeds in normal operation. The fallback preserves disabled-mode behavior
-- and keeps a declared id authoritative if attribution is retried around a
-- snapshot change.
principalAttribution :: DirectoryHandle -> Maybe (DeclarationCoordinate "principal") -> Text -> IO Text
principalAttribution directoryHandle declaredPrincipalId agentHandle = do
  found <- lookupPrincipal directoryHandle declaredPrincipalId agentHandle
  pure (maybe (maybe agentHandle declarationCoordinateText declaredPrincipalId) (declarationCoordinateText . (.principalId)) found)

-- | Look up by authoritative principal id, or by normalized handle only when
-- no id was declared.
lookupPrincipal :: DirectoryHandle -> Maybe (DeclarationCoordinate "principal") -> Text -> IO (Maybe PrincipalRecord)
lookupPrincipal DisabledDirectory _ _ = pure Nothing
lookupPrincipal (ConfiguredDirectory _ _ _ stateRef) declaredPrincipalId agentHandle = do
  state <- readIORef stateRef
  pure do
    view <- (.snapshot) state
    lookupIn view declaredPrincipalId agentHandle

lookupIn :: DirectoryView -> Maybe (DeclarationCoordinate "principal") -> Text -> Maybe PrincipalRecord
lookupIn view declaredPrincipalId agentHandle =
  case declaredPrincipalId of
    Just identifier -> Map.lookup identifier ((.byPrincipalId) view)
    Nothing -> Map.lookup (normalizeHandle agentHandle) ((.byHandle) view)

-- | Principals in deterministic handle order, for inspection and sync commands.
directoryPrincipals :: DirectoryHandle -> IO [PrincipalRecord]
directoryPrincipals DisabledDirectory = pure []
directoryPrincipals (ConfiguredDirectory _ _ _ stateRef) = do
  state <- readIORef stateRef
  pure case (.snapshot) state of
    Nothing -> []
    Just view -> sortOn (normalizeHandle . principalHandle) (Map.elems ((.byPrincipalId) view))

-- | Capture one complete directory generation for a larger decision boundary.
-- A refresh after this read cannot alter the returned value. A snapshot older
-- than the freshness bound is reported unavailable, as admission treats it.
readDirectorySnapshot :: DirectoryHandle -> IO DirectorySnapshot
readDirectorySnapshot DisabledDirectory =
  pure
    DirectoryDisabledSnapshot
      { version = directorySnapshotVersion DirectoryDisabledSource "disabled" []
      }
readDirectorySnapshot (ConfiguredDirectory sourceKind bound _ stateRef) = do
  state <- readIORef stateRef
  now <- getCurrentTime
  let unavailable =
        DirectoryUnavailableSnapshot
          { source = sourceKind,
            version = directorySnapshotVersion sourceKind "unavailable" []
          }
  pure case (.snapshot) state of
    Nothing -> unavailable
    Just view
      | Just _ <- staleness bound now state view -> unavailable
    Just view ->
      let principals = Map.elems ((.byPrincipalId) view)
       in DirectoryConfiguredSnapshot
            { source = sourceKind,
              version = directorySnapshotVersion sourceKind "available" principals,
              principals
            }

-- | Build both lookup indexes once per immutable snapshot. Like lookupIn,
-- a declared principal never falls back to the current holder of a handle.
snapshotPrincipal :: DirectorySnapshot -> Maybe (DeclarationCoordinate "principal") -> Text -> Maybe PrincipalRecord
snapshotPrincipal (DirectoryConfiguredSnapshot _ _ records) =
  let ids = Map.fromList [(record.principalId, record) | record <- records]
      handles = Map.fromList [(normalizeHandle (principalHandle record), record) | record <- records]
   in \declared handle -> case declared of
        Just identifier -> Map.lookup identifier ids
        Nothing -> Map.lookup (normalizeHandle handle) handles
snapshotPrincipal _ = \_ _ -> Nothing

-- | A configured handle's state for an operator: what is published and how
-- old it is. Disabled mode has none.
readDirectoryStatus :: DirectoryHandle -> IO (Maybe DirectoryStatus)
readDirectoryStatus DisabledDirectory = pure Nothing
readDirectoryStatus (ConfiguredDirectory sourceKind bound _ stateRef) = do
  state <- readIORef stateRef
  let view = (.snapshot) state
  pure . Just $
    DirectoryStatus
      { source = sourceKind,
        loadedAt = (.loadedAt) <$> view,
        revision = view >>= (.revision),
        size = maybe 0 (Map.size . (.byPrincipalId)) view,
        lastError = (.lastError) state,
        maxSnapshotAge = bound
      }

renderDirectorySourceKind :: DirectorySourceKind -> Text
renderDirectorySourceKind = \case
  DirectoryDisabledSource -> "local-enabled"
  DirectoryFileSource -> "directory-file"
  MeiboClientSource -> "meibo-client"

refreshLoop :: Log.Logger -> IO () -> DirectoryHandle -> Text -> Duration "directory-refresh" -> IO ()
refreshLoop logger heartbeat directoryHandle label interval = forever do
  threadDelay (durationMicroseconds interval)
  refreshDirectory directoryHandle >>= \case
    Left problem ->
      Log.logWarn
        logger
        "directory.refresh_failed"
        [ "source" .= label,
          "reason" .= problem
        ]
    Right () ->
      Log.logDebug logger "directory.refreshed" ["source" .= label]
  heartbeat

durationMicroseconds :: Duration "directory-refresh" -> Int
durationMicroseconds = ceiling . (* 1_000_000) . nominalDiffTimeToSeconds . durationTime

buildDirectoryView :: UTCTime -> Maybe Text -> [PrincipalRecord] -> Either Text DirectoryView
buildDirectoryView loadedAt revision principals = do
  validated <- traverse validatePrincipal principals
  principalIndex <- uniqueIndex "principal id" (.principalId) validated
  handleIndex <- uniqueIndex "normalized handle" (normalizeHandle . principalHandle) validated
  pure DirectoryView {byPrincipalId = principalIndex, byHandle = handleIndex, loadedAt, revision}

validatePrincipal :: PrincipalRecord -> Either Text PrincipalRecord
validatePrincipal principal
  | not ("agent_" `Text.isPrefixOf` declarationCoordinateText ((.principalId) principal)) =
      Left ("principal id must begin with agent_: " <> declarationCoordinateText ((.principalId) principal))
  | Text.null (declarationCoordinateText (normalizeHandle (principalHandle principal))) =
      Left ("principal handle must not be empty: " <> declarationCoordinateText ((.principalId) principal))
  | otherwise = Right principal

uniqueIndex :: Text -> (PrincipalRecord -> DeclarationCoordinate scope) -> [PrincipalRecord] -> Either Text (Map (DeclarationCoordinate scope) PrincipalRecord)
uniqueIndex label key = go Map.empty
  where
    go index [] = Right index
    go index (principal : rest) =
      let value = key principal
       in if Map.member value index
            then Left ("duplicate " <> label <> ": " <> declarationCoordinateText value)
            else go (Map.insert value principal index) rest

normalizeHandle :: Text -> DeclarationCoordinate "normalized-directory-handle"
normalizeHandle = declarationCoordinate . Text.toCaseFold . Text.strip

principalHandle :: PrincipalRecord -> Text
principalHandle PrincipalRecord {handle = value} = declarationCoordinateText value

directorySnapshotVersion :: DirectorySourceKind -> Text -> [PrincipalRecord] -> DirectorySnapshotVersion
directorySnapshotVersion sourceKind state principals =
  DirectorySnapshotVersion
    ( Text.pack
        ( UUID.toString
            ( UUID.V5.generateNamed
                UUID.V5.namespaceURL
                ( nameBytes
                    ( canonicalValues
                        ( ["shikigami-directory-snapshot-v1", renderDirectorySourceKind sourceKind, state]
                            <> concatMap principalValues (sortOn (.principalId) principals)
                        )
                    )
                )
            )
        )
    )
  where
    principalValues PrincipalRecord {principalId, handle, lifecycle} =
      [declarationCoordinateText principalId, declarationCoordinateText (normalizeHandle (declarationCoordinateText handle)), renderLifecycle lifecycle]

canonicalValues :: [Text] -> Text
canonicalValues = Text.concat . fmap canonicalValue

canonicalValue :: Text -> Text
canonicalValue value = Text.pack (show (Text.length value)) <> ":" <> value

renderLifecycle :: Lifecycle -> Text
renderLifecycle = \case
  Active -> "active"
  Paused -> "paused"
  Deactivated -> "deactivated"
