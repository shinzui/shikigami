-- | What the local operator granted one declaration on one repository.
--
-- A grant has two sources, which yield the same sealed 'LocalGrant': an
-- explicit entry in the approvals file, or a one-time confirmation in a
-- terminal stored under the digest of the declaration and the repository
-- (ADR-124). The store lives under the operator's state directory, outside
-- every workspace, so an agent cannot write its own grant, and an edited
-- declaration asks again because its digest changes.
module Shikigami.Trust.LocalOperator.Grant
  ( -- * Requests
    GrantRequest (..),
    requestedGrant,
    requestedGrantAt,
    proposeBudget,
    renderGrantRequest,
    renderGrantRequests,

    -- * Grants
    GrantDigest,
    grantDigest,
    grantDigestAt,
    grantDigestText,
    shortDigest,
    GrantSource (..),
    LocalGrant,
    grantEntry,

    -- * The store
    GrantStore (..),
    GrantError (..),
    openGrantStore,
    defaultStateDirectory,

    -- * Resolution
    Interaction (..),
    GrantRefusal (..),
    renderGrantRefusal,
    resolveGrant,
    confirmGrant,
    BatchGrantFailure (..),
    confirmGrants,
    grantsForAgent,
  )
where

import Control.Exception (IOException, try)
import Control.Monad (mfilter)
import Data.Aeson (FromJSON, ToJSON, Value, object, (.:), (.:?), (.=))
import Data.Aeson qualified as Aeson
import Data.Bifunctor (first)
import Data.ByteString.Lazy qualified as LazyByteString
import Data.List (isSuffixOf)
import Data.List.NonEmpty (NonEmpty (..))
import Data.List.NonEmpty qualified as NonEmpty
import Data.Maybe (isNothing)
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Time (UTCTime, getCurrentTime)
import GHC.Generics (Generic)
import GHC.Records (HasField (..))
import Shikigami.Agent.Decl (AgentDecl (..), codingAgentAccessOf, declaredToolCapabilities, requestedOverlays)
import Shikigami.Agent.Name (AgentName, agentNameText, mkAgentName)
import Shikigami.Capability.Declared (cliTools, mcpRequests, renderCliToolDecl)
import Shikigami.Capability.Mcp (McpToolRequest (..), mcpServerIdText, mcpToolNameText)
import Shikigami.Capability.Overlay (CapabilityId, capabilityIdText, mkCapabilityId)
import Shikigami.CodingAgent.Types (CodingAgentStep (..), accessText, providerText)
import Shikigami.Decision.Contract (versionedDigest)
import Shikigami.Record (RecordEntry, mkRecordEntry, mkRecordKind, recordErrorText)
import Shikigami.Repository (RepositoryId, repositoryId, repositoryIdText)
import Shikigami.Trust.LocalOperator.Approvals
import Shikigami.Workspace.SiteValue (WorkspaceSite (..), isCentralSite, workspaceSiteText)
import System.Directory (XdgDirectory (XdgState), createDirectoryIfMissing, doesFileExist, getXdgDirectory, listDirectory, removeFile, renameFile)
import System.FilePath ((</>))
import System.Posix.Files (setFileMode)

-- | What a declaration asks for on a repository. Pure, derived from the
-- declaration; the budget is what a confirmation would grant.
data GrantRequest = GrantRequest
  { agent :: !AgentName,
    repository :: !LocalRepository,
    placement :: !WorkspacePlacement,
    capabilities :: !(Set CapabilityId),
    -- | The vendor coding tool and access a @CodingAgent@ declaration asks
    -- to launch.
    codingAgent :: !(Maybe (Text, Text)),
    -- | Each declared CLI tool, rendered with its executable and patterns.
    tools :: ![Text],
    budget :: !Budget,
    -- | Where the run's workspace lives; 'CentralSite' for this host.
    site :: !WorkspaceSite
  }
  deriving stock (Eq, Show)

-- | What a declaration asks for on a repository on this host.
requestedGrant :: AgentDecl -> LocalRepository -> GrantRequest
requestedGrant = requestedGrantAt CentralSite

