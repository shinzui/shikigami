{-# LANGUAGE DataKinds #-}

-- | @admin conversations show@: which agents take part in a conversation, and
-- why they did or did not wake each other.
module Shikigami.Server.Command.Conversations
  ( runConversationsShow,
    renderConversation,
  )
where

import Data.Aeson (encode)
import Data.ByteString.Lazy.Char8 qualified as Lazy
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.IO qualified as TextIO
import Data.Time.Format.ISO8601 (iso8601Show)
import Keiro.Workflow.Types (unWorkflowId, unWorkflowName)
import Kiroku.Store.Connection (defaultConnectionSettings, withStore)
import Kiroku.Store.Effect (runStoreIO)
import Kiroku.Store.Transaction (runTransaction)
import Shikigami.Agent.Conversation.Inspection
import Shikigami.Agent.Conversation.Lane (conversationWorkflowName)
import Shikigami.Agent.DeclarationValue (declarationCoordinate, declarationCoordinateText)
import Shikigami.Agent.Name (agentNameText)
import Shikigami.App.Config (AppConfig, revealSecretText)
import Shikigami.App.Config.Load (requireDatabaseUrl)
import Shikigami.Migrations (verifyShikigamiMigrations)
import System.Exit (die)

runConversationsShow :: Text -> Bool -> AppConfig -> IO ()
runConversationsShow conversation asJson config = do
  connection <- revealSecretText <$> requireDatabaseUrl "conversations show" config
  verifyShikigamiMigrations connection
  withStore (defaultConnectionSettings connection) \store ->
    runStoreIO store (runTransaction (inspectConversation (declarationCoordinate conversation))) >>= \case
      Left _ -> die "conversations show: the conversation store is unavailable"
      Right Nothing -> die ("conversations show: no agent has been addressed in " <> Text.unpack conversation)
      Right (Just view)
        | asJson -> Lazy.putStrLn (encode view)
        | otherwise -> TextIO.putStr (renderConversation view)

-- | For a person to read. @--json@ is the stable form.
renderConversation :: ConversationView -> Text
renderConversation view =
  Text.unlines $
    ["conversation  " <> declarationCoordinateText view.conversationId, "", "lanes (" <> unWorkflowName conversationWorkflowName <> ")"]
      <> ["  " <> agentNameText lane.agent <> "  epoch " <> shown lane.epoch <> "  " <> unWorkflowId lane.workflowId | lane <- view.lanes]
      <> [""]
      <> case view.round of
        Nothing -> ["round         none: no agent with peers has replied"]
        Just current ->
          [ "round         " <> shown current.number <> maybe ", opened by an agent" (", opened by " <>) current.openedBy <> maybe "" ((" at " <>) . time) current.openedAt,
            "wakes used    " <> shown current.wakesUsed,
            "",
            "replies, latest first"
          ]
            <> ["  " <> Text.intercalate "  " ([time reply.decidedAt, "round " <> shown reply.round, reply.agent, reply.decision] <> [Text.intercalate "," reply.addressed | not (null reply.addressed)] <> ["answering " <> reply.messageId]) | reply <- view.replies]
  where
    shown :: Int -> Text
    shown = Text.pack . show
    time = Text.pack . iso8601Show
