-- | Load a declaration with its shikigami-schema imports answered from the
-- schema this binary embeds.
--
-- A declaration outside this repository imports
-- @https://raw.githubusercontent.com/shinzui/shikigami-schema/<commit>/<file> sha256:<hash>@
-- ("Shikigami.Schema.TrustRoot"). This resolver answers every such import from
-- "Shikigami.Schema.Embedded", offline, whatever commit it names, and clears
-- its @sha256@, in the entry file and in every local file the entry imports.
-- A declaration pinned to an older commit therefore type-checks against the
-- current schema and gets its defaults: every change to a stable schema file
-- is additive with a default (ADR-133). The commits each file named are
-- returned as 'SchemaPin's, so a caller can tell the operator when a file
-- names another commit than the binary's.
--
-- Every other import keeps Dhall's semantics: a local file is read, any other
-- remote import goes to the caller's 'RemoteFetch', and its hash is checked.
-- One limit follows, as in Mori's resolver this one mirrors
-- (@mori-core/src/Mori/Config/EmbeddedResolver.hs@ in mori://shinzui/mori):
-- a local fragment imported /with its own hash/ is Dhall's to check, so
-- its hash freezes the schema it was written against.
module Shikigami.Schema.Load
  ( -- * Pins
    SchemaPin (..),
    SchemaPinWarning (..),
    schemaPinWarnings,
    renderSchemaPinWarning,

    -- * Errors
    SchemaLoadError (..),
    renderSchemaLoadError,

    -- * Fetching other remote imports
    RemoteFetch (..),
    dhallFetch,
    refuseNetwork,

    -- * Loading
    Resolved (..),
    resolveDeclaration,
    resolveExpression,
    decodeResolved,
    Loaded (..),
    loadDeclaration,

    -- * Hashes
    semanticHash,
    embeddedHash,
  )
where

import Control.Exception (Exception (..), SomeException, fromException, throwIO, try)
import Control.Lens (set)
import Control.Monad (foldM)
import Control.Monad.IO.Class (liftIO)
import Control.Monad.Trans.State.Strict (StateT, runStateT)
import Control.Monad.Trans.State.Strict qualified as State
import Data.Foldable (toList)
import Data.IORef (IORef, modifyIORef', newIORef, readIORef)
import Data.List (nub)
import Data.List.NonEmpty qualified as NonEmpty
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text.Encoding
import Data.Text.IO qualified as Text.IO
import Data.Void (Void, absurd)
import Dhall (Decoder (..), InputSettings, defaultInputSettings, rootDirectory, sourceName)
import Dhall qualified
import Dhall.Core (Expr, Import (..), ImportHashed (..), ImportMode (..), ImportType (..), URL)
import Dhall.Core qualified as Core
import Dhall.Import (Status (..))
import Dhall.Import qualified as Import
import Dhall.Parser qualified as Parser
import Dhall.Src (Src)
import Dhall.TypeCheck qualified as TypeCheck
import Shikigami.Schema.Embedded (embeddedCommit, lookupEmbedded)
import Shikigami.Schema.TrustRoot
import System.Directory (makeAbsolute)
import System.FilePath (takeDirectory)

-- | Where a declaration named a schema file: the local file whose import
-- named it, and the URL it named.
data SchemaPin = SchemaPin
  { file :: !FilePath,
    url :: !SchemaUrl
  }
  deriving stock (Eq, Ord, Show)

-- | A file pinned to a commit other than the embedded one. It was loaded
-- against the embedded one. The binary cannot tell an older commit from a
-- newer one.
data SchemaPinWarning = SchemaPinWarning
  { file :: !FilePath,
    pinned :: !SchemaCommit,
    embedded :: !SchemaCommit
  }
  deriving stock (Eq, Ord, Show)

-- | One warning per file and commit that is not the embedded commit.
schemaPinWarnings :: [SchemaPin] -> [SchemaPinWarning]
schemaPinWarnings pins =
  nub
    [ SchemaPinWarning {file = pin.file, pinned = pin.url.commit, embedded = embeddedCommit}
    | pin <- pins,
      pin.url.commit /= embeddedCommit
    ]

renderSchemaPinWarning :: SchemaPinWarning -> Text
renderSchemaPinWarning warning =
  Text.pack warning.file
    <> " names shikigami-schema "
    <> schemaCommitText warning.pinned
    <> " but this binary embeds "
    <> schemaCommitText warning.embedded
    <> "; loaded against "
    <> schemaCommitText warning.embedded
    <> ". Repin with: shikigami-local schema upgrade "
    <> Text.pack warning.file
    <> " --apply (if "
    <> schemaCommitText warning.pinned
    <> " is the newer commit, upgrade shikigami instead)"

data SchemaLoadError
  = -- | A trust-root URL names a file this binary does not embed, typically
    -- one of a newer schema.
    NotEmbedded {file :: !FilePath, url :: !SchemaUrl, embedded :: !SchemaCommit}
  | -- | Dhall's own parse, import or type error, as @show@ renders it, and the
    -- pins seen before it failed.
    DhallFailure {message :: !Text, pins :: ![SchemaPin]}
  deriving stock (Eq, Show)

-- | Dhall's message unchanged. When a pin names another commit, one more
-- paragraph names both commits and says to upgrade shikigami.
renderSchemaLoadError :: SchemaLoadError -> Text
renderSchemaLoadError = \case
  NotEmbedded {file, url, embedded} ->
    Text.pack file
      <> " imports "
      <> schemaUrlText url
      <> ", but this binary embeds shikigami-schema "
      <> schemaCommitText embedded
      <> ", which has no "
      <> schemaPathText url.path
      <> ". "
      <> if url.commit == embedded
        then "The import names this binary's own commit, so the path is wrong: check it for a typo."
        else
          "The file was written for shikigami-schema "
            <> schemaCommitText url.commit
            <> ", likely a newer schema than this binary's (or the path is misspelled): upgrade shikigami."
  DhallFailure {message, pins} -> case schemaPinWarnings pins of
    [] -> message
    warnings -> message <> "\n\n" <> Text.intercalate "\n" (skewNote <$> warnings)
  where
    skewNote warning =
      Text.pack warning.file
        <> " names shikigami-schema "
        <> schemaCommitText warning.pinned
        <> " but this binary embeds "
        <> schemaCommitText warning.embedded
        <> ". If the declaration was written for a newer schema, upgrade shikigami; otherwise repin it with: shikigami-local schema upgrade "
        <> Text.pack warning.file
        <> " --apply"

-- | How a remote import other than the trust root is fetched. This is the
-- type of Dhall's own 'Import.fetchRemote', which reads its connection
-- manager and the import stack of its cross-origin check from 'Status'.
newtype RemoteFetch = RemoteFetch (URL -> StateT Status IO Text)

-- | Dhall's own fetch, over the network.
dhallFetch :: RemoteFetch
dhallFetch = RemoteFetch Import.fetchRemote

-- | Refuse every remote import other than the trust root, naming its URL.
-- Tests and the API baseline load with it, so a load is offline and cannot be
-- answered by the network.
refuseNetwork :: RemoteFetch
refuseNetwork = RemoteFetch \url -> liftIO (throwIO (NetworkRefused (Core.pretty url)))

newtype NetworkRefused = NetworkRefused Text

instance Show NetworkRefused where
  show (NetworkRefused url) = "network refused: " <> Text.unpack url <> " is not shikigami-schema, and this load is offline"

instance Exception NetworkRefused

-- | Raised from inside Dhall's resolution and caught by this module.
newtype SchemaLoadFailure = SchemaLoadFailure SchemaLoadError
  deriving stock (Show)

instance Exception SchemaLoadFailure

-- | A declaration with its imports resolved.
data Resolved = Resolved
  { -- | Imports resolved, source positions kept, not yet normalized.
    expression :: !(Expr Src Void),
    file :: !FilePath,
    -- | The schema files its local files named, in order of first import.
    pins :: ![SchemaPin]
  }

-- | Parse a declaration file and resolve every import: trust-root URLs from
-- the embedded copy, with their hashes cleared in this file and in every
-- local file it imports.
resolveDeclaration :: RemoteFetch -> FilePath -> IO (Either SchemaLoadError Resolved)
resolveDeclaration fetch path = do
  pinsRef <- newIORef []
  attempt <- try @SomeException do
    text <- Text.IO.readFile path
    parsed <- either throwIO pure (Parser.exprFromText path text)
    resolveParsed fetch pinsRef path parsed
  finish pinsRef path attempt

-- | 'resolveDeclaration' for an expression built in memory. The 'FilePath'
-- names it in diagnostics and pins, and its directory is where relative
-- imports start.
resolveExpression :: RemoteFetch -> FilePath -> Expr Src Import -> IO (Either SchemaLoadError Resolved)
resolveExpression fetch label expression = do
  pinsRef <- newIORef []
  attempt <- try @SomeException (resolveParsed fetch pinsRef label expression)
  finish pinsRef label attempt

finish :: IORef [SchemaPin] -> FilePath -> Either SomeException (Expr Src Void) -> IO (Either SchemaLoadError Resolved)
finish pinsRef path attempt = do
  pins <- nub . reverse <$> readIORef pinsRef
  pure case attempt of
    Right expression -> Right Resolved {expression, file = path, pins}
    Left problem
      | Just (SchemaLoadFailure failure) <- fromException problem -> Left failure
      | otherwise -> Left DhallFailure {message = Text.pack (show problem), pins}

resolveParsed :: RemoteFetch -> IORef [SchemaPin] -> FilePath -> Expr Src Import -> IO (Expr Src Void)
resolveParsed (RemoteFetch fetch) pinsRef path parsed = do
  cleared <- clearSchemaHashes pinsRef path parsed
  let base = Import.emptyStatusWithManager Import.defaultNewManager (takeDirectory path)
      status =
        base
          { _remote = schemaRemote path fetch,
            _remoteBytes = fmap Text.Encoding.encodeUtf8 . schemaRemote path fetch
          }
  memo <- newIORef Map.empty
  fst <$> runStateT (loadClearingNestedHashes pinsRef memo cleared) status

-- | Record every trust-root import of one local file as a pin, refuse one
-- naming a file this binary does not embed, and drop its hash. Other imports
-- are unchanged.
clearSchemaHashes :: IORef [SchemaPin] -> FilePath -> Expr Src Import -> IO (Expr Src Import)
clearSchemaHashes pinsRef path expression = do
  traverse_' (toList expression)
  pure (fmap clear expression)
  where
    traverse_' = mapM_ \case
      Import {importHashed = ImportHashed {importType = Remote url}}
        | Just schemaUrl <- parseSchemaUrl url -> do
            modifyIORef' pinsRef (SchemaPin {file = path, url = schemaUrl} :)
            case lookupEmbedded schemaUrl.path of
              Just _ -> pure ()
              Nothing -> throwIO (SchemaLoadFailure (NotEmbedded {file = path, url = schemaUrl, embedded = embeddedCommit}))
      _ -> pure ()
    clear imp@Import {importHashed = hashed@ImportHashed {importType = Remote url}}
      | Just _ <- parseSchemaUrl url = imp {importHashed = hashed {hash = Nothing}}
    clear imp = imp

-- | Answer a trust-root URL from the embedded bytes, and send every other URL
-- to the caller's fetch. A schema file's own relative imports (such as
-- @./Agent.dhall@ from @Routine.dhall@) chain to trust-root URLs and are
-- answered here too.
schemaRemote :: FilePath -> (URL -> StateT Status IO Text) -> URL -> StateT Status IO Text
schemaRemote path fetch url = case parseSchemaUrl url of
  Nothing -> fetch url
  Just schemaUrl -> case lookupEmbedded schemaUrl.path of
    Just bytes -> pure (Text.Encoding.decodeUtf8 bytes)
    Nothing -> liftIO (throwIO (SchemaLoadFailure (NotEmbedded {file = path, url = schemaUrl, embedded = embeddedCommit})))

-- | Local files already resolved during one load, keyed by Dhall's chained
-- import, so that a fragment imported twice is read once.
type ResolvedLocals = IORef (Map Import.Chained (Expr Src Void))

-- | 'Import.loadWith', except that every plain local code import is resolved
-- here first, with 'clearSchemaHashes' applied to that file too. Dhall reads
-- nested local files itself and offers no hook to rewrite them; without this
-- a fragment kept the @sha256@ of its schema import, which was then checked
-- against the embedded bytes or answered from a warm Dhall cache with the
-- schema it froze, so an additive schema change broke every declaration
-- split into fragments.
loadClearingNestedHashes :: IORef [SchemaPin] -> ResolvedLocals -> Expr Src Import -> StateT Status IO (Expr Src Void)
loadClearingNestedHashes pinsRef memo expression = do
  resolved <- foldM collect [] (nub (toList expression))
  Import.loadWith (expression >>= \imp -> maybe (Core.Embed imp) (fmap absurd) (lookup imp resolved))
  where
    collect acc imp = maybe acc (\e -> (imp, e) : acc) <$> resolveLocalCode pinsRef memo imp

-- | Resolve one plain local code import the way Dhall would: chained from the
-- current import stack, with the child pushed while its own imports resolve,
-- then type-checked and beta-normalized. Returns 'Nothing', leaving the
-- import to Dhall, for anything this does not own: hashed local imports
-- (their integrity check is Dhall's), other import modes, cycles, files that
-- do not exist (so @?@ alternatives keep their meaning), and any failure,
-- which Dhall then reports with its usual diagnostics. A 'SchemaLoadFailure'
-- is not Dhall's to report and propagates.
resolveLocalCode :: IORef [SchemaPin] -> ResolvedLocals -> Import -> StateT Status IO (Maybe (Expr Src Void))
resolveLocalCode pinsRef memo imp = case imp of
  Import {importHashed = ImportHashed {hash = Nothing, importType = Local {}}, importMode = Code} -> do
    status@Status {_stack = parentStack} <- State.get
    child <- Import.chainImport (NonEmpty.head parentStack) imp
    known <- liftIO (Map.lookup child <$> readIORef memo)
    case known of
      Just resolved -> pure (Just resolved)
      Nothing
        | child `elem` parentStack -> pure Nothing
        | otherwise -> do
            attempt <-
              liftIO . try @SomeException $
                runStateT (resolveChild child) status {_stack = NonEmpty.cons child parentStack}
            case attempt of
              Left problem
                | Just failure@(SchemaLoadFailure _) <- fromException problem -> liftIO (throwIO failure)
                | otherwise -> pure Nothing
              Right (resolved, status') -> do
                State.put status' {_stack = parentStack}
                liftIO (modifyIORef' memo (Map.insert child resolved))
                pure (Just resolved)
  _ -> pure Nothing
  where
    resolveChild child = case Import.chainedImport child of
      Import {importHashed = ImportHashed {importType = Local prefix localFile}} -> do
        path <- liftIO (Import.localToPath prefix localFile >>= makeAbsolute)
        text <- liftIO (Text.IO.readFile path)
        parsed <- either (liftIO . throwIO) pure (Parser.exprFromText path text)
        cleared <- liftIO (clearSchemaHashes pinsRef path parsed)
        resolved <- loadClearingNestedHashes pinsRef memo cleared
        Status {_startingContext, _normalizer} <- State.get
        case TypeCheck.typeWith _startingContext resolved of
          Left err -> liftIO (throwIO err)
          Right _ -> pure (Core.normalizeWith _normalizer resolved)
      _ -> liftIO (throwIO (userError "not a local import"))

-- | Decode a resolved declaration against a Haskell type, with the type check
-- that @Dhall.inputFile@ performs: against the decoder's expected type while
-- the expression still carries source positions, then normalize, then
-- extract. Errors render as @Dhall.inputFile@'s do.
decodeResolved :: Decoder a -> Resolved -> Either SchemaLoadError a
decodeResolved decoder resolved =
  case Dhall.expectWithSettings (inputSettings resolved.file) decoder resolved.expression of
    Left (problem :: SomeException) -> failure (show problem)
    Right () -> case Dhall.toMonadic (decoder.extract (Core.normalizeWith Nothing resolved.expression)) of
      Right value -> Right value
      Left problem -> failure (show problem)
  where
    failure message = Left DhallFailure {message = Text.pack message, pins = resolved.pins}

inputSettings :: FilePath -> InputSettings
inputSettings path =
  set rootDirectory (takeDirectory path) . set sourceName path $ defaultInputSettings

-- | A decoded declaration and the pins its files named.
data Loaded a = Loaded
  { value :: !a,
    pins :: ![SchemaPin]
  }
  deriving stock (Eq, Show, Functor)

-- | 'resolveDeclaration', then 'decodeResolved'.
loadDeclaration :: RemoteFetch -> Decoder a -> FilePath -> IO (Either SchemaLoadError (Loaded a))
loadDeclaration fetch decoder path = do
  resolved <- resolveDeclaration fetch path
  pure do
    declaration <- resolved
    value <- decodeResolved decoder declaration
    pure Loaded {value, pins = declaration.pins}

-- | The semantic hash (@sha256:…@) of a resolved expression, as @dhall hash@
-- prints it: of its alpha-beta-normal form. The expression must type-check;
-- 'embeddedHash' and the schema commands check it first.
semanticHash :: Resolved -> Text
semanticHash resolved =
  Import.hashExpressionToCode (Core.denote (Core.alphaNormalize (Core.normalize resolved.expression)))

-- | The semantic hash of an embedded file, from resolving its canonical URL at
-- 'embeddedCommit' with 'refuseNetwork'. These are the hashes
-- @shikigami-local schema pin@ prints and @schema upgrade@ writes, so no hash
-- constant can drift from the bytes.
embeddedHash :: SchemaPath -> IO (Either SchemaLoadError Text)
embeddedHash path = do
  let urlText = renderSchemaUrl embeddedCommit path
  case Parser.exprFromText "(embedded schema)" urlText of
    Left problem -> pure (Left DhallFailure {message = Text.pack (show problem), pins = []})
    Right expression -> do
      resolved <- resolveExpression refuseNetwork "." expression
      pure do
        declaration <- resolved
        case TypeCheck.typeOf declaration.expression of
          Left problem -> Left DhallFailure {message = Text.pack (show problem), pins = declaration.pins}
          Right _ -> Right (semanticHash declaration)
