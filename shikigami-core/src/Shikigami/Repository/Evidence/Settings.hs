{-# LANGUAGE DataKinds #-}

-- | Checked operator settings for the read-only repository capability.
module Shikigami.Repository.Evidence.Settings
  ( EvidenceSettings,
    EvidencePolicy (..),
    mergeEvidenceSources,
    evidencePolicyRepositories,
    grantedEvidencePolicy,
  )
where

import Control.Monad (unless, when)
import Data.Aeson (FromJSON (..), withObject, (.!=), (.:), (.:?))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as Keys
import Data.Aeson.Types qualified as Aeson
import Data.List (nub, sort)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import GHC.Generics (Generic)
import Shikigami.Agent.Name (AgentName)
import Shikigami.Agent.Principal (AgentPrincipal, mkAgentPrincipal)
import Shikigami.Decision.Contract (versionedDigest)
import Shikigami.Repository (RepositoryId)
import Shikigami.Repository.Evidence (EvidenceLimits, EvidenceRules, EvidenceSelector (..), mkEvidenceRules, validBranch, validPolicyKey, validateLimits)
import Shikigami.Workspace.Catalog (validateRepositorySource)
import Shikigami.Workspace.Value (WorkspaceLocator)

type Source = WorkspaceLocator "repository-source"

data RepositorySource = RepositorySource {identity :: !RepositoryId, source :: !Source}
  deriving stock (Generic, Eq)

instance FromJSON RepositorySource where
  parseJSON = Aeson.genericParseJSON strict

data EvidencePolicy = EvidencePolicy
  { repository :: !RepositoryId,
    selector :: !EvidenceSelector,
    limits :: !EvidenceLimits,
    rules :: !EvidenceRules,
    digest :: !Text
  }
  deriving stock (Eq)

data EvidenceGrant = EvidenceGrant !AgentName !AgentPrincipal !Text
  deriving stock (Eq)

instance FromJSON EvidenceGrant where
  parseJSON = withObject "EvidenceGrant" \fields -> do
    only ["agent", "principal", "policy"] fields
    principal <- fields .: "principal" >>= either (const (fail "invalid evidence grant principal")) pure . mkAgentPrincipal
    EvidenceGrant <$> fields .: "agent" <*> pure principal <*> fields .: "policy"

data EvidenceSettings = EvidenceSettings
  { sources :: !(Map RepositoryId Source),
    policies :: !(Map Text EvidencePolicy),
    grants :: ![EvidenceGrant]
  }
  deriving stock (Eq)

instance FromJSON EvidenceSettings where
  parseJSON = withObject "EvidenceSettings" \fields -> do
    only ["repositories", "policies", "grants"] fields
    repositories <- fields .:? "repositories" .!= []
    sources <- foldSources repositories
    declarations <- fields .:? "policies" .!= Map.empty
    when (Map.size declarations > 64) (fail "too many repository evidence policies")
    policies <- Map.traverseWithKey parsePolicy declarations
    grants <- fields .:? "grants" .!= []
    unless (length grants <= 256 && nub grants == grants && all (knownPolicy policies) grants) (fail "invalid repository evidence grants")
    pure EvidenceSettings {sources, policies, grants}
    where
      knownPolicy policies (EvidenceGrant _ _ key) = Map.member key policies
      foldSources :: [RepositorySource] -> Aeson.Parser (Map RepositoryId Source)
      foldSources entries = do
        let sources = Map.fromList [(entry.identity, entry.source) | entry <- entries]
        unless (Map.size sources == length entries && length entries <= 64) (fail "invalid repository evidence source catalog")
        _ <- either (const (fail "invalid repository evidence source mapping")) pure (Map.traverseWithKey validateRepositorySource sources)
        pure sources

parsePolicy :: Text -> Aeson.Value -> Aeson.Parser EvidencePolicy
parsePolicy key = withObject "EvidencePolicy" \fields -> do
  only ["repository", "commit", "ref", "limits", "allow", "deny"] fields
  repository <- fields .: "repository"
  fixed <- fields .:? "commit"
  ref <- fields .:? "ref"
  selector <- case (fixed, ref) of
    (Just commit, Nothing) -> pure (FixedCommit commit)
    (Nothing, Just branch) | validBranch branch -> pure (Branch branch)
    _ -> fail "repository evidence policy requires one full commit or exact branch ref"
  limits <- fields .: "limits"
  allow <- fields .: "allow"
  deny <- fields .:? "deny" .!= []
  rules <- either (const (fail "invalid repository evidence path rules")) pure (mkEvidenceRules allow deny)
  unless (validPolicyKey key && validateLimits limits) (fail "invalid repository evidence policy key or bounds")
  pure EvidencePolicy {repository, selector, limits, rules, digest = versionedDigest "shikigami.repository-evidence-policy/1" (key, repository, selector, limits, sort allow, sort deny)}

-- | Prefer the explicitly supplied source when the workspace and evidence
-- catalogs agree. A policy always has a validated source before worker boot.
-- | The repositories the evidence policies read.
evidencePolicyRepositories :: EvidenceSettings -> [RepositoryId]
evidencePolicyRepositories settings = nub [policy.repository | policy <- Map.elems settings.policies]

mergeEvidenceSources :: [(RepositoryId, Source)] -> EvidenceSettings -> Either Text EvidenceSettings
mergeEvidenceSources workspace settings = do
  let shared = Map.fromList workspace
      overlap = Map.intersectionWith (==) shared settings.sources
      sources = Map.union settings.sources shared
  unless (and overlap && all (\policy -> Map.member policy.repository sources) settings.policies) $
    Left "repository evidence source missing or conflicts with workspace catalog"
  pure settings {sources = sources}

grantedEvidencePolicy :: EvidenceSettings -> AgentName -> AgentPrincipal -> Text -> Maybe (EvidencePolicy, Source)
grantedEvidencePolicy settings agent principal key = do
  policy <- Map.lookup key settings.policies
  source <- Map.lookup policy.repository settings.sources
  if EvidenceGrant agent principal key `elem` settings.grants
    then
      let digest = versionedDigest "shikigami.repository-evidence-source/1" (policy.digest, source)
       in Just (policy {digest}, source)
    else Nothing

only :: [Aeson.Key] -> Keys.KeyMap value -> Aeson.Parser ()
only names values = unless (all (`elem` names) (Keys.keys values)) (fail "unknown repository evidence configuration field")

strict :: Aeson.Options
strict = Aeson.defaultOptions {Aeson.rejectUnknownFields = True}