-- | What a declaration asks for on a repository whose workspace lives at
-- the given site.
requestedGrantAt :: WorkspaceSite -> AgentDecl -> LocalRepository -> GrantRequest
requestedGrantAt site decl@AgentDecl {name, behavior, tools} repository =
  GrantRequest
    { site,
      agent = name,
      repository,
      placement = repository.placement,
      capabilities = Set.fromList (requestedOverlays decl <> declaredToolCapabilities decl),
      codingAgent = (\(provider, access) -> (providerText provider, accessText access)) <$> codingAgentAccessOf behavior,
      tools = (renderCliToolDecl <$> cliTools tools) <> [mcpServerIdText request.server <> " (MCP): " <> Text.intercalate ", " (mcpToolNameText <$> foldr (:) [] request.tools) | request <- mcpRequests tools],
      budget = defaultBudget
    }

-- | Show and grant a caller's own bounded budget instead of 'defaultBudget'.
proposeBudget :: Budget -> GrantRequest -> GrantRequest
proposeBudget proposed GrantRequest {agent, repository, placement, capabilities, codingAgent, tools, site} = GrantRequest {agent, repository, placement, capabilities, codingAgent, tools, budget = proposed, site}

renderGrantRequest :: GrantRequest -> Text
renderGrantRequest = renderGrantRequests . (:| [])

-- | One request for one declaration on several repositories: what is common
-- once, and one line per repository with its checkout and placement.
renderGrantRequests :: NonEmpty GrantRequest -> Text
renderGrantRequests requests@(GrantRequest {agent, capabilities, codingAgent, tools, site, budget = Budget {modelAttempts, toolAttempts, tokens, minutes}} :| others) =
  Text.unlines
    ( ["local-operator: " <> agentNameText agent <> " asks for"]
        <> repositories
        <> ["  site         " <> workspaceSiteText site | not (isCentralSite site)]
        <> maybe [] (\(provider, access) -> ["  coding agent " <> provider <> " with " <> access <> " access, unattended"]) codingAgent
        <> (("  tool         " <>) <$> tools)
        <> [ "  capabilities " <> if Set.null capabilities then "none" else Text.intercalate ", " (capabilityIdText <$> Set.toList capabilities),
             "  budget       "
               <> Text.pack (show modelAttempts)
               <> " model attempts, "
               <> Text.pack (show toolAttempts)
               <> " tool attempts, "
               <> Text.pack (show tokens)
               <> " tokens, "
               <> Text.pack (show minutes)
               <> " minutes"
               <> (if null others then "" else " for each run")
           ]
    )
  where
    repositories
      | null others = concat [["  repository   " <> named request, "  placement    " <> placementText request.placement] | request <- NonEmpty.toList requests]
      | otherwise =
          ("  repositories " <> Text.pack (show (length requests)))
            : ["    " <> named request <> ", " <> placementText request.placement | request <- NonEmpty.toList requests]
    named request = repositoryIdText request.repository.identity <> " (" <> Text.pack request.repository.source <> ")"

-- | @versionedDigest "shikigami.local-grant/1"@ over the declaration's
-- journal JSON and the repository identity.
newtype GrantDigest = GrantDigest Text
  deriving stock (Eq, Ord, Show)
  deriving newtype (ToJSON)

grantDigest :: AgentDecl -> LocalRepository -> GrantDigest
grantDigest = grantDigestAt CentralSite

-- | The digest of a grant at a site. A central grant's digest is
-- 'grantDigest''s; a pack site adds its text to the digested value, so a
-- grant at one site never covers another.
grantDigestAt :: WorkspaceSite -> AgentDecl -> LocalRepository -> GrantDigest
grantDigestAt site decl repository =
  GrantDigest (Text.replace ":" "-" digested)
  where
    digested = case site of
      CentralSite -> versionedDigest "shikigami.local-grant/1" (Aeson.toJSON decl, repositoryIdText repository.identity)
      PackSite _ _ -> versionedDigest "shikigami.local-grant/1" (Aeson.toJSON decl, repositoryIdText repository.identity, workspaceSiteText site)

