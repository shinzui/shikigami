-- | The three completion scripts ("Shikigami.App.Cli.Completions").
module Shikigami.App.Cli.CompletionsSpec (tests) where

import Data.Text qualified as Text
import Shikigami.App.Cli (mkProgramName, shikigamiProgramName)
import Shikigami.App.Cli.Completions
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "Completions"
    [ testCase "each script names the program and asks it through the protocol" $
        mapM_
          ( \shell -> do
              let script = completionScript shikigamiProgramName shell
              assertBool (show shell) ("shikigami" `Text.isInfixOf` script)
              assertBool (show shell) ("--bash-completion-index" `Text.isInfixOf` script)
              assertBool (show shell) ("--bash-completion-word" `Text.isInfixOf` script)
          )
          [minBound .. maxBound],
      testCase "zsh and fish ask for descriptions; bash does not" do
        assertBool "zsh" ("--bash-completion-enriched" `Text.isInfixOf` completionScript shikigamiProgramName Zsh)
        assertBool "fish" ("--bash-completion-enriched" `Text.isInfixOf` completionScript shikigamiProgramName Fish)
        assertBool "bash" (not ("--bash-completion-enriched" `Text.isInfixOf` completionScript shikigamiProgramName Bash)),
      testCase "a distribution's name gives function names without a hyphen" do
        let kikan = either (error . Text.unpack) id (mkProgramName "kikan-shikigami")
            bash = completionScript kikan Bash
        assertBool (Text.unpack bash) ("_kikan_shikigami_completions()" `Text.isInfixOf` bash)
        assertBool (Text.unpack bash) ("complete -o filenames -F _kikan_shikigami_completions kikan-shikigami" `Text.isInfixOf` bash)
        assertBool "zsh" ("_kikan_shikigami()" `Text.isInfixOf` completionScript kikan Zsh)
        assertBool "fish" ("function __kikan_shikigami_complete" `Text.isInfixOf` completionScript kikan Fish),
      testCase "only the program's first word is used" do
        let plane = either (error . Text.unpack) id (mkProgramName "shikigami admin")
        completionScript plane Bash @?= completionScript shikigamiProgramName Bash,
      testCase "the three shells parse by name" do
        mapM (parseShell . shellName) [minBound .. maxBound] @?= Right [Bash, Zsh, Fish]
        assertBool "tcsh" (either (const True) (const False) (parseShell "tcsh"))
    ]
