module Campaign.Apply (apply) where

import Campaign.Discover (Destination (..), Job (..), destination, owner, registeredSource)
import Campaign.Input (Blob (..), OpenAPI (..), Operation (..), readBlob, readOpenAPI, safePath, snapshot, trackedBlobs)
import Campaign.State
import Campaign.System (checked, checkedWithEnv, withEvidence)
import Control.Monad (forM_, unless, void, when)
import Data.Aeson (ToJSON, encode, object, (.=))
import Data.ByteString qualified as Bytes
import Data.ByteString.Lazy qualified as Lazy
import Data.Foldable (traverse_)
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding (decodeUtf8Lenient)
import Data.Text.IO qualified as TextIO
import System.Directory (XdgDirectory (XdgConfig), createDirectoryIfMissing, doesFileExist, doesPathExist, getXdgDirectory, pathIsSymbolicLink)
import System.Environment (getEnv, lookupEnv)
import System.FilePath (isAbsolute, takeDirectory, (</>))
import System.IO.Temp (createTempDirectory)

apply :: Settings -> Text -> IO ()
apply config identifier = do
  job <- loadJob config identifier
  slug <- targetName job
  started <- locked config slug "apply" do
    claim <- readClaim config slug
    unless (maybe False ((== identifier) . (.jobId)) claim) $
      failJob "this job does not own the destination"
    let receipt = receiptPath config identifier
        stage = jobDirectory config identifier
        target = config.clientRoot </> slug
        set phase = atomicJSON receipt Receipt {phase, lastError = Nothing}
    result <- withEvidence do
      phase <- maybe Creating (.phase) <$> loadReceipt receipt
      reconcile job stage target phase set
    case result of
      Right revision -> TextIO.putStrLn revision
      Left problem -> do
        recorded <- loadReceipt receipt
        traverse_ (\value -> atomicJSON receipt value {lastError = Just problem}) recorded
        failJob problem
  case started of
    Nothing -> failJob "another launcher still owns this destination"
    Just () -> pure ()

loadReceipt :: FilePath -> IO (Maybe Receipt)
loadReceipt path = do
  exists <- doesFileExist path
  if exists then Just <$> readJSON path else pure Nothing

reconcile :: Job -> FilePath -> FilePath -> Phase -> (Phase -> IO ()) -> IO Text
reconcile job stage target phase set = case phase of
  Creating -> do
    _ <- verifyInputs job
    local <- doesPathExist target
    remote <- destination job.target
    case (local, remote) of
      (False, Missing) -> do
        set Creating
        createDirectoryIfMissing True job.clientRoot
        createScaffold job stage
      (True, Present {}) -> do
        recorded <- doesFileExist (stage </> "receipt.json")
        unless recorded (failJob "destination appeared before this campaign attempted creation")
      _ -> failJob "creation is incomplete or a conflicting destination exists. Inspect both checkout and GitHub repository."
    localHead <- cleanHead job target
    remoteHead <- ownedRemote job target
    whenDifferent localHead remoteHead "scaffold checkout differs from the published branch"
    -- Only recognize the initial commit the real recipe leaves.
    rootCommit <- git target ["rev-list", "--count", "HEAD"]
    manifest <- doesFileExist (target </> ".seihou/manifest.json")
    unless (rootCommit == "1" && manifest) (failJob "checkout does not match the recipe scaffold")
    set (Scaffold localHead)
    reconcile job stage target (Scaffold localHead) set
  Scaffold base -> do
    cleanHead job target >>= \actual -> whenDifferent base actual "scaffold checkout has changed"
    ownedRemote job target >>= \actual -> whenDifferent base actual "scaffold remote has changed"
    build <- createTempDirectory stage "build-"
    void (checked Nothing "git" ["clone", "--quiet", "--no-hardlinks", "--", target, build])
    tested <- buildClient job build
    set (Tested base build tested)
    reconcile job stage target (Tested base build tested) set
  Tested base build tested -> do
    localHead <- cleanHead job target
    unless (localHead == base || localHead == tested) (failJob "checkout diverged from the tested client")
    remote <- ownedRemote job target
    unless (remote == base || remote == tested) (failJob "remote diverged from the tested client")
    testedHead <- git build ["rev-parse", "HEAD"]
    whenDifferent tested testedHead "test checkout changed since verification"
    status <- git build ["status", "--porcelain"]
    unless (Text.null status) (failJob "test checkout is dirty")
    git build ["rev-parse", "HEAD^"] >>= \actual -> whenDifferent base actual "tested commit has a different parent"
    unless (remote == tested) do
      origin <- git target ["config", "--get", "remote.origin.url"]
      void (git build ["-c", "core.hooksPath=/dev/null", "push", Text.unpack origin, Text.unpack tested <> ":refs/heads/master"])
    ownedRemote job target >>= \actual -> whenDifferent tested actual "remote did not retain the tested commit"
    set (Published tested)
    reconcile job stage target (Published tested) set
  Published tested -> do
    _ <- cleanHead job target
    ownedRemote job target >>= \actual -> whenDifferent tested actual "remote changed before registration"
    void (git target ["fetch", "--quiet", "origin", "refs/heads/master"])
    void (git target ["-c", "core.hooksPath=/dev/null", "merge", "--quiet", "--ff-only", Text.unpack tested])
    cleanHead job target >>= \actual -> whenDifferent tested actual "checkout is not the published tested commit"
    registered <- registeredSource job target
    unless registered do
      run target "mori" ["validate", "--check-deps"]
      run target "mori" ["register", "--local", "--no-seihou-discovery", "--path", target]
    verifyRegistration job target
    set (Registered tested)
    pure tested
  Registered tested -> do
    cleanHead job target >>= \actual -> whenDifferent tested actual "registered checkout changed"
    ownedRemote job target >>= \actual -> whenDifferent tested actual "registered remote changed"
    verifyRegistration job target
    pure tested

