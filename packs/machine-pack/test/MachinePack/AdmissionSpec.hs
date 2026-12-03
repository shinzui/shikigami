-- | Local admission (plan 120, Milestone 2): the enumerated cases of the
-- plan's Validation and Acceptance, and five properties at 2000 cases each:
-- totality, refusal precedence, monotonicity, control operations and
-- soundness.
--
-- Policies are real approvals files ("MachinePack.PolicyFixture"); states
-- and envelopes are built only through checked parsers and the public
-- functions of "MachinePack.Admission".
module MachinePack.AdmissionSpec (tests) where

import Control.Exception (evaluate)
import Data.Either (isLeft, isRight)
import Data.List.NonEmpty (NonEmpty (..))
import Data.List.NonEmpty qualified as NonEmpty
import Data.Map.Strict qualified as Map
import Data.Maybe (isJust, isNothing)
import Data.Set qualified as Set
import Data.Text qualified as Text
import MachinePack.Admission
import MachinePack.CommandFixture
import MachinePack.Policy
import MachinePack.PolicyFixture
import MachinePack.Protocol
import MachinePack.Types
import Numeric.Natural (Natural)
import Shikigami.Execution.Identity (OperationId)
import Shikigami.StateRevision (advanceRevision, initialRevision)
import Shikigami.Trust.LocalOperator.Approvals (ApprovedRule (..), MachineCeilings (..), commandConcurrencyNumber, launchDeadlineSeconds, outputLimitBytes)
import Shikigami.WorkerSession.Input (workerSessionId)
import Shikigami.Workspace.GitTypes (GitCommitRequest (..))
import Shikigami.Workspace.Provider (Replacement (..))
import Shikigami.Workspace.Reference (WorkspaceRef (..))
import Shikigami.Workspace.Value (processOutputBytesNumber, processSecondsNumber, workspaceCoordinate, workspaceCoordinateText)
import Test.QuickCheck
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (Assertion, assertBool, assertFailure, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "machine admission"
    [ testGroup "enumerated cases" enumerated,
      testGroup
        "properties"
        [ property' "totality" totality,
          property' "refusal precedence" precedence,
          property' "monotonicity" monotonicity,
          property' "control operations ignore the concurrency ceiling" controlOperations,
          property' "soundness" soundness
        ]
    ]
  where
    property' name check = testCase name $ withPolicyFixture \policies -> do
      fixture <- newFixture
      result <- quickCheckWithResult stdArgs {maxSuccess = 2000, chatty = False} (check policies fixture)
      assertBool (output result) (isSuccess result)

chooseNat :: (Natural, Natural) -> Gen Natural
chooseNat (lo, hi) = fromInteger <$> chooseInteger (toInteger lo, toInteger hi)

-- Enumerated cases ------------------------------------------------------------------

enumerated :: [TestTree]
enumerated =
  [ case' "Provision admits the entry's base and exact commits, and refuses anything else" \run fixture -> do
      let provision text = baseScenario fixture plainShape (Provision (selector text))
      admittedWith run (provision "HEAD") \view -> view.explicitBase @?= Nothing
      admittedWith run (provision exactE) \view -> fmap workspaceCoordinateText view.explicitBase @?= Just exactE
      refusedAs run (provision "main") UnknownRepository
      refusedAs run (provision (Text.replicate 39 "e")) UnknownRepository,
    case' "every non-process operation is admitted with its class" \run fixture -> do
      let operations =
            [ (ReadFile (workspaceCoordinate "README.md") fixture.captured, ReadClass),
              (ListFiles (workspaceCoordinate "src") fixture.captured, ReadClass),
              (ReplaceFile (replacement "src/Main.hs"), EditClass),
              (GitStatus, GitClass),
              (GitDiff fixture.captured, GitClass),
              (GitCommit GitCommitRequest {expectedParent = fixture.commitC, message = workspaceCoordinate "Upgrade"}, GitClass),
              (FenceOwner fixture.intentT, OwnershipClass),
              (AdmitWrite (workerSessionId "session-1"), OwnershipClass),
              (Cleanup, CleanupClass),
              (Integrate (fixture.first :| [fixture.second]), IntegrationClass)
            ]
      mapM_ (\(operation, class') -> admittedWith run (baseScenario fixture plainShape operation) \view -> view.operationClass @?= class') operations
      refusedAs run (baseScenario fixture plainShape (Integrate (fixture.second :| [fixture.fresh]))) UnknownRepository,
    case' "an edit must be in a workspace provisioned at its base" \run fixture -> do
      let edit = baseScenario fixture plainShape (ReplaceFile (replacement "a.txt"))
      refusedAs run edit {space = fixture.fresh} UnknownRepository
      refusedAs run edit {commit = Just fixture.commitD} UnknownRepository
      refusedAs run edit {commit = Nothing} MalformedCommand,
    case' "process operations need workspace.exec, a profile and a named rule" \run fixture -> do
      let processes = [launch fixture.build 60 4096, ObserveProcess, CancelProcess]
          under shape' operation = baseScenario fixture shape' operation
      mapM_ (\operation -> refusedAs run (under plainShape operation) (OutsidePolicy ProcessClass)) processes
      mapM_ (\operation -> refusedAs run (under (withExec plainShape) operation) UnqualifiedContainment) processes
      let qualified = (withExec plainShape) {systemd = True}
      mapM_ (\operation -> admitted run (under qualified operation)) processes
      refusedAs run (under qualified (launch fixture.unnamed 60 4096)) (OutsidePolicy ProcessClass),
    case' "another principal, another machine" \run fixture -> do
      let edit = baseScenario fixture plainShape (ReplaceFile (replacement "a.txt"))
      admitted run edit
      refusedAs run edit {who = fixture.stranger} PrincipalNotApproved
      refusedAs run edit {target = fixture.elsewhere} WrongMachine,
    case' "an applied fence refuses older epochs except the same transfer's retry" \run fixture -> do
      let fenced scenario = scenario {fenceList = [FenceEnvelope {workspace = fixture.first, fencedBelow = revisionAt 4, transfer = fixture.transferT}]}
          edit = fenced (baseScenario fixture plainShape (ReplaceFile (replacement "a.txt")))
      refusedAs run edit StaleEpoch
      admitted run edit {at = revisionAt 4}
      admittedWith run (fenced (baseScenario fixture plainShape (FenceOwner fixture.intentT))) \admitted' -> admitted'.retriedFence @?= True
      refusedAs run (fenced (baseScenario fixture plainShape (FenceOwner fixture.intentOther))) StaleEpoch,
    case' "the concurrency ceiling refuses work and admits control" \run fixture -> do
      let busy shape' operation = (baseScenario fixture shape' operation) {flight = 2}
          qualified = (withExec plainShape) {systemd = True}
      mapM_
        (\operation -> refusedAs run (busy plainShape operation) (CeilingExceeded ConcurrentCommands))
        [ReplaceFile (replacement "a.txt"), Provision (selector "HEAD"), GitCommit GitCommitRequest {expectedParent = fixture.commitC, message = workspaceCoordinate "Upgrade"}]
      mapM_ (admitted run . busy qualified) [ObserveProcess, CancelProcess]
      mapM_ (admitted run . busy plainShape) [FenceOwner fixture.intentT, AdmitWrite (workerSessionId "session-1"), Cleanup],
    case' "launch seconds and output bytes are bounded by the rule and the machine" \run fixture -> do
      let qualified = (withExec plainShape) {systemd = True}
          launching rule seconds bytes = baseScenario fixture qualified (launch rule seconds bytes)
      admitted run (launching fixture.build 600 4096)
      refusedAs run (launching fixture.build 601 4096) (CeilingExceeded ProcessSeconds)
      admitted run (launching fixture.short 300 4096)
      refusedAs run (launching fixture.short 301 4096) (CeilingExceeded ProcessSeconds)
      admitted run (launching fixture.short 60 65536)
      refusedAs run (launching fixture.short 60 65537) (CeilingExceeded OutputBytes)
      admitted run (launching fixture.build 60 262144)
      refusedAs run (launching fixture.build 60 262145) (CeilingExceeded OutputBytes)
      -- An omitted limit is the rule's, within the machine's ceiling.
      let asking rule seconds bytes = baseScenario fixture qualified (LaunchProcess rule (either (error . Text.unpack) id (mkLaunchInput seconds bytes)))
      admittedWith run (asking fixture.build Nothing Nothing) \admitted' -> admitted'.launch @?= Just Launch {seconds = 600, outputBytes = 262144}
      admittedWith run (asking fixture.short Nothing Nothing) \admitted' -> admitted'.launch @?= Just Launch {seconds = 300, outputBytes = 65536}
      admittedWith run (asking fixture.short (Just 60) Nothing) \admitted' -> admitted'.launch @?= Just Launch {seconds = 60, outputBytes = 65536},
    case' "a deadline at now has passed, and malformation is checked first" \run fixture -> do
      let edit = baseScenario fixture plainShape (ReplaceFile (replacement "a.txt"))
      refusedAs run edit {expiresOffset = 0} DeadlinePassed
      refusedAs run edit {expiresOffset = -10, sentOffset = -5} MalformedCommand,
    case' "a binding digest that is not a digest is malformed" \run fixture -> do
      let edit = baseScenario fixture plainShape (ReplaceFile (replacement "a.txt"))
      refusedAs run edit {bindingDigest = workspaceCoordinate "sha256:binding"} MalformedCommand,
    case' "paths that leave the workspace are malformed" \run fixture -> do
      refusedAs run (baseScenario fixture plainShape (ReplaceFile (replacement "../x"))) MalformedCommand
      refusedAs run (baseScenario fixture plainShape (ReplaceFile (replacement ".git/config"))) MalformedCommand
  ]
  where
    case' name body = testCase name $ withPolicyFixture \policies -> do
      fixture <- newFixture
      body (\scenario -> (\(_, _, _, _, result) -> result) <$> decide policies fixture scenario) fixture
    replacement path = Replacement {path = workspaceCoordinate path, expected = Nothing, content = "x"}

refusedAs :: (Scenario -> IO (Either MachineRefusal AdmittedCommand)) -> Scenario -> MachineRefusal -> Assertion
refusedAs run scenario expected =
  run scenario >>= \case
    Left refusal -> refusal @?= expected
    Right admitted' -> assertFailure ("expected " <> show expected <> ", admitted " <> show admitted' <> " for " <> show scenario.does)

