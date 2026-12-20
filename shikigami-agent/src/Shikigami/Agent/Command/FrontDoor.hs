-- | The stock @shikigami@ command: one front door over every plane.
--
-- @shikigami local@ and the three @shikigami agent@ commands run in this
-- process, because this package links them. Every other plane is an
-- executable of the package that owns it, reached by replacing this process with it, so installing
-- @shikigami@ never links the server stack (docs/adr/0003, docs/adr/0145).
--
-- The legacy verbs are exactly the commands the administration command listed
-- at its root when its help was pinned as the stable surface @cli-shikigami@
-- (tag @api-baseline-v1@). The list is frozen: a verb the administration
-- command gains later is reached only as @shikigami admin VERB@.
--
-- A distribution's command is the same table with @agent run@ and the
-- administration plane composed with its packs ('distributionFrontDoor').
module Shikigami.Agent.Command.FrontDoor
  ( stockFrontDoor,
    stockRoutes,
    stockLegacyVerbs,
    stockHelpers,
    Distribution (..),
    distributionFrontDoor,
    runFrontDoor,
  )
where

import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Shikigami.Agent.Command (agentRunRoleInfo, agentRunRoleInfoWith, localPlaneRoleInfo, runBehaviorRoleInfo)
import Shikigami.Agent.Command.Launch (runLaunchAs)
import Shikigami.App.Cli (ExecutableName, ProgramName, mkExecutableName, shikigamiProgramName)
import Shikigami.App.Cli.FrontDoor
import Shikigami.App.Cli.FrontDoor.Run (runFrontDoor)
import Shikigami.App.Role (runRoleAs)
import Shikigami.Flow.Pack (FlowPack)

-- | The stock command. Its words and names are literals, so a construction
-- error is a programming error; "Shikigami.Agent.FrontDoorSpec" forces it.
stockFrontDoor :: FrontDoor
stockFrontDoor =
  either (error . Text.unpack) id do
    verbs <- traverse mkCommandWord stockLegacyVerbs
    mkFrontDoor
      shikigamiProgramName
      "Run and operate declared agents"
      stockRoutes
      (Just LegacyVerbs {target = LegacyExternal (executable "shikigami-admin"), verbs = Set.fromList verbs})
      stockHelpers

-- | The stock planes, in help order.
stockRoutes :: NonEmpty (CommandWord, Route)
stockRoutes =
  either (error . Text.unpack) id $
    sequence
      ( plane "local" (Native "Routine agents on this machine, under your own authority" \name arguments -> runRoleAs name arguments localPlaneRoleInfo)
          :| [ plane "agent" . Group "Run one declared agent once"
                 =<< sequence
                   ( plane "run" (Native "Run an agent with the durable workflow and memory lifecycle" \name arguments -> runRoleAs name arguments agentRunRoleInfo)
                       :| [ plane "behavior" (Native "Run an agent's behavior once, with no database" \name arguments -> runRoleAs name arguments runBehaviorRoleInfo),
                            plane "launch" (Native "Open a foreground coding-agent session" runLaunchAs)
                          ]
                   ),
               plane "admin" (External "Operate a deployed service through its database" (executable "shikigami-admin") "shikigami-server"),
               plane "api" (External "Ask a deployed service over HTTP" (executable "shikigami-client") "shikigami-client"),
               plane "db" (External "Inspect and migrate the database schema" (executable "shikigami-migrate") "shikigami-migrations")
             ]
      )
  where
    plane word route = (,route) <$> mkCommandWord word

-- | Executables @version@ reports besides the routes' own. Other processes
-- start these by name: the coding-agent runner, the gate hook and the MCP
-- bridge.
stockHelpers :: [ExecutableName]
stockHelpers = [executable "shikigami-local", executable "shikigami-agent-launch"]

executable :: Text -> ExecutableName
executable = either (error . Text.unpack) id . mkExecutableName

-- | What a distribution supplies to its command.
data Distribution = Distribution
  { -- | The packs @agent run@ is composed with.
    packs :: ![FlowPack],
    -- | The administration command composed with the distribution's packs.
    -- It is handed over as a value because this package may not link the
    -- server package (docs/adr/0003).
    admin :: !NativeCommand,
    -- | The names of the administration verbs the packs contribute.
    packVerbs :: !(Set CommandWord)
  }

-- | The stock table with @agent run@ and the administration plane replaced by
-- the distribution's, each keeping its stock summary. Top-level
-- administration spellings, the stock frozen list and the packs' verbs, run
-- the distribution's administration command in process. A pack verb named
-- like a plane or a front-door verb is refused.
distributionFrontDoor :: ProgramName -> Text -> Distribution -> Either Text FrontDoor
distributionFrontDoor name summary distribution = do
  stock <- traverse mkCommandWord stockLegacyVerbs
  mkFrontDoor
    name
    summary
    (fmap composed stockRoutes)
    (Just LegacyVerbs {target = LegacyNative distribution.admin, verbs = Set.fromList stock <> distribution.packVerbs})
    stockHelpers
  where
    composed (word, route) = case (commandWordText word, route) of
      ("admin", External text _ _) -> (word, Native text distribution.admin)
      ("agent", Group text children) -> (word, Group text (fmap composedAgent children))
      _ -> (word, route)
    composedAgent (word, route) = case (commandWordText word, route) of
      ("run", Native text _) -> (word, Native text \invoked arguments -> runRoleAs invoked arguments (agentRunRoleInfoWith distribution.packs))
      _ -> (word, route)

-- | The commands @api-baseline/goldens/cli/shikigami.txt@ listed before the
-- front door took the name, in that order.
stockLegacyVerbs :: [Text]
stockLegacyVerbs =
  [ "validate",
    "render-lifecycle",
    "flows",
    "enqueue-run",
    "resolve-approval",
    "grants",
    "agents",
    "runs",
    "resources",
    "executions",
    "workers",
    "objectives",
    "mandates",
    "record",
    "directory",
    "wf",
    "timer",
    "outbox",
    "inbox",
    "pgmq",
    "projection",
    "shard",
    "snapshot",
    "stream",
    "replay-audit",
    "rebuild",
    "aggregate"
  ]
