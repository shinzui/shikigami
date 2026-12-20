-- | Repin a declaration's schema imports to the embedded commit, and say
-- whether that changes the declaration's value.
--
-- A schema import is a code import that names a Shikigami schema file: a
-- trust-root URL ("Shikigami.Schema.TrustRoot") at any commit, or a local path
-- (absolute, @~/…@ or relative) ending in @schema/@ and an embedded file's
-- path, such as a checkout's @…/shikigami/schema/Routine.dhall@ or an
-- installed @share/shikigami/schema/Routine.dhall@. Each one not already the
-- canonical import at 'embeddedCommit' is replaced, by its exact source span,
-- with that URL and the file's 'embeddedHash'. Everything outside the spans,
-- comments and formatting included, is kept.
--
-- The value check compares the semantic hash of the whole declaration before
-- and after. A grant digest is a hash of the decoded declaration, so equal
-- values mean every stored grant still applies.
module Shikigami.Schema.Upgrade
  ( SchemaImport (..),
    UpgradePlan (..),
    planUpgrade,
    planUpgradeText,
    resolveUpgraded,
    ValueComparison (..),
    compareValues,
    checkedHash,
  )
where

import Control.Exception (SomeException, try)
import Control.Lens (universeOf)
import Data.Char (isSpace)
import Data.List (isSuffixOf, nub, sortOn)
import Data.Map.Strict qualified as Map
import Data.Maybe (mapMaybe)
import Data.Ord (Down (..))
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.IO qualified as Text.IO
import Data.Void (Void)
import Dhall.Core (Directory (..), Expr (..), File (..), FilePrefix (..), Import (..), ImportHashed (..), ImportMode (..), ImportType (..))
import Dhall.Core qualified as Core
import Dhall.Diff qualified as Diff
import Dhall.Parser qualified as Parser
import Dhall.Pretty qualified as Pretty
import Dhall.Src (Src (..))
import Dhall.TypeCheck qualified as TypeCheck
import Prettyprinter qualified
import Prettyprinter.Render.Text qualified as Prettyprinter.Text
import Shikigami.Schema.Embedded (embeddedCommit, embeddedFiles)
import Shikigami.Schema.Load
import Shikigami.Schema.TrustRoot
import Text.Megaparsec qualified as Megaparsec

-- | One schema import to rewrite.
data SchemaImport = SchemaImport
  { -- | The 1-based line where the import starts.
    line :: !Int,
    -- | The schema file it names.
    path :: !SchemaPath,
    -- | Its source text, without trailing whitespace.
    current :: !Text,
    -- | The canonical import that replaces it.
    canonical :: !Text
  }
  deriving stock (Eq, Show)

-- | A file's rewrite. 'imports' is empty when the file is already current.
data UpgradePlan = UpgradePlan
  { file :: !FilePath,
    imports :: ![SchemaImport],
    original :: !Text,
    upgraded :: !Text
  }
  deriving stock (Eq, Show)

-- | Read and plan one file.
planUpgrade :: FilePath -> IO (Either Text UpgradePlan)
planUpgrade path =
  try @SomeException (Text.IO.readFile path) >>= \case
    Left problem -> pure (Left (Text.pack (show problem)))
    Right text -> planUpgradeText path text

-- | Plan the rewrite of a file's text. The result parses again, or this
-- refuses.
planUpgradeText :: FilePath -> Text -> IO (Either Text UpgradePlan)
planUpgradeText path text = case Parser.exprFromText path text of
  Left problem -> pure (Left (Text.pack (show problem)))
  Right expression -> do
    let candidates = mapMaybe (\(source, imp) -> (source,imp,) <$> schemaImportPath imp) (importsWithSpans expression)
    hashes <- traverse (\schemaPath -> (schemaPath,) <$> embeddedHash schemaPath) (nub [schemaPath | (_, _, schemaPath) <- candidates])
    case [renderSchemaLoadError problem | (_, Left problem) <- hashes] of
      problem : _ -> pure (Left problem)
      [] -> do
        let hashOf schemaPath = maybe "" id (lookup schemaPath [(p, h) | (p, Right h) <- hashes])
            rewrites =
              [ (source, SchemaImport {line = Megaparsec.unPos (Megaparsec.sourceLine source.srcStart), path = schemaPath, current, canonical})
              | (source, imp, schemaPath) <- candidates,
                not (isCanonical imp schemaPath (hashOf schemaPath)),
                let current = Text.dropWhileEnd isSpace source.srcText
                    canonical = canonicalImport current (renderSchemaUrl embeddedCommit schemaPath) (hashOf schemaPath)
              ]
            edits =
              [ ((offsetOf source.srcStart, offsetOf source.srcEnd), rewrite.canonical <> Text.takeWhileEnd isSpace source.srcText)
              | (source, rewrite) <- rewrites
              ]
            upgraded = applyEdits text edits
        pure case Parser.exprFromText path upgraded of
          Left problem -> Left ("the rewrite does not parse: " <> Text.pack (show problem))
          Right _ -> Right UpgradePlan {file = path, imports = snd <$> rewrites, original = text, upgraded}
  where
    -- Megaparsec counts a character as one column (tabs aside, which Dhall
    -- source does not use in imports).
    offsetOf position =
      let lineIndex = Megaparsec.unPos (Megaparsec.sourceLine position) - 1
          columnIndex = Megaparsec.unPos (Megaparsec.sourceColumn position) - 1
       in sum (map ((+ 1) . Text.length) (take lineIndex (Text.splitOn "\n" text))) + columnIndex

