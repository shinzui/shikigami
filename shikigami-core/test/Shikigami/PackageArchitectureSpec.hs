-- | The package boundaries are real, not aspirational.
--
-- @docs\/architecture\/packages.md@ says which packages exist and which may
-- depend on which. Cabal enforces the arrows that /are/ declared, but nothing
-- stops someone from declaring a new one: adding @shikigami-api@ to
-- @shikigami-workers@'s @build-depends@ compiles perfectly well and quietly
-- makes a worker able to import HTTP route types. These tests read the @.cabal@
-- files and fail when that happens.
--
-- They also pin the negative space in @shikigami-core@. The domain package must
-- not link a web server, an OpenTelemetry exporter, a supervised queue adapter,
-- or a Kafka client — not because those are bad, but because each one belongs to
-- a specific runtime role, and a core that links them is a core that has
-- absorbed one.
--
-- The @.cabal@ files are parsed as text rather than through @Cabal-syntax@. The
-- files are machine-formatted by @treefmt@, so the shape is stable, and a text
-- parse keeps this test suite from depending on the build system's own library.
-- The parser fails loudly rather than silently returning nothing: a package whose
-- library stanza yields no dependencies at all is treated as a parse failure,
-- because "no forbidden dependencies found" would otherwise be trivially true.
module Shikigami.PackageArchitectureSpec
  ( tests,
    Stanza (..),
    parseStanzas,
    cabalFieldEntries,
    haskellSources,
    expectedPackages,
    forbiddenInLightPackages,
    cabalPathIn,
    repositoryRoot,
  )
where

import Control.Lens ((&), (.~))
import Control.Monad (filterM)
import Data.Generics.Labels ()
import Data.List (isInfixOf, isSuffixOf, sort)
import Data.Map.Strict qualified as Map
import Data.Maybe (mapMaybe)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.IO qualified as TIO
import GHC.Generics (Generic)
import System.Directory (doesDirectoryExist, doesFileExist, listDirectory)
import System.FilePath (takeExtension, (</>))
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))

-- | The seven packages, in dependency order.
expectedPackages :: [Text]
expectedPackages =
  [ "shikigami-agent",
    "shikigami-api",
    "shikigami-client",
    "shikigami-core",
    "shikigami-migrations",
    "shikigami-server",
    "shikigami-workers"
  ]

-- | Which siblings each package's /production library/ may depend on.
--
-- Read as the arrows in @docs\/architecture\/packages.md@: api, workers, and
-- agent see core; serving roles also verify through migrations. Server sees
-- core and api; client sees api; core and
-- migrations see no sibling at all.
allowedLibraryEdges :: [(Text, [Text])]
allowedLibraryEdges =
  [ ("shikigami-core", []),
    ("shikigami-agent", ["shikigami-core", "shikigami-migrations"]),
    ("shikigami-api", ["shikigami-core"]),
    ("shikigami-server", ["shikigami-core", "shikigami-api", "shikigami-migrations"]),
    ("shikigami-workers", ["shikigami-core", "shikigami-migrations"]),
    ("shikigami-migrations", []),
    ("shikigami-client", ["shikigami-api"])
  ]

-- | The packages that must stay light, and what "light" means.
--
-- @shikigami-core@ is the domain library every other package builds on.
-- @shikigami-agent@ exists so a consumer who is not running the Kikan platform
-- can run one declared agent without acquiring the platform's messaging,
-- queueing, and telemetry-export stack; see
-- @docs\/architecture\/packages.md@.
lightPackages :: [Text]
lightPackages = ["shikigami-core", "shikigami-agent"]

-- | Runtime roles a light package must never absorb.
--
-- Each entry names what linking it would mean: a listener, an exporter, a
-- supervised queue adapter, or a stream client.
forbiddenInLightPackages :: [(Text, Text)]
forbiddenInLightPackages =
  [ ("wai", "an HTTP application interface belongs to shikigami-server"),
    ("warp", "an HTTP server belongs to the optional serving component"),
    ("keiro-ops-http", "inspection transport belongs to the optional serving component"),
    ("kiroku-metrics", "inspection collectors and providers belong to the optional serving component"),
    ("pgmq-inspect", "inspection transport belongs to the optional serving component"),
    ("servant-server", "HTTP route execution belongs to shikigami-server"),
    ("hs-opentelemetry-sdk", "a tracer provider belongs at an executable boundary"),
    ("hs-opentelemetry-exporter-otlp", "an exporter belongs at an executable boundary"),
    ("shibuya-pgmq-adapter", "the supervised queue adapter belongs to shikigami-workers"),
    ("pgmq-effectful", "the queue effect interpreter belongs to shikigami-workers"),
    ("hw-kafka-client", "stream clients belong to packs/kafka-intake"),
    ("kafka-effectful", "stream clients belong to packs/kafka-intake")
  ]

