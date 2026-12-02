-- | The machine policy (plan 120, Milestone 2): a file without a machine
-- section is refused, the capability mapping is ADR 0136's, and the
-- revision ignores list order but no decoded value.
module MachinePack.PolicySpec (tests) where

import Data.Set qualified as Set
import Data.Text qualified as Text
import MachinePack.Policy
import MachinePack.PolicyFixture
import MachinePack.Types (ContainmentProfile (..), OperationClass (..), policyRevisionText)
import Shikigami.Agent.Name (mkAgentName)
import Shikigami.Repository (repositoryId)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "machine policy"
    [ testCase "a file with no machine section is NoMachineSection" $ withPolicyFixture \fixture -> do
        loaded <- loadExpression fixture "L.Approvals::{ repositories = [ L.Repository::{ identity = \"mori://fixture/repo\", source = Some checkout } ] }"
        either (@?= NoMachineSection) (assertFailure . ("expected NoMachineSection, got " <>) . show) loaded,
      testCase "a missing file is NoMachineSection" do
        loaded <- loadMachinePolicy undefinedResolver "/nonexistent/shikigami/local-operator.dhall"
        either (@?= NoMachineSection) (assertFailure . ("expected NoMachineSection, got " <>) . show) loaded,
      testCase "the policy reports its repositories, containment and approval" $ withPolicyFixture \fixture -> do
        policy <- loadShape fixture fullShape
        map (.base) policy.repositories @?= ["HEAD"]
        case containmentProfile policy of
          SystemdCgroupV2 _ -> pure ()
          NoProcessProfile -> assertFailure "expected the systemd profile"
        narrowed <- loadShape fixture fullShape {systemd = False}
        containmentProfile narrowed @?= NoProcessProfile
        agent <- either (assertFailure . Text.unpack) pure (mkAgentName fixtureAgent)
        other <- either (assertFailure . Text.unpack) pure (mkAgentName "other-agent")
        assertBool "the approved agent has an entry" (approvalOf policy agent (repositoryId fixtureRepository) /= Nothing)
        assertBool "another agent has none" (approvalOf policy other (repositoryId fixtureRepository) == Nothing),
      testCase "capabilities map to operation classes as ADR 0136 says" $ withPolicyFixture \fixture -> do
        agent <- either (assertFailure . Text.unpack) pure (mkAgentName fixtureAgent)
        let classesOf capabilities = do
              policy <- loadShape fixture fullShape {entry = Just Entry {capabilities = Set.fromList capabilities, rules = Set.empty}}
              maybe (assertFailure "no entry") (pure . allowedClasses) (approvalOf policy agent (repositoryId fixtureRepository))
            followers = [ProvisionClass, OwnershipClass, CleanupClass]
        classesOf [] >>= (@?= Set.empty)
        classesOf ["workspace.read"] >>= (@?= Set.fromList (ReadClass : followers))
        classesOf ["workspace.edit"] >>= (@?= Set.fromList (EditClass : followers))
        classesOf ["workspace.git"] >>= (@?= Set.fromList (GitClass : IntegrationClass : followers))
        classesOf ["workspace.exec"] >>= (@?= Set.fromList (ProcessClass : followers)),
      testCase "reordering lists keeps the revision and changing a capability changes it" $ withPolicyFixture \fixture -> do
        let file order capabilities =
              "L.Approvals::{ repositories = "
                <> list order ["L.Repository::{ identity = \"mori://fixture/repo\", source = Some checkout }", "L.Repository::{ identity = \"mori://fixture/second\", source = Some checkout, base = \"main\" }"]
                <> ", agents = "
                <> list order ["L.AgentApproval::{ agent = \"upgrade-agent\", repository = \"mori://fixture/repo\", capabilities = " <> capabilities <> " }", "L.AgentApproval::{ agent = \"upgrade-agent\", repository = \"mori://fixture/second\", capabilities = [ \"workspace.read\" ] }"]
                <> ", machine = Some L.Machine::{ containment = L.Containment.NoProcessTools } }"
            list order items = "[ " <> Text.unpack (Text.intercalate ", " (map Text.pack (if order then items else reverse items))) <> " ]"
            revision expression = loadExpression fixture expression >>= either (assertFailure . show) (pure . policyRevisionText . policyRevision)
        forward <- revision (file True "[ \"workspace.read\", \"workspace.edit\" ]")
        reversed <- revision (file False "[ \"workspace.edit\", \"workspace.read\" ]")
        changed <- revision (file True "[ \"workspace.read\", \"workspace.git\" ]")
        reversed @?= forward
        assertBool "a changed capability changes the revision" (changed /= forward)
        assertBool "the revision is a sha256 digest" ("sha256:" `Text.isPrefixOf` forward)
    ]
  where
    undefinedResolver = error "a missing file resolves no checkout"
