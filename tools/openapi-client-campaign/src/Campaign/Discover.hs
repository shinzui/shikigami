module Campaign.Discover
  ( Job (..),
    Assessment (..),
    Destination (..),
    discover,
    destination,
    jobId,
    owner,
    publishedHead,
    registeredSource,
  )
where

import Campaign.Input (Blob (..), readBlob, readOpenAPI, safePath, snapshot, trackedBlobs)
import Campaign.System (Result (..), checked, command, digest, explain, jsonCommand, withEvidence)
import Control.Applicative ((<|>))
import Control.Concurrent.Async (mapConcurrently)
import Control.Concurrent.QSem (newQSem, signalQSem, waitQSem)
import Control.Exception (bracket_)
import Control.Monad (forM, unless)
import Data.Aeson (FromJSON (..), ToJSON, eitherDecodeStrict', encode, withObject, (.:))
import Data.ByteString.Lazy qualified as Lazy
import Data.Char (isAsciiLower, isDigit)
import Data.Functor ((<&>))
import Data.List (find, sort, sortOn)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (catMaybes, fromMaybe)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding (decodeUtf8Lenient)
import GHC.Generics (Generic)
import System.Directory (canonicalizePath, doesPathExist)
import System.Exit (ExitCode (..))
import System.FilePath (isAbsolute, makeRelative, splitDirectories, takeExtension, takeFileName, (</>))
import System.IO.Temp (withSystemTempDirectory)

owner :: Text
owner = "shinzui"

data Project = Project {namespace :: Text, name :: Text, path :: Maybe FilePath}
  deriving stock (Generic)
  deriving anyclass (FromJSON)

qualified :: Project -> Text
qualified project = project.namespace <> "/" <> project.name

data Dependency = Dependency {name :: Text}
  deriving stock (Generic)
  deriving anyclass (FromJSON)

newtype Portfolio = Portfolio [Dependency]

instance FromJSON Portfolio where
  parseJSON = withObject "portfolio" (fmap Portfolio . (.: "dependencies"))

data RegistryEntry = RegistryEntry {packages :: [Package], repositories :: [Repository], path :: Maybe FilePath}
  deriving stock (Generic)
  deriving anyclass (FromJSON)

data Repository = Repository {github :: Maybe Text, localPath :: Maybe FilePath}
  deriving stock (Generic)
  deriving anyclass (FromJSON)

data Package = Package {canonicalRef :: Text, language :: Text, packageType :: Text, path :: Maybe FilePath, apiSource :: Maybe Source}
  deriving stock (Generic)
  deriving anyclass (FromJSON)

data Source = Source {project :: Text, api :: Maybe Text, specPath :: Maybe FilePath}
  deriving stock (Generic)
  deriving anyclass (FromJSON)

newtype Descriptor = Descriptor [Api]

instance FromJSON Descriptor where
  parseJSON = withObject "provider descriptor" (fmap Descriptor . (.: "apis"))

data Api = Api {name :: Text, apiType :: Text, specPath :: FilePath}

instance FromJSON Api where
  parseJSON = withObject "API" \fields -> do
    tag <- withObject "API type" (.: "tag") =<< fields .: "apiType"
    Api <$> fields .: "name" <*> pure tag <*> fields .: "specPath"

data Job = Job
  { provider :: Text,
    api :: Text,
    declared :: Bool,
    checkout :: FilePath,
    commit :: Text,
    specPath :: FilePath,
    blobs :: Map FilePath Text,
    target :: Text,
    clientRoot :: FilePath,
    visibility :: Text
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

jobId :: Job -> Text
jobId = digest . Lazy.toStrict . encode

data Assessment = Assessment
  { provider :: Text,
    api :: Maybe Text,
    disposition :: Text,
    evidence :: [Text],
    jobId :: Maybe Text,
    job :: Maybe Job
  }
  deriving stock (Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

data Destination = Missing | Present Text Bool (Maybe Text)
  deriving stock (Eq, Show)

data RemoteInfo = RemoteInfo {full_name :: Text, private :: Bool, default_branch :: Maybe Text}
  deriving stock (Generic)
  deriving anyclass (FromJSON)

destination :: Text -> IO Destination
destination target = do
  response <- command Nothing "gh" ["api", "--include", "repos/" <> Text.unpack target]
  case response.exit of
    ExitSuccess -> do
      info <- jsonCommand @RemoteInfo Nothing "gh" ["api", "repos/" <> Text.unpack target]
      unless (Text.toCaseFold info.full_name == Text.toCaseFold target) $
        ioError (userError "GitHub returned a different repository identity")
      pure (Present info.full_name info.private info.default_branch)
    ExitFailure _ | any (\line -> case Text.words line of version : "404" : _ -> "HTTP/" `Text.isPrefixOf` version; _ -> False) (Text.lines (decodeUtf8Lenient response.output)) -> do
      login <- Text.strip . decodeUtf8Lenient <$> checked Nothing "gh" ["api", "user", "--jq", ".login"]
      unless (Text.toCaseFold login == Text.toCaseFold owner) $
        ioError (userError "cannot establish repository absence as the destination owner")
      pure Missing
    _ -> ioError (userError (Text.unpack (explain "gh" response)))

publishedHead :: FilePath -> Maybe Text -> IO Text
publishedHead checkout expected = do
  origin <- Text.strip . decodeUtf8Lenient <$> checked (Just checkout) "git" ["config", "--get", "remote.origin.url"]
  let githubUrls slug = ["https://github.com/" <> slug, "git@github.com:" <> slug, "ssh://git@github.com/" <> slug]
  unless (maybe True (\slug -> fromMaybe origin (Text.stripSuffix ".git" origin) `elem` githubUrls slug) expected) $
    ioError (userError "checkout origin differs from the registered GitHub repository")
  output <- checked (Just checkout) "git" ["ls-remote", "--exit-code", "origin", "HEAD"]
  case Text.words (decodeUtf8Lenient output) of
    [oid, "HEAD"] -> do
      _ <- checked (Just checkout) "git" ["cat-file", "-e", Text.unpack oid <> "^{commit}"]
      pure oid
    _ -> ioError (userError "origin did not return one published HEAD")

discover :: FilePath -> IO [Assessment]
discover clientRoot = do
  Portfolio dependencies <- jsonCommand Nothing "mori" ["registry", "show", "shinzui/kikan", "--json", "--full"]
  projects <- jsonCommand Nothing "mori" ["registry", "list", "--json"]
  let indexed = Map.fromList [(qualified project, project) | project <- projects]
      resolve name
        | Text.any (== '/') name = maybe (Left (name, "dependency is unregistered")) Right (Map.lookup name indexed)
        | otherwise = case Map.lookup ("shinzui/" <> name) indexed of
            Just project -> Right project
            Nothing -> case filter (\project -> project.name == name) projects of
              [project] -> Right project
              [] -> Left ("shinzui/" <> name, "dependency is unregistered")
              _ -> Left ("shinzui/" <> name, "unqualified dependency resolves to several projects")
      resolved = map (resolve . (.name)) dependencies
      providers = Map.elems (Map.fromList [(qualified project, project) | Right project <- resolved])
      unresolved = [assessment ("mori://" <> project) Nothing "unavailable" [problem] Nothing | Left (project, problem) <- resolved]
  entries <- bounded 12 projects \project -> do
    details <- withEvidence (jsonCommand Nothing "mori" ["registry", "show", Text.unpack (qualified project), "--json", "--full"])
    pure (qualified project, details)
  let details = Map.fromList entries
      inventory =
        [ (project, repository, package, source)
        | project <- projects,
          Just (Right repository) <- [Map.lookup (qualified project) details],
          package <- repository.packages,
          package.language == "typescript",
          package.packageType == "client",
          Just source <- [package.apiSource]
        ]
      inventoryErrors = [project <> ": " <> problem | (project, Left problem) <- entries]
  outcomes <- bounded 8 providers (discoverProvider clientRoot details inventory inventoryErrors)
  pure (sortOn (\row -> (row.provider, row.api)) (unresolved <> concat outcomes))

type Inventory = [(Project, RegistryEntry, Package, Source)]

discoverProvider :: FilePath -> Map Text (Either Text RegistryEntry) -> Inventory -> [Text] -> Project -> IO [Assessment]
discoverProvider clientRoot details inventory inventoryErrors project = do
  found <- withEvidence do
    checkout <- maybe (ioError (userError "provider has no registered checkout")) pure project.path
    registry <- case Map.lookup qualifiedName details of
      Just (Right entry) -> pure entry
      Just (Left problem) -> ioError (userError (Text.unpack problem))
      Nothing -> ioError (userError "provider registry details missing")
    let repo = mainRepository project registry
    checkout' <- case repo >>= (.localPath) of
      Just path | path /= "." && safePath path -> pure (checkout </> path)
      _ -> pure checkout
    commit <- publishedHead checkout' (repo >>= (.github))
    files <- trackedBlobs checkout' commit
    let plausible = filter fallbackName (Map.keys files)
    declared <-
      if Map.member "mori.dhall" files
        then readDescriptor checkout' commit
        else pure []
    validFallback <-
      if null declared
        then fmap catMaybes $ forM plausible \path -> case Map.lookup path files of
          Nothing -> pure Nothing
          Just blob -> do
            bytes <- readBlob checkout' blob
            pure (either (const Nothing) (const (Just path)) (readOpenAPI bytes))
        else pure []
    case surfacePaths qualifiedName declared validFallback of
      Left paths -> pure [assessment provider Nothing "ambiguous" (map Text.pack paths) Nothing]
      Right [] -> pure [assessment provider Nothing "no-openapi" ["No declared or tracked service schema at " <> commit] Nothing]
      Right apis -> forM apis \(api, path, declaredApi) -> do
        let targetName = project.name <> (if api == "public" || length apis == 1 then "" else "-" <> api) <> "-ts-client"
            target = owner <> "/" <> targetName
            evidence = ["published " <> commit <> ":" <> Text.pack path, if declaredApi then "declared OpenAPI" else "tracked service schema", "destination " <> target]
            row = assessment provider (Just api)
        result <- withEvidence do
          unless (validName targetName) (ioError (userError "destination is not a valid repository slug"))
          blob <- maybe (ioError (userError "schema is not a tracked regular file")) pure (Map.lookup path files)
          unless (safePath path) (ioError (userError "invalid tracked schema path"))
          spec <- readBlob checkout' blob >>= either (ioError . userError) pure . readOpenAPI
          inputs <- snapshot checkout' files blob spec
          let job =
                Job
                  { provider,
                    api,
                    declared = declaredApi,
                    checkout = checkout',
                    commit,
                    specPath = path,
                    blobs = Map.fromList [(item.path, item.oid) | item <- inputs],
                    target,
                    clientRoot,
                    visibility = "private"
                  }
              candidates =
                [ (client, entry, package, source)
                | (client, entry, package, source) <- inventory,
                  normalizeRef source.project == qualifiedName,
                  compatible client api path apis source
                ]
          actualClients <- forM candidates \(client, entry, package, _) -> do
            verified <- withEvidence (verifyClient client entry package)
            pure (package.canonicalRef, verified)
          let verified = [ref <> " at " <> revision | (ref, Right revision) <- actualClients]
              incomplete = [ref <> ": " <> errorText | (ref, Left errorText) <- actualClients]
              unspecific =
                [ package.canonicalRef
                | (_, _, package, source) <- inventory,
                  normalizeRef source.project == qualifiedName,
                  source.api == Nothing,
                  source.specPath == Nothing,
                  length apis > 1,
                  qualifiedName /= "shinzui/kotei"
                ]
              registryCollisions = [qualifiedName' | qualifiedName' <- Map.keys details, Text.toCaseFold qualifiedName' == Text.toCaseFold target]
          if not (null verified)
            then pure (row "existing" (evidence <> verified) Nothing)
            else
              if not (null incomplete) || not (null unspecific) || not (null registryCollisions)
                then pure (row "review" (evidence <> incomplete <> map ("ambiguous source: " <>) unspecific <> map ("registered destination: " <>) registryCollisions) (Just job))
                else
                  if not (null inventoryErrors)
                    then pure (row "unavailable" (evidence <> inventoryErrors) Nothing)
                    else do
                      local <- doesPathExist (clientRoot </> Text.unpack targetName)
                      remote <- destination target
                      pure case (local, remote) of
                        (False, Missing) -> row "eligible" evidence (Just job)
                        _ -> row "collision" (evidence <> ["local checkout: " <> Text.pack (show local), "remote: " <> Text.pack (show remote)]) (Just job)
        pure (either (\problem -> row "unavailable" (evidence <> [problem]) Nothing) id result)
  pure (either (\problem -> [assessment provider Nothing "unavailable" [problem] Nothing]) id found)
  where
    qualifiedName = qualified project
    provider = "mori://" <> qualifiedName
    compatible client api path apis source =
      maybe True (== api) source.api
        && maybe True (== path) sourcePath
        && (source.api /= Nothing || sourcePath /= Nothing || length apis == 1 || (qualifiedName == "shinzui/kotei" && path == "docs/api/openapi.json"))
      where
        sourcePath = relativeSourcePath client.path source

normalizeRef :: Text -> Text
normalizeRef ref = fromMaybe ref (Text.stripPrefix "mori://" ref)

relativeSourcePath :: Maybe FilePath -> Source -> Maybe FilePath
relativeSourcePath root source =
  source.specPath <&> \registered -> case root of
    Just directory | isAbsolute registered -> makeRelative directory registered
    _ -> registered

-- | The dependency, package and checkout must all match before a registration
-- can be reused. A different project at the same registry identity is a collision.
registeredSource :: Job -> FilePath -> IO Bool
registeredSource job target = do
  result <- command Nothing "mori" ["registry", "show", Text.unpack job.target, "--full", "--json"]
  case result.exit of
    ExitSuccess -> do
      entry <-
        either
          (ioError . userError . ("mori: invalid registry JSON: " <>))
          pure
          (eitherDecodeStrict' @RegistryEntry result.output)
      expected <- canonicalizePath target
      observed <- traverse canonicalizePath entry.path
      let ref = "mori://" <> job.target <> "/packages/" <> Text.pack (takeFileName target)
          sourceMatches source =
            normalizeRef source.project == normalizeRef job.provider
              && source.api == (if job.declared then Just job.api else Nothing)
              && relativeSourcePath entry.path source == Just job.specPath
          matches package =
            package.canonicalRef == ref
              && package.language == "typescript"
              && package.packageType == "client"
              && maybe False sourceMatches package.apiSource
      unless (observed == Just expected && any matches entry.packages) $
        ioError (userError "Mori already has a different checkout or API source at this client identity")
      pure True
    ExitFailure 1 | Text.strip result.diagnostic == "Project '" <> job.target <> "' not found in local registry" -> pure False
    _ -> ioError (userError (Text.unpack (explain "mori" result)))

assessment :: Text -> Maybe Text -> Text -> [Text] -> Maybe Job -> Assessment
assessment provider api disposition evidence job = Assessment {provider, api, disposition, evidence, jobId = jobId <$> job, job}

mainRepository :: Project -> RegistryEntry -> Maybe Repository
mainRepository project entry =
  find (\repo -> repo.github == Just (qualified project)) entry.repositories
    <|> case entry.repositories of [one] -> Just one; _ -> Nothing

readDescriptor :: FilePath -> Text -> IO [Api]
readDescriptor checkout commit = withSystemTempDirectory "campaign-descriptor" \temporary -> do
  _ <- checked Nothing "git" ["clone", "--quiet", "--shared", "--no-checkout", "--", checkout, temporary]
  _ <- checked (Just temporary) "git" ["-c", "core.hooksPath=/dev/null", "checkout", "--quiet", "--detach", Text.unpack commit]
  Descriptor apis <- jsonCommand (Just temporary) "mori" ["show", "--full", "--json"]
  pure apis

surfacePaths :: Text -> [Api] -> [FilePath] -> Either [FilePath] [(Text, FilePath, Bool)]
surfacePaths project declared paths
  | not (null declared) = Right [(api.name, api.specPath, True) | api <- declared, api.apiType == "open_api"]
  | project == "shinzui/kotei" && sort paths == ["docs/api/agent-openapi.json", "docs/api/openapi.json"] =
      Right [("public", "docs/api/openapi.json", False), ("agent", "docs/api/agent-openapi.json", False)]
  | [path] <- paths = Right [("public", path, False)]
  | null paths = Right []
  | otherwise = Left paths

fallbackName :: FilePath -> Bool
fallbackName path =
  safePath path
    && takeExtension name `elem` [".json", ".yaml", ".yml"]
    && any (`Text.isInfixOf` Text.pack name) ["openapi", "swagger"]
    && not (any excluded (splitDirectories path))
  where
    name = map lowerAscii (takeFileName path)
    lowerAscii char = case Text.unpack (Text.toLower (Text.singleton char)) of
      [one] -> one
      _ -> char
    excluded part =
      part `elem` ["test", "tests", "fixtures", "examples", "templates", "frozen", "api-baseline", "node_modules", "vendor"]
        || any (`Text.isPrefixOf` Text.toLower (Text.pack part)) ["example-", "fixture-", "template-"]

verifyClient :: Project -> RegistryEntry -> Package -> IO Text
verifyClient client entry package = do
  root <- maybe (ioError (userError "client checkout unavailable")) pure client.path
  let repo = mainRepository client entry
      checkout = case repo >>= (.localPath) of
        Just path | safePath path -> root </> path
        _ -> root
  commit <- publishedHead checkout (repo >>= (.github))
  files <- trackedBlobs checkout commit
  let prefix = fromMaybe "." package.path
      has path = Map.member (if prefix == "." then path else prefix </> path) files
  unless (has "package.json" && (has "orval.config.ts" || has "src/generated/api.ts" || has "openapi-generator-config.json")) $
    ioError (userError "published package has no recognized generator or generated client")
  pure commit

validName :: Text -> Bool
validName name = not (Text.null name) && Text.length name <= 100 && Text.all (\c -> isAsciiLower c || isDigit c || c == '-') name

bounded :: Int -> [a] -> (a -> IO b) -> IO [b]
bounded parallel items action = do
  gate <- newQSem parallel
  mapConcurrently (bracket_ (waitQSem gate) (signalQSem gate) . action) items
