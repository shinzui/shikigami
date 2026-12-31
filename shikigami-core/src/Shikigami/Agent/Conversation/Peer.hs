{-# LANGUAGE DataKinds #-}

-- | The agents of a conversation channel that may talk to each other.
--
-- A 'PeerDirectory' is the operator's checked list: which participant each agent
-- is in the channel, and which agents it may address. A channel reads it from its
-- pack's settings ("Shikigami.Agent.Conversation.Channel"). It is not the identity
-- directory of "Shikigami.Directory", which says whether a principal is active.
--
-- An agent addresses a peer by beginning a line of its reply with @\@name@. The
-- line is a proposal and carries no authority: only the directory says whether
-- the name may be addressed ('addressedPeers').
module Shikigami.Agent.Conversation.Peer
  ( -- * The limit on peers waking each other
    WakeLimit,
    parseWakeLimit,
    defaultWakeLimit,
    wakeLimitCount,

    -- * The directory
    Peer (..),
    PeerDirectory,
    PeerDirectoryProblem (..),
    renderPeerDirectoryProblem,
    mkPeerDirectory,
    directoryWakeLimit,
    directoryPeers,
    peerForParticipant,
    peerForAgent,

    -- * Who is speaking, and to whom
    Speaker (..),
    speakerOfParticipant,
    ProposedAddress (..),
    addressedPeers,

    -- * The thread they share
    ThreadMessage (..),
    ThreadReader (..),
    threadMessageLimit,
    threadContentLimit,
  )
where

import Data.Char (isSpace)
import Data.List (find, nub)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text qualified as Text
import Shikigami.Agent.DeclarationValue
import Shikigami.Agent.Name (AgentName, agentNameText)
import Shikigami.Prelude

-- | How many times peers may wake each other after one message from a person:
-- 1 to 100.
newtype WakeLimit = WakeLimit Int
  deriving stock (Eq, Ord, Show)

parseWakeLimit :: Integer -> Either Text WakeLimit
parseWakeLimit value
  | value >= 1 && value <= 100 = Right (WakeLimit (fromInteger value))
  | otherwise = Left "the wake limit must be from 1 to 100"

defaultWakeLimit :: WakeLimit
defaultWakeLimit = WakeLimit 6

wakeLimitCount :: WakeLimit -> Int
wakeLimitCount (WakeLimit count) = count

data Peer = Peer
  { agent :: !AgentName,
    participant :: !(DeclarationCoordinate "conversation-participant"),
    mayAddress :: !(Set AgentName)
  }
  deriving stock (Eq, Show)

-- | Sealed: agents and participants are unique, and every name in a
-- 'mayAddress' is another agent of the directory.
data PeerDirectory = PeerDirectory
  { limit :: !WakeLimit,
    byAgent :: !(Map AgentName Peer)
  }
  deriving stock (Eq, Show)

data PeerDirectoryProblem
  = NoPeers
  | DuplicatePeer !AgentName
  | -- | One participant for two agents.
    SharedParticipant !AgentName !AgentName
  | AddressesItself !AgentName
  | -- | The first agent may address the second, which the directory does not list.
    UnknownAddressee !AgentName !AgentName
  | -- | A name that cannot be written after @\@@, because it holds a space or
    -- ends in punctuation.
    UnaddressableName !AgentName
  deriving stock (Eq, Show)

renderPeerDirectoryProblem :: PeerDirectoryProblem -> Text
renderPeerDirectoryProblem = \case
  NoPeers -> "it lists no agent"
  DuplicatePeer agent -> "it lists " <> agentNameText agent <> " twice"
  SharedParticipant first second -> agentNameText first <> " and " <> agentNameText second <> " have the same participant"
  AddressesItself agent -> agentNameText agent <> " may address itself"
  UnknownAddressee agent addressee -> agentNameText agent <> " may address " <> agentNameText addressee <> ", which it does not list"
  UnaddressableName agent -> "the name " <> agentNameText agent <> " cannot be written after @"

mkPeerDirectory :: WakeLimit -> [Peer] -> Either PeerDirectoryProblem PeerDirectory
mkPeerDirectory limit peers = case problems of
  problem : _ -> Left problem
  [] -> Right PeerDirectory {limit, byAgent = Map.fromList [(peer.agent, peer) | peer <- peers]}
  where
    names = (.agent) <$> peers
    problems =
      [NoPeers | null peers]
        <> [DuplicatePeer name | (name, rest) <- withRest names, name `elem` rest]
        <> [SharedParticipant peer.agent other.agent | (peer, rest) <- withRest peers, other <- rest, other.participant == peer.participant]
        <> [UnaddressableName name | name <- names, withoutPunctuation (agentNameText name) /= agentNameText name || Text.any isSpace (agentNameText name)]
        <> [AddressesItself peer.agent | peer <- peers, peer.agent `Set.member` peer.mayAddress]
        <> [UnknownAddressee peer.agent name | peer <- peers, name <- Set.toAscList peer.mayAddress, name `notElem` names]

    withRest = \case
      [] -> []
      value : rest -> (value, rest) : withRest rest

directoryWakeLimit :: PeerDirectory -> WakeLimit
directoryWakeLimit directory = directory.limit

-- | Every peer, by agent name.
directoryPeers :: PeerDirectory -> [Peer]
directoryPeers directory = Map.elems directory.byAgent

peerForParticipant :: PeerDirectory -> DeclarationCoordinate "conversation-participant" -> Maybe Peer
peerForParticipant directory wanted = find ((== wanted) . (.participant)) directory.byAgent

peerForAgent :: PeerDirectory -> AgentName -> Maybe Peer
peerForAgent directory agent = Map.lookup agent directory.byAgent

-- | Anyone the directory does not list is a person, so an agent of another
-- deployment must be listed to count as an agent.
data Speaker = SpeakerAgent !AgentName | SpeakerPerson
  deriving stock (Eq, Show)

speakerOfParticipant :: PeerDirectory -> DeclarationCoordinate "conversation-participant" -> Speaker
speakerOfParticipant directory = maybe SpeakerPerson (SpeakerAgent . (.agent)) . peerForParticipant directory

data ProposedAddress
  = Permitted !Peer
  | -- | What followed the @\@@, which this agent may not address.
    NotPermitted !Text
  deriving stock (Eq, Show)

-- | Whom a reply addresses, in the order first named, each once.
--
-- Only a line that begins with @\@@ and a name counts, so a name in a sentence
-- wakes nobody, and neither does a line inside a fenced code block.
addressedPeers :: PeerDirectory -> AgentName -> Text -> [ProposedAddress]
addressedPeers directory speaker reply =
  nub [propose name | line <- outsideFences (Text.lines reply), Just rest <- [Text.stripPrefix "@" line], Just name <- [nameOf rest]]
  where
    allowed = maybe Set.empty (.mayAddress) (peerForAgent directory speaker)
    propose name = maybe (NotPermitted name) Permitted (find ((== name) . agentNameText . (.agent)) [peer | peer <- directoryPeers directory, peer.agent `Set.member` allowed])
    nameOf rest = case withoutPunctuation (Text.takeWhile (not . isSpace) rest) of
      "" -> Nothing
      name -> Just name

-- | A name as it stands in prose: @\@planner:@ and @\@planner,@ name @planner@.
withoutPunctuation :: Text -> Text
withoutPunctuation = Text.dropWhileEnd (`elem` (",.:;!?" :: String))

-- | The lines that are not in a Markdown code fence. A fence is closed by a run
-- of the same character at least as long; one that is never closed runs to the end.
outsideFences :: [Text] -> [Text]
outsideFences = go Nothing
  where
    go _ [] = []
    go Nothing (line : rest) = case fenceOf line of
      Just (fence, _) -> go (Just fence) rest
      Nothing -> line : go Nothing rest
    go (Just open) (line : rest) = case fenceOf line of
      Just (fence, "") | Text.take 1 fence == Text.take 1 open && Text.length fence >= Text.length open -> go Nothing rest
      _ -> go (Just open) rest

    -- The fence and what follows it on its line.
    fenceOf line =
      let (indent, body) = Text.span (== ' ') line
          fence = Text.takeWhile (== Text.head body) body
       in if Text.length indent <= 3 && not (Text.null body) && Text.head body `elem` ("`~" :: String) && Text.length fence >= 3
            then Just (fence, Text.strip (Text.drop (Text.length fence) body))
            else Nothing

-- | One message of a conversation, whoever wrote it.
data ThreadMessage = ThreadMessage
  { messageId :: !(DeclarationCoordinate "conversation-message"),
    author :: !(DeclarationCoordinate "conversation-participant"),
    content :: !Text,
    postedAt :: !UTCTime
  }
  deriving stock (Eq, Show)

-- | Reads the latest messages of a conversation, oldest first, at most the
-- count asked for. A 'Left' may pass: the turn is tried again.
newtype ThreadReader = ThreadReader
  { latest :: DeclarationCoordinate "conversation" -> Int -> IO (Either Text [ThreadMessage])
  }

-- | How many earlier messages an agent that may be woken by a peer is shown.
threadMessageLimit :: Int
threadMessageLimit = 20

-- | How many characters of each it is shown.
threadContentLimit :: Int
threadContentLimit = 2000
