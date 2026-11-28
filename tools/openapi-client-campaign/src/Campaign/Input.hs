module Campaign.Input
  ( Blob (..),
    OpenAPI (..),
    Operation (..),
    trackedBlobs,
    readBlob,
    readOpenAPI,
    snapshot,
    safePath,
  )
where

import Campaign.System (checked)
import Control.Applicative ((<|>))
import Control.Monad (foldM, unless)
import Data.Aeson (Value (..), toJSON, withObject, (.:), (.:?))
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as Object
import Data.Aeson.Types (Parser, parseEither, parseMaybe)
import Data.ByteString (ByteString)
import Data.ByteString qualified as Bytes
import Data.ByteString.Char8 qualified as Char8
import Data.Char (isAlphaNum, isAscii)
import Data.List (find, sortOn)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (catMaybes, fromMaybe, mapMaybe)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding (decodeUtf8Lenient)
import Data.Yaml qualified as Yaml
import System.FilePath.Posix (isRelative, normalise, splitDirectories, takeDirectory, (</>))

data Blob = Blob {path :: FilePath, oid :: Text}
  deriving stock (Eq, Show)

data OpenAPI = OpenAPI
  { document :: Value,
    operation :: Maybe Operation,
    optionalBinaryRequest :: Bool,
    hasResponseSchema :: Bool
  }

data Operation = Operation
  { route :: Text,
    path :: Text,
    identifier :: Maybe Text,
    pathArguments :: [Value],
    queryArguments :: Map Text Value,
    response :: Value,
    empty :: Bool
  }
  deriving stock (Eq, Show)

data Parameter = Parameter {name :: Text, location :: Text, required :: Bool, schema :: Maybe Value}

safePath :: FilePath -> Bool
safePath path =
  not (null path)
    && isRelative path
    && all (\part -> part /= ".." && part /= "." && part /= ".git") (splitDirectories path)
    && not (any (`elem` ("\\\NUL\n\r" :: String)) path)

trackedBlobs :: FilePath -> Text -> IO (Map FilePath Blob)
trackedBlobs checkout commit = do
  raw <- checked (Just checkout) "git" ["ls-tree", "-rz", "--full-tree", Text.unpack commit]
  pure (Map.fromList (mapMaybe parse (Bytes.split 0 raw)))
  where
    parse entry = case Char8.words metadata of
      [mode, "blob", oid]
        | mode == "100644" || mode == "100755" ->
            let path = Text.unpack (decodeUtf8Lenient (Bytes.drop 1 name))
             in Just (path, Blob {path, oid = decodeUtf8Lenient oid})
      _ -> Nothing
      where
        (metadata, name) = Char8.break (== '\t') entry

readBlob :: FilePath -> Blob -> IO ByteString
readBlob checkout blob = checked (Just checkout) "git" ["cat-file", "blob", Text.unpack blob.oid]

