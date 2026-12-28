-- | Which workflow asked for a review, read back by review id.
module Shikigami.ApprovalObservationSpec (tests) where

import Hasql.Transaction (Transaction)
import Kiroku.Store.Connection (defaultConnectionSettings, withStore)
import Kiroku.Store.Effect (runStoreIO)
import Kiroku.Store.Transaction (runTransaction)
import Shikigami.Agent.Approval (reviewRequestIdFor)
import Shikigami.Approval.Observation (approvalParent, recordApprovalAssociationTx)
import Shikigami.Migrations.TestSupport (DatabaseFixture, withShikigamiFreshDatabase)
import Shikigami.Workflow.Identity (knownWorkflowId, knownWorkflowName)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (testCase, (@?=))

tests :: DatabaseFixture -> TestTree
tests databaseFixture =
  testGroup
    "approval observation"
    [ testCase "a review id names the workflow that asked, and an unrecorded one names nothing" $
        withShikigamiFreshDatabase databaseFixture \connStr ->
          withStore (defaultConnectionSettings connStr) \store -> do
            let name = knownWorkflowName "shikigami.agent-run"
                run = knownWorkflowId "run-1"
                review = reviewRequestIdFor name run 0
                transact :: Transaction a -> IO a
                transact action = runStoreIO store (runTransaction action) >>= either (fail . show) pure
            transact (recordApprovalAssociationTx (review "a") name run) >>= (@?= Right ())
            transact (approvalParent (review "a")) >>= (@?= Just (name, run))
            transact (approvalParent (review "b")) >>= (@?= Nothing)
    ]
