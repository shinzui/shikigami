{-# LANGUAGE DataKinds #-}
{-# LANGUAGE MultilineStrings #-}

-- | How many times agents may wake each other before a person writes again.
--
-- A /round/ opens with a person's message. Every reply is counted once in the
-- round it belongs to, with the peers it addresses, and all of them are woken
-- or none. The decision is stored under the conversation, the message answered
-- and the agent, so a repeated attempt gets the first one's answer and names.
module Shikigami.Agent.Conversation.Round
  ( WakeDecision (..),
    wakeDecisionLabel,
    Reservation (..),
    reserveWakes,
  )
where

import Contravariant.Extras (contrazip3, contrazip5, contrazip7)
import Data.Functor.Contravariant ((>$<))
import Data.List.NonEmpty (NonEmpty (..), nonEmpty)
import Data.List.NonEmpty qualified as NonEmpty
import Data.Maybe (isNothing)
import Data.Text qualified as Text
import Hasql.Decoders qualified as Decoders
import Hasql.Encoders qualified as Encoders
import Hasql.Statement (Statement, preparable)
import Hasql.Transaction qualified as Tx
import Shikigami.Agent.Conversation.Channel (InboundMessage (..))
import Shikigami.Agent.Conversation.Lane (Lane (..))
import Shikigami.Agent.Conversation.Peer (Peer (..), Speaker (..), WakeLimit, wakeLimitCount)
import Shikigami.Agent.DeclarationValue (declarationCoordinateText)
import Shikigami.Agent.Name (AgentName, agentNameText, mkAgentName)
import Shikigami.Prelude

-- | What a reply may do with the peers it addresses. The names are the ones
-- stored with the decision.
data WakeDecision
  = WakesGranted !(NonEmpty AgentName)
  | WakeLimitReached
  | NoWakes
  deriving stock (Eq, Show)

wakeDecisionLabel :: WakeDecision -> Text
wakeDecisionLabel = \case
  WakesGranted _ -> "granted"
  WakeLimitReached -> "limit_reached"
  NoWakes -> "none"

data Reservation = Reservation
  { decision :: !WakeDecision,
    round :: !Int,
    -- | An earlier attempt made this decision, and it was counted then.
    repeated :: !Bool
  }
  deriving stock (Eq, Show)

-- | Count this lane's reply to this message, and decide whether the peers it
-- addresses are woken.
--
-- A person's message opens the next round when it is not the message that
-- opened this one and was addressed later than it. Two agents mentioned in one
-- message therefore share a round, and a late reply to an older message is
-- counted in the current one. A conversation that an agent opened starts in
-- round 1 with no opener, and the first person to write opens round 2.
reserveWakes :: WakeLimit -> Lane -> InboundMessage -> Speaker -> [Peer] -> UTCTime -> Tx.Transaction Reservation
reserveWakes limit lane message speaker addressed now = do
  Tx.statement conversation createRoundStmt
  -- The row lock makes two agents that reply at once count one after the other.
  current <- Tx.statement conversation lockRoundStmt
  Tx.statement key selectReplyStmt >>= \case
    Just StoredReply {round, label, names} ->
      pure Reservation {decision = storedDecision label names, round, repeated = True}
    Nothing -> do
      let counted = roundOfReply current
          wanted = length addressed
          (decision, used) = case nonEmpty ((.agent) <$> addressed) of
            Nothing -> (NoWakes, counted.wakesUsed)
            Just names
              | counted.wakesUsed + wanted <= wakeLimitCount limit -> (WakesGranted names, counted.wakesUsed + wanted)
              | otherwise -> (WakeLimitReached, counted.wakesUsed)
      Tx.statement (conversation, counted.number, used, fst <$> counted.opener, snd <$> counted.opener) updateRoundStmt
      Tx.statement (conversation, messageText, agentNameText lane.agent, counted.number, wakeDecisionLabel decision, agentNameText . (.agent) <$> addressed, now) insertReplyStmt
      pure Reservation {decision, round = counted.number, repeated = False}
  where
    conversation = declarationCoordinateText lane.conversationId
    messageText = declarationCoordinateText message.messageId
    key = (conversation, messageText, agentNameText lane.agent)

    roundOfReply current
      | current.number == 0 || opensNext = RoundRow {number = current.number + 1, wakesUsed = 0, opener = if fromPerson then Just (messageText, message.occurredAt) else Nothing}
      | otherwise = current
      where
        fromPerson = speaker == SpeakerPerson
        opensNext = fromPerson && maybe True (\(opener, openedAt) -> messageText /= opener && message.occurredAt > openedAt) current.opener

    -- Only this function writes the names, from checked ones.
    storedDecision label names = case label of
      "granted" | Just granted <- nonEmpty (either (error . Text.unpack) id . mkAgentName <$> names) -> WakesGranted granted
      "limit_reached" -> WakeLimitReached
      _ -> NoWakes

data RoundRow = RoundRow
  { number :: !Int,
    wakesUsed :: !Int,
    opener :: !(Maybe (Text, UTCTime))
  }

data StoredReply = StoredReply
  { round :: !Int,
    label :: !Text,
    names :: ![Text]
  }

-- | Round 0 has counted nothing. The transaction that creates it also counts
-- the first reply, so it is never seen.
createRoundStmt :: Statement Text ()
createRoundStmt =
  preparable
    """
    INSERT INTO shikigami.conversation_rounds (conversation_id, round, wakes_used)
    VALUES ($1, 0, 0)
    ON CONFLICT (conversation_id) DO NOTHING
    """
    text
    Decoders.noResult

lockRoundStmt :: Statement Text RoundRow
lockRoundStmt =
  preparable
    """
    SELECT round, wakes_used, opener_message_id, opener_at
    FROM shikigami.conversation_rounds
    WHERE conversation_id = $1
    FOR UPDATE
    """
    text
    ( Decoders.singleRow
        ( (\number wakesUsed opener openedAt -> RoundRow {number, wakesUsed, opener = (,) <$> opener <*> openedAt})
            <$> int
            <*> int
            <*> Decoders.column (Decoders.nullable Decoders.text)
            <*> Decoders.column (Decoders.nullable Decoders.timestamptz)
        )
    )

selectReplyStmt :: Statement (Text, Text, Text) (Maybe StoredReply)
selectReplyStmt =
  preparable
    """
    SELECT round, decision, addressed
    FROM shikigami.conversation_round_replies
    WHERE conversation_id = $1 AND message_id = $2 AND agent_name = $3
    """
    (contrazip3 text text text)
    ( Decoders.rowMaybe
        ( StoredReply
            <$> int
            <*> Decoders.column (Decoders.nonNullable Decoders.text)
            <*> Decoders.column (Decoders.nonNullable (Decoders.listArray (Decoders.nonNullable Decoders.text)))
        )
    )

updateRoundStmt :: Statement (Text, Int, Int, Maybe Text, Maybe UTCTime) ()
updateRoundStmt =
  preparable
    """
    UPDATE shikigami.conversation_rounds
    SET round = $2, wakes_used = $3, opener_message_id = $4, opener_at = $5, updated_at = now()
    WHERE conversation_id = $1
    """
    (contrazip5 text int4 int4 (Encoders.param (Encoders.nullable Encoders.text)) (Encoders.param (Encoders.nullable Encoders.timestamptz)))
    Decoders.noResult

insertReplyStmt :: Statement (Text, Text, Text, Int, Text, [Text], UTCTime) ()
insertReplyStmt =
  preparable
    """
    INSERT INTO shikigami.conversation_round_replies (conversation_id, message_id, agent_name, round, decision, addressed, decided_at)
    VALUES ($1, $2, $3, $4, $5, $6, $7)
    """
    (contrazip7 text text text int4 text (Encoders.param (Encoders.nonNullable (Encoders.foldableArray (Encoders.nonNullable Encoders.text)))) (Encoders.param (Encoders.nonNullable Encoders.timestamptz)))
    Decoders.noResult

text :: Encoders.Params Text
text = Encoders.param (Encoders.nonNullable Encoders.text)

int4 :: Encoders.Params Int
int4 = fromIntegral >$< Encoders.param (Encoders.nonNullable Encoders.int4)

int :: Decoders.Row Int
int = Decoders.column (Decoders.nonNullable (fromIntegral <$> Decoders.int4))
