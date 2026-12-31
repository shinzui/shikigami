-- | The @danwa-grants@ authority, for a distribution with no authority
-- service of its own.
--
-- It allows one thing: posting a @danwa.conversation@ output. Which agents may
-- post stays with the output grant, which the kernel checks as well, so an
-- operator still decides once for each agent. Every other action is refused.
--
-- 'DanwaPack.standaloneDanwaPack' registers it and 'DanwaPack.danwaPack' does
-- not: a deployment with a real authority must not be able to select this one
-- in its place.
module DanwaPack.Authority
  ( danwaGrantsAuthority,
    danwaGrantsMode,
  )
where

import DanwaPack.Outputs (danwaConversationKind)
import Data.Text (Text)
import Shikigami.Authority (Action (..), AuthorityFailure (PolicyDenied), Decision (..), DecisionSource (DecidedByOperator), actionTag, authority, outputKindText)
import Shikigami.Authority.Adapter (AuthorityAdapter (..))

-- | The @authorization.actions.mode@ that selects it.
danwaGrantsMode :: Text
danwaGrantsMode = "danwa-grants"

danwaGrantsAuthority :: AuthorityAdapter
danwaGrantsAuthority =
  AuthorityAdapter
    { mode = danwaGrantsMode,
      build = \_ -> pure (Right (authority DecidedByOperator \_principal action -> pure (decide action)))
    }
  where
    decide action = case action of
      EmitOutput kind _
        | kind == danwaConversationKind -> Right Decision {action, reference = danwaGrantsMode, expiresAt = Nothing}
        | otherwise -> refused ("output " <> outputKindText kind)
      UseCapability {} -> refused (actionTag action)
      LaunchCodingAgent {} -> refused (actionTag action)
    refused what = Left (PolicyDenied (what <> " is not allowed: authorization.actions.mode=" <> danwaGrantsMode <> " allows " <> outputKindText danwaConversationKind <> " outputs only"))
