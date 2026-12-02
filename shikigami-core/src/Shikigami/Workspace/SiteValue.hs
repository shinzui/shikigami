-- | Where a workspace's files live (plan 122, [ADR 0135]): the central host
-- running the agent, or a target served by a pack, such as the enrolled
-- machine @machines:mac-b@.
--
-- These are the values only, so that bindings, grants and settings can carry
-- a site. "Shikigami.Workspace.Site" re-exports them beside the registration
-- a pack contributes and the selection both composition roots perform.
module Shikigami.Workspace.SiteValue
  ( WorkspaceSite (..),
    SiteProvider,
    SiteTarget,
    SiteError (..),
    renderSiteError,
    parseSiteProvider,
    parseSiteTarget,
    parseWorkspaceSite,
    workspaceSiteText,
    siteProviderText,
    siteTargetText,
    isCentralSite,
  )
where

import Data.Aeson (FromJSON (..), ToJSON (..), Value (..), object, withObject, (.:), (.=))
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString qualified as ByteString
import Data.Char (isAsciiLower, isDigit)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text.Encoding

-- | 'CentralSite' is today's only case and the default everywhere: a record
-- that carries a site omits it when central, and an absent site decodes to
-- it.
data WorkspaceSite = CentralSite | PackSite !SiteProvider !SiteTarget
  deriving stock (Eq, Ord, Show)

-- | The pack that serves a site: 1 to 32 bytes of @[a-z0-9-]@, with no
-- leading or trailing hyphen.
newtype SiteProvider = SiteProvider Text
  deriving stock (Eq, Ord, Show)

-- | The pack's name for one place, such as a machine name: 1 to 64 bytes of
-- @[a-z0-9-]@.
newtype SiteTarget = SiteTarget Text
  deriving stock (Eq, Ord, Show)

data SiteError
  = InvalidSiteProvider
  | InvalidSiteTarget
  | -- | Neither @central@ nor @<provider>:<target>@.
    InvalidSiteSyntax
  deriving stock (Eq, Show)

renderSiteError :: SiteError -> Text
renderSiteError = \case
  InvalidSiteProvider -> "a site provider is 1 to 32 bytes of lowercase letters, digits and hyphens, with no hyphen at either end"
  InvalidSiteTarget -> "a site target is 1 to 64 bytes of lowercase letters, digits and hyphens"
  InvalidSiteSyntax -> "a site is \"central\" or \"<provider>:<target>\""

parseSiteProvider :: Text -> Either SiteError SiteProvider
parseSiteProvider text
  | bounded 32 text && Text.all siteChar text && Text.head text /= '-' && Text.last text /= '-' = Right (SiteProvider text)
  | otherwise = Left InvalidSiteProvider

parseSiteTarget :: Text -> Either SiteError SiteTarget
parseSiteTarget text
  | bounded 64 text && Text.all siteChar text = Right (SiteTarget text)
  | otherwise = Left InvalidSiteTarget

-- | @central@, or @<provider>:<target>@.
parseWorkspaceSite :: Text -> Either SiteError WorkspaceSite
parseWorkspaceSite "central" = Right CentralSite
parseWorkspaceSite text = case Text.splitOn ":" text of
  [provider, target] -> PackSite <$> parseSiteProvider provider <*> parseSiteTarget target
  _ -> Left InvalidSiteSyntax

workspaceSiteText :: WorkspaceSite -> Text
workspaceSiteText = \case
  CentralSite -> "central"
  PackSite provider target -> siteProviderText provider <> ":" <> siteTargetText target

siteProviderText :: SiteProvider -> Text
siteProviderText (SiteProvider text) = text

siteTargetText :: SiteTarget -> Text
siteTargetText (SiteTarget text) = text

isCentralSite :: WorkspaceSite -> Bool
isCentralSite = (== CentralSite)

-- | A pack site is @{"provider":"machines","target":"mac-b"}@; the central
-- site is the string @"central"@, which a containing record never writes.
instance ToJSON WorkspaceSite where
  toJSON = \case
    CentralSite -> String "central"
    PackSite provider target -> object ["provider" .= siteProviderText provider, "target" .= siteTargetText target]

-- | Accepts the object form, and the text form operators write in settings.
instance FromJSON WorkspaceSite where
  parseJSON = \case
    String text -> either (fail . Text.unpack . renderSiteError) pure (parseWorkspaceSite text)
    value@(Object fields)
      | KeyMap.size fields == 2 ->
          withObject
            "WorkspaceSite"
            ( \o -> do
                provider <- o .: "provider"
                target <- o .: "target"
                either (fail . Text.unpack . renderSiteError) pure (PackSite <$> parseSiteProvider provider <*> parseSiteTarget target)
            )
            value
    _ -> fail (Text.unpack (renderSiteError InvalidSiteSyntax))

bounded :: Int -> Text -> Bool
bounded limit text = let size = ByteString.length (Text.Encoding.encodeUtf8 text) in size >= 1 && size <= limit

siteChar :: Char -> Bool
siteChar c = isAsciiLower c || isDigit c || c == '-'
