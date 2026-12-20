-- | @shikigami-local schema@: which shikigami-schema this binary embeds, and
-- repinning a declaration to it (plan 147).
--
-- @schema pin@ prints the embedded commit and a ready-to-paste import for
-- every schema file. @schema upgrade FILE…@ rewrites each file's schema
-- imports to the embedded commit and reports whether the declaration's value
-- changed, which is what decides whether a stored grant still applies.
module Shikigami.Agent.Command.Schema
  ( SchemaCommand (..),
    runSchema,
    pinnedImportLines,
    UpgradeOutcome (..),
    upgradeFiles,
    schemaNotices,
    declarationSchemaFiles,
  )
where

import Control.Exception (SomeException, try)
import Control.Monad (forM, forM_, unless, when)
import Data.Aeson ((.=))
import Data.Aeson qualified as Aeson
import Data.ByteString.Lazy.Char8 qualified as LazyChar8
import Data.List (nub)
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.IO qualified as TextIO
import Shikigami.Agent.Decl (AgentDecl (..), Behavior (..))
import Shikigami.App.Config (AppConfig (..))
import Shikigami.Capability.Declared.Catalog (defaultToolCatalogPath)
import Shikigami.Schema.Embedded (embeddedCommit, embeddedFiles)
import Shikigami.Schema.Load (RemoteFetch, Resolved (..), SchemaPinWarning, dhallFetch, embeddedHash, renderSchemaLoadError, resolveDeclaration, schemaPinWarnings)
import Shikigami.Schema.TrustRoot (SchemaPath, renderSchemaUrl, schemaCommitText, schemaPathText)
import Shikigami.Schema.Upgrade
import Shikigami.Trust.LocalOperator.Approvals (defaultApprovalsPath)
import System.Directory (doesFileExist)
import System.Environment (getProgName)
import System.Exit (exitFailure)
import System.IO (hPutStrLn, stderr)

data SchemaCommand
  = SchemaPin {json :: !Bool}
  | SchemaUpgrade {files :: ![FilePath], apply :: !Bool}

runSchema :: SchemaCommand -> AppConfig -> IO ()
runSchema command _config = case command of
  SchemaPin {json} -> do
    files <- embeddedImports
    if json
      then
        LazyChar8.putStrLn . Aeson.encode $
          Aeson.object
            [ "commit" .= schemaCommitText embeddedCommit,
              "files" .= [Aeson.object ["path" .= schemaPathText path, "url" .= renderSchemaUrl embeddedCommit path, "hash" .= hash] | (path, hash) <- files]
            ]
      else do
        TextIO.putStrLn ("shikigami-schema " <> schemaCommitText embeddedCommit <> " (embedded in this binary)")
        forM_ files \(path, hash) -> TextIO.putStr ("\n" <> pinnedImportLines (bindingName path) path hash)
  SchemaUpgrade {files, apply} -> do
    outcomes <- upgradeFiles dhallFetch apply files
    forM_ outcomes (TextIO.putStr . renderOutcome)
    unless (apply || not (any rewrites outcomes)) (TextIO.putStrLn "dry run: nothing written (pass --apply)")
    when (any failed outcomes) exitFailure

-- | Every embedded file with its semantic hash.
embeddedImports :: IO [(SchemaPath, Text)]
embeddedImports =
  forM (Map.keys embeddedFiles) \path ->
    embeddedHash path >>= \case
      Right hash -> pure (path, hash)
      Left problem -> die ("cannot hash the embedded " <> schemaPathText path <> ": " <> renderSchemaLoadError problem)

-- | @let X =@, the URL and the hash, laid out as @dhall format@ lays them out.
pinnedImportLines :: Text -> SchemaPath -> Text -> Text
pinnedImportLines binding path hash =
  Text.unlines
    [ "let " <> binding <> " =",
      "      " <> renderSchemaUrl embeddedCommit path,
      "        " <> hash
    ]

bindingName :: SchemaPath -> Text
bindingName path = case schemaPathText path of
  "Agent.dhall" -> "A"
  "LocalOperator.dhall" -> "L"
  "Playbook.dhall" -> "P"
  "Routine.dhall" -> "R"
  "Tools.dhall" -> "T"
  "outputs/Local.dhall" -> "LocalReport"
  other -> Text.takeWhile (/= '.') (Text.takeWhileEnd (/= '/') other)

-- | What happened to one file.
data UpgradeOutcome
  = -- | No import to rewrite.
    AlreadyCurrent !FilePath
  | -- | Its imports are (or, in a dry run, would be) rewritten.
    Upgraded !UpgradePlan !ValueComparison
  | -- | It does not parse, or would not load after the rewrite; left as it was.
    Refused !FilePath !Text
  deriving stock (Eq, Show)

rewrites :: UpgradeOutcome -> Bool
rewrites = \case
  Upgraded {} -> True
  _ -> False

failed :: UpgradeOutcome -> Bool
failed = \case
  Refused {} -> True
  _ -> False