admitted :: (Scenario -> IO (Either MachineRefusal AdmittedCommand)) -> Scenario -> Assertion
admitted run scenario = admittedWith run scenario (const (pure ()))

admittedWith :: (Scenario -> IO (Either MachineRefusal AdmittedCommand)) -> Scenario -> (AdmittedCommand -> Assertion) -> Assertion
admittedWith run scenario check =
  run scenario >>= \case
    Left refusal -> assertFailure ("expected admission of " <> show scenario.does <> ", refused " <> show refusal)
    Right admitted' -> check admitted'

-- Generators --------------------------------------------------------------------------

-- | An admissible command of any operation, under a policy that allows it.
genAdmissible :: Fixture -> Gen Scenario
genAdmissible fixture = do
  lowered' <- arbitrary
  let shape' = fullShape {lowered = lowered'}
      secondsCeiling = if lowered' then 300 else 600
      bytesCeiling = if lowered' then 65536 else 262144
  operation <-
    frequency
      [ (8, Provision . selector <$> elements ["HEAD", exactE, exactE64]),
        (5, (`ReadFile` fixture.captured) . workspaceCoordinate <$> elements ["README.md", "src/Main.hs"]),
        (5, (`ListFiles` fixture.captured) . workspaceCoordinate <$> elements ["", "src"]),
        (5, (\path -> ReplaceFile Replacement {path = workspaceCoordinate path, expected = Nothing, content = "x"}) <$> elements ["a.txt", "src/Main.hs"]),
        ( 24,
          do
            (rule, ruleSeconds, ruleBytes) <- elements [(fixture.build, 900, 1048576), (fixture.short, 300, 65536)]
            seconds <- chooseNat (1, min ruleSeconds secondsCeiling)
            bytes <- chooseNat (1, min ruleBytes bytesCeiling)
            pure (launch rule seconds bytes)
        ),
        (5, pure ObserveProcess),
        (5, pure CancelProcess),
        (5, pure GitStatus),
        (5, pure (GitDiff fixture.captured)),
        (5, pure (GitCommit GitCommitRequest {expectedParent = fixture.commitC, message = workspaceCoordinate "Upgrade"})),
        (5, elements [Integrate (fixture.second :| []), Integrate (fixture.first :| [fixture.second])]),
        (8, pure (FenceOwner fixture.intentT)),
        (5, pure (AdmitWrite (workerSessionId "session-1"))),
        (5, pure Cleanup)
      ]
  let base' = baseScenario fixture shape' operation
  flight' <- if isWorkOperation operation then chooseNat (0, if lowered' then 0 else 1) else chooseNat (0, 50)
  via' <- oneof [pure fixture.site, fixture.dispatch . revisionAt <$> chooseInt (1, 5)]
  nowOffset' <- chooseInteger (-600, 0)
  expires <- chooseInteger (1, 3600)
  sent <- chooseInteger (-600, 0)
  -- A fence at or below the epoch, or a retried fence for the transfer that set it.
  fences' <- case operation of
    FenceOwner _ -> frequency [(2, pure []), (1, pure [fenceAt fixture.first 3 fixture.transferT]), (2, (\n -> [fenceAt fixture.first n fixture.transferT]) <$> chooseInt (4, 6))]
    _ -> elements [[], [fenceAt base'.space 3 fixture.transferOther], [fenceAt base'.space 2 fixture.transferOther]]
  pure base' {flight = flight', via = via', nowOffset = nowOffset', expiresOffset = expires, sentOffset = sent, fenceList = fences'}

