module Main (main) where

import Campaign.Discover (Assessment (..), Job (..))
import Campaign.Input (OpenAPI (..), Operation (..), readOpenAPI, safePath)
import Campaign.State (Claim (..), Phase (..), Receipt (..), Settings (..), currentClaims, readJSON, receiptPath)
import Campaign.Sweep (SweepResult (..))
import Campaign.System (Result (..), checked, command, jsonCommand)
import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (poll, wait, withAsync)
import Control.Exception (bracket_)
import Control.Monad (forM_, unless, void, when)
import Data.Aeson (eitherDecodeStrict', encode, object, toJSON, (.=))
import Data.ByteString qualified as Bytes
import Data.ByteString.Lazy.Char8 qualified as Lazy
import Data.List (find)
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding (decodeUtf8Lenient, encodeUtf8)
import Data.Text.IO qualified as TextIO
import System.Directory (canonicalizePath, copyFile, createDirectory, createDirectoryIfMissing, createFileLink, doesDirectoryExist, doesFileExist, findExecutable, getCurrentDirectory, getPermissions, listDirectory, renameFile, setOwnerExecutable, setPermissions)
import System.Environment (getArgs, getEnv, getExecutablePath, getProgName, lookupEnv, setEnv)
import System.Exit (ExitCode (..), exitFailure, exitWith)
import System.FilePath (searchPathSeparator, takeDirectory, takeFileName, (</>))
import System.IO (stderr)
import System.IO.Temp (withTempDirectory)
import Test.Tasty (defaultMain, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))

main :: IO ()
main = do
  program <- getProgName
  case program of
    "gh" -> getArgs >>= github
    "nix" -> getArgs >>= proxy "nix"
    "git-fixture" -> getArgs >>= proxy "git"
    "mori" -> getArgs >>= proxy "mori"
    "seihou" -> getArgs >>= proxy "seihou"
    "shikigami-agent-run" -> getArgs >>= proxy "shikigami-agent-run"
    _ -> do
      integration <- (== Just "1") <$> lookupEnv "OPENAPI_CAMPAIGN_INTEGRATION"
      defaultMain $
        testGroup "OpenAPI client campaign" $
          [ testCase "schema snapshot paths stay inside the repository" do
              map safePath ["docs/openapi.yaml", "../secret", "/etc/passwd", "docs/../openapi.yaml", ".git/config"] @?= [True, False, False, False, False],
            testCase "the smoke check samples the JSON response of the pinned health operation" do
              spec <- either fail pure (readOpenAPI (encodeUtf8 fixtureSpec))
              fmap (\op -> (op.path, op.identifier, op.response)) spec.operation
                @?= Just ("/health/live", Just "getHealthLive", object ["ok" .= True]),
            testCase "the smoke check samples path and query inputs with an inferred operation ID" do
              spec <- either fail pure (readOpenAPI (encodeUtf8 parameterizedSpec))
              op <- maybe (fail "missing smoke operation") pure spec.operation
              op.route @?= "/v1/{name}/items"
              op.path @?= "/v1/sample/items"
              op.identifier @?= Nothing
              op.pathArguments @?= ["sample"]
              op.queryArguments @?= Map.fromList [("pageSize", toJSON (1 :: Int))]
              assertBool "optional binary request body is detected" spec.optionalBinaryRequest
              assertBool "a Response component can shadow the Fetch API" spec.hasResponseSchema
              op.response @?= object ["items" .= ([] :: [Text]), "kind" .= ("ready" :: Text), "page" .= (1 :: Int)]
          ]
            <> [testCase "closed stdin, real recipe, isolated PostgreSQL and remote" qualification | integration]

