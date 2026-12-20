-- | The URL grammar of the published Shikigami schema, the "trust root": the
-- public repository @shinzui/shikigami-schema@ as GitHub serves its raw
-- files, @https://raw.githubusercontent.com/shinzui/shikigami-schema/<commit>/<path>@.
--
-- A declaration outside this repository imports a schema file by that URL.
-- Every Shikigami binary answers such an import from the schema it embeds,
-- whatever commit the URL names ("Shikigami.Schema.Load"), so the commit is
-- a label: tools outside Shikigami fetch it and check its hash as usual.
-- The plan is @docs/plans/147-publish-the-dhall-schemas-as-a-pinned-shikigami-schema-repository.md@.
module Shikigami.Schema.TrustRoot
  ( -- * Commits
    SchemaCommit,
    mkSchemaCommit,
    schemaCommitText,

    -- * Paths
    SchemaPath,
    mkSchemaPath,
    schemaPathText,

    -- * URLs
    SchemaUrl (..),
    parseSchemaUrl,
    renderSchemaUrl,
    schemaUrlText,
    schemaHost,
    schemaOwner,
    schemaRepository,
  )
where

import Data.Char (isAsciiLower, isDigit)
import Data.List (isSuffixOf)
import Data.Text (Text)
import Data.Text qualified as Text
import Dhall.Core (Directory (..), File (..), Scheme (..), URL (..))
import Language.Haskell.TH.Syntax (Lift)

-- | A 40-character lowercase hexadecimal Git commit of shikigami-schema.
newtype SchemaCommit = SchemaCommit Text
  deriving stock (Eq, Ord, Show, Lift)

mkSchemaCommit :: Text -> Either Text SchemaCommit
mkSchemaCommit commit
  | Text.length commit == 40 && Text.all hex commit = Right (SchemaCommit commit)
  | otherwise = Left ("not a 40-character lowercase hexadecimal commit: " <> commit)
  where
    hex c = isDigit c || (isAsciiLower c && c <= 'f')

schemaCommitText :: SchemaCommit -> Text
schemaCommitText (SchemaCommit commit) = commit

-- | A schema file's path within the repository, such as @Agent.dhall@ or
-- @outputs/Local.dhall@: relative, @/@-separated, no empty, @.@ or @..@
-- segment, ending in @.dhall@.
newtype SchemaPath = SchemaPath FilePath
  deriving stock (Eq, Ord, Show)

mkSchemaPath :: FilePath -> Either Text SchemaPath
mkSchemaPath path
  | null segments = invalid
  | any (`elem` ["", ".", ".."]) segments = invalid
  | '\\' `elem` path = invalid
  | not (".dhall" `isSuffixOf` path) || last segments == ".dhall" = invalid
  | otherwise = Right (SchemaPath path)
  where
    segments = splitOn path
    invalid = Left ("not a schema file path: " <> Text.pack path)
    splitOn s = case break (== '/') s of
      (segment, []) -> [segment]
      (segment, _ : rest) -> segment : splitOn rest

schemaPathText :: SchemaPath -> Text
schemaPathText (SchemaPath path) = Text.pack path

-- | A file of shikigami-schema at a commit.
data SchemaUrl = SchemaUrl
  { commit :: !SchemaCommit,
    path :: !SchemaPath
  }
  deriving stock (Eq, Ord, Show)

schemaHost, schemaOwner, schemaRepository :: Text
schemaHost = "raw.githubusercontent.com"
schemaOwner = "shinzui"
schemaRepository = "shikigami-schema"

-- | Recognize a trust-root URL: HTTPS, the raw host, owner and repository
-- above, a well-formed commit and a schema file path, with no query and no
-- @using@ headers. Anything else is 'Nothing', and Dhall resolves it as
-- usual.
parseSchemaUrl :: URL -> Maybe SchemaUrl
parseSchemaUrl URL {scheme, authority, path = File {directory = Directory {components}, file}, query, headers} = do
  case (scheme, query, headers) of
    (HTTPS, Nothing, Nothing) | authority == schemaHost -> Just ()
    _ -> Nothing
  -- Dhall stores directory components innermost first.
  owner : repository : commitText : rest <- Just (reverse components)
  if owner == schemaOwner && repository == schemaRepository then Just () else Nothing
  commit <- either (const Nothing) Just (mkSchemaCommit commitText)
  schemaPath <- either (const Nothing) Just (mkSchemaPath (Text.unpack (Text.intercalate "/" (rest <> [file]))))
  pure SchemaUrl {commit, path = schemaPath}

-- | The canonical HTTPS URL of a schema file at a commit.
renderSchemaUrl :: SchemaCommit -> SchemaPath -> Text
renderSchemaUrl commit path =
  "https://"
    <> schemaHost
    <> "/"
    <> schemaOwner
    <> "/"
    <> schemaRepository
    <> "/"
    <> schemaCommitText commit
    <> "/"
    <> schemaPathText path

schemaUrlText :: SchemaUrl -> Text
schemaUrlText SchemaUrl {commit, path} = renderSchemaUrl commit path