-- | Replace half-open character ranges, last first. The spans of distinct
-- imports never overlap.
applyEdits :: Text -> [((Int, Int), Text)] -> Text
applyEdits text edits = foldl' apply text (sortOn (Down . fst . fst) edits)
  where
    apply current ((start, end), replacement) = Text.take start current <> replacement <> Text.drop end current

-- | The new import text. The whitespace between an import's location and its
-- hash is kept, so a hash on its own line stays there.
canonicalImport :: Text -> Text -> Text -> Text
canonicalImport current url hash =
  let (_, afterLocation) = Text.break isSpace current
      separator = case Text.breakOn "sha256:" afterLocation of
        (spaces, rest) | not (Text.null rest), Text.all isSpace spaces, not (Text.null spaces) -> spaces
        _ -> " "
   in url <> separator <> hash

-- | Every import with the source span of the note directly around it, at
-- any depth.
importsWithSpans :: Expr Src Import -> [(Src, Import)]
importsWithSpans expression = [(source, imp) | Note source (Embed imp) <- universeOf Core.subExpressions expression]

-- | The schema file a code import names, if it names one.
schemaImportPath :: Import -> Maybe SchemaPath
schemaImportPath Import {importHashed = ImportHashed {importType}, importMode = Code} = case importType of
  Remote url -> (.path) <$> parseSchemaUrl url
  Local prefix File {directory = Directory {components}, file}
    | prefix `elem` [Absolute, Home, Here, Parent] ->
        let segments = reverse components <> [file]
         in case [schemaPath | schemaPath <- Map.keys embeddedFiles, ("schema" : splitPath schemaPath) `isSuffixOf` segments] of
              schemaPath : _ -> Just schemaPath
              [] -> Nothing
  _ -> Nothing
  where
    splitPath schemaPath = Text.splitOn "/" (schemaPathText schemaPath)
schemaImportPath _ = Nothing

isCanonical :: Import -> SchemaPath -> Text -> Bool
isCanonical Import {importHashed = ImportHashed {importType = Remote url, hash = Just digest}} schemaPath expected =
  parseSchemaUrl url == Just SchemaUrl {commit = embeddedCommit, path = schemaPath}
    && "sha256:" <> Text.pack (show digest) == expected
isCanonical _ _ _ = False

-- | Resolve the rewritten text as if it were the file: relative imports start
-- in the file's directory.
resolveUpgraded :: RemoteFetch -> UpgradePlan -> IO (Either SchemaLoadError Resolved)
resolveUpgraded fetch plan = case Parser.exprFromText plan.file plan.upgraded of
  Left problem -> pure (Left DhallFailure {message = Text.pack (show problem), pins = []})
  Right expression -> resolveExpression fetch plan.file expression

-- | The semantic hash of a resolved declaration that type-checks.
checkedHash :: Resolved -> Either SchemaLoadError Text
checkedHash resolved = case TypeCheck.typeOf resolved.expression of
  Left problem -> Left DhallFailure {message = Text.pack (show problem), pins = resolved.pins}
  Right _ -> Right (semanticHash resolved)

data ValueComparison
  = ValueUnchanged
  | -- | The first lines of a structural diff of the two normal forms.
    ValueChanged !Text
  | -- | The value before could not be computed, for example because an
    -- absolute import no longer exists. The text is the load error.
    ValueBeforeUnloadable !Text
  deriving stock (Eq, Show)

-- | Compare the value before a rewrite with the value after it.
compareValues :: Either SchemaLoadError Resolved -> Resolved -> Either SchemaLoadError ValueComparison
compareValues before after = do
  afterHash <- checkedHash after
  pure case before >>= checkedHash of
    Left problem -> ValueBeforeUnloadable (renderSchemaLoadError problem)
    Right beforeHash
      | beforeHash == afterHash -> ValueUnchanged
      | Right old <- before -> ValueChanged (diffText old after)
      | otherwise -> ValueChanged ""
  where
    diffText old new =
      let normal resolved = Core.alphaNormalize (Core.normalize (Core.denote resolved.expression)) :: Expr () Void
          rendered = Prettyprinter.Text.renderStrict (Pretty.layout (Prettyprinter.unAnnotate (Diff.doc (Diff.diffNormalized (normal old) (normal new)))))
       in Text.unlines (take 20 (Text.lines rendered))
