module Shikigami.LocalOperatorSpec (tests) where

import Control.Monad (forM_)
import Data.Either (isLeft)
import Data.IORef (modifyIORef', newIORef, readIORef)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Unique (hashUnique, newUnique)
import Shikigami.Agent.Decl (AgentDecl (..), Behavior (..), IdentityDecl (..), Trigger (..), defaultMemoryPolicy)
import Shikigami.Agent.DeclarationValue (agentEnablement, declarationCoordinate)
import Shikigami.Agent.Name (AgentName, mkAgentName)
import Shikigami.Authority
import Shikigami.Capability.Overlay (CapabilityId, mkCapabilityId)
import Shikigami.Repository (repositoryIdText)
import Shikigami.Trust.LocalOperator.Approvals
import Shikigami.Trust.LocalOperator.Authority
import Shikigami.Trust.LocalOperator.Grant
import Shikigami.Trust.Tier
import Shikigami.Workspace.SiteValue (WorkspaceSite (..), parseWorkspaceSite)
import Shikigami.Workspace.Value (processOutputBytesNumber, processSecondsNumber)
import System.Directory (canonicalizePath, createDirectoryIfMissing, getTemporaryDirectory, removePathForcibly)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.Process (readProcessWithExitCode)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "LocalOperator"
    [ tierTests,
      approvalsTests,
      grantTests,
      authorityTests
    ]

tierTests :: TestTree
tierTests =
  testGroup
    "TrustTier"
    [ testCase "tier text round-trips and unknown text is refused" do
        mapM_ (\tier -> parseTrustTier (trustTierText tier) @?= Right tier) [minBound .. maxBound]
        assertBool "unknown tier" (isLeft (parseTrustTier "local"))
    ]

-- | A temporary Git checkout and a state directory, removed afterwards.
withCheckout :: (FilePath -> FilePath -> IO a) -> IO a
withCheckout use = do
  temporary <- getTemporaryDirectory
  unique <- hashUnique <$> newUnique
  let root = temporary </> ("shikigami-local-operator-spec-" <> show unique)
      checkout = root </> "repo"
      state = root </> "state"
  removePathForcibly root
  createDirectoryIfMissing True checkout
  (code, _, err) <- readProcessWithExitCode "git" ["init", "-q", checkout] ""
  unlessSuccess code err
  result <- use checkout state
  removePathForcibly root
  pure result
  where
    unlessSuccess ExitSuccess _ = pure ()
    unlessSuccess _ err = assertFailure ("git init failed: " <> err)

approvalsTests :: TestTree
approvalsTests =
  testGroup
    "approvals file"
    [ testCase "a missing file is an empty set of approvals" do
        loaded <- loadLocalApprovals testResolver "/nonexistent/shikigami/local-operator.dhall"
        loaded @?= Right emptyApprovals,
      testCase "a valid file decodes and an unknown capability is refused" $ withCheckout \checkout state -> do
        let path = state </> "approvals.dhall"
        createDirectoryIfMissing True state
        schema <- schemaPath
        writeFile path (approvalsFile schema checkout ["workspace.read"])
        loaded <- loadLocalApprovals testResolver path
        case loaded of
          Left problem -> assertFailure (Text.unpack (renderApprovalsError problem))
          Right approvals -> do
            fmap (\r -> repositoryIdText r.identity) approvals.repositories @?= ["mori://test/repo"]
            fmap (\a -> a.capabilities) approvals.approvals @?= [Set.fromList [capability "workspace.read"]]
        writeFile path (approvalsFile schema checkout ["workspace.teleport"])
        loadLocalApprovals testResolver path >>= \case
          Left UnknownCapability {} -> pure ()
          other -> assertFailure ("expected UnknownCapability, got " <> show other),
      testCase "a source that is not a Git top level is refused" $ withCheckout \checkout state -> do
        let path = state </> "approvals.dhall"
            nested = checkout </> "nested"
        createDirectoryIfMissing True nested
        createDirectoryIfMissing True state
        schema <- schemaPath
        writeFile path (approvalsFile schema nested ["workspace.read"])
        loadLocalApprovals testResolver path >>= \case
          Left RepositoryNotGitToplevel {} -> pure ()
          other -> assertFailure ("expected RepositoryNotGitToplevel, got " <> show other),
      testCase "a placement parses from its stored spelling and an unknown one is refused" do
        traverse parsePlacement ["in-place", "separate-worktree"] @?= Right [InPlace, SeparateWorktree]
        assertBool "unknown placement refused" (isLeft (parsePlacement "elsewhere")),
      testCase "an unlisted checkout is selected by path with the default placement" $ withCheckout \checkout _ -> do
        selected <- selectRepository testResolver emptyApprovals (SelectByPath checkout)
        case selected of
          Right repository -> do
            repository.placement @?= SeparateWorktree
            repository.base @?= "HEAD"
          Left problem -> assertFailure (Text.unpack (renderApprovalsError problem)),
      testCase "a file without a machine section loads with no machine" $ withCheckout \checkout state -> do
        (approvals, _) <- approvedRepository checkout state ["workspace.read"]
        approvals.machine @?= Nothing,
      testCase "a NoProcessTools machine section loads with the default ceilings" $ withCheckout \checkout state -> do
        section <- machineSection checkout state "L.Machine::{ containment = L.Containment.NoProcessTools }"
        case section of
          Right (Just machine) -> do
            machine.containment @?= NoProcessTools
            commandConcurrencyNumber machine.ceilings.concurrentCommands @?= 2
            processSecondsNumber machine.ceilings.processSeconds @?= 600
            processOutputBytesNumber machine.ceilings.outputBytes @?= 262144
            diskAllowanceBytes machine.ceilings.diskBytes @?= 10737418240
          other -> assertFailure ("expected a machine section, got " <> show other),
      testCase "a SystemdProcess machine section with a digest and a range loads" $ withCheckout \checkout state -> do
        section <- machineSection checkout state (systemdSection validDigest "1000" "100")
        case section of
          Right (Just machine) -> case machine.containment of
            SystemdProcess _ _ -> pure ()
            other -> assertFailure ("expected SystemdProcess, got " <> show other)
          other -> assertFailure ("expected a machine section, got " <> show other),
      testCase "out-of-range ceilings, identities and a non-digest are refused" $ withCheckout \checkout state -> do
        let noProcess ceilings = "L.Machine::{ containment = L.Containment.NoProcessTools, ceilings = L.Ceilings::{ " <> ceilings <> " } }"
        forM_
          [ noProcess "concurrentCommands = 0",
            noProcess "concurrentCommands = 65",
            noProcess "processSeconds = 3601",
            noProcess "outputBytes = 0",
            noProcess "diskBytes = 1024",
            systemdSection validDigest "1000" "0",
            systemdSection validDigest "999" "10",
            systemdSection "\"not-a-digest\"" "1000" "10"
          ]
          \expression ->
            machineSection checkout state expression >>= \case
              Left InvalidMachineSection {} -> pure ()
              other -> assertFailure (expression <> ": expected InvalidMachineSection, got " <> show other)
    ]
  where
    validDigest = "\"sha256:" <> replicate 64 'a' <> "\""
    systemdSection digest first count =
      "L.Machine::{ containment = L.Containment.SystemdProcess { properties = " <> digest <> ", identities = { first = " <> first <> ", count = " <> count <> " } } }"

-- | Load an approvals file whose machine section is the given expression.
machineSection :: FilePath -> FilePath -> String -> IO (Either ApprovalsError (Maybe MachineSection))
machineSection checkout state expression = do
  createDirectoryIfMissing True state
  schema <- schemaPath
  let path = state </> "machine.dhall"
  writeFile path (approvalsFileWith schema checkout ["workspace.read"] ["machine = Some (" <> expression <> ")"])
  fmap (.machine) <$> loadLocalApprovals testResolver path

grantTests :: TestTree
grantTests =
  testGroup
    "grants"
    [ testCase "an approvals entry is the grant and is never prompted for" $ withCheckout \checkout state -> do
        (approvals, repository) <- approvedRepository checkout state ["workspace.read"]
        store <- openStore state
        (ask, asked) <- countingPrompt True
        grant <- resolveGrant ask approvals store noRecord CentralSite (decl ["workspace.read"]) repository
        fmap (\g -> g.grantedBy) grant @?= Right FromApprovalsFile
        asked >>= (@?= 0),
      testCase "a request beyond its approvals entry is refused" $ withCheckout \checkout state -> do
        (approvals, repository) <- approvedRepository checkout state ["workspace.read"]
        store <- openStore state
        grant <- resolveGrant Unattended approvals store noRecord CentralSite (decl ["workspace.read", "workspace.edit"]) repository
        grant @?= Left (RequestExceedsApproval (Set.fromList [capability "workspace.edit"])),
      testCase "an interactive yes is recorded, stored and not asked again" $ withCheckout \checkout state -> do
        repository <- either (fail . show) pure =<< selectRepository testResolver emptyApprovals (SelectByPath checkout)
        store <- openStore state
        (ask, asked) <- countingPrompt True
        recorded' <- newIORef (0 :: Int)
        let recordOnce _ = modifyIORef' recorded' (+ 1) >> pure (Right ())
        first' <- resolveGrant ask emptyApprovals store recordOnce CentralSite (decl ["workspace.read"]) repository
        second <- resolveGrant ask emptyApprovals store recordOnce CentralSite (decl ["workspace.read"]) repository
        assertBool "first grant confirmed" (either (const False) (\g -> case g.grantedBy of ConfirmedByOperator _ -> True; _ -> False) first')
        fmap (\g -> g.digest) second @?= fmap (\g -> g.digest) first'
        asked >>= (@?= 1)
        readIORef recorded' >>= (@?= 1),
      testCase "a no is a refusal and nothing is stored" $ withCheckout \checkout state -> do
        repository <- either (fail . show) pure =<< selectRepository testResolver emptyApprovals (SelectByPath checkout)
        store <- openStore state
        (ask, _) <- countingPrompt False
        resolveGrant ask emptyApprovals store noRecord CentralSite (decl ["workspace.read"]) repository >>= (@?= Left OperatorDeclined)
        store.list >>= \listed -> fmap length listed @?= Right 0,
      testCase "an unattended run with no stored grant is refused" $ withCheckout \checkout state -> do
        repository <- either (fail . show) pure =<< selectRepository testResolver emptyApprovals (SelectByPath checkout)
        store <- openStore state
        resolveGrant Unattended emptyApprovals store noRecord CentralSite (decl ["workspace.read"]) repository >>= \case
          Left NoStoredGrant {} -> pure ()
          other -> assertFailure ("expected NoStoredGrant, got " <> show other),
      testCase "any change to the declaration changes its digest" $ withCheckout \checkout _ -> do
        repository <- either (fail . show) pure =<< selectRepository testResolver emptyApprovals (SelectByPath checkout)
        let original = decl ["workspace.read"]
            edited = original {description = "x"}
        assertBool "digest changes" (grantDigest original repository /= grantDigest edited repository),
      testCase "a confirmation under a chosen placement replaces the earlier one and is what a run reads" $ withCheckout \checkout state -> do
        repository <- either (fail . show) pure =<< selectRepository testResolver emptyApprovals (SelectByPath checkout)
        store <- openStore state
        (ask, _) <- countingPrompt True
        first' <- either (fail . show) pure =<< resolveGrant ask emptyApprovals store noRecord CentralSite (decl ["workspace.read"]) repository
        first'.placement @?= SeparateWorktree
        again <- either (fail . show) pure =<< confirmGrant (\_ -> pure True) store noRecord CentralSite (decl ["workspace.read"]) (withPlacement InPlace repository)
        again.digest @?= first'.digest
        store.list >>= \listed -> fmap (fmap (\g -> g.placement)) listed @?= Right [InPlace]
        resolveGrant Unattended emptyApprovals store noRecord CentralSite (decl ["workspace.read"]) repository >>= \stored -> fmap (\g -> g.placement) stored @?= Right InPlace,
      testCase "the confirmation shows the chosen placement" $ withCheckout \checkout state -> do
        repository <- either (fail . show) pure =<< selectRepository testResolver emptyApprovals (SelectByPath checkout)
        store <- openStore state
        shown <- newIORef ""
        _ <- confirmGrant (\request -> modifyIORef' shown (const request) >> pure False) store noRecord CentralSite (decl ["workspace.read"]) (withPlacement InPlace repository)
        readIORef shown >>= \request -> assertBool (Text.unpack request) (placementText InPlace `Text.isInfixOf` request),
      testCase "an unattended refusal names the repository and the grant command" $ withCheckout \checkout state -> do
        repository <- either (fail . show) pure =<< selectRepository testResolver emptyApprovals (SelectByPath checkout)
        store <- openStore state
        resolveGrant Unattended emptyApprovals store noRecord CentralSite (decl ["workspace.read"]) repository >>= \case
          Left refusal -> do
            let text = renderGrantRefusal refusal
            assertBool (Text.unpack text) ("shikigami local grants add" `Text.isInfixOf` text && repositoryIdText repository.identity `Text.isInfixOf` text)
          Right _ -> assertFailure "expected a refusal",
      testCase "a failing record refuses the confirmation and stores nothing" $ withCheckout \checkout state -> do
        repository <- either (fail . show) pure =<< selectRepository testResolver emptyApprovals (SelectByPath checkout)
        store <- openStore state
        (ask, _) <- countingPrompt True
        resolveGrant ask emptyApprovals store (\_ -> pure (Left "record unavailable")) CentralSite (decl ["workspace.read"]) repository
          >>= (@?= Left (GrantUnavailable "record unavailable"))
        store.list >>= \listed -> fmap length listed @?= Right 0,
      testCase "a grant at a pack site is its own: neither the approvals file nor a central grant covers it" $ withCheckout \checkout state -> do
        (approvals, repository) <- approvedRepository checkout state ["workspace.read"]
        store <- openStore state
        machine <- either (fail . show) pure (parseWorkspaceSite "machines:mac-b")
        let declaration = decl ["workspace.read"]
        -- A central grant's digest is unchanged, and a site's differs.
        grantDigestAt CentralSite declaration repository @?= grantDigest declaration repository
        assertBool "a site has its own digest" (grantDigestAt machine declaration repository /= grantDigest declaration repository)
        central <- either (fail . show) pure =<< resolveGrant Unattended approvals store noRecord CentralSite declaration repository
        central.grantedBy @?= FromApprovalsFile
        -- The approvals-file entry does not cover the machine.
        resolveGrant Unattended approvals store noRecord machine declaration repository >>= \case
          Left (NoStoredGrant _ _ site) -> site @?= machine
          other -> assertFailure ("expected NoStoredGrant, got " <> show other)
        -- A stored central confirmation does not cover it either.
        _ <- either (fail . show) pure =<< confirmGrant (\_ -> pure True) store noRecord CentralSite declaration repository
        resolveGrant Unattended emptyApprovals store noRecord machine declaration repository >>= \case
          Left refusal -> assertBool (Text.unpack (renderGrantRefusal refusal)) ("--site machines:mac-b" `Text.isInfixOf` renderGrantRefusal refusal)
          Right _ -> assertFailure "a central grant covered a machine"
        -- A confirmation at the site shows it, is stored with it and is found again.
        shown <- newIORef ""
        atSite <- either (fail . show) pure =<< confirmGrant (\request -> modifyIORef' shown (const request) >> pure True) store noRecord machine declaration repository
        readIORef shown >>= \request -> assertBool (Text.unpack request) ("site         machines:mac-b" `Text.isInfixOf` request)
        atSite.site @?= machine
        resolveGrant Unattended emptyApprovals store noRecord machine declaration repository >>= \found -> fmap (.digest) found @?= Right atSite.digest
        -- A central confirmation shows no site line.
        central' <- newIORef ""
        _ <- confirmGrant (\request -> modifyIORef' central' (const request) >> pure False) store noRecord CentralSite declaration repository
        readIORef central' >>= \request -> assertBool (Text.unpack request) (not ("site " `Text.isInfixOf` request))
    ]

authorityTests :: TestTree
authorityTests =
  testGroup
    "local authority"
    [ testCase "granted capabilities are approved and everything else is refused" $ withCheckout \checkout state -> do
        (approvals, repository) <- approvedRepository checkout state ["workspace.read"]
        store <- openStore state
        grant <- either (fail . show) pure =<< resolveGrant Unattended approvals store noRecord CentralSite (decl ["workspace.read"]) repository
        let selection = LocalSelection {agent = agentName, principals = Set.fromList [principal], grant}
            read' = either (error . Text.unpack) id (invokeToolAction "workspace.read" "1" "read")
            edit = either (error . Text.unpack) id (invokeToolAction "workspace.edit" "local-1" "replace")
            emit = either (error . Text.unpack) id (EmitOutput <$> mkOutputKind "kizashi.signal" <*> mkOutputTarget (pure "person"))
        decideLocalAction selection principal read' @?= Approved grant.digest
        decideLocalAction selection principal edit @?= Refused (CapabilityNotGranted "workspace.edit")
        decideLocalAction selection (declarationCoordinate "someone_else") read' @?= Refused ForeignPrincipal
        decideLocalAction selection principal emit @?= Refused (OutsideGrant "emit_output")
        (localOperatorAuthority selection).source @?= DecidedByOperator
        refused <- (localOperatorAuthority selection).decide principal edit
        assertBool "a refusal is a policy denial" (case refused of Left PolicyDenied {} -> True; _ -> False)
    ]

agentName :: AgentName
agentName = either (error . Text.unpack) id (mkAgentName "local-maintainer")

principal :: Principal
principal = declarationCoordinate "principal_local_maintainer"

capability :: Text -> CapabilityId
capability = either (error . show) id . mkCapabilityId

decl :: [Text] -> AgentDecl
decl capabilities =
  AgentDecl
    { name = agentName,
      description = "",
      trigger = Event {eventType = declarationCoordinate "local.maintenance.requested"},
      behavior = Skill {path = declarationCoordinate "agents/skills/local-maintainer"},
      delegates = [],
      execution = Nothing,
      repositoryEvidence = Nothing,
      validatedCommit = Nothing,
      harness = Nothing,
      decisionModels = [],
      delegationBudget = Nothing,
      sanctionedProfile = Nothing,
      capabilityOverlays = capability <$> capabilities,
      tools = [],
      outputs = [],
      identity = Just IdentityDecl {principal},
      memory = defaultMemoryPolicy,
      enabled = agentEnablement True,
      expertise = [],
      routing = Nothing
    }

approvalsFile :: FilePath -> FilePath -> [Text] -> String
approvalsFile schema checkout capabilities = approvalsFileWith schema checkout capabilities []

-- | An approvals file with further top-level fields, such as @machine = …@.
approvalsFileWith :: FilePath -> FilePath -> [Text] -> [String] -> String
approvalsFileWith schema checkout capabilities fields =
  unlines
    ( [ "let L = " <> schema,
        "in  L.Approvals::{",
        "    , repositories = [ L.Repository::{ identity = \"mori://test/repo\", source = Some \"" <> checkout <> "\" } ]",
        "    , agents = [ L.AgentApproval::{ agent = \"local-maintainer\", repository = \"mori://test/repo\", capabilities = " <> show (Text.unpack <$> capabilities) <> " } ]"
      ]
        <> map ("    , " <>) fields
        <> ["    }"]
    )

-- | The checked-in schema, by absolute path: Dhall resolves a relative
-- import against the importing file, which lives in a temporary directory.
schemaPath :: IO FilePath
schemaPath = canonicalizePath "../schema/LocalOperator.dhall"

approvedRepository :: FilePath -> FilePath -> [Text] -> IO (LocalApprovals, LocalRepository)
approvedRepository checkout state capabilities = do
  createDirectoryIfMissing True state
  let path = state </> "approvals.dhall"
  schema <- schemaPath
  writeFile path (approvalsFile schema checkout capabilities)
  approvals <- either (fail . Text.unpack . renderApprovalsError) pure =<< loadLocalApprovals testResolver path
  repository <- either (fail . Text.unpack . renderApprovalsError) pure =<< selectRepository testResolver approvals (SelectByPath checkout)
  pure (approvals, repository)

openStore :: FilePath -> IO GrantStore
openStore state = either (fail . show) pure =<< openGrantStore state

noRecord :: LocalGrant -> IO (Either Text ())
noRecord _ = pure (Right ())

countingPrompt :: Bool -> IO (Interaction, IO Int)
countingPrompt answer = do
  count <- newIORef 0
  pure (Interactive (\_ -> modifyIORef' count (+ 1) >> pure answer), readIORef count)

-- | A Git-only resolver: these tests use no Mori registry.
testResolver :: CheckoutResolver
testResolver =
  CheckoutResolver
    { toplevelOf = \directory -> do
        (code, out, err) <- readProcessWithExitCode "git" ["-C", directory, "rev-parse", "--show-toplevel"] ""
        pure case (code, lines out) of
          (ExitSuccess, [top]) -> Right top
          _ -> Left (Text.pack err),
      moriPath = \_ -> pure (Left "no Mori registry in tests"),
      moriIdentity = \_ -> pure Nothing
    }
