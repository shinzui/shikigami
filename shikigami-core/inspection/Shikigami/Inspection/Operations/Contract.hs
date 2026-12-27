{-# LANGUAGE DataKinds #-}
{-# LANGUAGE TypeFamilies #-}
{-# LANGUAGE UndecidableInstances #-}
{-# OPTIONS_GHC -Wno-orphans #-}

module Shikigami.Inspection.Operations.Contract where

import Control.Lens ((%~), (&), (.~), (?~))
import Data.Aeson qualified as A
import Data.Aeson.Encode.Pretty qualified as Pretty
import Data.ByteString.Lazy qualified as Lazy
import Data.HashMap.Strict.InsOrd.Compat qualified as Map
import Data.OpenApi qualified as O
import Data.Proxy (Proxy (..))
import Data.SOP (I (..), NS (..))
import Data.Text (Text)
import Data.Text.Encoding qualified as Text
import Data.Time (UTCTime)
import GHC.Generics (Generic)
import Network.HTTP.Media ((//))
import Network.HTTP.Types
import Relay.Pagination.Servant.OpenApi ()
import Servant.API
import Servant.API.MultiVerb
import Servant.OpenApi (HasOpenApi (..))
import Servant.Server.Experimental.Auth (AuthServerData)
import Shikigami.AgentRun.Explanation qualified as E
import Shikigami.AgentRun.Status (lifecycleText)
import Shikigami.AgentRun.TaskGraph qualified as Graph
import Shikigami.Inspection.Operations.Authority
import Shikigami.Inspection.Operations.Reference (RunReference, parseReference)

data Problem = Problem
  {typeUri :: !Text, title :: !Text, status :: !Int, detail :: !Text, code :: !Text, retryable :: !Bool}
  deriving stock (Eq, Show, Generic)

options :: A.Options
options = A.defaultOptions {A.fieldLabelModifier = \case "typeUri" -> "type"; other -> other}

instance A.ToJSON Problem where toJSON = A.genericToJSON options

instance A.FromJSON Problem where parseJSON = A.genericParseJSON options

instance O.ToSchema Problem where declareNamedSchema = O.genericDeclareNamedSchema (O.fromAesonOptions options)

data ProblemJSON

instance Accept ProblemJSON where contentType _ = "application" // "problem+json"

instance MimeRender ProblemJSON Problem where mimeRender _ = A.encode

instance MimeUnrender ProblemJSON Problem where mimeUnrender _ = A.eitherDecode

problem :: Fault -> (Status, Problem)
problem fault =
  let (status, code, detail) = case fault of
        Invalid -> (status400, "invalid_request", "Check the request format.")
        Unauthorized -> (status401, "unauthorized", "A current operator credential is required.")
        Forbidden -> (status403, "forbidden", "This operation is not permitted.")
        Missing -> (status404, "not_found", "The resource is unavailable.")
        Conflict -> (status409, "conflict", "Refresh the resource before continuing.")
        TooLarge -> (status413, "too_large", "Reduce the request or selection size.")
        Busy -> (status429, "busy", "Retry after a delay.")
        Internal -> (status500, "internal_error", "The operation failed.")
        Unavailable -> (status503, "unavailable", "Retry after a delay.")
   in (status, Problem "about:blank" (Text.decodeUtf8 (statusMessage status)) (statusCode status) detail code (fault `elem` [Busy, Unavailable]))

type Responses a =
  '[ Respond 200 "Success" a,
     RespondAs ProblemJSON 400 "Invalid request" Problem,
     RespondAs ProblemJSON 401 "Operator credential required" Problem,
     RespondAs ProblemJSON 403 "Forbidden" Problem,
     RespondAs ProblemJSON 404 "Not found" Problem,
     RespondAs ProblemJSON 409 "Conflict" Problem,
     RespondAs ProblemJSON 413 "Too large" Problem,
     RespondAs ProblemJSON 429 "Busy" Problem,
     RespondAs ProblemJSON 500 "Internal error" Problem,
     RespondAs ProblemJSON 503 "Unavailable" Problem
   ]

data Result a = Ok !a | Refused !Fault !Problem deriving stock (Eq, Show)

refuse :: Fault -> Result a
refuse fault = Refused fault (snd (problem fault))

instance AsUnion (Responses a) (Result a) where
  toUnion = \case
    Ok body -> Z (I body)
    Refused Invalid body -> S (Z (I body))
    Refused Unauthorized body -> S (S (Z (I body)))
    Refused Forbidden body -> S (S (S (Z (I body))))
    Refused Missing body -> S (S (S (S (Z (I body)))))
    Refused Conflict body -> S (S (S (S (S (Z (I body))))))
    Refused TooLarge body -> S (S (S (S (S (S (Z (I body)))))))
    Refused Busy body -> S (S (S (S (S (S (S (Z (I body))))))))
    Refused Internal body -> S (S (S (S (S (S (S (S (Z (I body)))))))))
    Refused Unavailable body -> S (S (S (S (S (S (S (S (S (Z (I body))))))))))
  fromUnion = \case
    Z (I body) -> Ok body
    S (Z (I body)) -> Refused Invalid body
    S (S (Z (I body))) -> Refused Unauthorized body
    S (S (S (Z (I body)))) -> Refused Forbidden body
    S (S (S (S (Z (I body))))) -> Refused Missing body
    S (S (S (S (S (Z (I body)))))) -> Refused Conflict body
    S (S (S (S (S (S (Z (I body))))))) -> Refused TooLarge body
    S (S (S (S (S (S (S (Z (I body)))))))) -> Refused Busy body
    S (S (S (S (S (S (S (S (Z (I body))))))))) -> Refused Internal body
    S (S (S (S (S (S (S (S (S (Z (I body)))))))))) -> Refused Unavailable body
    S (S (S (S (S (S (S (S (S (S impossible))))))))) -> case impossible of {}

data Limits = Limits {requestBytes :: !Int, responseBytes :: !Int, subscriptions :: !Int, frameBytes :: !Int}
  deriving stock (Eq, Show, Generic)
  deriving anyclass (A.ToJSON, A.FromJSON, O.ToSchema)

data Disabled = Disabled {operation :: !Text, reason :: !Text}
  deriving stock (Eq, Show, Generic)
  deriving anyclass (A.ToJSON, A.FromJSON, O.ToSchema)

data Capabilities = Capabilities
  { deployment :: !Text,
    major :: !Int,
    serverTime :: !UTCTime,
    operations :: ![Text],
    feeds :: ![Text],
    limits :: !Limits,
    disabled :: ![Disabled]
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (A.ToJSON, A.FromJSON, O.ToSchema)

type Operator = AuthProtect "operations"

type instance AuthServerData Operator = Scope

instance (HasOpenApi api) => HasOpenApi (Operator :> api) where
  toOpenApi _ =
    toOpenApi (Proxy @api)
      & O.components . O.securitySchemes .~ O.SecurityDefinitions (Map.singleton "operator" (O.SecurityScheme (O.SecuritySchemeHttp (O.HttpSchemeBearer Nothing)) Nothing))
      & O.allOperations . O.security .~ [O.SecurityRequirement (Map.singleton "operator" [])]

instance FromHttpApiData RunReference where
  parseUrlPiece = maybe (Left "invalid run reference") Right . parseReference

instance O.ToParamSchema RunReference where
  toParamSchema _ = O.toParamSchema (Proxy @Text) & O.pattern ?~ "^run_[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"

instance O.ToSchema E.Key

instance O.ToSchema E.Edge

instance O.ToSchema E.Coverage

data VisibleNode = VisibleNode
  {key :: !E.Key, state :: !Text, reason :: !Text, deadline :: !(Maybe UTCTime)}
  deriving stock (Generic)
  deriving anyclass (A.ToJSON, O.ToSchema)

data RunGraph = RunGraph
  { root :: !E.Key,
    observedAt :: !UTCTime,
    lifecycle :: !Text,
    coverage :: !E.Coverage,
    nodes :: ![VisibleNode],
    edges :: ![E.Edge]
  }
  deriving stock (Generic)
  deriving anyclass (A.ToJSON, O.ToSchema)

runGraph :: Graph.Graph -> RunGraph
runGraph graph =
  let e = Graph.view graph
   in RunGraph e.root e.observedAt (lifecycleText e.lifecycle) e.coverage [VisibleNode n.key n.state n.reason n.deadline | n <- e.nodes] e.edges

data Routes mode = Routes
  { capabilities :: mode :- "capabilities" :> Operator :> MultiVerb 'GET '[JSON] (Responses Capabilities) (Result Capabilities),
    graph :: mode :- "runs" :> Capture "run" RunReference :> "graph" :> Operator :> Description "Operator-only live observation of one run. Exempt from entity batch lookup because this is a fresh graph snapshot." :> MultiVerb 'GET '[JSON] (Responses RunGraph) (Result RunGraph)
  }
  deriving stock (Generic)

type API = "v1" :> "shikigami" :> "ops" :> NamedRoutes Routes

renderContract :: Lazy.ByteString
renderContract = Pretty.encodePretty' Pretty.defConfig {Pretty.confCompare = compare, Pretty.confIndent = Pretty.Spaces 2} doc <> "\n"
  where
    doc =
      toOpenApi (Proxy @API)
        & O.info . O.title .~ "Shikigami Operations"
        & O.info . O.version .~ "1.0.0"
        & O.paths %~ Map.mapWithKey assign
    assign path item =
      item
        & O.get
          %~ fmap
            ( O.operationId ?~ case path of
                "/v1/shikigami/ops/capabilities" -> "getCapabilities"
                "/v1/shikigami/ops/runs/{run}/graph" -> "getRunGraph"
                _ -> error "missing operations id"
            )