tests :: TestTree
tests =
  testGroup
    "package architecture"
    [ testCase "the repository has exactly the seven declared packages" do
        root <- repositoryRoot
        found <- mapM (\name -> (name,) <$> doesFileExist (cabalPathIn root name)) expectedPackages
        mapM_
          (\(name, exists) -> assertBool (Text.unpack name <> ": missing .cabal file") exists)
          found
        projectPackages <- declaredProjectPackages root
        sort projectPackages @?= sort expectedPackages,
      testCase "no production library depends on a forbidden sibling" do
        stanzas <- allStanzas
        mapM_
          ( \(package, allowed) -> do
              libraryDeps <- productionLibraryDeps package stanzas
              -- A package's own sublibrary, such as shikigami-workers:physical,
              -- is not a sibling.
              let siblings = filter (\sibling -> sibling `elem` expectedPackages && sibling /= package) (fmap dropSublibrary libraryDeps)
                  illegal = filter (`notElem` allowed) siblings
              assertBool
                ( Text.unpack package
                    <> "'s library may depend on "
                    <> show allowed
                    <> " but also depends on "
                    <> show illegal
                )
                (null illegal)
          )
          allowedLibraryEdges,
      testCase "no light package links a listener, exporter, queue adapter, or stream client" do
        stanzas <- allStanzas
        mapM_
          ( \package -> do
              deps <- productionLibraryDeps package stanzas
              mapM_
                ( \(dependency, why) ->
                    assertBool
                      (Text.unpack package <> "'s library depends on " <> Text.unpack dependency <> ": " <> Text.unpack why)
                      (dependency `notElem` deps)
                )
                forbiddenInLightPackages
          )
          lightPackages,
      testCase "inspection is optional serving infrastructure and never a light library dependency" do
        stanzas <- allStanzas
        mapM_
          ( \package -> do
              deps <- productionLibraryDeps package stanzas
              assertBool "light library must not acquire inspection" ("shikigami-core:inspection" `notElem` deps)
          )
          lightPackages
        case lookup "shikigami-core" stanzas of
          Nothing -> assertFailure "core package missing"
          Just components -> case filter (\component -> component.kind == "library" && component.name == "inspection") components of
            [component] -> mapM_ (\dependency -> assertBool "inspection component has an explicit dependency budget" (dependency `elem` component.dependencies)) ["shikigami-core:internal", "keiro-ops-http", "kiroku-metrics", "pgmq-inspect"]
            _ -> assertFailure "exactly one named inspection library is required"
        mapM_ (\package -> productionLibraryDeps package stanzas >>= \deps -> assertBool "serving role uses the shared component" ("shikigami-core:inspection" `elem` deps)) ["shikigami-server", "shikigami-workers"],
      testCase "core links the neutral tool registry without a provider adapter" do
        stanzas <- allStanzas
        deps <- productionLibraryDeps "shikigami-core" stanzas
        assertBool "shikigami-core must link the released shikumi-tools registry" ("shikumi-tools" `elem` deps)
        let linkedAdapters = filter isProviderAdapterDependency deps
        assertBool
          ("provider adapters belong in leaf composition packages; core links " <> show linkedAdapters)
          (null linkedAdapters),
      testCase "the credential renderer stays an internal core module" do
        root <- repositoryRoot
        contents <- TIO.readFile (cabalPathIn root "shikigami-core")
        let internalModule = "Shikigami.Sink.Auth.Internal"
            exposedModules = cabalFieldEntries "exposed-modules:" contents
            otherModules = cabalFieldEntries "other-modules:" contents
        assertBool "the authorization renderer must not be publicly importable" (internalModule `notElem` exposedModules)
        assertBool "the authorization renderer must remain declared as an internal module" (internalModule `elem` otherModules),
      -- The check that would have caught the regression plan 55 exists to fix.
      --
      -- The sibling-edge case above looks at what a *library* declares. It
      -- cannot see an executable that links a sibling heavier than its own role,
      -- which is exactly how shikigami-run-behavior — documented as needing no
      -- database and no key — ended up linking Kafka, PGMQ, and an OTLP
      -- exporter: it lived in shikigami-workers and depended on that whole
      -- library.
      --
      -- The rule is deliberately absolute rather than a weight budget: an
      -- executable belongs to a package and links that package's library. An
      -- executable that needs two siblings is an umbrella dispatcher, which is
      -- what plan 36 deleted shikigami-cli for.
      testCase "every executable links only its own package's library" do
        stanzas <- allStanzas
        let offenders =
              [ (package, (.name) stanza, foreign')
              | (package, packageStanzas) <- stanzas,
                stanza <- packageStanzas,
                (.kind) stanza == "executable",
                let siblings = filter (`elem` expectedPackages) (fmap dropSublibrary ((.dependencies) stanza)),
                let foreign' = filter (/= package) siblings,
                not (null foreign')
              ]
        assertBool
          ( "an executable may depend only on its own package's library; found "
              <> show offenders
          )
          (null offenders),
      -- @shikigami-core:postgres-fixtures@ is itself fixtures, shared with a
      -- pack's test suite, so it may use the sublibrary and is held to the rule.
      testCase "only test suites depend on the test fixture sublibraries" do
        stanzas <- allStanzas
        let fixtures = ["shikigami-migrations:test-support", "shikigami-core:postgres-fixtures"]
            offenders =
              [ (package, (.kind) stanza, (.name) stanza)
              | (package, packageStanzas) <- stanzas,
                stanza <- packageStanzas,
                (.kind) stanza /= "test-suite",
                (package, (.name) stanza) /= ("shikigami-core", "postgres-fixtures"),
                any (`elem` fixtures) ((.dependencies) stanza)
              ]
        assertBool
          ("only test suites may use " <> show fixtures <> "; found " <> show offenders)
          (null offenders),
      testCase "every package that ships a library also ships a test suite" do
        stanzas <- allStanzas
        let untested =
              [ package
              | (package, packageStanzas) <- stanzas,
                any (\s -> (.kind) s == "library" && Text.null ((.name) s)) packageStanzas,
                not (any (\s -> (.kind) s == "test-suite") packageStanzas)
              ]
        assertBool ("packages with a library but no test suite: " <> show untested) (null untested),
      -- The Kikan-En adapter of the authority port lives in the Kikan binding
      -- (plan 135, M2); no stock module imports its contract, its client or
      -- Shomei. Plan 135's M6 widens this to every Kikan client.
      testCase "no stock module imports the Kikan-En contract or client, or Shomei" do
        root <- repositoryRoot
        sources <- concat <$> mapM (\package -> concat <$> mapM (haskellSources . ((root </> Text.unpack package) </>)) ["src", "app"]) expectedPackages
        assertBool "the walk found the stock sources" (length sources > 100)
        offenders <-
          filterM
            ( \path -> do
                contents <- TIO.readFile path
                pure (any (\line -> any (`Text.isPrefixOf` Text.strip line) ["import Kikan.En.", "import qualified Kikan.En.", "import Shomei.", "import qualified Shomei."]) (Text.lines contents))
            )
            sources
        assertBool ("stock modules import Kikan-En or Shomei; they belong in packs/kikan-shikigami-binding: " <> show offenders) (null offenders),
      -- The machine daemon links the supervised path's physical steps through
      -- this sublibrary (plan 121, M2). It must not reach the database: no
      -- database package in its stanza, and, because shikigami-core itself
      -- exposes stores, no import of a store, the application environment
      -- or the authority in its sources.
      testCase "the workers' physical sublibrary cannot reach the database" do
        stanzas <- allStanzas
        case lookup "shikigami-workers" stanzas of
          Nothing -> assertFailure "workers package missing"
          Just components -> case filter (\component -> component.kind == "library" && component.name == "physical") components of
            [component] -> do
              assertBool "the physical stanza parsed with dependencies" ("shikigami-core" `elem` component.dependencies)
              let reached = filter ((`elem` databasePackages) . dropSublibrary) component.dependencies
              assertBool ("the physical sublibrary depends on " <> show reached) (null reached)
            _ -> assertFailure "exactly one physical sublibrary is required"
        root <- repositoryRoot
        sources <- haskellSources (root </> "shikigami-workers" </> "physical")
        assertBool "the walk found the physical sources" (length sources >= 9)
        offenders <- filterM (fmap (any (maybe False databaseModule . importedModule) . Text.lines) . TIO.readFile) sources
        assertBool ("physical modules import a database, store, application or authority module: " <> show offenders) (null offenders)
    ]

-- | The packages that reach PostgreSQL or its queues.
databasePackages :: [Text]
databasePackages = ["hasql", "hasql-pool", "hasql-transaction", "kiroku-store", "pgmq-hasql", "keiro-pgmq", "shikigami-migrations"]

-- | The module a source line imports, if it is an import.
importedModule :: Text -> Maybe Text
importedModule line = case Text.words (Text.strip line) of
  ("import" : "qualified" : name : _) -> Just name
  ("import" : name : _) -> Just name
  _ -> Nothing

-- | A module that reaches the database or the run's authority: Hasql,
-- Kiroku, the application environment, the authority, or any store.
databaseModule :: Text -> Bool
databaseModule name =
  any (`Text.isPrefixOf` name) ["Hasql.", "Kiroku."]
    || any (\root -> name == root || (root <> ".") `Text.isPrefixOf` name) ["Shikigami.App", "Shikigami.Authority"]
    || "Store" `Text.isSuffixOf` name

-- | Every @.hs@ file below a directory, or nothing when it does not exist.
haskellSources :: FilePath -> IO [FilePath]
haskellSources directory = do
  exists <- doesDirectoryExist directory
  if not exists
    then pure []
    else do
      entries <- listDirectory directory
      concat
        <$> mapM
          ( \entry -> do
              let path = directory </> entry
              isDirectory <- doesDirectoryExist path
              if isDirectory then haskellSources path else pure [path | takeExtension path == ".hs"]
          )
          entries

-- | Read the indented entries following a Cabal field. The package files are
-- treefmt-owned, so a field ends at the next line indented no deeper than the
-- field itself.
cabalFieldEntries :: Text -> Text -> [Text]
cabalFieldEntries field contents =
  case dropWhile ((/= field) . Text.strip) (Text.lines contents) of
    [] -> []
    (_ : rest) ->
      filter (not . Text.null)
        . fmap Text.strip
        . takeWhile isContinuation
        $ rest
  where
    isContinuation line = Text.null (Text.strip line) || Text.length (Text.takeWhile (== ' ') line) > 2

-- ── Reading the packages ────────────────────────────────────────────────────

-- | One @library@, @executable@, or @test-suite@ block and the packages it needs.
data Stanza = Stanza
  { kind :: !Text,
    name :: !Text,
    dependencies :: ![Text]
  }
  deriving stock (Eq, Show, Generic)

allStanzas :: IO [(Text, [Stanza])]
allStanzas = do
  root <- repositoryRoot
  mapM
    ( \package -> do
        contents <- TIO.readFile (cabalPathIn root package)
        pure (package, parseStanzas contents)
    )
    expectedPackages

-- | The dependencies of a package's main (unnamed) library stanza.
--
-- Fails the test rather than returning an empty list when the stanza is missing
-- or yields nothing, so a parser regression cannot make the invariants pass
-- vacuously.
productionLibraryDeps :: Text -> [(Text, [Stanza])] -> IO [Text]
productionLibraryDeps package stanzas =
  case lookup package stanzas of
    Nothing -> assertFailure (Text.unpack package <> ": not parsed")
    Just packageStanzas ->
      case filter (\s -> (.kind) s == "library" && Text.null ((.name) s)) packageStanzas of
        [] -> assertFailure (Text.unpack package <> ": no library stanza found")
        (libraryStanza : _)
          | null ((.dependencies) libraryStanza) ->
              assertFailure (Text.unpack package <> ": library stanza parsed with no dependencies")
          -- A main library that re-exports a private internal library is that
          -- library's public face (EP-11 M3): its production dependencies are
          -- the internal library's.
          | internal `elem` (.dependencies) libraryStanza ->
              case filter (\s -> (.kind) s == "library" && (.name) s == "internal") packageStanzas of
                (internalStanza : _)
                  | not (null ((.dependencies) internalStanza)) ->
                      pure (filter (/= internal) ((.dependencies) libraryStanza) <> (.dependencies) internalStanza)
                _ -> assertFailure (Text.unpack package <> ": the main library re-exports an internal library that parsed with no dependencies")
          | otherwise -> pure ((.dependencies) libraryStanza)
  where
    internal = package <> ":internal"

-- | @shikigami-migrations:test-support@ names the @shikigami-migrations@ package.
dropSublibrary :: Text -> Text
dropSublibrary = Text.takeWhile (/= ':')

isProviderAdapterDependency :: Text -> Bool
isProviderAdapterDependency dependency =
  "mcp" `Text.isInfixOf` dependency
    || dependency `elem` ["process", "typed-process"]

-- | Split a @.cabal@ file into its stanzas and collect each one's dependencies.
--
-- A stanza begins at a line with no leading whitespace whose first word is
-- @common@, @library@, @executable@, @test-suite@, or @benchmark@, and continues until the
-- next such line. Accept both the repository's older leading-comma dependency
-- style and cabal-fmt's trailing-comma style so the configured formatter cannot
-- silently empty the architecture model.
--
-- A stanza also gets the dependencies of every @common@ stanza it imports, so a
-- dependency cannot escape the rules by moving into one. The @common@ stanzas
-- themselves are not returned.
parseStanzas :: Text -> [Stanza]
parseStanzas contents = [stanza & #dependencies .~ inherited stanza imports | (stanza, imports) <- parsed, (.kind) stanza /= "common"]
  where
    parsed = go (Text.lines contents) Nothing []
    commons = Map.fromList [((.name) stanza, (stanza, imports)) | (stanza, imports) <- parsed, (.kind) stanza == "common"]
    -- Cabal requires a common stanza to be defined before it is imported, so
    -- the imports cannot form a cycle.
    inherited stanza imports =
      (.dependencies) stanza <> concat [uncurry inherited common | name <- imports, Just common <- [Map.lookup name commons]]

    go [] current acc = reverse (maybe acc (: acc) current)
    go (line : rest) current acc =
      case stanzaHeader line of
        Just (kind, name) -> go rest (Just (Stanza kind name [], [])) (maybe acc (: acc) current)
        Nothing -> case current of
          Just (stanza, imports)
            | Just names <- importedStanzas line -> go rest (Just (stanza, imports <> names)) acc
            | Just found <- inlineDependencies line -> go rest (Just (adding found stanza, imports)) acc
            | Just dependency <- dependencyName line -> go rest (Just (adding [dependency] stanza, imports)) acc
          _ -> go rest current acc

    adding found stanza = stanza & #dependencies .~ ((.dependencies) stanza <> found)

    importedStanzas = fieldEntries "import:"

    -- @build-depends: a, b@, all on the field's own line.
    inlineDependencies = fieldEntries "build-depends:"

    fieldEntries field line =
      filter (not . Text.null) . fmap (Text.takeWhile (/= ' ') . Text.strip) . Text.splitOn "," <$> Text.stripPrefix field (Text.strip line)

    stanzaHeader line
      | Text.null line = Nothing
      | Text.head line == ' ' = Nothing
      | otherwise = case Text.words line of
          (kind : rest)
            | kind `elem` ["common", "library", "executable", "test-suite", "benchmark"] ->
                Just (kind, Text.unwords rest)
          _ -> Nothing

    dependencyName line = case Text.words (Text.strip line) of
      ("," : dependency : _) -> Just dependency
      (dependency : _)
        | "," `Text.isSuffixOf` Text.strip line -> Just (Text.dropWhileEnd (== ',') dependency)
      _ -> Nothing

-- ── Locating the repository ─────────────────────────────────────────────────

cabalPathIn :: FilePath -> Text -> FilePath
cabalPathIn root package = root </> Text.unpack package </> (Text.unpack package <> ".cabal")

-- | The packages @cabal.project@ actually builds.
--
-- Compared against 'expectedPackages' so that adding a seventh package to the
-- project fails here rather than being noticed in review.
declaredProjectPackages :: FilePath -> IO [Text]
declaredProjectPackages root = do
  contents <- TIO.readFile (root </> "cabal.project")
  pure (mapMaybe packageLine (takeWhile (not . Text.null) (drop 1 (Text.lines contents))))
  where
    packageLine line = case Text.words line of
      [word] | "shikigami-" `Text.isPrefixOf` word -> Just word
      _ -> Nothing

-- | Find the repository root from wherever the test runner started.
--
-- Cabal runs a test suite with the working directory set to its own package, but
-- a developer may run the built binary from the repository root, so both are
-- tried.
repositoryRoot :: IO FilePath
repositoryRoot = go [".", ".."]
  where
    go [] = assertFailure "cannot find cabal.project from the working directory; tried \".\" and \"..\""
    go (candidate : rest) = do
      exists <- doesFileExist (candidate </> "cabal.project")
      if exists then pure candidate else go rest