readOpenAPI :: ByteString -> Either String OpenAPI
readOpenAPI bytes = do
  document <- either (Left . Yaml.prettyPrintParseException) Right (Yaml.decodeEither' bytes)
  paths <- parseEither (withObject "OpenAPI" parseDocument) document
  pure
    OpenAPI
      { document,
        operation = findOperation document paths,
        optionalBinaryRequest = any (hasOptionalBinaryRequest document) (Object.elems paths),
        hasResponseSchema = hasFetchResponseCollision document
      }
  where
    parseDocument fields = do
      version <- fields .: "openapi"
      unless ("3." `Text.isPrefixOf` version) (fail "expected OpenAPI 3")
      info <- fields .: "info"
      withObject
        "info"
        ( \entry -> do
            _ <- entry .: "title" :: Parser Text
            _ <- entry .: "version" :: Parser Text
            pure ()
        )
        info
      fields .: "paths"

hasOptionalBinaryRequest :: Value -> Value -> Bool
hasOptionalBinaryRequest document (Object path) = any binaryRequest (Object.elems path)
  where
    binaryRequest (Object operation) = fromMaybe False do
      request <- Object.lookup "requestBody" operation >>= dereference document 16
      parseMaybe
        ( withObject "request body" \body -> do
            required <- fromMaybe False <$> body .:? "required"
            content <- body .: "content" :: Parser (Object.KeyMap Value)
            pure (not required && any binaryMedia (Object.toList content))
        )
        request
    binaryRequest _ = False
    binaryMedia (key, Object media) =
      Text.takeWhile (/= ';') (Key.toText key) == "application/octet-stream"
        || maybe False (binarySchema 16) (Object.lookup "schema" media)
    binaryMedia _ = False
    binarySchema 0 _ = False
    binarySchema depth input = case dereference document depth input of
      Just (Object shape) ->
        Object.lookup "format" shape == Just (String "binary")
          || maybe False (binarySchema (depth - 1)) (Object.lookup "items" shape)
      _ -> False
hasOptionalBinaryRequest _ _ = False

hasFetchResponseCollision :: Value -> Bool
hasFetchResponseCollision document =
  fromMaybe False $
    parseMaybe
      ( withObject "OpenAPI" \fields -> do
          components <- fields .: "components"
          withObject
            "components"
            ( \entries -> do
                schemas <- entries .: "schemas" :: Parser (Object.KeyMap Value)
                pure (any ((== "response") . Text.toCaseFold . Key.toText) (Object.keys schemas))
            )
            components
      )
      document

findOperation :: Value -> Object.KeyMap Value -> Maybe Operation
findOperation document paths = case sortOn preference (mapMaybe candidate (Object.toList paths)) of
  first : _ -> Just first
  [] -> Nothing
  where
    preference op = (not ("/health" `Text.isPrefixOf` op.path), length op.pathArguments + Map.size op.queryArguments, op.route)
    candidate (key, value)
      | not ("/" `Text.isPrefixOf` route) = Nothing
      | otherwise =
          parseMaybe
            ( withObject
                "path"
                ( \item -> do
                    inherited <- fromMaybe [] <$> item .:? "parameters"
                    get <- item .: "get"
                    withObject
                      "get"
                      ( \op -> do
                          identifier <- op .:? "operationId"
                          params <- fromMaybe [] <$> op .:? "parameters"
                          (path, pathArguments, queryArguments) <-
                            maybe (fail "unsupported smoke-test request parameters") pure (sampleRequest document route (inherited <> params))
                          responses <- op .: "responses" :: Parser (Object.KeyMap Value)
                          rawSuccess <- responses .: "200"
                          success <- maybe (fail "unresolved response") pure (dereference document 16 rawSuccess)
                          (response, empty) <-
                            withObject
                              "200 response"
                              ( \entry -> case Object.lookup "content" entry of
                                  Nothing -> pure (Null, True)
                                  Just (Object content)
                                    | Just media <- lookupJsonMedia content ->
                                        withObject
                                          "JSON media"
                                          ( \mediaFields -> do
                                              schema <- mediaFields .: "schema"
                                              sample <-
                                                maybe
                                                  (fail "cannot construct a representative response")
                                                  pure
                                                  (Object.lookup "example" mediaFields <|> sampleValue document 16 schema)
                                              pure (sample, False)
                                          )
                                          media
                                  _ -> fail "unsupported smoke-test response media"
                              )
                              success
                          pure Operation {route, path, identifier, pathArguments, queryArguments, response, empty}
                      )
                      get
                )
            )
            value
      where
        route = Key.toText key

lookupJsonMedia :: Object.KeyMap Value -> Maybe Value
lookupJsonMedia content =
  Object.lookup "application/json" content
    <|> (snd <$> find (isJson . Key.toText . fst) (sortOn fst (Object.toList content)))
  where
    isJson = (== "application/json") . Text.strip . Text.toLower . Text.takeWhile (/= ';')

sampleRequest :: Value -> Text -> [Value] -> Maybe (Text, [Value], Map Text Value)
sampleRequest document route inputs = do
  parameters <- traverse parameter inputs
  let effective = Map.fromList [((item.location, item.name), item) | item <- parameters]
      required = filter (.required) (Map.elems effective)
  unless (all (\item -> item.location == "path" || item.location == "query") required) Nothing
  vars <- routeVariables route
  pathSamples <- traverse (\name -> Map.lookup ("path", name) effective >>= sample) vars
  pathValues <- traverse urlPathValue pathSamples
  let path = foldl (\acc (name, value) -> Text.replace ("{" <> name <> "}") value acc) route (zip vars pathValues)
  query <- traverse (\item -> (item.name,) <$> sample item) (filter ((== "query") . (.location)) required)
  unless (all (isScalar . snd) query) Nothing
  pure (path, pathSamples, Map.fromList query)
  where
    parameter value =
      dereference document 16 value
        >>= parseMaybe
          ( withObject "parameter" \fields ->
              Parameter <$> fields .: "name" <*> fields .: "in" <*> (fromMaybe False <$> fields .:? "required") <*> fields .:? "schema"
          )
    sample item = item.schema >>= sampleValue document 16
    isScalar = \case
      String {} -> True
      Number {} -> True
      Bool {} -> True
      _ -> False
    urlPathValue = \case
      String value
        | not (Text.null value) && value /= "." && value /= "..",
          Text.all (\c -> (isAscii c && isAlphaNum c) || c `elem` ("-._~" :: String)) value ->
            Just value
      Number number
        | let whole = round number :: Integer,
          fromInteger whole == number ->
            Just (Text.pack (show whole))
      Bool flag -> Just (if flag then "true" else "false")
      _ -> Nothing
    routeVariables path = case Text.breakOn "{" path of
      (_, "") -> Just []
      (_, rest) -> do
        let (name, suffix) = Text.breakOn "}" (Text.drop 1 rest)
        unless (not (Text.null name) && not (Text.null suffix)) Nothing
        (name :) <$> routeVariables (Text.drop 1 suffix)

-- | A bounded sample of the common OpenAPI JSON response shapes. Any response
-- that cannot be sampled remains ineligible for automatic verification.
sampleValue :: Value -> Int -> Value -> Maybe Value
sampleValue _ 0 _ = Nothing
sampleValue document depth input = do
  Object schema <- dereference document depth input
  Object.lookup "example" schema
    <|> Object.lookup "const" schema
    <|> Object.lookup "default" schema
    <|> (Object.lookup "enum" schema >>= firstValue)
    <|> sampleComposition schema
  where
    sampleComposition schema = do
      conjunctions <- case Object.lookup "allOf" schema of
        Just (Array values) -> traverse descend (foldr (:) [] values)
        Nothing -> Just []
        _ -> Nothing
      disjunctions <- traverse (sampleAlternative schema) ["oneOf", "anyOf"]
      case catMaybes [sampleShape schema] <> conjunctions <> catMaybes disjunctions of
        [] -> Nothing
        first : rest -> Just (foldl mergeSample first rest)
    sampleAlternative schema key = case Object.lookup key schema of
      Just (Array values) -> Just <$> foldr ((<|>) . descend) Nothing values
      Nothing -> Just Nothing
      _ -> Nothing
    mergeSample (Object base) (Object addition) = Object (Object.unionWith mergeSample base addition)
    mergeSample _ addition = addition
    sampleShape schema = case Object.lookup "type" schema of
      Just (String "object") -> case Object.lookup "properties" schema of
        Just (Object props) ->
          case Object.lookup "required" schema of
            Just (Array required) -> do
              names <- traverse (\case String name -> Just (Key.fromText name); _ -> Nothing) (foldr (:) [] required)
              Object . Object.fromList <$> traverse (\name -> (name,) <$> (Object.lookup name props >>= descend)) names
            _ -> Just (Object Object.empty)
        _ -> Just (Object Object.empty)
      Just (String "array") -> Just (toJSON ([] :: [Value]))
      Just (String "boolean") -> Just (Bool True)
      Just (String "string") -> Just (String "sample")
      Just (String "integer") -> Just (fromMaybe (Number 1) (Object.lookup "minimum" schema))
      Just (String "number") -> Just (fromMaybe (Number 1) (Object.lookup "minimum" schema))
      Just (String "null") -> Just Null
      _ -> Nothing
    descend = sampleValue document (depth - 1)
    firstValue (Array values) = foldr (\value _ -> Just value) Nothing values
    firstValue _ = Nothing

dereference :: Value -> Int -> Value -> Maybe Value
dereference _ 0 _ = Nothing
dereference document depth value@(Object fields)
  | Just (String ref) <- Object.lookup "$ref" fields = do
      pointer <- Text.stripPrefix "#/" ref
      target <- foldM lookupKey document (Text.splitOn "/" pointer)
      dereference document (depth - 1) target
  | otherwise = Just value
  where
    lookupKey (Object object) key = Object.lookup (Key.fromText (Text.replace "~1" "/" (Text.replace "~0" "~" key))) object
    lookupKey _ _ = Nothing
dereference _ _ value = Just value

-- | Resolve reference documents from the same tracked tree. A reference may
-- walk upward within the repository but may never leave the snapshot root.
snapshot :: FilePath -> Map FilePath Blob -> Blob -> OpenAPI -> IO [Blob]
snapshot checkout tree root spec =
  Map.elems <$> visit (Map.singleton root.path root) root.path spec.document
  where
    visit seen origin value = foldM (resolve origin) seen (references value)
    resolve origin seen ref
      | Text.null file = pure seen
      | otherwise = do
          let path = Text.unpack file
          unless (isRelative path && not (Text.any (`elem` (":?%\\" :: String)) file)) $
            ioError (userError ("unsupported external OpenAPI reference in " <> origin <> ": " <> Text.unpack ref))
          relative <- either (ioError . userError) pure (withinRoot (takeDirectory origin </> path))
          case Map.lookup relative seen of
            Just _ -> pure seen
            Nothing -> case Map.lookup relative tree of
              Nothing -> ioError (userError ("reference is not a tracked regular file: " <> relative))
              Just blob -> do
                bytes <- readBlob checkout blob
                value <- either (ioError . userError . Yaml.prettyPrintParseException) pure (Yaml.decodeEither' bytes)
                visit (Map.insert relative blob seen) relative value
      where
        file = Text.takeWhile (/= '#') ref
    references = \case
      Object fields ->
        [ref | Just (String ref) <- [Object.lookup "$ref" fields]] <> concatMap references (Object.elems fields)
      Array values -> foldMap references values
      _ -> []
    withinRoot path = do
      parts <- foldM step [] (splitDirectories path)
      let relative = normalise (foldr1 (</>) (reverse parts))
      if null parts || not (safePath relative) then Left "invalid OpenAPI reference path" else Right relative
    step seen "." = Right seen
    step [] ".." = Left "OpenAPI reference escapes the repository"
    step (_ : rest) ".." = Right rest
    step seen component = Right (component : seen)
