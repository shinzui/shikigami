module Shikigami.DelegationBatchSpec (tests) where

import Control.Lens ((&), (.~))
import Data.Aeson (Value (Null))
import Data.Generics.Labels ()
import Data.List.NonEmpty (NonEmpty (..))
import Data.List.NonEmpty qualified as NonEmpty
import Data.Set qualified as Set
import Data.Text (Text)
import Keiro.Workflow (WorkflowId)
import Kioku.Id qualified as NominalId
import Shikigami.Activity.Coordinate
import Shikigami.Agent.Decl
  ( AgentDecl (..),
    AmbiguousPolicy (ReturnAmbiguous),
    Behavior (..),
    NoMatchPolicy (ReturnNoMatch),
    RouterConfidence (RoutingMedium),
    RouterPolicy (..),
    Trigger (..),
    defaultDelegationBudget,
    defaultMemoryPolicy,
  )
import Shikigami.Agent.DeclarationValue
import Shikigami.Agent.Delegate
  ( DelegationBatchPreflightError (..),
    DelegationRequest (..),
    PreparedDelegation (..),
    delegatedWorkflowIdV2,
    preflightDelegationBatch,
  )
import Shikigami.Agent.Delegate.Context (DelegateCtx (..), DelegationError (..))
import Shikigami.Agent.Delegate.Depth (DelegationDepth, parseDelegationDepth)
import Shikigami.Agent.Name (AgentName, mkAgentName)
import Shikigami.Agent.Principal (compatibilityIdentity)
import Shikigami.Directory (DirectorySnapshotVersion, DirectorySourceKind (DirectoryDisabledSource), parseDirectorySnapshotVersion)
import Shikigami.Router.Catalog
  ( CandidateAvailability (..),
    CandidateCatalog (..),
    CandidateEntry (..),
    CatalogVersion,
    ExclusionReason (Paused),
    parseCatalogVersion,
  )
import Shikigami.Router.SelectionLimit (SelectionLimit, parseSelectionLimit)
import Shikigami.Trigger.Schedule (parseCron)
import Shikigami.Workflow.Identity (knownWorkflowId)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertEqual, assertFailure, testCase)