verifyRegistration :: Job -> FilePath -> IO ()
verifyRegistration job target = do
  registered <- registeredSource job target
  unless registered (failJob "Mori did not register the tested client source")
  slug <- targetName job
  run target "mori" ["path", Text.unpack ("mori://" <> job.target <> "/packages/") <> slug]

verifyInputs :: Job -> IO ([Blob], OpenAPI)
verifyInputs job = do
  files <- trackedBlobs job.checkout job.commit
  schema <- maybe (failJob "recorded schema disappeared") pure (Map.lookup job.specPath files)
  spec <- readBlob job.checkout schema >>= either (failJob . Text.pack) pure . readOpenAPI
  unless (safePath job.specPath) (failJob "recorded schema path is invalid")
  blobs <- snapshot job.checkout files schema spec
  unless (Map.fromList [(blob.path, blob.oid) | blob <- blobs] == job.blobs) $
    failJob "tracked inputs differ from the immutable job"
  pure (blobs, spec)

createScaffold :: Job -> FilePath -> IO ()
createScaffold job stage = do
  slug <- targetName job
  seihouConfig <- getEnv "OPENAPI_CAMPAIGN_SEIHOU_CONFIG"
  unless (isAbsolute seihouConfig) (failJob "OPENAPI_CAMPAIGN_SEIHOU_CONFIG must be absolute")
  ghConfig <- lookupEnv "GH_CONFIG_DIR" >>= maybe (getXdgDirectory XdgConfig "gh") pure
  case Text.splitOn "/" (Text.drop (Text.length "mori://") job.provider) of
    [namespace, project]
      | "mori://" `Text.isPrefixOf` job.provider ->
          void $
            checkedWithEnv [("XDG_CONFIG_HOME", seihouConfig), ("GH_CONFIG_DIR", ghConfig)] (Just stage) "seihou" $
              ["run", "kikan-openapi-typescript-client-repo", "--no-save-prompted"]
                <> concatMap
                  (\(key, value) -> ["--var", key <> "=" <> value])
                  [ ("repo.parentDir", job.clientRoot),
                    ("project.name", slug),
                    ("project.description", "OpenAPI TypeScript client for " <> slug),
                    ("git.githubOwner", Text.unpack owner),
                    ("git.githubVisibility", "private"),
                    ("git.defaultBranch", "master"),
                    ("repo.postCreateScript", ""),
                    ("nix.bun2nix", "false"),
                    ("mori.generate", "true"),
                    ("mori.namespace", Text.unpack owner),
                    ("mori.source-namespace", Text.unpack namespace),
                    ("mori.source-project", Text.unpack project)
                  ]
    _ -> failJob "invalid provider project URI"

ownedRemote :: Job -> FilePath -> IO Text
ownedRemote job target = do
  remote <- destination job.target
  case remote of
    Present _ True (Just "master") -> pure ()
    _ -> failJob "destination is missing or has a different visibility or default branch"
  git target ["ls-remote", "--exit-code", "origin", "refs/heads/master"] >>= \output -> case Text.words output of
    [oid, "refs/heads/master"] -> pure oid
    _ -> failJob "Git did not find the expected default branch"