grantDigestText :: GrantDigest -> Text
grantDigestText (GrantDigest value) = value

-- | The first twelve hex digits, for display and @shikigami-local revoke@.
shortDigest :: GrantDigest -> Text
shortDigest (GrantDigest value) = Text.take 12 (Text.drop 1 (Text.dropWhile (/= '-') value))

data GrantSource
  = FromApprovalsFile
  | ConfirmedByOperator !UTCTime
  deriving stock (Eq, Show)

-- | A sealed grant. Read it through its views: @agent@, @repository@,
-- @source@ (the checkout), @placement@, @capabilities@, @rules@, @budget@,
-- @grantedBy@, @digest@ and @site@.
-- Positional so that only this module builds a grant; the views below are
-- the read interface.
data LocalGrant
  = LocalGrant
      !AgentName
      !RepositoryId
      !FilePath
      !WorkspacePlacement
      !(Set CapabilityId)
      ![ApprovedRule]
      !Budget
      !GrantSource
      !GrantDigest
      !WorkspaceSite
  deriving stock (Eq, Show)

instance HasField "agent" LocalGrant AgentName where getField (LocalGrant agent _ _ _ _ _ _ _ _ _) = agent

instance HasField "repository" LocalGrant RepositoryId where getField (LocalGrant _ repository _ _ _ _ _ _ _ _) = repository

instance HasField "source" LocalGrant FilePath where getField (LocalGrant _ _ checkout _ _ _ _ _ _ _) = checkout

instance HasField "placement" LocalGrant WorkspacePlacement where getField (LocalGrant _ _ _ placement _ _ _ _ _ _) = placement

instance HasField "capabilities" LocalGrant (Set CapabilityId) where getField (LocalGrant _ _ _ _ capabilities _ _ _ _ _) = capabilities

instance HasField "rules" LocalGrant [ApprovedRule] where getField (LocalGrant _ _ _ _ _ rules _ _ _ _) = rules

instance HasField "budget" LocalGrant Budget where getField (LocalGrant _ _ _ _ _ _ budget _ _ _) = budget

instance HasField "grantedBy" LocalGrant GrantSource where getField (LocalGrant _ _ _ _ _ _ _ grantedBy _ _) = grantedBy

instance HasField "digest" LocalGrant GrantDigest where getField (LocalGrant _ _ _ _ _ _ _ _ digest _) = digest

instance HasField "site" LocalGrant WorkspaceSite where getField (LocalGrant _ _ _ _ _ _ _ _ _ site) = site

-- | The @authority.granted@ record entry for a grant. It names the digest,
-- the repository, the capabilities and the budget, never a rule's arguments.
grantEntry :: LocalGrant -> Either Text RecordEntry
grantEntry grant = do
  kind <- mkRecordKind "authority.granted"
  first recordErrorText (mkRecordEntry kind (storedJson grant))

storedJson :: LocalGrant -> Value
storedJson (LocalGrant grantAgent grantRepository grantCheckout grantPlacement grantCapabilities grantRules grantBudget grantSource grantDigestValue grantSite) =
  object $
    ["site" .= grantSite | not (isCentralSite grantSite)]
      <> [ "digest" .= grantDigestValue,
           "agent" .= agentNameText grantAgent,
           "repository" .= repositoryIdText grantRepository,
           "checkout" .= grantCheckout,
           "placement" .= grantPlacement,
           "capabilities" .= (capabilityIdText <$> Set.toList grantCapabilities),
           "rules" .= ((\rule -> ruleNameText rule.name) <$> grantRules),
           "budget" .= grantBudget,
           "grantedBy" .= case grantSource of
             FromApprovalsFile -> "approvals-file" :: Text
             ConfirmedByOperator _ -> "operator-confirmation",
           "confirmedAt" .= case grantSource of
             FromApprovalsFile -> Nothing
             ConfirmedByOperator at -> Just at
         ]

