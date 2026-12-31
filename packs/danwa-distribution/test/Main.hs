-- | What this distribution composes, and what its worker refuses at start.
module Main (main) where

import Data.List (isInfixOf)
import Data.Text qualified as Text
import Packs (packs)
import Shikigami.Authority.Adapter (AuthorityAdapter (..))
import Shikigami.Flow.Pack (FlowPack (..), flowPackNameText)
import Shikigami.Migrations.TestSupport (withShikigamiFreshDatabase, withShikigamiMigratedSuite)
import System.Exit (ExitCode (..))
import System.Process (CreateProcess (..), proc, readCreateProcessWithExitCode)
import Test.Tasty (defaultMain, testGroup)
import Test.Tasty.HUnit (assertBool, testCase, (@?=))

main :: IO ()
main = withShikigamiMigratedSuite \fixture ->
  defaultMain
    ( testGroup
        "danwa-distribution"
        [ testCase "it composes the Danwa pack alone, with danwa-grants as its one authority" do
            (flowPackNameText . (.name) <$> packs) @?= ["danwa"]
            ((.mode) <$> concatMap (.authorities) packs) @?= ["danwa-grants"],
          testCase "the worker refuses to start with the Kikan authority" $ withShikigamiFreshDatabase fixture \connection -> do
            (code, out, err) <-
              readCreateProcessWithExitCode
                (proc "shikigami-danwa-worker" ["--agents", "agents", "--set", "authorization.actions.mode=kikan"]) {env = Just [("PG_CONNECTION_STRING", Text.unpack connection)]}
                ""
            assertBool ("it exited with an error: " <> show code) (code /= ExitSuccess)
            assertBool (out <> err) ("authorization.actions.mode=kikan names an authority this executable does not compose (registered: danwa-grants)" `isInfixOf` (out <> err))
        ]
    )
