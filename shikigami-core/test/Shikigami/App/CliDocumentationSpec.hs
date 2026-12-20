-- | The user and operations documents name only commands that exist.
--
-- @shikigami-agent-run@ and @shikigami-run-behavior@ were retired in favour of
-- @shikigami agent run@ and @shikigami agent behavior@
-- (@docs\/plans\/152-package-one-command-on-the-path-and-teach-the-canonical-spellings.md@).
-- A living document that still tells a reader to type one sends them to a
-- command that is not installed. The rule is deliberately narrow: it guards
-- the two removed names and nothing else. A distribution's own executable,
-- such as @kikan-shikigami-agent-run@, is a different program and is allowed.
--
-- Two places may still name them: the "Earlier names" section of
-- @docs\/user\/cli.md@, which maps each earlier spelling to its plane
-- spelling, and @docs\/user\/log.md@, the bundle's change log, which records
-- what was true when each entry was written.
module Shikigami.App.CliDocumentationSpec
  ( tests,
    RetiredMention (..),
    retiredMentions,
  )
where

import Control.Monad (filterM, forM)
import Data.List (isPrefixOf, sort)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.IO qualified as TIO
import Shikigami.PackageArchitectureSpec (repositoryRoot)
import System.Directory (doesDirectoryExist, listDirectory)
import System.FilePath (makeRelative, takeExtension, takeFileName, (</>))
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertFailure, testCase, (@?=))

-- | One line that names a retired executable.
data RetiredMention = RetiredMention
  { file :: !FilePath,
    line :: !Int,
    name :: !Text
  }
  deriving stock (Eq, Show)

retiredNames :: [Text]
retiredNames = ["shikigami-agent-run", "shikigami-run-behavior"]

-- | The mentions of a retired name in one document, given its path relative
-- to the repository root. A name preceded by a letter or a hyphen is part of
-- another executable's name and is not a mention.
retiredMentions :: FilePath -> Text -> [RetiredMention]
retiredMentions path contents =
  [ RetiredMention {file = path, line = number, name = retired}
  | (number, text, earlier) <- zip3 [1 ..] lines' sections,
    not earlier,
    retired <- retiredNames,
    mentions retired text
  ]
  where
    lines' = Text.lines contents
    -- Whether each line sits in the "Earlier names" section of the CLI reference.
    sections
      | path == "docs/user/cli.md" = drop 1 (scanl inEarlierNames False lines')
      | otherwise = map (const False) lines'
    inEarlierNames current text
      | "## " `Text.isPrefixOf` text = text == "## Earlier names"
      | otherwise = current

mentions :: Text -> Text -> Bool
mentions retired text = any standalone (Text.breakOnAll retired text)
  where
    standalone (before, _) = case Text.unsnoc before of
      Nothing -> True
      Just (_, previous) -> not (previous == '-' || isLetter previous)
    isLetter c = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')

-- | Every Markdown file under a directory, recursively.
markdownFiles :: FilePath -> IO [FilePath]
markdownFiles directory = do
  entries <- map (directory </>) . sort <$> listDirectory directory
  directories <- filterM doesDirectoryExist entries
  nested <- concat <$> mapM markdownFiles directories
  pure ([entry | entry <- entries, entry `notElem` directories, takeExtension entry == ".md"] <> nested)

tests :: TestTree
tests =
  testGroup
    "CLI documentation"
    [ testCase "a retired name is found, but not inside another executable's name" do
        map (.line) (retiredMentions "docs/user/x.md" "run shikigami-agent-run --agent x\nrun kikan-shikigami-agent-run\n`shikigami-run-behavior`\n")
          @?= [1, 3],
      testCase "the earlier-names section of the CLI reference may name them" do
        let reference = "## `shikigami agent`\nshikigami-agent-run\n## Earlier names\n| `shikigami-agent-run` |\n## After\nshikigami-run-behavior\n"
        map (.line) (retiredMentions "docs/user/cli.md" reference) @?= [2, 6]
        map (.line) (retiredMentions "docs/user/other.md" reference) @?= [2, 4, 6],
      testCase "no user or operations document names a retired executable" do
        root <- repositoryRoot
        files <- (<>) <$> markdownFiles (root </> "docs/user") <*> markdownFiles (root </> "docs/operations")
        found <- forM ((root </> "README.md") : filter ((/= "log.md") . takeFileName) files) \path -> do
          let relative = makeRelative root path
          retiredMentions (if "./" `isPrefixOf` relative then drop 2 relative else relative) <$> TIO.readFile path
        case concat found of
          [] -> pure ()
          offending ->
            assertFailure
              ( unlines
                  ( "these lines name a retired executable; use `shikigami agent run` or `shikigami agent behavior`:"
                      : [mention.file <> ":" <> show mention.line <> ": " <> Text.unpack mention.name | mention <- offending]
                  )
              )
    ]