data StoredGrant = StoredGrant
  { digest :: !Text,
    agent :: !Text,
    repository :: !Text,
    checkout :: !FilePath,
    placement :: !WorkspacePlacement,
    capabilities :: ![Text],
    budget :: !Budget,
    confirmedAt :: !UTCTime,
    site :: !WorkspaceSite
  }
  deriving stock (Generic)

instance FromJSON StoredGrant where
  parseJSON = Aeson.withObject "StoredGrant" \value ->
    StoredGrant
      <$> value .: "digest"
      <*> value .: "agent"
      <*> value .: "repository"
      <*> value .: "checkout"
      <*> value .: "placement"
      <*> value .: "capabilities"
      <*> value .: "budget"
      <*> value .: "confirmedAt"
      <*> (value .:? "site" >>= maybe (pure CentralSite) pure)

data GrantError
  = GrantStoreUnavailable !Text
  | GrantFileInvalid !FilePath !Text
  deriving stock (Eq, Show)

-- | Confirmed grants, one JSON file per digest, mode 0600, under a 0700
-- directory.
data GrantStore = GrantStore
  { lookup :: !(GrantDigest -> IO (Either GrantError (Maybe LocalGrant))),
    save :: !(LocalGrant -> IO (Either GrantError ())),
    list :: !(IO (Either GrantError [LocalGrant])),
    revoke :: !(Text -> IO (Either GrantError [GrantDigest]))
  }

-- | @$XDG_STATE_HOME/shikigami@: grants, worktrees, locks and the one-off
-- record live here.
defaultStateDirectory :: IO FilePath
defaultStateDirectory = getXdgDirectory XdgState "shikigami"

openGrantStore :: FilePath -> IO (Either GrantError GrantStore)
openGrantStore stateDirectory = do
  let directory = stateDirectory </> "grants"
  prepared <- try do
    createDirectoryIfMissing True directory
    setFileMode directory 0o700
  pure case prepared of
    Left (problem :: IOException) -> Left (GrantStoreUnavailable (Text.pack (show problem)))
    Right () ->
      Right
        GrantStore
          { lookup = \(GrantDigest value) -> do
              let path = directory </> (Text.unpack value <> ".json")
              exists <- doesFileExist path
              if exists then fmap Just <$> readGrant path else pure (Right Nothing),
            save = \grant -> do
              let GrantDigest value = grant.digest
                  path = directory </> (Text.unpack value <> ".json")
                  temporary = path <> ".tmp"
              written <- try do
                LazyByteString.writeFile temporary (Aeson.encode (storedJson grant))
                setFileMode temporary 0o600
                renameFile temporary path
              pure (first (\(problem :: IOException) -> GrantStoreUnavailable (Text.pack (show problem))) written),
            list = do
              entries <- try (listDirectory directory)
              case entries of
                Left (problem :: IOException) -> pure (Left (GrantStoreUnavailable (Text.pack (show problem))))
                Right names -> sequence <$> mapM (readGrant . (directory </>)) (filter (".json" `isSuffixOf`) names),
            revoke = \prefix -> do
              entries <- try (listDirectory directory)
              case entries of
                Left (problem :: IOException) -> pure (Left (GrantStoreUnavailable (Text.pack (show problem))))
                Right names -> do
                  let matching = [name | name <- names, ".json" `isSuffixOf` name, prefix `Text.isInfixOf` Text.pack name, Text.length prefix >= 8]
                  mapM_ (removeFile . (directory </>)) matching
                  pure (Right (GrantDigest . Text.dropEnd 5 . Text.pack <$> matching))
          }
  where
    readGrant path = do
      contents <- try (LazyByteString.readFile path)
      pure case contents of
        Left (problem :: IOException) -> Left (GrantStoreUnavailable (Text.pack (show problem)))
        Right bytes -> case Aeson.eitherDecode bytes of
          Left detail -> Left (GrantFileInvalid path (Text.pack detail))
          Right stored -> fromStored path stored
    fromStored path StoredGrant {digest, agent, repository, checkout, placement, capabilities, budget, confirmedAt, site} =
      first (GrantFileInvalid path) do
        agentName <- either Left Right (mkAgentNameText agent)
        ids <- traverse (first (Text.pack . show) . mkCapabilityId) capabilities
        pure (LocalGrant agentName (repositoryId repository) checkout placement (Set.fromList ids) [] budget (ConfirmedByOperator confirmedAt) (GrantDigest digest) site)
    mkAgentNameText = mkAgentName

