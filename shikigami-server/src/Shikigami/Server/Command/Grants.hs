-- | @shikigami grants list|grant|revoke@: the operator surface over the C11
-- sink-grant table.
--
-- Before this command, granting an agent a sink meant editing
-- @defaultGrantTable@ in @shikigami-core@ and redeploying every process. These
-- three subcommands write @shikigami.sink_grants@, and the running worker picks
-- the change up on its next dispatch — there is no cache to invalidate and no
-- restart to schedule, because the gate reads the table per check.
--
-- Output is human-readable on standard out. These are one-shot operator
-- commands, not a runtime loop, so they are a terminal interface rather than a
-- log stream; the structured-JSON vocabulary in "Shikigami.Log" deliberately
-- does not apply here.
module Shikigami.Server.Command.Grants
  ( runGrantsList,
    runGrantsGrant,
    runGrantsRevoke,
  )
where

import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.IO qualified as TextIO
import Data.Time.Format.ISO8601 (iso8601Show)
import Hasql.Pool (Pool)
import Kiroku.Store.Connection (KirokuStore (..), defaultConnectionSettings, withStore)
import Shikigami.Agent.Name (AgentName, agentNameText, mkAgentName)
import Shikigami.Agent.Principal (AgentIdentity)
import Shikigami.App.Config (AppConfig (directorySettings, packSettings), revealSecretText)
import Shikigami.App.Config.Load (requireDatabaseUrl)
import Shikigami.Authority (OutputKind, mkOutputKind, outputKindText)
import Shikigami.Directory (DirectoryRuntime (..), DirectorySourceRegistration, DirectorySources (..))
import Shikigami.Directory qualified as Directory
import Shikigami.Log qualified as Log
import Shikigami.Migrations (verifyShikigamiMigrations)
import Shikigami.Sink.GrantStore
  ( GrantCursor (..),
    GrantPage (..),
    GrantPageRequest (..),
    GrantRow (..),
    defaultPageSize,
    listGrants,
    mkPageSize,
    revokeGrant,
    upsertGrant,
  )
import System.Exit (exitFailure)
import System.IO (hPutStrLn, stderr)

-- | @grants list [--limit N] [--after AGENT:KIND]@.
--
-- Validation happens before the pool opens, so a bad @--limit@ or cursor costs
-- no connection.
runGrantsList :: Maybe Int -> Maybe String -> AppConfig -> IO ()
runGrantsList mlimit mafter config = do
  size <- either (die "grants list") pure (maybe (Right defaultPageSize) mkPageSize mlimit)
  after <- either (die "grants list") pure (traverse parseCursor mafter)
  withPool config "grants list" \pool -> do
    result <- listGrants pool GrantPageRequest {size, after}
    case result of
      Left err -> die "grants list" err
      Right GrantPage {items, next} -> do
        if null items
          then putStrLn "no grants"
          else mapM_ (TextIO.putStrLn . renderRow) items
        case next of
          Nothing -> pure ()
          Just GrantCursor {agentName = a, kind = k} ->
            putStrLn ("-- more: --after " <> Text.unpack (agentNameText a) <> ":" <> Text.unpack (outputKindText k))

-- | @grants grant <agent> <kind> [--by WHO]@.
runGrantsGrant :: [DirectorySourceRegistration] -> AgentName -> String -> Maybe String -> AppConfig -> IO ()
runGrantsGrant registrations agent kindArg by config = do
  kind <- requireKind "grants grant" kindArg
  withResolvedIdentity registrations config "grants grant" agent \identity ->
    withPool config "grants grant" \pool ->
      upsertGrant pool (agentNameText agent) identity kind (Text.pack <$> by) >>= \case
        Left err -> die "grants grant" err
        Right () ->
          putStrLn ("granted " <> Text.unpack (agentNameText agent) <> " " <> Text.unpack (outputKindText kind))

