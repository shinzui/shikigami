-- | The invoked-name contract and the sibling lookup rule
-- ("Shikigami.App.Cli").
module Shikigami.App.CliSpec (tests) where

import Control.Exception (bracket)
import Data.Either (isLeft, isRight)
import Data.List (isPrefixOf)
import Data.Text qualified as Text
import Options.Applicative (ParserResult (..), argument, execParserPure, info, metavar, prefs, renderFailure, str)
import Shikigami.App.Cli
import System.Directory (createDirectoryIfMissing, getTemporaryDirectory, removePathForcibly)
import System.FilePath ((</>))
import System.Posix.Files (setFileMode)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "Cli"
    [ testCase "a program name is one to four plain words of at most 64 characters" do
        assertBool "two words" (isRight (mkProgramName "shikigami admin"))
        assertBool "a distribution" (isRight (mkProgramName "kikan-shikigami-agent-run"))
        assertBool "empty" (isLeft (mkProgramName ""))
        assertBool "control character" (isLeft (mkProgramName "shikigami\tadmin"))
        assertBool "five words" (isLeft (mkProgramName "a b c d e"))
        assertBool "sixty-five characters" (isLeft (mkProgramName (Text.replicate 65 "a")))
        assertBool "a doubled space" (isLeft (mkProgramName "shikigami  admin"))
        assertBool "upper case" (isLeft (mkProgramName "Shikigami")),
      testCase "a route's words extend the name" do
        fmap programNameText (extendProgramName shikigamiProgramName ["admin"]) @?= Just "shikigami admin"
        extendProgramName shikigamiProgramName ["a", "b", "c", "d"] @?= Nothing,
      testCase "a failing parse renders usage under the supplied name" do
        let parser = info (argument str (metavar "ID")) mempty
        case execParserPure (prefs mempty) parser [] of
          Failure failure -> do
            let (message, _) = renderFailure failure (programNameString (named "shikigami admin"))
            assertBool message ("Usage: shikigami admin ID" `Text.isInfixOf` Text.pack message)
          _ -> assertFailure "an empty argument list parsed",
      testCase "an executable name has no directory part" do
        assertBool "plain" (isRight (mkExecutableName "shikigami-admin"))
        assertBool "a path" (isLeft (mkExecutableName "bin/shikigami"))
        assertBool "dot dot" (isLeft (mkExecutableName ".."))
        assertBool "empty" (isLeft (mkExecutableName "")),
      testCase "a sibling is found in each of the five places, in order" $ withTree "order" \root -> do
        let self = root </> "prefix" </> "bin" </> "shikigami"
            libexec = root </> "libexec-variable"
            besideLibexec = root </> "prefix" </> "libexec" </> "shikigami"
            beside = root </> "prefix" </> "bin"
            onPath = root </> "path"
            explicit = root </> "explicit" </> "tool"
            locator variables = Locator {lookupVariable = \name -> pure (lookup name variables), self, searchPath = [root </> "empty", onPath]}
            everything = [("TOOL_PATH", explicit), (libexecVariable, libexec)]
            find variables = locateExecutableWith (locator variables) (Just "TOOL_PATH") tool
        mapM_ (\directory -> createDirectoryIfMissing True directory) [libexec, besideLibexec, beside, onPath, root </> "explicit"]
        mapM_ executableFile [libexec </> "tool", besideLibexec </> "tool", beside </> "tool", onPath </> "tool", explicit]
        (fmap (.source) <$> find everything) >>= (@?= Right (FromVariable "TOOL_PATH"))
        (fmap (.path) <$> find everything) >>= (@?= Right explicit)
        (fmap (.source) <$> find (drop 1 everything)) >>= (@?= Right FromLibexecVariable)
        removePathForcibly (libexec </> "tool")
        (fmap (.source) <$> find (drop 1 everything)) >>= (@?= Right FromLibexecBeside)
        removePathForcibly (besideLibexec </> "tool")
        (fmap (.source) <$> find []) >>= (@?= Right FromBeside)
        removePathForcibly (beside </> "tool")
        (fmap (.path) <$> find []) >>= (@?= Right (onPath </> "tool")),
      testCase "a file without the execute bit is not a sibling, and a miss names every place searched" $ withTree "miss" \root -> do
        let self = root </> "bin" </> "shikigami"
            locator = Locator {lookupVariable = \name -> pure (lookup name [(libexecVariable, root </> "libexec")]), self, searchPath = [root </> "path"]}
        createDirectoryIfMissing True (root </> "path")
        writeFile (root </> "path" </> "tool") "#!/bin/sh\n"
        found <- locateExecutableWith locator Nothing tool
        case found of
          Right located -> assertFailure ("found " <> show located)
          Left missing ->
            missing.searched
              @?= [ root </> "libexec" </> "tool",
                    root </> "bin" </> ".." </> "libexec" </> "shikigami" </> "tool",
                    root </> "bin" </> "tool",
                    root </> "path" </> "tool"
                  ],
      testCase "a detected terminal width is held between 80 columns and the maximum" do
        map clampColumns [0, 40, 79, 80, 100, 120, 121, 300] @?= [80, 80, 80, 80, 100, 120, 120, 120]
        maxAutoColumns @?= 120,
      testCase "the reserved words are the planes and the front door's verbs" do
        assertBool "planes" (all (`elem` reservedFrontDoorWords) ["local", "agent", "admin", "api", "db"])
        assertBool "own verbs" (all (`elem` reservedFrontDoorWords) ["version", "completions"])
    ]
  where
    tool = either (error . Text.unpack) id (mkExecutableName "tool")
    named = either (error . Text.unpack) id . mkProgramName
    executableFile path = writeFile path "#!/bin/sh\n" >> setFileMode path 0o755
    -- Tasty runs cases concurrently, so each case has its own tree.
    withTree label action = do
      temporary <- getTemporaryDirectory
      let root = temporary </> ("shikigami-cli-spec-" <> label)
      bracket (removePathForcibly root >> createDirectoryIfMissing True root >> pure root) removePathForcibly \directory ->
        if "/" `isPrefixOf` directory then action directory else assertFailure "temporary directory is relative"
