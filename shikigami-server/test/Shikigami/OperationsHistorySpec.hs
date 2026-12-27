{-# LANGUAGE MultilineStrings #-}

-- | Seed retained outcomes at the persistence boundary. Neither API caller
-- has a command grant, a preview or a stored idempotency key.
module Shikigami.OperationsHistorySpec (history) where

import Control.Monad (forM_)
import Data.Aeson
import Data.Aeson.KeyMap qualified as Keys
import Data.ByteString qualified as BS
import Data.ByteString.Lazy qualified as Lazy
import Data.Text (Text)
import Data.Text qualified as T
import Hasql.Pool qualified as Pool
import Hasql.Session qualified as Session
import Kiroku.Store.Connection (KirokuStore (..))
import Network.HTTP.Client qualified as Http
import Network.HTTP.Types
import OperationsClient qualified as Client
import Relay.Pagination
import Relay.Pagination.Conformance
import Test.Tasty.HUnit

history :: KirokuStore -> Http.Manager -> Int -> Header -> Header -> Header -> Assertion
history store manager port own auditor denied = do
  Right () <-
    Pool.use
      store.pool
      ( Session.script
          """
          INSERT INTO shikigami.operator_receipts
            (operation_ref,preview_ref,deployment,subject,key_digest,request_digest,policy_revision,command_kind,target_ref,reviewed,outcome,recorded_at)
          SELECT 'operation_00000000-0000-0000-0000-'||lpad(i::text,12,'0'), 'PRIVATE_PREVIEW_'||i,
            CASE WHEN i=10 THEN 'outside' ELSE 'test' END,
            CASE WHEN i=9 THEN 'other' ELSE 'owner' END, 'PRIVATE_KEY_'||i, 'PRIVATE_REQUEST', '1',
            'stop-root','PRIVATE_TARGET','{"root":"PRIVATE_OWNER"}'::jsonb,'final', '2026-06-01T15:00:00Z'
            FROM generate_series(1,10) i;
          INSERT INTO shikigami.operator_audit
            (operation_ref,deployment,subject,policy_revision,command_kind,target_ref,outcome,recorded_at)
            SELECT operation_ref,deployment,subject,policy_revision,command_kind,target_ref,outcome,recorded_at
              FROM shikigami.operator_receipts;
          INSERT INTO shikigami.operator_audit (deployment,subject,policy_revision,command_kind,outcome,recorded_at)
            VALUES ('test','other','1','stop-root','denied','2026-06-01T15:00:00Z');
          """
      )
  let prefix = "/v1/shikigami/ops/"
      fetch credential suffix = Client.fetch manager port methodGet (prefix <> suffix) [credential]
      check response = do
        Http.responseStatus response @?= status200
        let bytes = Lazy.toStrict (Http.responseBody response)
        forM_ ["PRIVATE_", "outside", "reviewed", "keyDigest", "seq\""] \secret -> assertBool "private receipt data" (not (BS.isInfixOf secret bytes))
      readPage credential path page = do
        let forward = page.direction == Forward
            query = (if forward then "?first=" else "?last=") <> show page.pageSize <> maybe "" (\c -> (if forward then "&after=" else "&before=") <> T.unpack (cursorToText c)) page.cursor
        response <- fetch credential (path <> query)
        check response
        lookup "X-Coverage" (Http.responseHeaders response) @?= Just "retained"
        either fail pure (eitherDecode @(Connection Value) (Http.responseBody response))
      walk credential path count = do
        let readWindow = readPage credential path
        page <- readWindow (PageRequest 20 Forward Nothing)
        length page.edges @?= count
        report <- checkConformance (defaultConformanceConfig 3) show readWindow (map (.node) page.edges)
        assertBool (T.unpack (renderConformanceReport report)) (conformancePassed report)
        pure page
      operation n = "operation_00000000-0000-0000-0000-" <> T.justifyRight 12 '0' (T.pack (show (n :: Int)))
      detail i = "commands/" <> T.unpack (operation i)
      batch credential ids = do
        request <- Http.parseRequest ("http://127.0.0.1:" <> show port <> prefix <> "commands/batch")
        Http.httpLbs request {Http.method = methodPost, Http.requestHeaders = [credential, (hContentType, "application/json")], Http.requestBody = Http.RequestBodyLBS (encode (object ["ids" .= (ids :: [Text])]))} manager
  commands <- walk own "commands" 8
  _ <- walk auditor "audit" 10
  response <- fetch own (detail 1)
  check response
  Just item <- pure (decode (Http.responseBody response))
  map (.node) (take 1 commands.edges) @?= [item]
  forM_ [(auditor, "commands"), (denied, "commands"), (denied, "audit"), (own, "audit"), (own, detail 9), (own, detail 10), (auditor, detail 1)] \(credential, path) ->
    fetch credential path >>= \result -> Http.responseStatus result @?= status404
  forM_ [own, auditor, denied] \credential -> do
    result <- batch credential (map operation [1, 9, 10, 1])
    check result
    Just (Object fields) <- pure (decode (Http.responseBody result))
    Keys.lookup "commands" fields @?= Just (toJSON [item | credential == own])
    Keys.lookup "missing" fields @?= Just (toJSON (map operation ([1 | credential /= own] <> [9, 10])))
  forM_ [[], ["preview"], replicate 101 (operation 1)] \bad -> batch own bad >>= \result -> Http.responseStatus result @?= status400
  fetch own "commands?from=invalid" >>= \result -> Http.responseStatus result @?= status422
  fetch auditor "audit?until=2026-06-01T15:00:00Z" >>= \result -> do
    check result
    Just (Object fields) <- pure (decode (Http.responseBody result))
    Keys.lookup "edges" fields @?= Just (toJSON ([] :: [Value]))
  -- A lost row invalidates a frozen continuation rather than sliding it.
  Just cursor <- pure commands.pageInfo.startCursor
  Right () <- Pool.use store.pool (Session.script "DELETE FROM shikigami.operator_receipts WHERE operation_ref='operation_00000000-0000-0000-0000-000000000002'")
  fetch own ("commands?first=1&after=" <> T.unpack (cursorToText cursor)) >>= \result -> Http.responseStatus result @?= status400