fenceAt :: WorkspaceRef -> Int -> OperationId -> FenceEnvelope
fenceAt workspace' n transfer' = FenceEnvelope {workspace = workspace', fencedBelow = revisionAt n, transfer = transfer'}

-- | Breaker @k@ falsifies admission check @k@ (1 to 10), and only it.
-- 'Nothing' when it cannot apply to the scenario's operation.
breaker :: Fixture -> Int -> Scenario -> Maybe (Gen Scenario)
breaker fixture k scenario = case k of
  1 ->
    Just $
      oneof $
        [ (\d -> scenario {sentOffset = scenario.expiresOffset + d}) <$> chooseInteger (1, 600),
          pure scenario {commit = maybe (Just fixture.commitC) (const Nothing) scenario.commit},
          pure scenario {via = fixture.dispatch initialRevision}
        ]
          <> [pure scenario {does = path'} | Just path' <- [escapingPath scenario.does]]
  2 -> Just ((\d -> scenario {nowOffset = scenario.expiresOffset + d}) <$> chooseInteger (0, 600))
  3 -> Just (pure scenario {target = fixture.elsewhere})
  4 -> Just ((\n -> scenario {fenceList = scenario.fenceList <> [fenceAt scenario.space n fixture.transferOther]}) <$> chooseInt (4, 7))
  5 -> Just $ case scenario.does of
    Provision _ -> elements [scenario {does = Provision (selector "main")}, scenario {does = Provision (selector (Text.replicate 39 "e"))}, unhosted]
    Integrate workspaces -> elements [scenario {does = Integrate (NonEmpty.cons fixture.fresh workspaces)}, scenario {provisionedAt = Map.delete scenario.space scenario.provisionedAt}, unhosted]
    _ -> elements [scenario {provisionedAt = Map.delete scenario.space scenario.provisionedAt}, scenario {commit = Just fixture.commitD}, unhosted]
  6 -> Just (pure scenario {who = fixture.stranger})
  7 -> Just (pure scenario {shape = withoutClass (operationClass scenario.does) scenario.shape})
  8 -> if operationClass scenario.does == ProcessClass then Just (pure scenario {shape = scenario.shape {systemd = False}}) else Nothing
  9 -> case scenario.does of
    LaunchProcess _ input -> Just (pure scenario {does = LaunchProcess fixture.unnamed input})
    _ -> Nothing
  10 -> case scenario.does of
    LaunchProcess rule input ->
      let (ruleSeconds, ruleBytes) = if rule == fixture.short then (300, 65536) else (900, 1048576)
          secondsLimit = min ruleSeconds (if scenario.shape.lowered then 300 else 600)
          bytesLimit = min ruleBytes (if scenario.shape.lowered then 65536 else 262144)
       in Just $
            oneof
              [ busy,
                (\s -> scenario {does = LaunchProcess rule (either (error . Text.unpack) id (mkLaunchInput (Just s) (launchOutputBytes input)))}) <$> chooseNat (secondsLimit + 1, secondsLimit + 300),
                (\b -> scenario {does = LaunchProcess rule (either (error . Text.unpack) id (mkLaunchInput (launchSeconds input) (Just b)))}) <$> chooseNat (bytesLimit + 1, bytesLimit + 4096)
              ]
    operation | isWorkOperation operation -> Just busy
    _ -> Nothing
  _ -> Nothing
  where
    unhosted = scenario {shape = scenario.shape {hosted = False, entry = Nothing}}
    busy = (\extra -> scenario {flight = (if scenario.shape.lowered then 1 else 2) + extra}) <$> chooseNat (0, 20)

escapingPath :: MachineOperation -> Maybe MachineOperation
escapingPath = \case
  ReadFile _ limit -> Just (ReadFile (workspaceCoordinate "../x") limit)
  ListFiles _ limit -> Just (ListFiles (workspaceCoordinate ".git") limit)
  ReplaceFile Replacement {expected, content} -> Just (ReplaceFile Replacement {path = workspaceCoordinate ".git/config", expected, content})
  _ -> Nothing

-- | Remove the capabilities that grant a class. Provisioning, ownership and
-- cleanup follow any capability, so for them every capability goes.
withoutClass :: OperationClass -> Shape -> Shape
withoutClass class' shape' = shape' {entry = fmap (\e -> e {capabilities = Set.difference e.capabilities granting}) shape'.entry}
  where
    granting = case class' of
      ReadClass -> Set.singleton "workspace.read"
      EditClass -> Set.singleton "workspace.edit"
      GitClass -> Set.singleton "workspace.git"
      IntegrationClass -> Set.singleton "workspace.git"
      ProcessClass -> Set.singleton "workspace.exec"
      ProvisionClass -> everything
      OwnershipClass -> everything
      CleanupClass -> everything
    everything = Set.fromList ["workspace.read", "workspace.edit", "workspace.git", "workspace.exec"]

