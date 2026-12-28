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
import Shikigami.Inspection.Operations qualified as Operations
import Shikigami.Inspection.Settings
import Shikigami.InspectionHttpSpec (Parked (..), withParked)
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
      policy revision operators = do
        let document field = object ["deployment" .= settings.deployment, "revision" .= (revision :: Int), field]
        encodeFile staging (document ("operators" .= (operators :: [Value])))
        encodeFile manifest (document ("roots" .= ([] :: [Value])))
        Operations.publishRootGrants store config staging manifest >>= (@?= True)
      base = "/v1/shikigami/ops/"
      auth token = (hAuthorization, "Bearer " <> token)
      get port token suffix = Client.fetch manager port methodGet (base <> suffix) [auth token]
      post port token suffix headers body = do
        req <- Http.parseRequest ("http://127.0.0.1:" <> show port <> base <> suffix)
        Http.httpLbs req {Http.method = methodPost, Http.requestHeaders = auth token : (hOrigin, "https://ops.example") : (hContentType, "application/json") : headers, Http.requestBody = Http.RequestBodyLBS (encode body)} manager
      check code request = do
        response <- request
        Http.responseStatus response @?= code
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