-- | Plan every file and compute every "before" value first, then write, so a
-- rewritten fragment cannot change the "before" value of a file that
-- imports it. A file whose rewrite would not load is not written. After the
-- writes, each written file's value is computed again from disk.
upgradeFiles :: RemoteFetch -> Bool -> [FilePath] -> IO [UpgradeOutcome]
upgradeFiles fetch apply files = do
  planned <- forM files \file -> do
    plan <- planUpgrade file
    before <- resolveDeclaration fetch file
    pure (file, plan, before)
  checked <- forM planned \(file, plan, before) -> case plan of
    Left problem -> pure (Left (Refused file ("does not parse: " <> firstLine problem)))
    Right UpgradePlan {imports = []} -> pure (Left (AlreadyCurrent file))
    Right upgrade ->
      resolveUpgraded fetch upgrade >>= \case
        Left problem -> pure (Left (Refused file ("would not load after the rewrite: " <> firstLine (renderSchemaLoadError problem))))
        Right after -> pure (Right (upgrade, before, after))
  written <-
    if apply
      then forM checked \case
        Right (upgrade, before, _) ->
          try @SomeException (TextIO.writeFile upgrade.file upgrade.upgraded) >>= \case
            Left problem -> pure (Left (Refused upgrade.file ("cannot write: " <> Text.pack (show problem))))
            Right () -> pure (Right (upgrade, before))
        Left outcome -> pure (Left outcome)
      else pure [(\(upgrade, before, _) -> (upgrade, before)) <$> entry | entry <- checked]
  forM (zip written checked) \case
    (Left outcome, _) -> pure outcome
    (Right (upgrade, before), Right (_, _, inMemory)) -> do
      after <-
        if apply
          then resolveDeclaration fetch upgrade.file
          else pure (Right inMemory)
      pure case after >>= compareValues before of
        Left problem -> Refused upgrade.file ("does not load after the rewrite: " <> firstLine (renderSchemaLoadError problem))
        Right comparison -> Upgraded upgrade comparison
    (Right (upgrade, _), Left _) -> pure (Refused upgrade.file "internal: plan and check disagree")

renderOutcome :: UpgradeOutcome -> Text
renderOutcome = \case
  AlreadyCurrent file -> Text.pack file <> "\n  already current\n"
  Refused file reason -> Text.pack file <> "\n  left unchanged: " <> reason <> "\n"
  Upgraded plan comparison ->
    Text.unlines $
      [Text.pack plan.file]
        <> concat
          [ ["  line " <> Text.pack (show schemaImport.line) <> ": " <> oneLine schemaImport.current, "       -> " <> oneLine schemaImport.canonical]
          | schemaImport <- plan.imports
          ]
        <> case comparison of
          ValueUnchanged -> ["  value unchanged: stored grants still apply"]
          ValueChanged diff -> "  value changes: a stored grant for this declaration will ask again" : (("    " <>) <$> Text.lines diff)
          ValueBeforeUnloadable reason -> ["  value before: not loadable (" <> firstLine reason <> ")"]

oneLine :: Text -> Text
oneLine = Text.unwords . Text.words

-- | One line of a Dhall error: its @Error:@ line when it has one (Dhall
-- prefixes the import stack), without terminal colour codes.
firstLine :: Text -> Text
firstLine message =
  case filter (not . Text.null) (Text.strip . stripAnsi <$> Text.lines message) of
    [] -> message
    nonEmpty@(first : _) -> case filter ("Error:" `Text.isPrefixOf`) nonEmpty of
      errorLine : _ -> errorLine
      [] -> first
  where
    stripAnsi text = case Text.breakOn "\ESC[" text of
      (before, rest)
        | Text.null rest -> before
        | otherwise -> before <> stripAnsi (Text.drop 1 (Text.dropWhile (/= 'm') rest))

-- | The notice for every file that names another shikigami-schema commit
-- than the embedded one, from resolving each existing file (and its local
-- fragments) without decoding it. A file that does not resolve contributes
-- nothing: its load reports the failure.
schemaNotices :: [FilePath] -> IO [SchemaPinWarning]
schemaNotices files = do
  pins <- forM (nub files) \file -> do
    exists <- doesFileExist file
    if not exists
      then pure []
      else either (const []) (.pins) <$> resolveDeclaration dhallFetch file
  pure (nub (schemaPinWarnings (concat pins)))

-- | The files a run of a declaration loads besides the declaration itself:
-- its playbook bundle, the approvals file and the tools file.
declarationSchemaFiles :: AppConfig -> AgentDecl -> IO [FilePath]
declarationSchemaFiles config decl = do
  approvals <- maybe defaultApprovalsPath pure config.localOperatorApprovalsFile
  tools <- defaultToolCatalogPath
  let bundle = case decl.behavior of
        Playbook {bundle = path} -> [Text.unpack path]
        _ -> []
  pure (bundle <> [approvals, tools])

die :: Text -> IO a
die message = getProgName >>= \program -> hPutStrLn stderr (program <> ": " <> Text.unpack message) >> exitFailure
