-- | The @danwa-grants@ authority allows a Danwa post and nothing else, and
-- the shared pack value does not carry it.
module DanwaPack.AuthoritySpec (tests) where

import DanwaPack (danwaPack, standaloneDanwaPack)
import DanwaPack.Authority (danwaGrantsAuthority)
import DanwaPack.Fixture.Dispatch (DanwaDispatch (..), danwaDispatch, dispatchDanwa, testDanwaService, unreachableDanwa)
import DanwaPack.Outputs (DanwaConversationOutput (..), danwaConversationKind, danwaConversationOutput)
import Data.Aeson (object, (.=))
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as Text
import Shikigami.Agent.DeclarationValue (declarationCoordinate)
import Shikigami.Authority
import Shikigami.Authority.Adapter (AuthorityAdapter (..), AuthorityContext (..))
import Shikigami.Flow.Pack (FlowPack (..))
import Shikigami.Log qualified as Log
import Shikigami.Pack.Setting (packSettingsFromList)
import Shikigami.Sink (GrantSource (StaticGrants), SinkOutcome (..), SinkResult (..))
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (assertBool, assertFailure, testCase, (@?=))

tests :: TestTree
tests =
  testGroup
    "danwa-grants"
    [ testCase "a Danwa post is allowed, and the operator is named as the source" do
        decided <- decideOn (EmitOutput danwaConversationKind (ok (mkOutputTarget (pure "conv_target"))))
        case decided of
          Right decision -> decision.reference @?= "danwa-grants"
          other -> assertFailure (show other),
      testCase "every other output kind, a capability and a coding agent are refused by name" do
        mapM_
          refused
          [ EmitOutput (ok (mkOutputKind "kizashi.signal")) (ok (mkOutputTarget (pure "recipient"))),
            EmitOutput (ok (mkOutputKind "local.report")) (ok (mkOutputTarget (pure "report"))),
            UseCapability ConnectProvider (ok (mkCapabilityTarget "workspace.exec" "1")),
            LaunchCodingAgent (ok (mkCodingAgentTarget "claude" "write" "github:shinzui/shikigami"))
          ],
      testCase "only the standalone pack registers it" do
        ((.mode) <$> danwaPack.authorities) @?= []
        ((.mode) <$> standaloneDanwaPack.authorities) @?= ["danwa-grants"],
      -- The authority allows the kind; the grant still names the agent. The
      -- service is unreachable, so a post would fail as a delivery.
      testCase "an agent with no output grant posts nothing" do
        service <- testDanwaService unreachableDanwa
        result <- dispatchDanwa (danwaDispatch service) {grants = StaticGrants Map.empty} (danwaConversationOutput DanwaConversationOutput {topic = "support", thread = Nothing, author = Nothing, mentions = []}) (object ["summary" .= ("hello" :: Text)])
        case result.outcome of
          DeniedOutcome _ -> pure ()
          other -> assertFailure ("expected a refusal before delivery, got " <> show other)
    ]
  where
    decideOn action = do
      built <- danwaGrantsAuthority.build AuthorityContext {logger = Log.silentLogger, settings = packSettingsFromList []}
      granted <- either (assertFailure . Text.unpack) pure built
      granted.decide (declarationCoordinate "agent_greeter") action
    refused action =
      decideOn action >>= \case
        Left (PolicyDenied reason) -> assertBool (Text.unpack reason) ("authorization.actions.mode=danwa-grants" `Text.isInfixOf` reason)
        other -> assertFailure (show other)
    ok = either (error . Text.unpack) id