cleanHead :: Job -> FilePath -> IO Text
cleanHead job target = do
  isLink <- pathIsSymbolicLink target
  unless (not isLink) (failJob "client checkout is a symbolic link")
  origin <- git target ["config", "--get", "remote.origin.url"]
  let slug = job.target
      accepted = ["https://github.com/" <> slug, "git@github.com:" <> slug, "ssh://git@github.com/" <> slug]
  unless (origin `elem` (accepted <> map (<> ".git") accepted)) (failJob "checkout points at a different origin")
  branch <- git target ["branch", "--show-current"]
  status <- git target ["status", "--porcelain"]
  unless (branch == "master" && Text.null status) (failJob "client checkout is dirty or on a different branch")
  git target ["rev-parse", "HEAD"]

buildClient :: Job -> FilePath -> IO Text
buildClient job build = do
  (blobs, spec) <- verifyInputs job
  let schema = "provider-schema" </> job.specPath
  forM_ blobs \blob -> do
    let output = build </> "provider-schema" </> blob.path
    createDirectoryIfMissing True (takeDirectory output)
    Bytes.writeFile output =<< readBlob job.checkout blob
  Lazy.writeFile
    (build </> "openapi-source.json")
    ( encode
        ( object
            [ "provider" .= job.provider,
              "api" .= job.api,
              "commit" .= job.commit,
              "specPath" .= job.specPath,
              "blobs" .= job.blobs
            ]
        )
        <> "\n"
    )
  replace build "scripts/generate.ts" "const schema = \"openapi.yaml\"" ("const schema = " <> literal schema)
  replace build "orval.config.ts" "\"openapi.yaml\"" (literal schema)
  -- Keep a provider's Response component distinct from the Fetch API type
  -- that Orval uses in its generated response wrapper.
  when spec.hasResponseSchema $
    replace build "orval.config.ts" "override: {" "override: {\n        components: { schemas: { suffix: \"Schema\" } },"
  replace build "mori.dhall" ", projectRef = Some source" $
    ", projectRef = Some source\n      , specPath = Some "
      <> dhallString job.specPath
      <> if job.declared then "\n      , api = Some " <> dhallString job.api else ""
  void (git build ["rm", "--", "openapi.yaml"])
  void (git build ["add", "--all"])
  toolchain build ["just", "install"]
  when spec.optionalBinaryRequest (patchOptionalBinaryRequest build)
  smoke <- case spec.operation of
    Just op -> pure op
    Nothing -> do
      let bundled = "node_modules/.campaign-openapi.json"
      toolchain build ["bun", "run", "--no-install", "redocly", "bundle", schema, "--output", bundled]
      final <- Bytes.readFile (build </> bundled) >>= either (failJob . Text.pack) pure . readOpenAPI
      maybe (failJob "no GET operation with a supported request and 200 response for the smoke check") pure final.operation
  name <- generatedOperationName build smoke
  writeChecks job build name smoke
  toolchain build ["just", "generate"]
  toolchain build ["just", "format"]
  toolchain build ["just", "check"]
  void (git build ["add", "--all"])
  void (git build ["add", "--force", "--", "src/generated"])
  void (git build ["-c", "core.hooksPath=/dev/null", "commit", "-m", "feat: generate client from pinned OpenAPI schema"])
  git build ["rev-parse", "HEAD"]

-- Orval 8.46 emits an explicitly undefined RequestInit.body for optional
-- binary uploads. Keep TypeScript's exact optional properties check and
-- record the compatibility patch in the generated client's Bun lockfile.
patchOptionalBinaryRequest :: FilePath -> IO ()
patchOptionalBinaryRequest build = do
  toolchain build ["bun", "patch", "@orval/fetch@8.46.0"]
  replace build "node_modules/@orval/fetch/dist/index.mjs" "body: ${requestBodyParams}`" "body: ${requestBodyParams} ?? null`"
  toolchain build ["bun", "patch", "--commit", "node_modules/@orval/fetch"]
  void (git build ["add", "--", "package.json", "bun.lock", "patches"])
  toolchain build ["bun", "install", "--frozen-lockfile"]