-- | An admissible scenario with breakers: the lowest is chosen uniformly
-- (or none), and each higher one is added with probability 0.3.
genScenario :: Fixture -> Gen (Scenario, Maybe Int)
genScenario fixture = do
  baseline <- genAdmissible fixture
  lowest <- elements (Nothing : map Just [1 .. 10])
  case lowest of
    Nothing -> pure (baseline, Nothing)
    Just k -> do
      higher <- filterM' (const ((< 3) <$> chooseInt (0, 9))) [k + 1 .. 10]
      broken <- foldDescending baseline (k : higher)
      pure (broken, Just k)
  where
    -- Apply breakers from the highest to the lowest, so a lower breaker's
    -- change is the last word on any field two of them touch.
    foldDescending scenario ks = go scenario (reverse ks)
    go scenario [] = pure scenario
    go scenario (k : rest) = case breaker fixture k scenario of
      Just gen -> gen >>= \next -> go next rest
      Nothing -> go scenario rest

filterM' :: (a -> Gen Bool) -> [a] -> Gen [a]
filterM' _ [] = pure []
filterM' keep (x : xs) = do
  kept <- keep x
  rest <- filterM' keep xs
  pure (if kept then x : rest else rest)

-- Properties ------------------------------------------------------------------------------

totality :: PolicyFixture -> Fixture -> Property
totality policies fixture =
  checkCoverage $ forAllShow (genScenario fixture) (show . fst) \(scenario, _) -> ioProperty do
    (_, _, _, _, result) <- decide policies fixture scenario
    _ <- evaluate (length (either show describe result))
    pure
      (foldr (\tag p -> cover 1 (operationTagOf scenario.does == tag) ("operation " <> tag) p) (refusalCoverage result) operationTags)
  where
    refusalCoverage result = foldr (\tag p -> cover 1 (refusalTag result == tag) ("refusal " <> tag) p) (property True) refusalTags
    describe admitted' = show admitted' <> show admitted'.repository <> show admitted'.rule <> show admitted'.retriedFence <> show admitted'.explicitBase <> show admitted'.admittedAt

