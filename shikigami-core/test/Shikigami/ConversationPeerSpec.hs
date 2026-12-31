{-# LANGUAGE DataKinds #-}

-- | The peer directory of a conversation channel: what it refuses, who is
-- speaking, and whom a reply may address.
module Shikigami.ConversationPeerSpec (tests) where

import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Shikigami.Agent.Conversation.Peer
import Shikigami.Agent.DeclarationValue (declarationCoordinate)
import Shikigami.Agent.Name (AgentName, agentNameText, mkAgentName)
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertFailure, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "conversation peers"
    [ testCase "the wake limit is from 1 to 100" do
        [value | value <- [-1 .. 102], Right _ <- [parseWakeLimit value]] @?= [1 .. 100]
        wakeLimitCount defaultWakeLimit @?= 6,
      testCase "each unusable directory is refused with its reason" do
        refusal [] @?= Just NoPeers
        refusal [planner, planner {participant = declarationCoordinate "p3"}, researcher] @?= Just (DuplicatePeer (name "planner"))
        refusal [planner, researcher {participant = planner.participant}] @?= Just (SharedParticipant (name "planner") (name "researcher"))
        refusal [planner {mayAddress = Set.singleton (name "planner")}] @?= Just (AddressesItself (name "planner"))
        refusal [planner] @?= Just (UnknownAddressee (name "planner") (name "researcher"))
        refusal [planner {agent = name "the planner", mayAddress = mempty}] @?= Just (UnaddressableName (name "the planner"))
        refusal [planner {agent = name "planner.", mayAddress = mempty}] @?= Just (UnaddressableName (name "planner."))
        refusal [planner, researcher] @?= Nothing,
      testCase "a participant the directory does not list is a person" do
        peers <- directory
        speakerOfParticipant peers (declarationCoordinate "p2") @?= SpeakerAgent (name "researcher")
        speakerOfParticipant peers (declarationCoordinate "someone") @?= SpeakerPerson,
      testCase "a line that begins with a name addresses it, once" do
        addressed "Two checks.\n@researcher which version?\n@researcher, and when?" >>= (@?= ["researcher"])
        addressed "@researcher: which version?" >>= (@?= ["researcher"]),
      testCase "a name anywhere else addresses nobody" do
        mapM_
          (\text -> addressed text >>= (@?= []))
          [ "",
            "@",
            "ask @researcher",
            " @researcher",
            "- @researcher",
            "> @researcher",
            "```\n@researcher hi\n```",
            "~~~~ text\n@researcher\n~~~\n@researcher\n~~~~",
            "```\nnever closed\n@researcher"
          ]
        addressed "```\n@researcher\n```\n@researcher now" >>= (@?= ["researcher"]),
      testCase "a name the operator did not allow is reported and not granted" do
        peers <- directory
        addressedPeers peers (name "planner") "@planner me\n@researchers you\n@Researcher" @?= [NotPermitted "planner", NotPermitted "researchers", NotPermitted "Researcher"]
        addressedPeers peers (name "observer") "@planner" @?= [NotPermitted "planner"],
      -- Whatever a model writes, only a permitted peer is ever granted.
      testCase "no reply reaches a peer outside mayAddress" do
        peers <- directory
        let pieces = ["@researcher", "@planner", "@observer", "@", "```", "~~~", " ", "\n", ":", "x"]
            replies = [Text.concat [a, b, c, d] | a <- pieces, b <- pieces, c <- pieces, d <- pieces]
        concat [[agentNameText peer.agent | Permitted peer <- addressedPeers peers (name "observer") reply] | reply <- replies] @?= []
        Set.fromList (concat [[agentNameText peer.agent | Permitted peer <- addressedPeers peers (name "planner") reply] | reply <- replies]) @?= Set.fromList ["researcher"]
    ]

planner, researcher, observer :: Peer
planner = Peer {agent = name "planner", participant = declarationCoordinate "p1", mayAddress = Set.singleton (name "researcher")}
researcher = Peer {agent = name "researcher", participant = declarationCoordinate "p2", mayAddress = Set.singleton (name "planner")}
observer = Peer {agent = name "observer", participant = declarationCoordinate "p3", mayAddress = mempty}

name :: Text -> AgentName
name = either (error . Text.unpack) id . mkAgentName

refusal :: [Peer] -> Maybe PeerDirectoryProblem
refusal = either Just (const Nothing) . mkPeerDirectory defaultWakeLimit

directory :: IO PeerDirectory
directory = either (assertFailure . show) pure (mkPeerDirectory defaultWakeLimit [planner, researcher, observer])

addressed :: Text -> IO [Text]
addressed reply = do
  peers <- directory
  pure [agentNameText peer.agent | Permitted peer <- addressedPeers peers (name "planner") reply]
