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
module Shikigami.Agent.Command.FrontDoor
  ( stockFrontDoor,
    stockLegacyVerbs,
    runFrontDoor,
  )
where

import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Shikigami.Agent.Command (agentRunRoleInfo, localPlaneRoleInfo, runBehaviorRoleInfo)
import Shikigami.Agent.Command.Launch (runLaunchAs)
import Shikigami.App.Cli (ExecutableName, mkExecutableName, shikigamiProgramName)
import Shikigami.App.Cli.FrontDoor
import Shikigami.App.Cli.FrontDoor.Run (runFrontDoor)
import Shikigami.App.Role (runRoleAs)

-- | The table. Its words and names are literals, so a construction error is a
-- programming error; "Shikigami.Agent.FrontDoorSpec" forces it.
stockFrontDoor :: FrontDoor
stockFrontDoor =
  either (error . Text.unpack) id do
    routes <-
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
    verbs <- traverse mkCommandWord stockLegacyVerbs
    mkFrontDoor
      shikigamiProgramName
      "Run and operate declared agents"
      routes
      (Just LegacyVerbs {target = LegacyExternal (executable "shikigami-admin"), verbs = Set.fromList verbs})
      -- Other processes start these by name: the coding-agent runner, the
      -- gate hook and the MCP bridge.
      [executable "shikigami-local", executable "shikigami-agent-launch"]
  where
    plane word route = (,route) <$> mkCommandWord word
    executable :: Text -> ExecutableName
    executable = either (error . Text.unpack) id . mkExecutableName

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