precedence :: PolicyFixture -> Fixture -> Property
precedence policies fixture =
  forAllShow genBroken (show . fst) \(scenario, (lowest, ceilingKind)) -> ioProperty do
    (_, _, _, _, result) <- decide policies fixture scenario
    let expected = case lowest of
          1 -> MalformedCommand
          2 -> DeadlinePassed
          3 -> WrongMachine
          4 -> StaleEpoch
          5 -> UnknownRepository
          6 -> PrincipalNotApproved
          7 -> OutsidePolicy ProcessClass
          8 -> UnqualifiedContainment
          9 -> OutsidePolicy ProcessClass
          _ -> CeilingExceeded ceilingKind
    pure (counterexample ("lowest breaker " <> show lowest) (either (=== expected) (\a -> counterexample ("admitted " <> show a) False) result))
  where
    -- A launch of the build rule in the first workspace, under the full
    -- policy, then a non-empty set of the ten breakers.
    genBroken = do
      seconds <- chooseNat (1, 600)
      bytes <- chooseNat (1, 262144)
      let baseline = (baseScenario fixture fullShape (launch fixture.build seconds bytes)) {via = fixture.dispatch (revisionAt 1)}
      lowest <- chooseInt (1, 10)
      higher <- filterM' (const arbitrary) [lowest + 1 .. 10]
      ceilingKind <- elements [ConcurrentCommands, ProcessSeconds, OutputBytes]
      let apply scenario k = case k of
            1 -> (\d -> scenario {sentOffset = scenario.expiresOffset + d}) <$> chooseInteger (1, 600)
            2 -> (\d -> scenario {nowOffset = scenario.expiresOffset + d}) <$> chooseInteger (0, 600)
            3 -> pure scenario {target = fixture.elsewhere}
            4 -> (\n -> scenario {fenceList = [fenceAt fixture.first n fixture.transferOther]}) <$> chooseInt (4, 7)
            5 -> pure scenario {provisionedAt = Map.delete fixture.first scenario.provisionedAt}
            6 -> pure scenario {who = fixture.stranger}
            7 -> pure scenario {shape = withoutClass ProcessClass scenario.shape}
            8 -> pure scenario {shape = scenario.shape {systemd = False}}
            9 -> case scenario.does of
              LaunchProcess _ input -> pure scenario {does = LaunchProcess fixture.unnamed input}
              _ -> pure scenario
            _ -> case (ceilingKind, scenario.does) of
              (ConcurrentCommands, _) -> (\extra -> scenario {flight = 2 + extra}) <$> chooseNat (0, 20)
              (ProcessSeconds, LaunchProcess rule input) -> (\s -> scenario {does = LaunchProcess rule (either (error . Text.unpack) id (mkLaunchInput (Just s) (launchOutputBytes input)))}) <$> chooseNat (601, 900)
              (OutputBytes, LaunchProcess rule input) -> (\b -> scenario {does = LaunchProcess rule (either (error . Text.unpack) id (mkLaunchInput (launchSeconds input) (Just b)))}) <$> chooseNat (262145, 1048576)
              _ -> pure scenario
          -- Breaker 9 renames the rule, so apply it before 10 reads the
          -- launch; every breaker touches its own field.
          order = filter (/= 9) (lowest : higher) <> [9 | 9 `elem` (lowest : higher)]
      broken <- foldlM' apply baseline order
      pure (broken, (lowest, ceilingKind))
    foldlM' _ acc [] = pure acc
    foldlM' f acc (x : xs) = f acc x >>= \next -> foldlM' f next xs