-- Use the installed Orval release's own default name calculation so the
-- smoke checks call the same export for explicit and inferred operation IDs.
generatedOperationName :: FilePath -> Operation -> IO Text
generatedOperationName build operation =
  Text.strip . decodeUtf8Lenient
    <$> checked
      (Just build)
      "nix"
      [ "develop",
        "-c",
        "bun",
        "-e",
        "import { camel, getOperationId, sanitize } from '@orval/core'; const [operationId, route] = JSON.parse(process.argv.at(-1)); console.log(sanitize(camel(getOperationId({ operationId: operationId ?? undefined }, route, 'get')), { es5keyword: true }));",
        "--",
        Text.unpack (literal (operation.identifier, operation.route))
      ]

writeChecks :: Job -> FilePath -> Text -> Operation -> IO ()
writeChecks job build name operation = do
  slug <- targetName job
  let sample = literal operation.response
      arguments = map literal operation.pathArguments <> [literal operation.queryArguments | not (Map.null operation.queryArguments)]
      call = "api[" <> literal name <> "](" <> Text.intercalate ", " arguments <> ")"
      response = if operation.empty then "new Response(null, { status: 200 })" else "Response.json(" <> sample <> ", { status: 200 })"
  TextIO.writeFile (build </> "tests/client.test.ts") $
    Text.unlines
      [ "import { expect, test } from \"bun:test\"",
        "import { make } from \"../src/index.js\"",
        "",
        "test(\"generated client calls the provider operation\", async () => {",
        "  let called = 0",
        "  const transport = Object.assign(async (input: RequestInfo | URL, init?: RequestInit) => {",
        "    called += 1",
        "    expect(init?.method ?? \"GET\").toBe(\"GET\")",
        "    const url = new URL(String(input))",
        "    expect(url.pathname).toBe(" <> literal operation.path <> ")"
      ]
      <> Text.unlines
        [ "    expect(url.searchParams.get(" <> literal key <> ")).toBe(String(" <> literal value <> "))"
        | (key, value) <- Map.toList operation.queryArguments
        ]
      <> Text.unlines
        [ "    return " <> response,
          "  }, globalThis.fetch)",
          "  const api = make({ baseUrl: \"https://service.invalid\", fetch: transport })",
          "  const response = await " <> call,
          "  expect(response.status).toBe(200)"
        ]
      <> (if operation.empty then "" else "  expect(response.data).toEqual(" <> sample <> ")\n")
      <> "  expect(called).toBe(1)\n})\n"
  TextIO.writeFile (build </> "tests/types.ts") $
    Text.unlines
      [ "import { make } from \"../src/index.js\"",
        "",
        "async function example(api: ReturnType<typeof make>) {",
        "  const result = await " <> call,
        "  if (result.status === 200) {",
        "    const status: 200 = result.status",
        "    return status",
        "  }",
        "  return undefined",
        "}",
        "void example"
      ]
  TextIO.writeFile (build </> "README.md") $
    Text.unlines
      [ "# " <> Text.pack slug,
        "",
        "TypeScript client for the " <> job.api <> " API. The pinned provider commit and schema inputs are in [openapi-source.json](openapi-source.json).",
        "",
        "[Provider](" <> job.provider <> ")",
        "",
        "```ts",
        "import { make } from " <> literal slug,
        "",
        "const api = make({ baseUrl: \"https://service.example\" })",
        "const result = await " <> call,
        "```",
        "",
        "Run `nix develop`, then `just install`, `just generate`, and `just check`."
      ]

replace :: FilePath -> FilePath -> Text -> Text -> IO ()
replace root filename needle replacement = do
  let path = root </> filename
  content <- TextIO.readFile path
  unless (Text.count needle content == 1) (failJob ("unexpected recipe file: " <> Text.pack filename))
  TextIO.writeFile path (Text.replace needle replacement content)

dhallString :: (ToJSON a) => a -> Text
dhallString = Text.replace "${" "\\${" . literal

literal :: (ToJSON a) => a -> Text
literal = decodeUtf8Lenient . Lazy.toStrict . encode

git :: FilePath -> [String] -> IO Text
git root args = Text.strip . decodeUtf8Lenient <$> checked (Just root) "git" args

run :: FilePath -> FilePath -> [String] -> IO ()
run root program args = void (checked (Just root) program args)

toolchain :: FilePath -> [String] -> IO ()
toolchain root args = run root "nix" (["develop", "-c"] <> args)

whenDifferent :: Text -> Text -> Text -> IO ()
whenDifferent expected observed problem = unless (expected == observed) (failJob (problem <> " (" <> expected <> ", found " <> observed <> ")"))

failJob :: Text -> IO a
failJob = ioError . userError . Text.unpack