qualification :: IO ()
qualification = do
  repo <- repositoryRoot =<< getCurrentDirectory
  recipe <- registryPath
  migration <-
    lookupEnv "OPENAPI_CAMPAIGN_TEST_MORI_MIGRATIONS"
      >>= maybe (findExecutable "mori-migrations") (pure . Just)
      >>= maybe (fail "put mori-migrations on PATH or set OPENAPI_CAMPAIGN_TEST_MORI_MIGRATIONS") pure
  withTempDirectory "/tmp" "openapi-campaign-test" \raw -> do
    root <- canonicalizePath raw
    let pg = root </> "pg"
        socket = root </> "socket"
        cfg = root </> "config"
        installed = cfg </> "seihou/installed"
        bin = root </> "bin"
        stateRoot = root </> "campaign"
        clientRoot = root </> "clients"
        settings = Settings {stateRoot, clientRoot}
        declaration = repo </> "agents/campaigns/openapi-clients/agent.dhall"
        checkout = root </> "checkout"
        approvals = root </> "local-operator.dhall"
        workspace = "mori://shinzui/shikigami"
        targetSlug = "fixture-api-ts-client"
        target = clientRoot </> targetSlug
        remote = root </> "remotes/shinzui" </> targetSlug <> ".git"
        provider = root </> "fixture-api"
        gitconfig = root </> "gitconfig"
    forM_ [socket, installed, bin, checkout, root </> "remotes/shinzui"] (createDirectoryIfMissing True)
    executable <- getExecutablePath
    createFileLink executable (bin </> "gh")
    forM_ ["git", "nix", "mori", "seihou", "shikigami-agent-run"] \tool -> do
      origin <- findExecutable tool >>= maybe (fail ("missing " <> tool)) pure
      setEnv (proxyVariable tool) origin
      if tool == "git"
        then writeGitProxy bin executable origin
        else createFileLink executable (bin </> tool)
    path <- getEnv "PATH"
    forM_
      [ ("PATH", bin <> [searchPathSeparator] <> path),
        ("XDG_CONFIG_HOME", cfg),
        ("GIT_CONFIG_GLOBAL", gitconfig),
        ("GIT_AUTHOR_NAME", "Campaign Test"),
        ("GIT_AUTHOR_EMAIL", "campaign@example.invalid"),
        ("GIT_COMMITTER_NAME", "Campaign Test"),
        ("GIT_COMMITTER_EMAIL", "campaign@example.invalid"),
        ("OPENAPI_CAMPAIGN_TEST_ROOT", root),
        ("OPENAPI_CAMPAIGN_CLIENT_ROOT", clientRoot),
        ("OPENAPI_CAMPAIGN_STATE", stateRoot),
        ("OPENAPI_CAMPAIGN_DECLARATION", declaration),
        ("OPENAPI_CAMPAIGN_WORKSPACE", workspace),
        ("OPENAPI_CAMPAIGN_SEIHOU_CONFIG", cfg),
        ("SHIKIGAMI_TRUST_LOCAL_OPERATOR_APPROVALS_FILE", approvals),
        ("SHIKIGAMI_TRUST_LOCAL_OPERATOR_STATE_DIR", root </> "operator"),
        ("SHIKIGAMI_BEHAVIOR_PROVIDER", "stub")
      ]
      (uncurry setEnv)
    forM_
      [ "modules/typescript/nix-bun-flake",
        "modules/typescript/openapi-typescript-client",
        "modules/typescript/openapi-typescript-client-dir",
        "modules/git/git-init",
        "recipes/openapi-typescript-client-repo",
        "recipes/kikan-openapi-typescript-client-repo"
      ]
      \name ->
        copyTree (recipe </> name) (installed </> takeFileName name)
    run root "git" ["config", "--global", "url.file://" <> root <> "/remotes/.insteadOf", "https://github.com/"]
    run root "git" ["config", "--global", "protocol.file.allow", "always"]
    run checkout "git" ["init", "--quiet", "-b", "master"]
    run checkout "git" ["commit", "--allow-empty", "-qm", "campaign checkout"]
    run root "initdb" ["--auth=trust", "--no-locale", "--encoding=UTF8", "-D", pg]
    user <- Text.unpack . Text.strip . decodeUtf8Lenient <$> checked Nothing "id" ["-un"]
    let connection database = "host=" <> socket <> " dbname=" <> database <> " user=" <> user
    bracket_
      (run root "pg_ctl" ["-D", pg, "-l", root </> "pg.log", "-o", "-k " <> socket <> " -h ''", "start", "-w"])
      (run root "pg_ctl" ["-D", pg, "stop", "-m", "fast", "-w"])
      do
        run root "createdb" ["-h", socket, "campaign"]
        run root "createdb" ["-h", socket, "registry"]
        setEnv "DATABASE_URL" (connection "campaign")
        setEnv "PG_CONNECTION_STRING" (connection "campaign")
        setEnv "MORI_PG_CONNECTION_STRING" (connection "registry")
        run root "shikigami-migrate" ["up"]
        run root migration ["up", "--database-url", connection "registry"]
        schemaPin <- Text.unlines . take 3 . Text.lines <$> TextIO.readFile (repo </> "mori.dhall")
        writeProject root schemaPin "test" "fixture-api" "[] : List Text" [("docs/openapi.yaml", fixtureSpec)]
        writeProject root schemaPin "test" "ambiguous-api" "[] : List Text" [("docs/openapi.json", fixtureSpec), ("docs/agent-openapi.yaml", fixtureSpec)]
        writeProject root schemaPin "test" "embedded-api" "[] : List Text" [("docs/openapi.yaml", fixtureSpec)]
        writeEmbedded root schemaPin
        writeProject root schemaPin "shinzui" "kikan" "[ \"test/fixture-api\", \"test/ambiguous-api\", \"test/embedded-api\" ]" []
        let writeApproval =
              TextIO.writeFile approvals $
                Text.unlines
                  [ "let L = " <> Text.pack (repo </> "schema/LocalOperator.dhall"),
                    "in L.Approvals::{",
                    "  repositories = [ L.Repository::{ identity = \"" <> Text.pack workspace <> "\", source = Some \"" <> Text.pack checkout <> "\" } ]",
                    "}"
                  ]
            invoke args = command (Just root) "openapi-client-campaign" args
        writeApproval
        assessment <- jsonCommand @[Assessment] (Just root) "openapi-client-campaign" ["discover", "--json"]
        let row uri = maybe (fail ("missing assessment " <> Text.unpack uri)) pure (find (\item -> item.provider == uri) assessment)
        eligible <- row "mori://test/fixture-api"
        eligible.disposition @?= "eligible"
        ambiguous <- row "mori://test/ambiguous-api"
        ambiguous.disposition @?= "ambiguous"
        embedded <- row "mori://test/embedded-api"
        embedded.disposition @?= "existing"
        identifier <- maybe (fail "missing job identifier") (pure . Text.unpack) eligible.jobId
        job <- maybe (fail "missing immutable job") pure eligible.job
        gitHead provider >>= (@?= job.commit)
        let sweep = invoke ["sweep", "--only", identifier, "--json"]
        denied <- sweep
        denied.exit @?= ExitFailure 1
        assertBool "closed-stdin refusal is structured" ("\"disposition\":\"refused\"" `Text.isInfixOf` decodeUtf8Lenient denied.output)
        doesFileExist (root </> "created") >>= (@?= False)
        run
          root
          "expect"
          [ "-c",
            unlines
              [ "set timeout 30",
                "spawn shikigami-local grant $env(OPENAPI_CAMPAIGN_DECLARATION) --in $env(OPENAPI_CAMPAIGN_WORKSPACE) --placement separate-worktree",
                "expect {",
                "  \"Grant this declaration?\" { send \"y\\r\" }",
                "  timeout { exit 1 }",
                "  eof { exit 1 }",
                "}",
                "expect eof",
                "exit [lindex [wait] 3]"
              ]
          ]
        [(slug, rejected)] <- currentClaims settings
        slug @?= targetSlug
        writeFile (root </> "before-launch") ""
        assertFailedSweep =<< sweep
        [(_, beforeLaunch)] <- currentClaims settings
        beforeLaunch.workflowId @?= rejected.workflowId
        beforeLaunch.result @?= Nothing
        writeFile (root </> "after-scaffold") ""
        withAsync sweep \active -> do
          let awaitCreation 0 = fail "timed out waiting for the scaffold"
              awaitCreation remaining = do
                created <- doesFileExist (root </> "created")
                unless created do
                  ended <- poll active
                  case ended of
                    Nothing -> threadDelay 100000 >> awaitCreation (remaining - 1)
                    Just result -> fail ("sweep stopped before creating the scaffold: " <> either show (Text.unpack . decodeUtf8Lenient . (.output)) result)
          awaitCreation (450 :: Int)
          overlapping <- sweep
          assertBool "a second launcher sees the claim" ("\"disposition\":\"busy\"" `Text.isInfixOf` decodeUtf8Lenient overlapping.output)
          writeFile (root </> "release-scaffold") ""
          assertFailedSweep =<< wait active
        assertPhase settings identifier \case Creating -> True; _ -> False
        writeFile (root </> "after-generate") ""
        assertFailedSweep =<< sweep
        assertPhase settings identifier \case Scaffold _ -> True; _ -> False
        writeFile (root </> "after-push") ""
        assertFailedSweep =<< sweep
        assertPhase settings identifier \case Tested {} -> True; _ -> False
        writeFile (root </> "before-register") ""
        assertFailedSweep =<< sweep
        assertPhase settings identifier \case Published _ -> True; _ -> False
        first <- sweep
        unless (first.exit == ExitSuccess) $ do
          receipt <- readJSON @Receipt (receiptPath settings (Text.pack identifier))
          assertFailure (show receipt <> "\n" <> Text.unpack first.diagnostic <> Text.unpack (decodeUtf8Lenient first.output))
        [(publishedSlug, claim)] <- currentClaims settings
        publishedSlug @?= targetSlug
        revision <- gitHead target
        gitHead remote >>= (@?= revision)
        readJSON @Receipt (receiptPath settings (Text.pack identifier)) >>= \receipt -> receipt.phase @?= Registered revision
        creations <- Text.lines <$> TextIO.readFile (root </> "created")
        creations @?= ["shinzui/fixture-api-ts-client"]
        pushes <- gitText remote ["rev-list", "--count", "HEAD"]
        pushes @?= "2"
        void (checked (Just target) "git" ["cat-file", "-e", "HEAD:src/generated/api.ts"])
        run root "mori" ["path", "mori://shinzui/fixture-api-ts-client/packages/fixture-api-ts-client"]
        ledger <- checked (Just root) "shikigami-local" ["ledger", "--run", Text.unpack claim.workflowId]
        assertBool "one admitted application" (length (filter (Text.isInfixOf "tool.called admitted") (Text.lines (decodeUtf8Lenient ledger))) == 1)
        second <- sweep
        second.exit @?= ExitSuccess
        assertBool "second sweep is an existing-client skip" ("\"disposition\":\"existing\"" `Text.isInfixOf` decodeUtf8Lenient second.output)
        Text.lines <$> TextIO.readFile (root </> "created") >>= (@?= creations)
        putStrLn
          ( "provider "
              <> Text.unpack job.commit
              <> ", one creation, one final push "
              <> Text.unpack revision
              <> ", registered source, zero writes for embedded or ambiguous APIs, second sweep existing"
          )
        putStrLn "Recovered the saved workflow ID after launch failure and reconciled interruptions at scaffold, generation, push and registration."
        let umbrella = root </> "kikan"
            collision = root </> "remotes/shinzui/collision-api-ts-client.git"
        forM_ ["broken-api", "sibling-api", "collision-api"] $ \name ->
          writeProject
            root
            schemaPin
            "test"
            name
            "[] : List Text"
            [("docs/openapi.yaml", if name == "sibling-api" then parameterizedSpec else fixtureSpec)]
        run root "git" ["clone", "--quiet", "--bare", root </> "collision-api", collision]
        collisionBefore <- gitHead collision
        descriptor <- TextIO.readFile (umbrella </> "mori.dhall")
        TextIO.writeFile (umbrella </> "mori.dhall") $
          Text.replace
            "\"test/embedded-api\" ]"
            "\"test/embedded-api\", \"test/broken-api\", \"test/sibling-api\", \"test/collision-api\" ]"
            descriptor
        run umbrella "git" ["commit", "-qam", "add sibling qualification providers"]
        run umbrella "git" ["push", "--quiet", "origin", "master"]
        run umbrella "mori" ["register", "--local", "--no-seihou-discovery"]
        writeFile (root </> "failing-generator") ""
        portfolio <- invoke ["sweep", "--json"]
        portfolio.exit @?= ExitFailure 1
        outcomes <- either fail pure (eitherDecodeStrict' @[SweepResult] portfolio.output)
        let reported uri = (.disposition) <$> find (\item -> item.provider == uri) outcomes
        reported "mori://test/broken-api" @?= Just "failed"
        when (reported "mori://test/sibling-api" /= Just "completed") do
          claims <- currentClaims settings
          forM_ (lookup "sibling-api-ts-client" claims) \siblingClaim -> do
            receipt <- readJSON @Receipt (receiptPath settings siblingClaim.jobId)
            assertFailure (show receipt)
        reported "mori://test/sibling-api" @?= Just "completed"
        reported "mori://test/collision-api" @?= Just "collision"
        gitHead collision >>= (@?= collisionBefore)
        doesDirectoryExist (clientRoot </> "collision-api-ts-client") >>= (@?= False)
        putStrLn "A generator failure left its sibling free to finish and did not modify an unrelated remote."

registryPath :: IO FilePath
registryPath = do
  -- The registry path is read before switching to the fixture database.
  path <- Text.strip . decodeUtf8Lenient <$> checked Nothing "mori" ["path", "mori://shinzui/seihou-modules"]
  case reverse (Text.lines path) of
    lastLine : _ -> pure (Text.unpack lastLine)
    [] -> fail "registered seihou-modules checkout unavailable"

fixtureSpec :: Text
fixtureSpec = "{\"openapi\":\"3.0.3\",\"info\":{\"title\":\"Fixture service\",\"version\":\"1.0.0\"},\"paths\":{\"/health/live\":{\"get\":{\"operationId\":\"getHealthLive\",\"responses\":{\"200\":{\"description\":\"Live\",\"content\":{\"application/json\":{\"schema\":{\"type\":\"object\",\"required\":[\"ok\"],\"properties\":{\"ok\":{\"type\":\"boolean\"}}}}}}}}}}}"

parameterizedSpec :: Text
parameterizedSpec =
  Text.unlines
    [ "openapi: 3.1.0",
      "info: {title: Fixture, version: '1.0.0'}",
      "paths:",
      "  /v1/{name}/items:",
      "    get:",
      "      parameters:",
      "        - {in: path, name: name, required: true, schema: {type: string}}",
      "        - {in: query, name: pageSize, required: true, schema: {type: integer, minimum: 1}}",
      "      responses:",
      "        '200':",
      "          description: Items",
      "          content:",
      "            application/json;charset=utf-8:",
      "              schema: {$ref: '#/components/schemas/Response'}",
      "  /upload:",
      "    put:",
      "      requestBody:",
      "        content:",
      "          image/jpeg:",
      "            schema: {type: string, format: binary}",
      "      responses:",
      "        '204': {description: Uploaded}",
      "components:",
      "  schemas:",
      "    Response:",
      "      type: object",
      "      properties: {items: {type: array, items: {type: string}}, kind: {type: string}}",
      "      required: [items, kind]",
      "      allOf:",
      "        - {type: object, properties: {page: {type: integer}}, required: [page]}",
      "      oneOf:",
      "        - {type: object, properties: {kind: {const: ready}}, required: [kind]}",
      "        - {type: object, properties: {kind: {const: pending}}, required: [kind]}"
    ]

writeProject :: FilePath -> Text -> Text -> Text -> Text -> [(FilePath, Text)] -> IO ()
writeProject root schema namespace name dependencies files = do
  let project = root </> Text.unpack name
  createDirectory project
  TextIO.writeFile (project </> "mori.dhall") $
    schema <> "in Schema.Project::{ " <> identity namespace name <> ", dependencies = " <> dependencies <> " }\n"
  forM_ files \(file, content) -> do
    createDirectoryIfMissing True (takeDirectory (project </> file))
    TextIO.writeFile (project </> file) content
  publishProvider root project

writeEmbedded :: FilePath -> Text -> IO ()
writeEmbedded root schema = do
  let project = root </> "embedded-package"
  createDirectoryIfMissing True (project </> "clients/frontend")
  TextIO.writeFile (project </> "mori.dhall") $
    schema
      <> "in Schema.Project::{ "
      <> identity "other" "embedded-package"
      <> Text.unlines
        [ ", dependencies = [ \"test/embedded-api\" ]",
          ", packages = [ Schema.Package::{ name = \"unusual-client\", type = Schema.PackageType.Client",
          ", language = Schema.Language.TypeScript, path = Some \"clients/frontend\"",
          ", apiSource = Some Schema.ApiSource::{ project = \"test/embedded-api\", specPath = Some \"docs/openapi.yaml\" } } ] }"
        ]
  writeFile (project </> "clients/frontend/package.json") "{\"name\":\"unusual-client\"}"
  writeFile (project </> "clients/frontend/orval.config.ts") "export default {}"
  publishProvider root project

identity :: Text -> Text -> Text
identity namespace name =
  "project = Schema.ProjectIdentity::{ namespace = \""
    <> namespace
    <> "\", name = \""
    <> name
    <> "\", type = Schema.PackageType.Application, language = Schema.Language.Haskell, lifecycle = Schema.Lifecycle.Experimental }"

publishProvider :: FilePath -> FilePath -> IO ()
publishProvider root project = do
  let remote = root </> "remotes" </> takeFileName project <> ".git"
  run project "git" ["init", "--quiet", "-b", "master"]
  run project "git" ["add", "."]
  run project "git" ["commit", "-qm", "fixture provider"]
  run project "git" ["clone", "--quiet", "--bare", project, remote]
  run project "git" ["remote", "add", "origin", remote]
  run project "mori" ["register", "--local", "--no-seihou-discovery"]

github :: [String] -> IO ()
github args = do
  root <- getEnv "OPENAPI_CAMPAIGN_TEST_ROOT"
  here <- getCurrentDirectory
  case args of
    ["api", "user", "--jq", ".login"] -> putStrLn "shinzui"
    ["repo", "create", slug, "--private", "--source=.", "--remote=origin", "--push"] -> do
      let remote = root </> "remotes" </> slug <> ".git"
      createDirectory remote
      run here "git" ["init", "--quiet", "--bare", "-b", "master", remote]
      run here "git" ["remote", "add", "origin", "https://github.com/" <> slug <> ".git"]
      run here "git" ["push", "-qu", "origin", "master"]
      appendFile (root </> "created") (slug <> "\n")
    ["api", "--include", path] -> view root True path
    ["api", path] -> view root False path
    _ -> fail ("unexpected GitHub CLI arguments: " <> show args)
  where
    view root headers path = do
      slug <- maybe (fail "expected repos/OWNER/NAME") pure (Text.stripPrefix "repos/" (Text.pack path))
      exists <- doesDirectoryExist (root </> "remotes" </> Text.unpack slug <> ".git")
      if exists
        then do
          when headers (putStrLn "HTTP/2.0 200 OK\n")
          Lazy.putStrLn (encode (object ["full_name" .= slug, "private" .= True, "default_branch" .= ("master" :: Text)]))
        else do
          when headers (putStrLn "HTTP/2.0 404 Not Found\n")
          exitFailure

proxyVariable :: String -> String
proxyVariable tool = "OPENAPI_CAMPAIGN_TEST_REAL_" <> map (\c -> if c == '-' then '_' else c) tool

-- Bun may resolve Git first, then run it to create a dependency patch with
-- an empty environment. The fixture sends that call directly to real Git.
writeGitProxy :: FilePath -> FilePath -> FilePath -> IO ()
writeGitProxy bin executable origin = do
  let git = bin </> "git"
      fixture = bin </> "git-fixture"
      quote value = "'" <> concatMap (\char -> if char == '\'' then "'\\''" else [char]) value <> "'"
  createFileLink executable fixture
  writeFile git $
    unlines
      [ "#!/bin/sh",
        "if [ -z \"${OPENAPI_CAMPAIGN_TEST_ROOT:-}\" ]; then",
        "  exec " <> quote origin <> " \"$@\"",
        "fi",
        "exec " <> quote fixture <> " \"$@\""
      ]
  permissions <- getPermissions git
  setPermissions git (setOwnerExecutable True permissions)

proxy :: String -> [String] -> IO ()
proxy tool args = do
  root <- getEnv "OPENAPI_CAMPAIGN_TEST_ROOT"
  executable <- getEnv (proxyVariable tool)
  let failOnce marker code = do
        let path = root </> marker
        exists <- doesFileExist path
        when exists do
          renameFile path (path <> ".triggered")
          exitWith (ExitFailure code)
  case (tool, args) of
    ("shikigami-agent-run", _) -> failOnce "before-launch" 73
    ("nix", ["develop", "-c", "just", "generate"]) -> failOnce "failing-generator" 77
    ("mori", "register" : "--local" : "--no-seihou-discovery" : "--path" : _) ->
      failOnce "before-register" 76
    _ -> pure ()
  result <- command Nothing executable args
  when (result.exit == ExitSuccess) $ case (tool, args) of
    ("seihou", "run" : "kikan-openapi-typescript-client-repo" : _) -> do
      fault <- doesFileExist (root </> "after-scaffold")
      when fault do
        waitForFile (root </> "release-scaffold")
        failOnce "after-scaffold" 71
    ("git", "-c" : "core.hooksPath=/dev/null" : "push" : _) -> failOnce "after-push" 75
    ("nix", ["develop", "-c", "just", "generate"]) -> failOnce "after-generate" 74
    _ -> pure ()
  forwardResult result

forwardResult :: Result -> IO ()
forwardResult result = do
  Bytes.putStr result.output
  TextIO.hPutStr stderr result.diagnostic
  exitWith result.exit

waitForFile :: FilePath -> IO ()
waitForFile path = waitUntil (300 :: Int)
  where
    waitUntil 0 = fail ("timed out waiting for " <> path)
    waitUntil remaining = do
      exists <- doesFileExist path
      unless exists (threadDelay 100000 >> waitUntil (remaining - 1))

assertFailedSweep :: Result -> IO ()
assertFailedSweep result = result.exit @?= ExitFailure 1

assertPhase :: Settings -> String -> (Phase -> Bool) -> IO ()
assertPhase settings identifier expected = do
  receipt <- readJSON @Receipt (receiptPath settings (Text.pack identifier))
  assertBool (show receipt) (expected receipt.phase)

copyTree :: FilePath -> FilePath -> IO ()
copyTree source destination = do
  createDirectory destination
  listDirectory source >>= mapM_ \entry -> do
    nested <- doesDirectoryExist (source </> entry)
    if nested
      then copyTree (source </> entry) (destination </> entry)
      else copyFile (source </> entry) (destination </> entry)

repositoryRoot :: FilePath -> IO FilePath
repositoryRoot path = do
  exists <- doesFileExist (path </> "cabal.project")
  if exists
    then pure path
    else do
      let parent = takeDirectory path
      if parent == path then fail "Shikigami repository root unavailable" else repositoryRoot parent

run :: FilePath -> FilePath -> [String] -> IO ()
run root tool arguments = void (checked (Just root) tool arguments)

gitText :: FilePath -> [String] -> IO Text
gitText root args = Text.strip . decodeUtf8Lenient <$> checked (Just root) "git" args

gitHead :: FilePath -> IO Text
gitHead root = gitText root ["rev-parse", "HEAD"]