monotonicity :: PolicyFixture -> Fixture -> Property
monotonicity policies fixture =
  forAllShow genNarrowed (\(scenario, narrowed) -> show scenario <> "\nnarrowed to\n" <> show narrowed) \(scenario, narrowed) -> ioProperty do
    (_, _, _, _, before) <- decide policies fixture scenario
    case before of
      Right _ -> pure (property True)
      Left refusal -> do
        (_, _, _, _, after) <- decide policies fixture narrowed
        pure (counterexample ("refused " <> show refusal <> ", then admitted after narrowing") (isLeft after))
  where
    genNarrowed = do
      (scenario, _) <- genScenario fixture
      narrowed <- oneof (map pure (narrowShape scenario) <> narrowState scenario)
      pure (scenario, narrowed)
    narrowShape scenario = [scenario {shape = narrower} | narrower <- narrowings scenario.shape]
    narrowState scenario =
      [ pure scenario {fenceList = scenario.fenceList <> [FenceEnvelope {workspace = scenario.space, fencedBelow = advanceRevision (maximum (scenario.at : map (.fencedBelow) scenario.fenceList)), transfer = fixture.transferNarrow}]},
        (\extra -> scenario {flight = scenario.flight + extra}) <$> chooseNat (1, 3)
      ]
        <> [elements [scenario {provisionedAt = Map.delete key scenario.provisionedAt} | key <- Map.keys scenario.provisionedAt] | not (Map.null scenario.provisionedAt)]

