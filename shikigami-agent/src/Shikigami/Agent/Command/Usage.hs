module Shikigami.Agent.Command.Usage (Scope (..), runUsage, renderUsage) where

import Control.Exception (IOException, try)
import Data.Aeson qualified as A
import Data.ByteString.Lazy.Char8 qualified as Lazy
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.IO qualified as TextIO
import Kiroku.Store.Connection (defaultConnectionSettings, withStore)
import Shikigami.AgentRun.Usage qualified as U
import Shikigami.App.Config (AppConfig, revealSecretText)
import Shikigami.App.Config.Load (requireDatabaseUrl)
import Shikigami.Migrations (verifyShikigamiMigrations)
import Shikigami.Workflow.Identity (checkWorkflowId)
import System.Exit (die)

data Scope = Run Text | Conversation Text deriving stock (Eq, Show)

runUsage :: Scope -> Bool -> Int -> AppConfig -> IO ()
runUsage scope json offset config
  | offset < 0 = die "--offset must be nonnegative"
  | otherwise = do
      connection <- revealSecretText <$> requireDatabaseUrl "shikigami-local usage" config
      result <- try @IOException do
        verifyShikigamiMigrations connection
        withStore (defaultConnectionSettings connection) \store -> case scope of
          Run raw -> either (const (pure (Left U.Missing))) (\wid -> U.readRunUsage store wid offset) (checkWorkflowId raw)
          Conversation key -> U.readConversationUsage store key offset
      case either (const (Left U.Unavailable)) id result of
        Left U.Missing -> die "no admission for this run"
        Left U.Invalid -> die "invalid usage history"
        Left U.Unavailable -> die "usage store unavailable"
        Right report
          | json -> Lazy.putStrLn (A.encode report)
          | otherwise -> TextIO.putStr (renderUsage report)

renderUsage :: U.Report -> Text
renderUsage report =
  let summary = report.summary
      number :: (Show a) => a -> Text
      number = Text.pack . show
      known = maybe "unknown" number
      measurement (m :: U.Measurement) = known m.known <> " (" <> number m.observed <> "/" <> number m.eligible <> " measured)"
   in Text.unlines $
        [ "Attempts sent  "
            <> known summary.sent
            <> "  uncertain "
            <> number summary.uncertain
            <> "  refused "
            <> number summary.refused
            <> if summary.inventoryComplete then "" else "  (incomplete inventory)",
          "Models  " <> if null summary.models then "unknown" else Text.intercalate ", " summary.models,
          "Tokens  " <> measurement summary.total,
          "Input  " <> measurement summary.input <> "  output " <> measurement summary.output <> "  reasoning subset " <> measurement summary.reasoning,
          "Cache read  " <> measurement summary.cacheRead <> "  write " <> measurement summary.cacheWrite
        ]
          <> ["Cost  unknown" | null summary.costs]
          <> ["Cost  " <> c.basis <> " " <> c.currency <> " millionths " <> measurement c.amount <> " v" <> number c.revision <> " " <> Text.unwords c.reasons | c <- summary.costs]
          <> ["Additional groups omitted" | summary.groupsTruncated]
          <> [Text.unwords [d.attempt, d.purpose, d.phase, d.selectedModel, maybe "" ("observed " <>) d.observedModel] | d <- report.attempts]
          <> ["More attempts with --offset " <> number offset | Just offset <- [report.next]]
