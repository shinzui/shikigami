-- | A command line against the @--help@ text it had when pinned.
--
-- Scripts and muscle memory depend on option and subcommand names, so a name
-- that disappears is breaking. Any other difference in the text, such as a
-- reworded description or a new option, is a change to review and re-pin.
module ApiBaseline.Check.CliHelp
  ( cliHelpFindings,
    helpVocabulary,
    goldenName,
  )
where

import ApiBaseline.Types (Finding (..), Severity (..))
import Data.Char (isAlphaNum, isLower)
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text

-- | The findings for one verb: its pinned help text, if any, and its current text.
cliHelpFindings :: Text -> [Text] -> Maybe Text -> Text -> [Finding]
cliHelpFindings executable verb pinned current = case pinned of
  Nothing -> [Finding Changed (command <> " --help has no pinned text")]
  Just golden
    | golden == current -> []
    | not (Set.null removed) ->
        [Finding Breaking (command <> " no longer offers: " <> Text.intercalate ", " (Set.toAscList removed))]
    | otherwise -> [Finding Changed (command <> " --help text changed; every pinned option and command is still offered")]
    where
      removed = helpVocabulary golden `Set.difference` helpVocabulary current
  where
    command = Text.unwords (executable : verb)

-- | The names a help text offers: its long and short options, and the
-- subcommands listed in any section, whatever its heading.
helpVocabulary :: Text -> Set Text
helpVocabulary text = Set.fromList (options <> commands)
  where
    options =
      [ option
      | word <- Text.words (Text.map separator text),
        Just option <- [optionName word]
      ]
    separator character = if character `elem` (",|[]()=" :: String) then ' ' else character
    optionName word
      | Just name <- Text.stripPrefix "--" word, valid name = Just ("--" <> Text.takeWhile nameCharacter name)
      | Just name <- Text.stripPrefix "-" word, Text.length name == 1, Text.all isAlphaNum name = Just word
      | otherwise = Nothing
    valid name = not (Text.null name) && nameCharacter (Text.head name) && Text.head name /= '-'
    nameCharacter character = isAlphaNum character || character == '-'
    commands =
      [ command
      | body <- sections (Text.lines text),
        line <- body,
        Just rest <- [Text.stripPrefix "  " line],
        command : _ <- [Text.words rest],
        not (" " `Text.isPrefixOf` rest),
        Just (first, _) <- [Text.uncons command],
        isLower first
      ]

-- | The bodies of a help text's sections. A section starts at a heading, a
-- non-empty line with no leading space other than the usage line, and runs to
-- the next blank line. optparse-applicative lists commands under
-- "Available commands" or under a group heading such as "Routine agents"; an
-- option section contributes nothing because its entries start with @-@ or
-- are upper-case argument names, and the program description follows a blank
-- line with no heading.
sections :: [Text] -> [[Text]]
sections lines' = case dropWhile (not . heading) lines' of
  [] -> []
  _ : rest -> let (body, after) = break (Text.null . Text.strip) rest in body : sections after
  where
    heading line =
      not (Text.null (Text.strip line))
        && not (" " `Text.isPrefixOf` line)
        && not ("Usage:" `Text.isPrefixOf` line)

-- | The golden file of a verb: @shikigami@, @shikigami runs show@ and so on.
goldenName :: Text -> [Text] -> FilePath
goldenName executable verb = Text.unpack (Text.intercalate "." (executable : verb)) <> ".txt"
