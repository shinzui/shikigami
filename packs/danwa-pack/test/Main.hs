-- | The Danwa pack's own tests: the pack value, its output, approval and
-- conversation channels, and the typed client against local HTTP stubs.
module Main (main) where

import DanwaPack (danwaPack)
import DanwaPack.ApprovalSpec qualified as ApprovalSpec
import DanwaPack.AuthoritySpec qualified as AuthoritySpec
import DanwaPack.ConversationSpec qualified as ConversationSpec
import DanwaPack.OutputSpec qualified as OutputSpec
import DanwaPack.Outputs (danwaApprovalChannel)
import DanwaPack.PeerPostSpec qualified as PeerPostSpec
import DanwaPack.PeersSpec qualified as PeersSpec
import DanwaPack.TypedClientSpec qualified as TypedClientSpec
import Shikigami.Approval.Channel (chooseApprovalChannel)
import Shikigami.Flow.Pack (FlowPack (..), flowPackNameText)
import Test.Tasty (defaultMain, testGroup)
import Test.Tasty.HUnit (testCase, (@?=))

main :: IO ()
main =
  defaultMain
    ( testGroup
        "danwa-pack"
        [ testCase "the pack is named danwa, and a composition with no approval.channel asks through it" do
            flowPackNameText danwaPack.name @?= "danwa"
            chooseApprovalChannel danwaPack.approvalChannels Nothing @?= Right danwaApprovalChannel,
          OutputSpec.tests,
          PeersSpec.tests,
          PeerPostSpec.tests,
          ApprovalSpec.tests,
          AuthoritySpec.tests,
          ConversationSpec.tests,
          TypedClientSpec.tests
        ]
    )
