{-# LANGUAGE MultilineStrings #-}

-- | Retained history stays available with the separate control adapter
-- unmounted. Domain-scoped grants cannot establish
-- historical membership from a redacted target, so fail closed for them.
module Shikigami.Inspection.Operations.Commands (History, newHistory, enabled, handlers, recent) where

import Control.Monad.IO.Class (liftIO)
import Data.Aeson (ToJSON, Value, object, (.=))
import Data.Foldable (toList)
import Data.Int (Int64)
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as T
import Data.Time
import Hasql.Decoders qualified as D
import Hasql.Encoders qualified as E
import Hasql.Pool qualified as Pool
import Hasql.Session qualified as Session
import Hasql.Statement (Statement, preparable)
import Kiroku.Store.Connection (KirokuStore (..))
import Relay.Pagination (PageRequest (..))
import Servant.Server (Handler)
import Servant.Server.Generic (AsServer)
import Shikigami.Inspection.Operations.Authority
import Shikigami.Inspection.Operations.Contract
import Shikigami.Inspection.Operations.Control qualified as Control
import Shikigami.Inspection.Operations.Selection qualified as Selection
import Shikigami.Inspection.Operations.Supervision qualified as S

data History = History !(Maybe KirokuStore) !(Selection.Cache CommandReference) !(Selection.Cache Int64)

newHistory :: IO UTCTime -> Maybe KirokuStore -> IO History
newHistory clock store = History store <$> Selection.newCache clock <*> Selection.newCache clock

enabled :: Scope -> [Operation]
enabled scope = [op | op <- [ReadReceipt, ReadAudit], permits scope op (Target Nothing Nothing Nothing Nothing)]

type Window = (Maybe UTCTime, Maybe UTCTime)

type Query key row = Scope -> Window -> Maybe [key] -> IO (Either Fault [(key, row)])

handlers :: History -> Maybe Control.Source -> CommandRoutes AsServer
handlers (History store own audit) control =
  let receipts = readRows store ReadReceipt (receiptStatement False)
      exact scope keys = receipts scope (Nothing, Nothing) (Just keys)
   in CommandRoutes
        { previewCommand = \scope body -> liftIO (Control.preview control scope body),
          confirmCommand = \scope key body -> liftIO (Control.confirm control scope key body),
          listCommands = page own receipts,
          listAudit = page audit (readRows store ReadAudit auditStatement),
          getCommand = \ref scope -> liftIO do
            exact scope [ref] >>= \case
              Left fault -> pure (refuse fault)
              Right [(_, item)] -> pure (Ok item)
              _ -> pure (refuse Missing),
          batchGetCommands = \scope (CommandIds ids) -> liftIO do
            let wanted = Set.fromList ids
                missing = Ok (CommandBatch [] (Set.toList wanted))
            exact scope (Set.toList wanted) >>= \case
              Left Missing -> pure missing
              Left fault -> pure (refuse fault)
              Right found -> pure (Ok (CommandBatch (map snd found) (Set.toList (wanted `Set.difference` Set.fromList (map fst found)))))
        }

-- Freeze only identities. Resumed pages recheck current authority and
-- reread exactly their rows. A retention gap invalidates the cursor.
page :: (Ord key) => Selection.Cache key -> Query key row -> Scope -> Maybe Text -> Maybe Text -> PageRequest -> Handler (FilterResult (PageResult row))
page cache query scope start end request =
  case Selection.interval start end of
    Nothing -> pure (BadFilter (Problem "about:blank" "Unprocessable Entity" 422 "Check the UTC time range." "invalid_filter" False))
    Just window -> liftIO do
      let filters = T.pack (show window)
          invalid = Selected (BadPage (Selection.pageError request))
          failed fault = Selected (PageFault fault (snd (problem fault)))
          render keys rows = do
            now <- getCurrentTime
            let byId = Map.fromList rows
                observed = T.pack (formatTime defaultTimeLocale "%FT%T%QZ" now)
            pure case traverse (`Map.lookup` byId) keys of
              Nothing -> invalid
              Just result -> Selected (PageOk (Observed observed "retained" result))
      case request.cursor of
        _ | request.pageSize <= 0 -> pure invalid
        Nothing ->
          query scope window Nothing >>= \case
            Left fault -> pure (failed fault)
            Right rows | length rows > 1024 -> pure (failed TooLarge)
            Right rows -> do
              keys <- Selection.freeze cache scope filters "retained" (map fst rows) request
              render keys rows
        Just _ ->
          Selection.resume cache scope filters request >>= \case
            Nothing -> pure invalid
            Just (_, keys) ->
              query scope window (Just (toList keys)) >>= \case
                Left fault -> pure (failed fault)
                Right rows -> render keys rows

readRows :: (ToJSON key) => Maybe KirokuStore -> Operation -> Statement Value [(key, row)] -> Query key row
readRows (Just store) op statement scope (start, end) keys
  | op `elem` enabled scope = do
      let input = object (["deployment" .= scope.deployment, "subject" .= scope.subject, "from" .= start, "until" .= end] <> maybe [] (\ids -> ["ids" .= ids]) keys)
      result <- Pool.use store.pool (Session.statement input statement)
      pure (either (const (Left Unavailable)) Right result)
readRows _ _ _ _ _ _ = pure (Left Missing)

text :: D.Row Text
text = D.column (D.nonNullable D.text)

stamp :: D.Row UTCTime
stamp = D.column (D.nonNullable D.timestamptz)

recent :: KirokuStore -> Scope -> IO (Either Fault [CommandReceipt])
recent store scope = do
  rows <- readRows (Just store) ReadReceipt (receiptStatement True) scope (Nothing, Nothing) Nothing
  pure (map snd <$> rows)

receiptStatement :: Bool -> Statement Value [(CommandReference, CommandReceipt)]
receiptStatement short =
  preparable
    ( "SELECT operation_ref, command_kind, outcome, recorded_at, "
        <> S.targetsSql
        <> " "
        <> """
            FROM shikigami.operator_receipts r
           WHERE deployment=$1::jsonb->>'deployment' AND subject=$1->>'subject'
             AND command_kind IN ('stop-root','approve-review','reject-review','cancel-run','cancel-worker','resume-handoff')
             AND (($1->>'from') IS NULL OR recorded_at >= ($1->>'from')::timestamptz)
             AND (($1->>'until') IS NULL OR recorded_at < ($1->>'until')::timestamptz)
             AND (($1->'ids') IS NULL OR operation_ref IN (SELECT jsonb_array_elements_text($1->'ids')))
           ORDER BY recorded_at DESC, operation_ref
           """
        <> if short then " LIMIT 21" else " LIMIT 1025"
    )
    (E.param (E.nonNullable E.jsonb))
    (D.rowList ((\item -> (item.id, item)) <$> (CommandReceipt <$> D.column (D.nonNullable (D.refine parseCommandReference D.text)) <*> text <*> text <*> stamp <*> S.targetsRow)))

auditStatement :: Statement Value [(Int64, AuditEntry)]
auditStatement =
  preparable
    """
    SELECT seq, operation_ref, subject, policy_revision, command_kind, outcome, recorded_at
      FROM shikigami.operator_audit
     WHERE deployment=$1::jsonb->>'deployment' AND command_kind IN ('stop-root','approve-review','reject-review','cancel-run','cancel-worker','resume-handoff')
       AND (($1->>'from') IS NULL OR recorded_at >= ($1->>'from')::timestamptz)
       AND (($1->>'until') IS NULL OR recorded_at < ($1->>'until')::timestamptz)
       AND (($1->'ids') IS NULL OR seq IN (SELECT jsonb_array_elements_text($1->'ids')::bigint))
     ORDER BY seq DESC LIMIT 1025
    """
    (E.param (E.nonNullable E.jsonb))
    (D.rowList ((,) <$> D.column (D.nonNullable D.int8) <*> (AuditEntry <$> D.column (D.nullable (D.refine parseCommandReference D.text)) <*> text <*> text <*> text <*> text <*> stamp)))
