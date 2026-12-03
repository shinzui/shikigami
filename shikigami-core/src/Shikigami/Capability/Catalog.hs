{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DeriveAnyClass #-}
{-# LANGUAGE DeriveGeneric #-}

-- | Pure operator catalog construction and fail-closed overlay resolution.
-- Live providers and leases belong to the separate runtime registry.
module Shikigami.Capability.Catalog
  ( CapabilityCatalog,
    CapabilityCatalogError (..),
    mkCapabilityCatalog,
    emptyCapabilityCatalog,
    lookupCapability,
    listCapabilities,
    withAgentCapabilities,
    capabilitiesForAgent,
    ExecutionMode (..),
    ResolutionSubject (..),
    CapabilityResolutionError (..),
    resolveCapabilityOverlays,
    resolveGovernedCapabilityOverlays,
  )
where

import Data.Aeson ((.:), (.=))
import Data.Aeson qualified as Aeson
import Data.Foldable (traverse_)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text qualified as Text
import Shikigami.Agent.Decl (Behavior (..))
import Shikigami.Agent.DeclarationValue (DeclarationCoordinate)
import Shikigami.Agent.Name (AgentName)
import Shikigami.Attestation.Resolve (ResolvedProfile)
import Shikigami.Capability.Overlay
import Shikigami.Execution.Coordinate (ExecutionCoordinate, executionCoordinateText)
import Shikigami.Prelude hiding ((.=))

-- | The operator's descriptors, and the descriptors that replace them for
-- one agent (an agent whose workspace grant is at a pack site sees that
-- site's revisions). Only 'capabilitiesForAgent' reads the second map.
data CapabilityCatalog = CapabilityCatalog !(Map CapabilityId CapabilityDescriptor) !(Map AgentName (Map CapabilityId CapabilityDescriptor))
  deriving stock (Eq, Show)

data CapabilityCatalogError
  = DuplicateCapability {capability :: !CapabilityId}
  | EmptyCapabilityToolSet {capability :: !CapabilityId}
  | EmptyCapabilityToolName {capability :: !CapabilityId}
  | DuplicateCapabilityToolName {capability :: !CapabilityId, name :: !(ExecutionCoordinate "tool-name")}
  deriving stock (Eq, Show, Generic)

mkCapabilityCatalog :: [CapabilityDescriptor] -> Either CapabilityCatalogError CapabilityCatalog
mkCapabilityCatalog descriptors = (`CapabilityCatalog` Map.empty) <$> foldl' addDescriptor (Right Map.empty) descriptors
  where
    addDescriptor accumulated descriptor@CapabilityDescriptor {capability} = do
      catalog <- accumulated
      validateDescriptor descriptor
      case Map.lookup capability catalog of
        Just _ -> Left DuplicateCapability {capability}
        Nothing -> Right (Map.insert capability descriptor catalog)

emptyCapabilityCatalog :: CapabilityCatalog
emptyCapabilityCatalog = CapabilityCatalog Map.empty Map.empty

-- | Give one agent its own descriptors, validated as a catalog of their own.
-- Each replaces the operator's descriptor for its capability, for that agent
-- only; a later call for the same agent replaces the earlier one.
withAgentCapabilities :: AgentName -> [CapabilityDescriptor] -> CapabilityCatalog -> Either CapabilityCatalogError CapabilityCatalog
withAgentCapabilities agent descriptors (CapabilityCatalog base agents) = do
  CapabilityCatalog own _ <- mkCapabilityCatalog descriptors
  pure (CapabilityCatalog base (Map.insert agent own agents))

-- | The catalog one agent resolves against: the operator's, with the
-- agent's own descriptors in place of theirs. An agent without its own is
-- given the operator's catalog unchanged.
capabilitiesForAgent :: AgentName -> CapabilityCatalog -> CapabilityCatalog
capabilitiesForAgent agent (CapabilityCatalog base agents) = CapabilityCatalog (maybe base (`Map.union` base) (Map.lookup agent agents)) Map.empty

validateDescriptor :: CapabilityDescriptor -> Either CapabilityCatalogError ()
validateDescriptor CapabilityDescriptor {capability, tools}
  | null tools = Left EmptyCapabilityToolSet {capability}
  | otherwise = validateToolNames capability tools

validateToolNames :: CapabilityId -> [CapabilityToolDescriptor] -> Either CapabilityCatalogError ()
validateToolNames capability = go Set.empty
  where
    go :: Set (ExecutionCoordinate "tool-name") -> [CapabilityToolDescriptor] -> Either CapabilityCatalogError ()
    go _ [] = Right ()
    go seen (CapabilityToolDescriptor {name} : rest)
      | Text.null (executionCoordinateText name) = Left EmptyCapabilityToolName {capability}
      | name `Set.member` seen = Left DuplicateCapabilityToolName {capability, name}
      | otherwise = go (Set.insert name seen) rest

lookupCapability :: CapabilityCatalog -> CapabilityId -> Maybe CapabilityDescriptor
lookupCapability (CapabilityCatalog catalog _) capability = Map.lookup capability catalog

listCapabilities :: CapabilityCatalog -> [CapabilityDescriptor]
listCapabilities (CapabilityCatalog catalog _) = Map.elems catalog

data ExecutionMode = Durable | OneOff
  deriving stock (Eq, Ord, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

data ResolutionSubject = ResolutionSubject
  { principal :: !(Maybe (DeclarationCoordinate "principal")),
    mode :: !ExecutionMode,
    behavior :: !Behavior,
    -- | The already journaled sanctioned-profile snapshot, when the agent
    -- requested one. Capability policy receives this value rather than reading
    -- mutable profile state independently.
    profile :: !(Maybe ResolvedProfile)
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

-- | Permanent, public refusals produced before any provider is acquired.
data CapabilityResolutionError
  = DuplicateCapabilityRequest {capability :: !CapabilityId}
  | UnknownCapability {capability :: !CapabilityId}
  | MissingCapabilityIdentity
  | CapabilityAuthorizationDenied {capability :: !CapabilityId, reason :: !Text}
  | CapabilityBehaviorUnsupported {behaviorKind :: !Text}
  | DurableCapabilityOperationNotAllowed
      { capability :: !CapabilityId,
        name :: !(ExecutionCoordinate "tool-name"),
        operationClass :: !CapabilityOperationClass
      }
  deriving stock (Eq, Show, Generic)

instance ToJSON CapabilityResolutionError where
  toJSON = \case
    DuplicateCapabilityRequest {capability} ->
      Aeson.object ["type" .= ("duplicate-request" :: Text), "capability" .= capability]
    UnknownCapability {capability} ->
      Aeson.object ["type" .= ("unknown-capability" :: Text), "capability" .= capability]
    MissingCapabilityIdentity ->
      Aeson.object ["type" .= ("missing-identity" :: Text)]
    CapabilityAuthorizationDenied {capability, reason} ->
      Aeson.object
        [ "type" .= ("authorization-denied" :: Text),
          "capability" .= capability,
          "reason" .= reason
        ]
    CapabilityBehaviorUnsupported {behaviorKind} ->
      Aeson.object
        [ "type" .= ("behavior-unsupported" :: Text),
          "behavior" .= behaviorKind
        ]
    DurableCapabilityOperationNotAllowed {capability, name, operationClass} ->
      Aeson.object
        [ "type" .= ("durable-operation-not-allowed" :: Text),
          "capability" .= capability,
          "tool" .= name,
          "operationClass" .= operationClass
        ]

instance FromJSON CapabilityResolutionError where
  parseJSON = Aeson.withObject "CapabilityResolutionError" \value -> do
    tag <- value .: "type"
    case (tag :: Text) of
      "duplicate-request" -> DuplicateCapabilityRequest <$> value .: "capability"
      "unknown-capability" -> UnknownCapability <$> value .: "capability"
      "missing-identity" -> pure MissingCapabilityIdentity
      "authorization-denied" ->
        CapabilityAuthorizationDenied
          <$> value .: "capability"
          <*> value .: "reason"
      "behavior-unsupported" -> CapabilityBehaviorUnsupported <$> value .: "behavior"
      "durable-operation-not-allowed" ->
        DurableCapabilityOperationNotAllowed
          <$> value .: "capability"
          <*> value .: "tool"
          <*> value .: "operationClass"
      _ -> fail ("unknown capability resolution error type: " <> show tag)

resolveCapabilityOverlays ::
  CapabilityCatalog ->
  (ResolutionSubject -> CapabilityDescriptor -> Either CapabilityResolutionError ()) ->
  ResolutionSubject ->
  [CapabilityId] ->
  Either CapabilityResolutionError ResolvedCapabilitySet
resolveCapabilityOverlays = resolveGovernedCapabilityOverlays (const False)

-- | Only an operator-installed exact adapter supplies the pure admission view.
-- Generic callers retain the historical observation-only durable gate.
resolveGovernedCapabilityOverlays ::
  (CapabilityDescriptor -> Bool) ->
  CapabilityCatalog ->
  (ResolutionSubject -> CapabilityDescriptor -> Either CapabilityResolutionError ()) ->
  ResolutionSubject ->
  [CapabilityId] ->
  Either CapabilityResolutionError ResolvedCapabilitySet
resolveGovernedCapabilityOverlays installed catalog authorize subject@ResolutionSubject {principal, mode, behavior} requested
  | null requested = Right emptyResolvedCapabilitySet
  | Just duplicate <- firstDuplicate requested = Left DuplicateCapabilityRequest {capability = duplicate}
  | principal == Nothing = Left MissingCapabilityIdentity
  | behaviorKindText behavior /= "Skill" = Left CapabilityBehaviorUnsupported {behaviorKind = behaviorKindText behavior}
  | otherwise = do
      descriptors <- traverse resolveOne requested
      traverse_ (\descriptor -> if mode == Durable && installed descriptor then Right () else admitOperationClass mode descriptor) descriptors
      traverse_ (authorize subject) descriptors
      pure (mkResolvedCapabilitySet descriptors)
  where
    resolveOne capability =
      maybe
        (Left UnknownCapability {capability})
        Right
        (lookupCapability catalog capability)

firstDuplicate :: (Ord value) => [value] -> Maybe value
firstDuplicate = go Set.empty
  where
    go _ [] = Nothing
    go seen (value : rest)
      | value `Set.member` seen = Just value
      | otherwise = go (Set.insert value seen) rest

admitOperationClass :: ExecutionMode -> CapabilityDescriptor -> Either CapabilityResolutionError ()
admitOperationClass OneOff _ = Right ()
admitOperationClass Durable CapabilityDescriptor {capability, tools} = go tools
  where
    go [] = Right ()
    go (CapabilityToolDescriptor {name, operationClass} : rest) =
      case operationClass of
        Observation -> go rest
        _ -> Left DurableCapabilityOperationNotAllowed {capability, name, operationClass}

behaviorKindText :: Behavior -> Text
behaviorKindText = \case
  ShikumiProgram {} -> "ShikumiProgram"
  Skill {} -> "Skill"
  CoordinatingSkill {} -> "Skill"
  Flow {} -> "Flow"
  CodingAgent {} -> "CodingAgent"
  Playbook {} -> "Playbook"
