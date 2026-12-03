-- | Machine policies for the policy and admission tests, written as real
-- approvals files and loaded through 'loadMachinePolicy'.
--
-- A 'Shape' describes one policy over the fixture repository
-- @mori://fixture/repo@ (base @HEAD@) and agent @upgrade-agent@. Loading a
-- shape is memoized, so a property can visit the same policy many times
-- while evaluating Dhall once per shape.
module MachinePack.PolicyFixture
  ( PolicyFixture (..),
    withPolicyFixture,
    Shape (..),
    Entry (..),
    RuleShape (..),
    fullShape,
    loadShape,
    loadExpression,
    writeExpression,
    render,
    narrowings,
    fixtureRepository,
    fixtureAgent,
    fixtureRoot,
  )
where

import Control.Exception (bracket)
import Data.IORef (IORef, atomicModifyIORef', newIORef, readIORef)
import Data.List (intercalate)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Unique (hashUnique, newUnique)
import MachinePack.Policy (MachinePolicy, PolicyError, loadMachinePolicy, renderPolicyError)
import Shikigami.Trust.LocalOperator.Approvals (CheckoutResolver (..))
import System.Directory (canonicalizePath, createDirectoryIfMissing, findExecutable, getTemporaryDirectory, removePathForcibly)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.Process (readProcessWithExitCode)

data PolicyFixture = PolicyFixture
  { root :: !FilePath,
    checkout :: !FilePath,
    schema :: !FilePath,
    program :: !FilePath,
    cache :: !(IORef (Map Shape MachinePolicy))
  }

-- | One approval entry: its capabilities and its rules.
data Entry = Entry {capabilities :: !(Set Text), rules :: !(Set RuleShape)}
  deriving stock (Eq, Ord, Show)

-- | @build@ has a 900-second deadline and a 1 MiB output limit; @short@
-- has 300 seconds and 64 KiB.
data RuleShape = BuildRule | ShortRule
  deriving stock (Eq, Ord, Show, Enum, Bounded)

data Shape = Shape
  { -- | Whether @mori://fixture/repo@ is listed; without it there is no entry.
    hosted :: !Bool,
    entry :: !(Maybe Entry),
    systemd :: !Bool,
    -- | Lowered ceilings: 1 command, 300 seconds, 65536 bytes.
    lowered :: !Bool
  }
  deriving stock (Eq, Ord, Show)

-- | Every capability and rule, a systemd profile and the default ceilings.
fullShape :: Shape
fullShape =
  Shape
    { hosted = True,
      entry = Just Entry {capabilities = Set.fromList ["workspace.read", "workspace.edit", "workspace.git", "workspace.exec"], rules = Set.fromList [minBound .. maxBound]},
      systemd = True,
      lowered = False
    }

-- | The directory holding the fixture's checkout and approvals files.
fixtureRoot :: PolicyFixture -> FilePath
fixtureRoot fixture = fixture.root

fixtureRepository :: Text
fixtureRepository = "mori://fixture/repo"

fixtureAgent :: Text
fixtureAgent = "upgrade-agent"

-- | Every one-step narrowing of a shape: removing the repository, the entry,
-- a capability or a rule; dropping the process profile; lowering the
-- ceilings.
narrowings :: Shape -> [Shape]
narrowings shape =
  [shape {hosted = False, entry = Nothing} | shape.hosted]
    <> [shape {entry = Nothing} | Just _ <- [shape.entry]]
    <> [shape {entry = Just e {capabilities = Set.delete c e.capabilities}} | Just e <- [shape.entry], c <- Set.toList e.capabilities]
    <> [shape {entry = Just e {rules = Set.delete r e.rules}} | Just e <- [shape.entry], r <- Set.toList e.rules]
    <> [shape {systemd = False} | shape.systemd]
    <> [shape {lowered = True} | not shape.lowered]

withPolicyFixture :: (PolicyFixture -> IO a) -> IO a
withPolicyFixture use = do
  temporary <- getTemporaryDirectory
  unique <- hashUnique <$> newUnique
  let root = temporary </> ("machine-policy-spec-" <> show unique)
  bracket (pure root) removePathForcibly \_ -> do
    removePathForcibly root
    let checkout = root </> "repo"
    createDirectoryIfMissing True checkout
    (code, _, err) <- readProcessWithExitCode "git" ["init", "-q", checkout] ""
    case code of
      ExitSuccess -> pure ()
      ExitFailure _ -> fail ("git init failed: " <> err)
    schema <- canonicalizePath "../../schema/LocalOperator.dhall"
    program <- maybe (fail "no `true` executable on PATH") pure =<< findExecutable "true"
    cache <- newIORef Map.empty
    use PolicyFixture {root, checkout, schema, program, cache}

-- | Load a shape's policy, once per fixture.
loadShape :: PolicyFixture -> Shape -> IO MachinePolicy
loadShape fixture shape = do
  cached <- Map.lookup shape <$> readIORef fixture.cache
  case cached of
    Just policy -> pure policy
    Nothing -> do
      loaded <- loadExpression fixture (render fixture shape)
      policy <- either (fail . (("shape " <> show shape <> ": ") <>) . Text.unpack . renderPolicyError) pure loaded
      atomicModifyIORef' fixture.cache \table -> (Map.insert shape policy table, ())
      pure policy

-- | Load an approvals file whose body is the given expression, with @L@
-- bound to the schema and @checkout@ to the fixture checkout.
loadExpression :: PolicyFixture -> String -> IO (Either PolicyError MachinePolicy)
loadExpression fixture expression = loadMachinePolicy resolver =<< writeExpression fixture expression

-- | Write an approvals file whose body is the expression, and return its path.
writeExpression :: PolicyFixture -> String -> IO FilePath
writeExpression fixture expression = do
  unique <- hashUnique <$> newUnique
  let path = fixture.root </> ("approvals-" <> show unique <> ".dhall")
  writeFile path (unlines ["let L = " <> fixture.schema, "let checkout = " <> show fixture.checkout, "in  " <> expression])
  pure path

render :: PolicyFixture -> Shape -> String
render fixture shape =
  unwords
    [ "L.Approvals::{ repositories = [ L.Repository::{ identity = " <> show (if shape.hosted then fixtureRepository else "mori://fixture/other") <> ", source = Some checkout } ]",
      ", agents = " <> agents,
      ", machine = Some L.Machine::{ containment = " <> containment <> ", ceilings = " <> ceilings <> " } }"
    ]
  where
    agents = case (shape.hosted, shape.entry) of
      (True, Just e) ->
        "[ L.AgentApproval::{ agent = "
          <> show fixtureAgent
          <> ", repository = "
          <> show fixtureRepository
          <> ", capabilities = "
          <> list (show <$> Set.toList e.capabilities) "Text"
          <> ", rules = "
          <> list (rule <$> Set.toList e.rules) "L.Rule.Type"
          <> " } ]"
      _ -> "[] : List L.AgentApproval.Type"
    rule = \case
      BuildRule -> "L.Rule::{ name = \"build\", argv = [ " <> show fixture.program <> " ], timeoutSeconds = 900, outputBytes = 1048576 }"
      ShortRule -> "L.Rule::{ name = \"short\", argv = [ " <> show fixture.program <> " ], timeoutSeconds = 300, outputBytes = 65536 }"
    list items element = if null items then "[] : List " <> element else "[ " <> intercalate ", " items <> " ]"
    containment
      | shape.systemd = "L.Containment.SystemdProcess { properties = \"sha256:" <> replicate 64 'a' <> "\", identities = { first = 61000, count = 100 } }"
      | otherwise = "L.Containment.NoProcessTools"
    ceilings
      | shape.lowered = "L.Ceilings::{ concurrentCommands = 1, processSeconds = 300, outputBytes = 65536 }"
      | otherwise = "L.Ceilings.default"

resolver :: CheckoutResolver
resolver =
  CheckoutResolver
    { toplevelOf = \directory -> do
        (code, out, err) <- readProcessWithExitCode "git" ["-C", directory, "rev-parse", "--show-toplevel"] ""
        pure case (code, lines out) of
          (ExitSuccess, [top]) -> Right top
          _ -> Left (Text.pack err),
      moriPath = \_ -> pure (Left "no Mori registry in tests"),
      moriIdentity = \_ -> pure Nothing
    }