-- | Whether the command may ask. Only a command whose standard input and
-- output are both terminals, and which was not given @--no-confirm@, asks.
data Interaction
  = Interactive !(Text -> IO Bool)
  | Unattended

data GrantRefusal
  = -- | Nothing granted this declaration on this repository and the command
    -- could not ask.
    NoStoredGrant !GrantDigest !RepositoryId !WorkspaceSite
  | OperatorDeclined
  | -- | The approvals-file entry does not list these requested capabilities.
    RequestExceedsApproval !(Set CapabilityId)
  | GrantUnavailable !Text
  deriving stock (Eq, Show)

renderGrantRefusal :: GrantRefusal -> Text
renderGrantRefusal = \case
  NoStoredGrant _ repository site ->
    "no stored grant for this declaration on "
      <> repositoryIdText repository
      <> atSite site
      <> "; confirm it once in a terminal with: shikigami local grants add <DECLARATION> --in "
      <> repositoryIdText repository
      <> siteOption site
  OperatorDeclined -> "the operator declined the grant"
  RequestExceedsApproval missing -> "the declaration requests capabilities its approval does not list: " <> Text.intercalate ", " (capabilityIdText <$> Set.toList missing)
  GrantUnavailable detail -> "the grant could not be read or recorded: " <> detail
  where
    atSite site = if isCentralSite site then "" else " at site " <> workspaceSiteText site
    siteOption site = if isCentralSite site then "" else " --site " <> workspaceSiteText site

-- | Resolve the grant of a declaration on a repository, in order: an
-- approvals-file entry (never prompted); a stored confirmation under the
-- declaration's digest; a confirmation asked now when 'Interactive', which is
-- recorded (through the supplied recorder, before it is stored) and saved; or
-- 'NoStoredGrant'.
--
-- The approvals file grants only on this host: for a pack site only a stored
-- or freshly confirmed grant at that site's digest counts, so neither a file
-- entry nor a central confirmation ever covers a machine.
resolveGrant ::
  Interaction ->
  LocalApprovals ->
  GrantStore ->
  (LocalGrant -> IO (Either Text ())) ->
  WorkspaceSite ->
  AgentDecl ->
  LocalRepository ->
  IO (Either GrantRefusal LocalGrant)
resolveGrant interaction approvals store recordGrant site decl repository =
  case (if isCentralSite site then approvalFor approvals request.agent repository else Nothing) of
    Just approval -> do
      let missing = request.capabilities `Set.difference` approval.capabilities
      pure
        if Set.null missing
          then Right (fromApproval approval)
          else Left (RequestExceedsApproval missing)
    Nothing ->
      store.lookup digest >>= \case
        Left problem -> pure (Left (GrantUnavailable (renderGrantError problem)))
        Right (Just stored) -> pure (Right stored)
        Right Nothing -> case interaction of
          Unattended -> pure (Left (NoStoredGrant digest repository.identity site))
          Interactive ask -> confirmGrant ask store recordGrant site decl repository
  where
    request = requestedGrantAt site decl repository
    digest = grantDigestAt site decl repository
    fromApproval approval =
      LocalGrant request.agent repository.identity repository.source repository.placement approval.capabilities approval.rules (maybe defaultBudget id approval.budget) FromApprovalsFile digest site

-- | Show what the declaration asks for on the repository, under the
-- repository's placement, and on a yes record the grant (before it is stored)
-- and store it, replacing any earlier confirmation of the same declaration on
-- the same repository. @shikigami-local grant@ calls this directly, so a grant
-- is confirmed without starting a run (FRIC-102) and with the placement the
-- operator chose (FRIC-103).
confirmGrant ::
  (Text -> IO Bool) ->
  GrantStore ->
  (LocalGrant -> IO (Either Text ())) ->
  WorkspaceSite ->
  AgentDecl ->
  LocalRepository ->
  IO (Either GrantRefusal LocalGrant)