tests :: TestTree
tests =
  testGroup
    "DelegationBatch"
    [ testCase "separator-bearing delegation coordinates retain distinct child identities" do
        let declaration = routerDecl & #delegates .~ map fixtureAgentName ["a:b", "a"]
            admitted = catalog & #candidates .~ [candidate "a:b" Available, candidate "a" Available]
            requests = batchRequest "c" "a:b" :| [batchRequest "b:c" "a"]
        case preflightDelegationBatch declaration delegateCtx admitted parentWorkflowId requests of
          Left errors -> assertFailure ("valid distinct coordinates were refused: " <> show errors)
          Right prepared -> do
            let ids = fmap (.childWorkflowId) (NonEmpty.toList prepared)
            assertEqual "distinct children cannot share a reservation or spawn identity" 2 (Set.size (Set.fromList ids))
            assertEqual "retry retains both identities" (Right prepared) (preflightDelegationBatch declaration delegateCtx admitted parentWorkflowId requests),
      testCase "preflight computes every deterministic child id in selection order" do
        let requests = batchRequest "first-key" "first" :| [batchRequest "second-key" "second"]
            expectedIds =
              [ delegatedWorkflowIdV2 parentWorkflowId (fixtureAgentName "first") (declarationCoordinate "first-key"),
                delegatedWorkflowIdV2 parentWorkflowId (fixtureAgentName "second") (declarationCoordinate "second-key")
              ]
        case preflightDelegationBatch routerDecl delegateCtx catalog parentWorkflowId requests of
          Left errors -> assertFailure ("expected valid batch, got " <> show errors)
          Right prepared ->
            assertEqual
              "child ids are all computed before reservation"
              expectedIds
              [childWorkflowId | PreparedDelegation {childWorkflowId} <- NonEmpty.toList prepared],
      testCase "preflight accumulates fan-out, duplicate-key, catalog, and governance failures" do
        let constrained = (routerDecl & #routing .~ (Just (routerPolicy & #maxSelections .~ (fixtureSelectionLimit 1))))
            requests =
              batchRequest "same-key" "first"
                :| [ batchRequest "same-key" "paused",
                     batchRequest "third-key" "intruder"
                   ]
        case preflightDelegationBatch constrained delegateCtx catalog parentWorkflowId requests of
          Right _ -> assertFailure "expected the complete batch to be rejected"
          Left errors -> do
            let found = NonEmpty.toList errors
            assertBool "fan-out is checked" (DelegationBatchSelectionLimitExceeded 3 1 `elem` found)
            assertBool "stable keys are distinct" (DelegationBatchDuplicateKey (declarationCoordinate "same-key") `elem` found)
            assertBool "recorded availability is checked" (DelegationBatchCatalogTargetUnavailable (fixtureAgentName "paused") Paused `elem` found)
            assertBool "missing catalog targets are checked" (DelegationBatchCatalogTargetMissing (fixtureAgentName "intruder") `elem` found)
            assertBool
              "the declaration allow-list remains authoritative"
              (DelegationBatchGovernanceRejected (Just (fixtureAgentName "intruder")) (DelegationNotAllowed (fixtureAgentName "intruder")) `elem` found),
      testCase "preflight checks complete lineage, depth, and parent session before reservation" do
        let blockedCtx = (delegateCtx & #depth .~ (fixtureDelegationDepth 3) & #sessionId .~ (Nothing) & #lineage .~ (map fixtureAgentName ["root", "first"]))
        case preflightDelegationBatch routerDecl blockedCtx catalog parentWorkflowId (batchRequest "cycle" "first" :| []) of
          Right _ -> assertFailure "expected lineage, depth, and session rejection"
          Left errors -> do
            let found = NonEmpty.toList errors
            assertBool "the parent session is required" (DelegationBatchSessionMissing `elem` found)
            assertBool
              "the depth bound is checked before reservation"
              (DelegationBatchGovernanceRejected Nothing (DelegationDepthExceeded 4) `elem` found)
            assertBool
              "the complete ancestor lineage is checked"
              (DelegationBatchGovernanceRejected (Just (fixtureAgentName "first")) (DelegationCycleDetected (fixtureAgentName "first")) `elem` found)
    ]

batchRequest :: Text -> Text -> DelegationRequest
batchRequest key target = DelegationRequest {key = declarationCoordinate key, target = fixtureAgentName target, payload = Null}

parentWorkflowId :: WorkflowId
parentWorkflowId = knownWorkflowId "router-parent"

delegateCtx :: DelegateCtx
delegateCtx =
  DelegateCtx
    { identity = compatibilityIdentity (fixtureAgentName "router"),
      depth = fixtureDelegationDepth 0,
      sessionId = Just nominalSessionFixture,
      parentSessionId = Nothing,
      parentRunWorkflowId = Nothing,
      lineage = map fixtureAgentName ["router"],
      executionPermissions = Nothing,
      executionRootId = Nothing,
      delegationBudgetId = Nothing,
      budgetLimit = defaultDelegationBudget
    }

routerDecl :: AgentDecl
routerDecl =
  AgentDecl
    { name = fixtureAgentName "router",
      description = "batch routing fixture",
      trigger = Event {eventType = declarationCoordinate ("test")},
      behavior = Flow {name = declarationCoordinate "test-flow"},
      delegates = map fixtureAgentName ["first", "second", "paused"],
      delegationBudget = Nothing,
      sanctionedProfile = Nothing,
      capabilityOverlays = [],
      tools = [],
      outputs = [],
      identity = Nothing,
      memory = defaultMemoryPolicy,
      enabled = agentEnablement (True),
      expertise = [],
      execution = Nothing,
      repositoryEvidence = Nothing,
      validatedCommit = Nothing,
      harness = Nothing,
      decisionModels = [],
      routing = Just routerPolicy
    }

routerPolicy :: RouterPolicy
routerPolicy =
  RouterPolicy
    { maxSelections = fixtureSelectionLimit 2,
      minimumConfidence = RoutingMedium,
      onNoMatch = ReturnNoMatch,
      onAmbiguous = ReturnAmbiguous
    }

catalog :: CandidateCatalog
catalog =
  CandidateCatalog
    { router = fixtureAgentName "router",
      version = (either (error . show) id (parseCatalogVersion "a6ef7db1-ecd3-5923-a9ce-3f95ffa4cde4")),
      lifecycleSource = DirectoryDisabledSource,
      lifecycleSourceVersion = either (error . show) id (parseDirectorySnapshotVersion "a6ef7db1-ecd3-5923-a9ce-3f95ffa4cde4"),
      candidates =
        [ candidate "first" Available,
          candidate "second" Available,
          candidate "paused" (Excluded Paused)
        ],
      unassociatedLoadFailures = 0
    }

candidate :: Text -> CandidateAvailability -> CandidateEntry
candidate name availability =
  CandidateEntry
    { name = fixtureAgentName name,
      description = Just name,
      expertise = [],
      availability
    }

nominalSessionFixture :: NominalId.SessionId
nominalSessionFixture = either (error . show) id (NominalId.parseId "kioku_session_01kvxa7d2cezhs874g3n8dfgme")

fixtureAgentName :: Text -> AgentName
fixtureAgentName = either (error . show) id . mkAgentName

fixtureDelegationDepth :: Int -> DelegationDepth
fixtureDelegationDepth = either (error . show) id . parseDelegationDepth . toInteger

fixtureSelectionLimit :: Integer -> SelectionLimit
fixtureSelectionLimit = either (error . show) id . parseSelectionLimit . fromInteger
