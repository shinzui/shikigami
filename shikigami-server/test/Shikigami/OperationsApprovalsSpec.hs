-- | A real local request, two remote approvers and a policy rollover.
-- Both serving compositions call this after the root control scenario.
module Shikigami.OperationsApprovalsSpec (decisions) where

import Control.Concurrent.Async (concurrently)
import Control.Monad (forM_)
import Data.Aeson
import Data.Aeson.KeyMap qualified as Keys
import Data.ByteString qualified as BS
import Data.ByteString.Lazy qualified as Lazy
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as T
import Data.Time
import Data.UUID qualified as UUID
import Data.UUID.V4 qualified as UUID
import Kiroku.Store.Connection (KirokuStore)
import Network.HTTP.Client qualified as Http
import Network.HTTP.Types
import OperationsClient qualified as Client
import Relay.Pagination
import Relay.Pagination.Conformance
import Shikigami.Agent.Approval (parseReviewRequestId, reviewDetailPath)
import Shikigami.Inspection.Operations qualified as Operations
import Shikigami.Inspection.Settings
import Shikigami.InspectionHttpSpec (Parked (..), withOtherAgentParked, withParked)
import System.Directory (renameFile)
import Test.Tasty.HUnit

decisions :: Text -> KirokuStore -> InspectionSettings -> (InspectionSettings -> (Int -> Assertion) -> Assertion) -> Assertion
decisions connection store native serve = withParked connection \parked -> do
  Just settings <- pure native.operations
  let config = native {operations = Just settings {mutations = True}}
      path = settings.grantsFile
      staging = path <> ".stage"
      manifest = path <> ".roots"
  now <- getCurrentTime
  manager <- Http.newManager Http.defaultManagerSettings
  let issue = UUID.toASCIIBytes <$> UUID.nextRandom
      operator subject token =
        object
          [ "subject" .= (subject :: Text),
            "token" .= T.decodeUtf8 token,
            "expires" .= addUTCTime 600 now,
            "operations" .= (["runs.read", "reviews.read", "reviews.decide", "commands.submit", "receipts.read"] :: [Text]),
            "restrictions" .= object ["agent" .= Null, "objective" .= Null, "repository" .= Null, "run" .= Null]
          ]
      policy revision operators = publish revision operators []
      publish revision operators grants = do
        let document field = object ["deployment" .= settings.deployment, "revision" .= (revision :: Int), field]
        encodeFile staging (document ("operators" .= (operators :: [Value])))
        encodeFile manifest (object ["deployment" .= settings.deployment, "revision" .= revision, "roots" .= ([] :: [Value]), "runs" .= (grants :: [Value])])
        Operations.publishRootGrants store config staging manifest >>= (@?= True)
      base = "/v1/shikigami/ops/"
      auth token = (hAuthorization, "Bearer " <> token)
      get port token suffix = Client.fetch manager port methodGet (base <> suffix) [auth token]
      post port token suffix headers body = do
        req <- Http.parseRequest ("http://127.0.0.1:" <> show port <> base <> suffix)
        Http.httpLbs req {Http.method = methodPost, Http.requestHeaders = auth token : (hOrigin, "https://ops.example") : (hContentType, "application/json") : headers, Http.requestBody = Http.RequestBodyLBS (encode body)} manager
      check code request = do
        response <- request
        assertEqual (show (Http.path (Http.getOriginalRequest response))) code (Http.responseStatus response)
        let bytes = Lazy.toStrict (Http.responseBody response)
        forM_ [T.encodeUtf8 parked.review, T.encodeUtf8 parked.runId, "PRIVATE_GRAPH", "incarnation", "promiseId", "private-reason"] \secret -> assertBool "private approval data leaked" (not (secret `BS.isInfixOf` bytes))
        Just (Object body) <- pure (decode (Http.responseBody response))
        pure body
      inbox port token = do
        page <- check status200 (get port token "approvals")
        Just (Success [Object edge]) <- pure (fromJSON @[Value] <$> Keys.lookup "edges" page)
        Just (Object item) <- pure (Keys.lookup "node" edge)
        Keys.lookup "canDecide" item @?= Just (Bool True)
        Just (String review) <- pure (Keys.lookup "id" item)
        pure review
      preview port token review kind = do
        body <- check status200 (post port token "commands/preview" [] (object ["kind" .= (kind :: Text), "target" .= (review :: Text)]))
        Just (String ref) <- pure (Keys.lookup "preview" body)
        Just (String op) <- pure (Keys.lookup "operation" body)
        pure (ref, op)
      decide port token ref reason = post port token "commands" [("Idempotency-Key", "decision")] (object ["confirm" .= True, "preview" .= (ref :: Text), "reason" .= (reason :: Text)])
  old <- issue
  policy 10 [operator "approver" old]
  renameFile staging path
  serve config \port -> do
    review <- inbox port old
    Right key <- pure (parseReviewRequestId parked.review)
    reviewDetailPath key @?= T.pack base <> "approvals/" <> review
    (ref, _) <- preview port old review "reject-review"
    policy 11 []
    -- The verifier still has revision 10. The application grant must veto.
    result <- decide port old ref "private-reason"
    assertBool "revoked approval admitted" (Http.responseStatus result `elem` [status404, status409])
    item <- check status200 (get port old ("approvals/" <> T.unpack review))
    Keys.lookup "canDecide" item @?= Just (Bool False)
  a <- issue
  b <- issue
  policy 12 [operator "approver" a, operator "other" b]
  renameFile staging path
  serve config \port -> do
    review <- inbox port a
    inbox port b >>= (@?= review)
    (approve, first) <- preview port a review "approve-review"
    (reject, second) <- preview port b review "reject-review"
    let send token ref = decide port token ref "private-reason"
    (left, right) <- concurrently (send a approve) (send b reject)
    let contenders = [(a, approve, first, left), (b, reject, second, right)]
    [(winner, ref, op, _)] <- pure [entry | entry@(_, _, _, reply) <- contenders, Http.responseStatus reply == status200]
    [(loser, _, other, reply)] <- pure [entry | entry@(_, _, _, r) <- contenders, Http.responseStatus r /= status200]
    assertBool "unexpected decision failure" (Http.responseStatus reply `elem` [status404, status409])
    _ <- check status404 (get port loser ("commands/" <> T.unpack other))
    receipt <- check status200 (get port winner ("commands/" <> T.unpack op))
    Keys.lookup "outcome" receipt @?= Just (String "final")
    check status200 (send winner ref) >>= (@?= receipt)
    _ <- check status409 (decide port winner ref "changed")
    _ <- check status404 (get port winner ("approvals/" <> T.unpack review))
    pure ()
  parked.resume
  forM_ [(13, False), (14, True)] \(revision, race) -> withParked connection \nested -> do
    a <- issue
    b <- issue
    let subject = "controller-" <> T.pack (show revision)
        other = "reviewer-" <> T.pack (show revision)
        grant = object ["subject" .= subject, "run" .= nested.runId, "command" .= String "cancel-run", "expires" .= addUTCTime 500 now]
    publish revision [operator subject a, operator other b] [grant]
    renameFile staging path
    serve config \port -> do
      review <- inbox port a
      detail <- check status200 (get port a ("approvals/" <> T.unpack review))
      Just (String run) <- pure (Keys.lookup "run" detail)
      _ <- check status404 (post port b "commands/preview" [] (object ["kind" .= String "cancel-run", "target" .= run]))
      (cancel, operation) <- preview port a run "cancel-run"
      (approve, decision) <- preview port b review "approve-review"
      let stop = decide port a cancel "private-reason"
          vote = decide port b approve "private-reason"
          reject reply = assertBool "expected stale confirmation" (Http.responseStatus reply `elem` [status404, status409])
          receipt token ref = get port token ("commands/" <> T.unpack ref)
      (stopped, voted) <- if race then concurrently stop vote else (,) <$> stop <*> vote
      if Http.responseStatus stopped == status200
        then do
          reject voted
          _ <- check status404 (receipt b decision)
          saved <- check status200 (receipt a operation)
          check status200 stop >>= (@?= saved)
          Keys.lookup "outcome" saved @?= Just (String "final")
          let target position owner delivery = object ["position" .= (position :: Int), "owner" .= (owner :: Text), "delivery" .= (delivery :: Text), "downstream" .= String "unconfirmed", "status" .= String "cancelled"]
          Keys.lookup "targets" saved @?= Just (toJSON [target 1 "run" "no-parent", target 2 "approval" "withheld-cancelled", object ["position" .= (3 :: Int), "owner" .= String "execution", "status" .= String "already-terminal", "delivery" .= String "unknown", "downstream" .= String "unconfirmed"]])
        else do
          assertBool ("cancel failed " <> show (Http.responseStatus stopped)) race
          reject stopped
          _ <- check status404 (receipt a operation)
          _ <- check status200 (receipt b decision)
          Http.responseStatus voted @?= status200
          nested.resume
      _ <- check status404 (get port a ("approvals/" <> T.unpack review))
      pure ()
  withParked connection \first ->
    withOtherAgentParked connection \hidden ->
      withParked connection \lastWait -> do
        reader <- issue
        let limited = case operator "reader" reader of
              Object fields -> Object (Keys.insert "operations" (toJSON (["reviews.read", "runs.read"] :: [Text])) (Keys.insert "restrictions" (object ["agent" .= String "portable-note", "objective" .= Null, "repository" .= Null, "run" .= Null]) fields))
              _ -> error "operator fixture"
            identity pending = case parseReviewRequestId pending.review of
              Right key -> T.takeWhileEnd (/= '/') (reviewDetailPath key)
              _ -> error "fixture review"
        policy 15 [limited]
        renameFile staging path
        serve config \port -> do
          let readPage page = do
                let forward = page.direction == Forward
                    query = (if forward then "?first=" else "?last=") <> show page.pageSize <> maybe "" (\c -> (if forward then "&after=" else "&before=") <> T.unpack (cursorToText c)) page.cursor
                reply <- get port reader ("approvals" <> query)
                Http.responseStatus reply @?= status200
                either fail pure (eitherDecode @(Connection Value) (Http.responseBody reply))
              batch ids = post port reader "approvals/batch" [] (object ["ids" .= (ids :: [Text])])
          page <- readPage (PageRequest 20 Forward Nothing)
          let expected = map (.node) page.edges
              ids = map identity [first, hidden, lastWait]
          [Keys.lookup "id" node | Object node <- expected] @?= map (Just . String . identity) [first, lastWait]
          report <- checkConformance (defaultConformanceConfig 1) show readPage expected
          assertBool (T.unpack (renderConformanceReport report)) (conformancePassed report)
          _ <- check status404 (get port reader ("approvals/" <> T.unpack (identity hidden)))
          selected <- check status200 (batch ids)
          Keys.lookup "approvals" selected @?= Just (toJSON expected)
          Keys.lookup "missing" selected @?= Just (toJSON [identity hidden])
          first.resolve
          after <- check status200 (batch ids)
          Keys.lookup "approvals" after @?= Just (toJSON (drop 1 expected))
          _ <- check status404 (get port reader ("approvals/" <> T.unpack (identity first)))
          pure ()
        hidden.resolve
        remote <- issue
        policy 16 [operator "remote-contender" remote]
        renameFile staging path
        serve config \port -> do
          review <- inbox port remote
          review @?= identity lastWait
          (previewRef, operation) <- preview port remote review "reject-review"
          (localWon, reply) <- concurrently lastWait.tryResolve (decide port remote previewRef "private-reason")
          let status = Http.responseStatus reply
          assertBool "only the winning operator receives a success" (if localWon then status `elem` [status404, status409] else status == status200)
          _ <- check (if localWon then status404 else status200) (get port remote ("commands/" <> T.unpack operation))
          _ <- check status404 (get port remote ("approvals/" <> T.unpack review))
          lastWait.resume