confirmGrant ask store recordGrant site decl repository = do
  accepted <- ask (renderGrantRequest request)
  if not accepted
    then pure (Left OperatorDeclined)
    else storeConfirmed store recordGrant site decl repository
  where
    request = requestedGrantAt site decl repository

-- | Record, then store, a grant the operator just confirmed.
storeConfirmed :: GrantStore -> (LocalGrant -> IO (Either Text ())) -> WorkspaceSite -> AgentDecl -> LocalRepository -> IO (Either GrantRefusal LocalGrant)
storeConfirmed store recordGrant site decl repository = do
  now <- getCurrentTime
  let request = requestedGrantAt site decl repository
      grant = LocalGrant request.agent repository.identity repository.source request.placement request.capabilities [] request.budget (ConfirmedByOperator now) (grantDigestAt site decl repository) site
  recordGrant grant >>= \case
    Left problem -> pure (Left (GrantUnavailable problem))
    Right () -> either (Left . GrantUnavailable . renderGrantError) (const (Right grant)) <$> store.save grant

-- | Why a batch confirmation ended early: the grants it had stored by then,
-- and the repository it could not grant, when one is to blame.
data BatchGrantFailure = BatchGrantFailure
  { stored :: ![LocalGrant],
    failedTarget :: !(Maybe RepositoryId),
    reason :: !GrantRefusal
  }
  deriving stock (Eq, Show)

-- | Show one request, and on a yes record and store one grant per
-- repository. A no grants nothing. A grant already stored for a repository
-- under the same placement is left as it is and is not asked for again, so a
-- batch that failed partway asks only for the rest when repeated.
confirmGrants ::
  (Text -> IO Bool) ->
  GrantStore ->
  (LocalGrant -> IO (Either Text ())) ->
  AgentDecl ->
  NonEmpty LocalRepository ->
  IO (Either BatchGrantFailure (NonEmpty LocalGrant))
confirmGrants ask store recordGrant decl repositories =
  -- Read every stored grant before asking for any.
  traverse held (NonEmpty.nubBy (\one two -> one.identity == two.identity) repositories) >>= \looked -> case sequence looked of
    Left problem -> pure (Left problem)
    Right targets -> case NonEmpty.nonEmpty [repository | (repository, Nothing) <- NonEmpty.toList targets] of
      Nothing -> storeAll [] targets
      Just missing -> do
        accepted <- ask (renderGrantRequests (requestedGrant decl <$> missing))
        if accepted
          then storeAll [] targets
          else pure (Left BatchGrantFailure {stored = [], failedTarget = Nothing, reason = OperatorDeclined})
  where
    held repository =
      store.lookup (grantDigest decl repository) >>= \case
        Left problem -> pure (Left (failure [] repository (GrantUnavailable (renderGrantError problem))))
        Right found -> pure (Right (repository, mfilter (\grant -> grant.placement == repository.placement) found))
    storeAll done ((repository, existing) :| rest) =
      maybe (storeConfirmed store recordGrant CentralSite decl repository) (pure . Right) existing >>= \case
        Left problem -> pure (Left (failure done repository problem))
        Right grant -> case NonEmpty.nonEmpty rest of
          Nothing -> pure (Right (grant :| []))
          Just more -> fmap (NonEmpty.cons grant) <$> storeAll (done <> [grant | isNothing existing]) more
    failure done repository reason = BatchGrantFailure {stored = done, failedTarget = Just repository.identity, reason}

renderGrantError :: GrantError -> Text
renderGrantError = \case
  GrantStoreUnavailable detail -> detail
  GrantFileInvalid path detail -> Text.pack path <> ": " <> detail

-- | Every stored grant of one agent. A scheduled run carries no repository,
-- so its composition takes the repository from the agent's single grant.
grantsForAgent :: GrantStore -> AgentName -> IO (Either GrantError [LocalGrant])
grantsForAgent store agent = fmap (filter (\grant -> grant.agent == agent)) <$> store.list
