-- | The shell scripts that enable Tab completion for a Shikigami front door.
--
-- Each script is static: on every Tab press it asks the program itself what
-- to offer, through optparse-applicative's completion protocol
-- (@--bash-completion-index@, @--bash-completion-word@). So one script covers
-- every plane, and nothing is regenerated when a command is added
-- (docs/adr/0146). The pattern is
-- mori://shinzui/haskell-jitsurei/docs/cli-shell-completions.
module Shikigami.App.Cli.Completions
  ( Shell (..),
    parseShell,
    shellName,
    completionScript,
  )
where

import Data.Char (isAsciiLower, isAsciiUpper, isDigit)
import Data.Text (Text)
import Data.Text qualified as Text
import Shikigami.App.Cli (ProgramName, programNameText)

data Shell = Bash | Zsh | Fish
  deriving stock (Eq, Show, Bounded, Enum)

parseShell :: Text -> Either Text Shell
parseShell = \case
  "bash" -> Right Bash
  "zsh" -> Right Zsh
  "fish" -> Right Fish
  other -> Left ("not a supported shell: " <> other <> "; use bash, zsh or fish")

shellName :: Shell -> Text
shellName = \case
  Bash -> "bash"
  Zsh -> "zsh"
  Fish -> "fish"

-- | The script for the program's first word. Bash shows no descriptions and
-- uses the plain protocol; zsh and fish use the enriched one and split each
-- line at its tab.
completionScript :: ProgramName -> Shell -> Text
completionScript name shell = Text.replace "@PROGRAM@" program (Text.replace "@FUNCTION@" function template)
  where
    program = Text.takeWhile (/= ' ') (programNameText name)
    -- A shell function name may not contain a hyphen in every shell.
    function = Text.map (\character -> if isAsciiLower character || isAsciiUpper character || isDigit character then character else '_') program
    template = case shell of
      Bash -> bashTemplate
      Zsh -> zshTemplate
      Fish -> fishTemplate

bashTemplate :: Text
bashTemplate =
  Text.unlines
    [ "_@FUNCTION@_completions() {",
      "    local CMDLINE",
      "    local IFS=$'\\n'",
      "    CMDLINE=(--bash-completion-index $COMP_CWORD)",
      "",
      "    for arg in ${COMP_WORDS[@]}; do",
      "        CMDLINE=(${CMDLINE[@]} --bash-completion-word \"$arg\")",
      "    done",
      "",
      "    COMPREPLY=( $(@PROGRAM@ \"${CMDLINE[@]}\" 2>/dev/null) )",
      "}",
      "",
      "complete -o filenames -F _@FUNCTION@_completions @PROGRAM@"
    ]

zshTemplate :: Text
zshTemplate =
  Text.unlines
    [ "#compdef @PROGRAM@",
      "",
      "_@FUNCTION@() {",
      "    local -a completions",
      "    local CMDLINE",
      "    local IFS=$'\\n'",
      "",
      "    CMDLINE=(--bash-completion-enriched --bash-completion-index $((CURRENT - 1)))",
      "",
      "    for arg in ${words[@]}; do",
      "        CMDLINE=(${CMDLINE[@]} --bash-completion-word \"$arg\")",
      "    done",
      "",
      "    local line",
      "    for line in $(@PROGRAM@ \"${CMDLINE[@]}\" 2>/dev/null); do",
      "        local word=${line%%$'\\t'*}",
      "        local desc=${line#*$'\\t'}",
      "        if [[ \"$word\" != \"$desc\" ]]; then",
      "            completions+=(\"${word//:/\\\\:}:${desc}\")",
      "        else",
      "            completions+=(\"$word\")",
      "        fi",
      "    done",
      "",
      "    if [[ ${#completions[@]} -gt 0 ]]; then",
      "        _describe '@PROGRAM@' completions",
      "    fi",
      "}",
      "",
      "# Autoloaded from fpath, this file is the completion function; sourced,",
      "# it registers the function instead.",
      "if [[ \"$funcstack[1]\" == \"_@FUNCTION@\" ]]; then",
      "    _@FUNCTION@ \"$@\"",
      "else",
      "    compdef _@FUNCTION@ @PROGRAM@",
      "fi"
    ]

fishTemplate :: Text
fishTemplate =
  Text.unlines
    [ "complete -c @PROGRAM@ -f",
      "",
      "function __@FUNCTION@_complete",
      "    set -l tokens (commandline -cop)",
      "    set -l current (commandline -ct)",
      "    set -l index (count $tokens)",
      "",
      "    set -l args --bash-completion-enriched --bash-completion-index $index",
      "    for token in $tokens",
      "        set args $args --bash-completion-word $token",
      "    end",
      "    set args $args --bash-completion-word \"$current\"",
      "",
      "    for line in (@PROGRAM@ $args 2>/dev/null)",
      "        set -l parts (string split \\t -- $line)",
      "        if test (count $parts) -ge 2",
      "            printf '%s\\t%s\\n' $parts[1] $parts[2]",
      "        else",
      "            echo $line",
      "        end",
      "    end",
      "end",
      "",
      "complete -c @PROGRAM@ -a '(__@FUNCTION@_complete)'"
    ]
