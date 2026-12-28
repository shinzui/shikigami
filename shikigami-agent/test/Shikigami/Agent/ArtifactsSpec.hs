-- | A run's kept files: which attempts belong to it, and where a step's key
-- may lead a copy (plan 154, M2).
module Shikigami.Agent.ArtifactsSpec (tests) where

import Control.Monad (forM_)
import Data.Aeson (Value (..), object, (.=))
import Data.Aeson qualified as Aeson
import Data.Either (isLeft)
import Data.List (isPrefixOf, sort)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.IO qualified as TextIO
import Keiro.Workflow.Types (unWorkflowId)
import Shikigami.Agent.Command.Artifacts
import Shikigami.Agent.Scratch (withScratch)
import Shikigami.CodingAgent.Local (safeName)
import Shikigami.Workflow.Identity (knownWorkflowId)
import Shikigami.Workflow.StepChild (StepChild (..), StepChildKind (..), stepChildId)
import System.Directory (createDirectoryIfMissing, doesDirectoryExist, listDirectory)
import System.FilePath ((</>))
import System.Posix.Files (createNamedPipe, createSymbolicLink, fileMode, getFileStatus, intersectFileModes)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "run artifacts"
    [ testCase "a campaign's answers are listed by step, for one item or all, with tools on request" $ withScratch \root -> do
        mapM_ (envelope root) codingChildren
        attemptFile root (toolChild "each.0.check") "stdout.log" "out"
        attemptFile root (toolChild "each.0.check") "stderr-tool.log" "err"
        envelope root (child CodingAgentChild "other-run" "each.0.fix")
        let list scope selection = runArtifacts root journal run scope selection >>= either (assertFailure . Text.unpack) pure
        everything <- list WholeRun MessagesOnly
        length everything @?= 20
        ((.step) <$> everything) @?= sort [item <> "." <> step | item <- items, step <- steps]
        one <- list (ItemPrefix "each.1.") MessagesOnly
        ((.step) <$> one) @?= sort [("each.1." <>) step | step <- steps]
        withTools <- list WholeRun IncludeToolLogs
        length withTools @?= 22
        [Text.isInfixOf "capture unknown" (renderArtifact item) | item <- withTools, item.kind == ToolOutput] @?= [True, True]
        -- The kept answer replaces the envelope as the source once it exists.
        attemptFile root (codingChild "each.0.fix") "final-message.md" "the kept answer"
        kept <- list (ItemPrefix "each.0.") MessagesOnly
        [artifact.bytes | artifact <- kept, artifact.step == "each.0.fix"] @?= [15],
      testCase "an ask selects its own item and a top-level ask the run" do
        let scope step = askScope (object ["step" .= (step :: Text)])
        scope "repos.2.register-review" @?= ItemPrefix "repos.2."
        scope "repos.2.nested.review" @?= ItemPrefix "repos.2."
        scope "review" @?= WholeRun
        scope "nested.review" @?= WholeRun
        askScope Null @?= WholeRun,
      testCase "steps that share an attempt directory are refused, never mixed" $ withScratch \root -> do
        let shared = Map.fromList [("child:" <> codingChild "a.b", Null), ("child:" <> codingChild "a_b", Null)]
        listed <- runArtifacts root shared run WholeRun MessagesOnly
        assertBool (show listed) (isLeft listed),
      testCase "more than 2,000 artifacts are an error, not a partial list" $ withScratch \root -> do
        let keys = ["each." <> Text.pack (show index) <> ".fix" | index <- [0 .. 2000 :: Int]]
        forM_ keys \key -> attemptFile root (codingChild key) "final-message.md" "x"
        let index = Map.fromList [("child:" <> codingChild key, Null) | key <- keys]
        whole <- runArtifacts root index run WholeRun MessagesOnly
        assertBool "refused" (isLeft whole)
        part <- runArtifacts root index run (ItemPrefix "each.2000.") MessagesOnly
        fmap length part @?= Right 1,
      testCase "an export is private and repeatable, and never replaces other content" $ withScratch \root -> do
        mapM_ (envelope root) codingChildren
        found <- runArtifacts root journal run (ItemPrefix "each.1.") MessagesOnly >>= either (assertFailure . Text.unpack) pure
        let out = root </> "out"
        first' <- exportMessages out found
        fmap (fmap (.written)) first' @?= Right [True, True, True, True]
        content <- TextIO.readFile (out </> "each.1.fix.md")
        content @?= answerOf (codingChild "each.1.fix")
        mode <- fileMode <$> getFileStatus (out </> "each.1.fix.md")
        intersectFileModes mode 0o077 @?= 0
        again <- exportMessages out found
        fmap (fmap (.written)) again @?= Right [False, False, False, False]
        sort <$> listDirectory out >>= (@?= sort ["each.1." <> Text.unpack step <> ".md" | step <- steps])
        -- One changed file stops the export before another is written.
        TextIO.writeFile (out </> "each.1.fix.md") "edited"
        everything <- runArtifacts root journal run WholeRun MessagesOnly >>= either (assertFailure . Text.unpack) pure
        refused <- exportMessages out everything
        assertBool "refused" (isLeft refused)
        TextIO.readFile (out </> "each.1.fix.md") >>= (@?= "edited")
        length <$> listDirectory out >>= (@?= 4),
      testCase "a hostile key names a file inside the destination or nothing" do
        exportFileName "each.0.fix-it_now" @?= "each.0.fix-it_now.md"
        forM_ ["../report", "/etc/passwd", "a..b", "", ".", "a/b", "a b", "caf\233", Text.replicate 181 "x"] \key -> do
          let name = exportFileName key
          assertBool name ("~" `isPrefixOf` name && length name == 68 && '/' `notElem` name)
        exportFileName "../a" == exportFileName "../b" @?= False,
      testCase "an export writes nothing through a link, over a pipe or for clashing names" $ withScratch \root -> do
        let out = root </> "out"
            outside = root </> "outside"
            message key = do
              attemptFile root (codingChild key) "final-message.md" "answer"
              pure RunArtifact {step = key, kind = FinalMessage, path = root </> "attempts" </> Text.unpack (safeName (codingChild key)) </> "final-message.md", bytes = 6}
        createDirectoryIfMissing True out
        TextIO.writeFile outside "untouched"
        createSymbolicLink outside (out </> "linked.md")
        createNamedPipe (out </> "piped.md") 0o600
        forM_ ["linked", "piped"] \key -> do
          artifact <- message key
          exported <- exportMessages out [artifact]
          assertBool (show exported) (isLeft exported)
        TextIO.readFile outside >>= (@?= "untouched")
        escaping <- message "../../escape"
        Right [placed] <- exportMessages out [escaping]
        assertBool placed.path (out `isPrefixOf` placed.path)
        createSymbolicLink out (root </> "out-link")
        plain <- message "plain"
        throughLink <- exportMessages (root </> "out-link") [plain]
        assertBool "a linked destination is refused" (isLeft throughLink)
        upper <- message "Same"
        lower <- message "same"
        clashing <- exportMessages (root </> "clash") [upper, lower]
        assertBool "clashing names are refused" (isLeft clashing)
        doesDirectoryExist (root </> "clash") >>= (@?= False)
    ]
  where
    run = knownWorkflowId "run-1"
    items = ["each." <> Text.pack (show index) | index <- [0 .. 4 :: Int]]
    steps = ["bootstrap", "fix", "learn", "pin"]
    child kind parent key = unWorkflowId (stepChildId StepChild {kind, parent, generation = 0, key})
    codingChild = child CodingAgentChild "run-1"
    -- A tool step of a run that finished before Keiro 0.29.
    toolChild key = "run-1:declared-tool:0:" <> key
    codingChildren = [codingChild (item <> "." <> step) | item <- items, step <- steps]
    -- Spawn and result entries of this run, another run's child, and steps.
    journal :: Map Text Value
    journal =
      Map.fromList
        ( [("child:" <> spawned <> suffix, Null) | spawned <- toolChild "each.0.check" : codingChildren, suffix <- ["", ":result"]]
            <> [("child:" <> child CodingAgentChild "other-run" "each.0.fix", Null), ("playbook-admission", Null)]
        )

answerOf :: Text -> Text
answerOf child = "answer of " <> child

envelope :: FilePath -> Text -> IO ()
envelope root child = do
  directory <- attemptDirectory root child
  Aeson.encodeFile (directory </> "envelope.json") (object ["outcome" .= ("ran" :: Text), "stdout" .= answerOf child])

attemptFile :: FilePath -> Text -> FilePath -> Text -> IO ()
attemptFile root child name content = do
  directory <- attemptDirectory root child
  TextIO.writeFile (directory </> name) content

attemptDirectory :: FilePath -> Text -> IO FilePath
attemptDirectory root child = do
  let directory = root </> "attempts" </> Text.unpack (safeName child)
  createDirectoryIfMissing True directory
  pure directory