-- | @grants revoke <agent> <kind> [--by WHO]@.
--
-- Revoking something that was never granted is reported rather than silently
-- succeeding: an operator who mistyped an agent name should find out here, not
-- when the sink they meant to stop keeps being delivered.
runGrantsRevoke :: [DirectorySourceRegistration] -> AgentName -> String -> Maybe String -> AppConfig -> IO ()
runGrantsRevoke registrations agent kindArg by config = do
  kind <- requireKind "grants revoke" kindArg
  withResolvedIdentity registrations config "grants revoke" agent \identity ->
    withPool config "grants revoke" \pool ->
      revokeGrant pool identity kind (Text.pack <$> by) >>= \case
        Left err -> die "grants revoke" err
        Right True ->
          putStrLn ("revoked " <> Text.unpack (agentNameText agent) <> " " <> Text.unpack (outputKindText kind))
        Right False ->
          putStrLn
            ( "no grant row for "
                <> Text.unpack (agentNameText agent)
                <> " "
                <> Text.unpack (outputKindText kind)
                <> " (nothing to revoke)"
            )

-- | One row, tab-free and greppable: state, agent, kind, then the audit trail.
renderRow :: GrantRow -> Text
renderRow GrantRow {agentName, sinkKind, granted, grantedBy, grantedAt, revokedBy, revokedAt} =
  Text.intercalate
    "  "
    [ if granted then "granted" else "revoked",
      agentName,
      sinkKind,
      audit
    ]
  where
    audit
      | granted = "by=" <> orUnknown grantedBy <> " at=" <> stamp grantedAt
      | otherwise =
          "by=" <> orUnknown revokedBy <> " at=" <> maybe "?" stamp revokedAt
    orUnknown = maybe "?" id
    stamp = Text.pack . iso8601Show

-- | @AGENT:KIND@, the same shape @grants list@ prints as its continuation hint.
parseCursor :: String -> Either Text GrantCursor
parseCursor raw =
  case Text.breakOn ":" (Text.pack raw) of
    (_, "") -> Left ("--after must be AGENT:KIND (got '" <> Text.pack raw <> "')")
    (a, rest) ->
      let k = Text.drop 1 rest
       in if Text.null a || Text.null k
            then Left ("--after must be AGENT:KIND (got '" <> Text.pack raw <> "')")
            else do
              agentName <- mkAgentName a
              kind <- either (Left . ("unknown output kind in --after: " <>)) Right (mkOutputKind k)
              Right GrantCursor {agentName, kind}

-- | Reject a malformed output kind with an example, because the strings are
-- exact and an operator guessing "kawa" deserves one.
requireKind :: String -> String -> IO OutputKind
requireKind ctx raw =
  case mkOutputKind (Text.pack raw) of
    Right k -> pure k
    Left problem ->
      die
        ctx
        ( "invalid output kind '"
            <> Text.pack raw
            <> "' ("
            <> problem
            <> "); grants name output kinds such as kawa.digest, kizashi.signal, rei.action, danwa.conversation or channel.egress"
        )

withPool :: AppConfig -> String -> (Pool -> IO a) -> IO a
withPool config ctx use = do
  connStr <- revealSecretText <$> requireDatabaseUrl (Text.pack ctx) config
  verifyShikigamiMigrations connStr
  withStore (defaultConnectionSettings connStr) (use . pool)

withResolvedIdentity :: [DirectorySourceRegistration] -> AppConfig -> String -> AgentName -> (AgentIdentity -> IO a) -> IO a
withResolvedIdentity registrations config context agent use = do
  runtime <- Directory.startDirectoryWith (DirectorySources {registrations, settings = config.packSettings}) Log.silentLogger (pure ()) ((.directorySettings) config) >>= either (die context) pure
  -- 'startDirectory' has already loaded the projection once. Its @refresher@
  -- is the periodic loop a long-lived role supervises; a one-shot verb must not
  -- run it, because it never returns.
  Directory.identityAdmission ((.handle) runtime) Nothing agent >>= either (die context) use

die :: String -> Text -> IO a
die ctx msg = do
  hPutStrLn stderr (ctx <> ": " <> Text.unpack msg)
  exitFailure