controlOperations :: PolicyFixture -> Fixture -> Property
controlOperations policies fixture =
  forAllShow genControl show \scenario -> ioProperty do
    (_, _, _, _, result) <- decide policies fixture scenario
    pure (counterexample (either show show result) (isRight result))
  where
    genControl = do
      lowered' <- arbitrary
      operation <- elements [ObserveProcess, CancelProcess, FenceOwner fixture.intentT, AdmitWrite (workerSessionId "session-1"), Cleanup]
      flight' <- chooseNat (0, 1000)
      pure (baseScenario fixture fullShape {lowered = lowered'} operation) {flight = flight'}

soundness :: PolicyFixture -> Fixture -> Property
soundness policies fixture =
  forAllShow (fst <$> genScenario fixture) show \scenario -> ioProperty do
    (policy, state, now, envelope, result) <- decide policies fixture scenario
    pure case result of
      Left _ -> property True
      Right admitted' -> conjoin (sound policy state now envelope admitted')
  where
    sound policy state now envelope admitted' =
      let binding = envelope.binding
          hosted' = filter (\repository -> repository.identity == binding.repository) policy.repositories
          fence = lookup binding.workspace (fenceEntries state.fences)
          ceilings = policy.ceilings
          entry' = approvalOf policy binding.principal binding.repository
       in [ counterexample "same machine" (binding.machine == state.machine),
            counterexample "deadline ahead" (envelope.deadline > now),
            counterexample "hosted repository" (not (null hosted')),
            counterexample "epoch not below the fence" (admitted'.retriedFence || maybe True (\f -> binding.epoch >= f.fencedBelow) fence),
            counterexample "provisioned at the base" case envelope.operation of
              Provision _ -> True
              _ -> isJust binding.base && Map.lookup binding.workspace state.provisioned == binding.base,
            counterexample "provision selector" case envelope.operation of
              Provision chosen ->
                let text = baseSelectorText chosen
                    entryBase = map (.base) hosted'
                 in (text `elem` entryBase || isJust (exactCommit text))
                      && (isJust admitted'.explicitBase == (isJust (exactCommit text) && text `notElem` entryBase))
              _ -> isNothing admitted'.explicitBase,
            counterexample "launch within the rule and the machine" case (envelope.operation, admitted'.rule, admitted'.launch) of
              (LaunchProcess _ input, Just rule, Just effective) ->
                let seconds = min (launchDeadlineSeconds rule.deadline) (fromIntegral (processSecondsNumber ceilings.processSeconds))
                    bytes = min (outputLimitBytes rule.outputLimit) (fromIntegral (processOutputBytesNumber ceilings.outputBytes))
                 in effective.seconds <= seconds
                      && effective.outputBytes <= bytes
                      && maybe True (== effective.seconds) (launchSeconds input)
                      && maybe True (== effective.outputBytes) (launchOutputBytes input)
              (LaunchProcess _ _, _, _) -> False
              _ -> True,
            counterexample "work below the concurrency ceiling" (not (isWorkOperation envelope.operation) || state.inFlight < commandConcurrencyNumber ceilings.concurrentCommands),
            counterexample "approved class" (maybe False (\e -> operationClass envelope.operation `Set.member` allowedClasses e) entry')
          ]

-- Coverage tags -------------------------------------------------------------------------

operationTags :: [String]
operationTags = ["Provision", "ReadFile", "ListFiles", "ReplaceFile", "LaunchProcess", "ObserveProcess", "CancelProcess", "GitStatus", "GitDiff", "GitCommit", "Integrate", "FenceOwner", "AdmitWrite", "Cleanup"]

operationTagOf :: MachineOperation -> String
operationTagOf = \case
  Provision _ -> "Provision"
  ReadFile _ _ -> "ReadFile"
  ListFiles _ _ -> "ListFiles"
  ReplaceFile _ -> "ReplaceFile"
  LaunchProcess _ _ -> "LaunchProcess"
  ObserveProcess -> "ObserveProcess"
  CancelProcess -> "CancelProcess"
  GitStatus -> "GitStatus"
  GitDiff _ -> "GitDiff"
  GitCommit _ -> "GitCommit"
  Integrate _ -> "Integrate"
  FenceOwner _ -> "FenceOwner"
  AdmitWrite _ -> "AdmitWrite"
  Cleanup -> "Cleanup"

-- | Every refusal but 'MachineRevoked' and 'PathUnavailable', which
-- admission never returns.
refusalTags :: [String]
refusalTags = ["OutsidePolicy", "WrongMachine", "StaleEpoch", "UnknownRepository", "PrincipalNotApproved", "UnqualifiedContainment", "CeilingExceeded", "DeadlinePassed", "MalformedCommand"]

refusalTag :: Either MachineRefusal a -> String
refusalTag = \case
  Right _ -> "Admitted"
  Left refusal -> case refusal of
    OutsidePolicy _ -> "OutsidePolicy"
    WrongMachine -> "WrongMachine"
    StaleEpoch -> "StaleEpoch"
    UnknownRepository -> "UnknownRepository"
    PrincipalNotApproved -> "PrincipalNotApproved"
    UnqualifiedContainment -> "UnqualifiedContainment"
    CeilingExceeded _ -> "CeilingExceeded"
    DeadlinePassed -> "DeadlinePassed"
    MalformedCommand -> "MalformedCommand"
    MachineRevoked -> "MachineRevoked"
    PathUnavailable -> "PathUnavailable"
