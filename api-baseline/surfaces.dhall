{- The inventory of Shikigami's public surfaces.

   An owning plan adds its entry here, in report mode, in the commit that ships
   its surface. `just api-baseline` checks every entry against its pin, and
   `just api-baseline-pin <name>` re-pins one after a deliberate, reviewed
   change. A freeze sets `stability` and turns `enforcement` to Enforce.

   Policy: docs/architecture/api-baseline.md
-}
let S = ./Surface.dhall

let masterPlan =
      "docs/masterplans/22-rebuild-shikigami-as-a-kernel-where-use-cases-are-declared-not-coded.md"

let packPlan =
      "docs/plans/130-move-the-extension-boundary-out-of-shikigami-core-with-flow-packs-and-an-architecture-fitness-check.md"

let portsPlan =
      "docs/plans/133-give-the-kernel-its-own-action-record-output-approval-and-trigger-contracts-with-local-adapters.md"

let bindingPlan =
      "docs/plans/135-move-the-kikan-service-bindings-out-of-shikigami-core-and-compose-a-kikan-distribution.md"

let danwaPlan =
      "docs/plans/179-move-danwa-and-the-kafka-intake-out-of-the-kikan-binding.md"

let baselinePlan =
      "docs/plans/136-freeze-the-v1-api-baseline-with-a-surface-inventory-and-compatibility-checks.md"

let operatorPlan =
      "docs/plans/126-run-declared-agents-on-the-operator-s-own-machine-through-a-local-operator-trust-tier.md"

let toolsPlan =
      "docs/plans/128-let-agents-declare-cli-tools-and-mcp-servers-with-authority-attached-to-the-declaration.md"

let schemaPlan =
      "docs/plans/147-publish-the-dhall-schemas-as-a-pinned-shikigami-schema-repository.md"

let playbookPlan =
      "docs/plans/129-execute-dhall-declared-playbooks-with-fan-out-approval-gates-and-learning-capture.md"

-- shikigami-local's verbs: the local-operator commands (EP-1), the declared-tool
-- checks (EP-3; there is no separate shikigami-tools executable), the playbook
-- check (EP-4), the approval inbox (EP-8) and the routine-agent commands (EP-9).
-- gate, mcp-bridge and tool-attempt are internal hooks, not operator commands:
-- they still parse but are hidden from help (plan 150), so no golden names them.
let localVerbs =
      [ [] : List Text
      , [ "new" ]
      , [ "run" ]
      , [ "runs" ]
      , [ "runs", "list" ]
      , [ "runs", "explain" ]
      , [ "runs", "watch" ]
      , [ "runs", "usage" ]
      , [ "conversations" ]
      , [ "conversations", "usage" ]
      , [ "runs", "show" ]
      , [ "grants" ]
      , [ "grants", "list" ]
      , [ "grants", "add" ]
      , [ "grants", "revoke" ]
      , [ "doctor" ]
      , [ "up" ]
      , [ "approvals" ]
      , [ "approvals", "pending" ]
      , [ "approvals", "show" ]
      , [ "approvals", "resolve" ]
      , [ "grant" ]
      , [ "revoke" ]
      , [ "ledger" ]
      , [ "tools" ]
      , [ "mcp" ]
      , [ "playbook", "validate" ]
      , [ "schema" ]
      , [ "schema", "pin" ]
      , [ "schema", "upgrade" ]
      ]

let adminVerbs =
      [ [] : List Text
      , [ "validate" ]
      , [ "render-lifecycle" ]
      , [ "flows" ]
      , [ "enqueue-run" ]
      , [ "resolve-approval" ]
      , [ "grants" ]
      , [ "agents" ]
      , [ "runs" ]
      , [ "runs", "show" ]
      , [ "resources" ]
      , [ "executions" ]
      , [ "workers" ]
      , [ "objectives" ]
      , [ "mandates" ]
      , [ "record" ]
      , [ "record", "list" ]
      , [ "directory" ]
      , [ "directory", "check" ]
      , -- The administration command under its plane: every option and command
        -- the root listed before the front door took the name (docs/adr/0145).
        [ "admin" ]
      , [ "admin", "publish-root-grants" ]
      , [ "admin", "conversations" ]
      , [ "admin", "conversations", "show" ]
      , -- The object-and-verb spellings of the four verb-first commands (plan 151).
        [ "admin", "runs" ]
      , [ "admin", "runs", "enqueue" ]
      , [ "admin", "approvals" ]
      , [ "admin", "approvals", "resolve" ]
      , [ "admin", "agents" ]
      , [ "admin", "agents", "validate" ]
      , [ "admin", "agents", "render-lifecycle" ]
      ]

in  [ { name = "agent-declaration"
      , owner = masterPlan
      , stability = S.Stability.Stable
      , rule =
          "Every declaration in the corpus keeps loading to the same value; a new field has a default."
      , check =
          S.Check.DhallSchema
            { schema = "schema/Agent.dhall"
            , hash = "sha256:e41d0fa2bedd963fd1dcacf9dfffd5561310c3630fa4586786473ba93e27c42a"
            , corpus = "api-baseline/corpus/agents"
            }
      , freeze = S.Freeze.Declaration
      , enforcement = S.Enforcement.Enforce
      }
    , { name = "agent-journal-codec"
      , owner = masterPlan
      , stability = S.Stability.Stable
      , rule =
          "A journaled declaration keeps decoding to the value its Dhall file loads to."
      , check =
          S.Check.JournalCodec
            { corpus = "api-baseline/corpus/agents"
            , goldens = "api-baseline/goldens/agents"
            }
      , freeze = S.Freeze.Declaration
      , enforcement = S.Enforcement.Enforce
      }
    , { name = "cli-shikigami-machine-admin"
      , owner = "docs/plans/119-enroll-machines-and-hold-outbound-daemon-sessions-with-revocable-identities.md"
      , -- Provisional: the machine pack's admin command (MasterPlan 21). Its machine
      -- verbs are still being added by the initiative's child plans.
      stability = S.Stability.Provisional
      , rule =
          "An option or command that existed keeps its name and meaning; new ones may be added."
      , check =
          S.Check.CliHelp
            { executable = "shikigami-machine-admin"
            , verbs =
              [ [] : List Text
              , [ "machines" ]
              , [ "machines", "offer" ]
              , [ "machines", "approve" ]
              , [ "machines", "revoke" ]
              , [ "machines", "relocate" ]
              , [ "machines", "list" ]
              , [ "machines", "inspect" ]
              , [ "directory" ]
              , [ "directory", "check" ]
              ]
            , goldens = "api-baseline/goldens/cli"
            }
      , freeze = S.Freeze.Declaration
      , enforcement = S.Enforcement.Enforce
      }
    , { name = "cli-shikigami-machine"
      , owner = "docs/plans/119-enroll-machines-and-hold-outbound-daemon-sessions-with-revocable-identities.md"
      , -- Provisional: the machine daemon (MasterPlan 21). Later child plans
      -- add its approvals and workspace operations.
      stability = S.Stability.Provisional
      , rule =
          "An option or command that existed keeps its name and meaning; new ones may be added."
      , check =
          S.Check.CliHelp
            { executable = "shikigami-machine"
            , verbs =
              [ [] : List Text, [ "enroll" ], [ "run" ], [ "status" ], [ "check-policy" ] ]
            , goldens = "api-baseline/goldens/cli"
            }
      , freeze = S.Freeze.Declaration
      , enforcement = S.Enforcement.Enforce
      }
    , { name = "cli-shikigami-agent-run"
      , owner = baselinePlan
      , -- Provisional at the declaration baseline: the one-off command is still settling
      -- its grant and resume options (FRIC-102, FRIC-105).
      stability = S.Stability.Provisional
      , rule =
          "An option or command that existed keeps its name and meaning; new ones may be added."
      , check =
          S.Check.CliHelp
            { executable = "shikigami"
            , verbs = [ [ "agent", "run" ] ]
            , goldens = "api-baseline/goldens/cli"
            }
      , freeze = S.Freeze.Declaration
      , enforcement = S.Enforcement.Enforce
      }
    , { name = "playbook-bundle"
      , owner = playbookPlan
      , stability = S.Stability.Stable
      , rule =
          "Every bundle in the corpus keeps evaluating to a Bundle; a step kind, field or constructor is never removed or renamed."
      , check =
          S.Check.DhallSchema
            { schema = "schema/Playbook.dhall"
            , hash = "sha256:70265746e04082423792bd58a83b13699eb36920341bc2b0b365b61c2e39dba2"
            , corpus = "api-baseline/corpus/playbooks"
            }
      , freeze = S.Freeze.Declaration
      , enforcement = S.Enforcement.Enforce
      }
    , -- Plan 147: a declaration outside the repository imports shikigami-schema
      -- by its published URL. Under replay the commit selects no bytes, so these
      -- guard the URL grammar and the hash clearing; schema compatibility stays
      -- with the relative-import corpora above. Every load refuses the network.
      { name = "agent-declaration-pinned"
      , owner = schemaPlan
      , stability = S.Stability.Stable
      , rule =
          "A declaration that imports shikigami-schema by its published URL keeps loading offline, whatever commit it names."
      , check =
          S.Check.DhallSchema
            { schema = "schema/Agent.dhall"
            , hash = "sha256:e41d0fa2bedd963fd1dcacf9dfffd5561310c3630fa4586786473ba93e27c42a"
            , corpus = "api-baseline/corpus/pinned/agents"
            }
      , freeze = S.Freeze.Declaration
      , enforcement = S.Enforcement.Enforce
      }
    , { name = "agent-journal-codec-pinned"
      , owner = schemaPlan
      , stability = S.Stability.Stable
      , rule =
          "A declaration that imports shikigami-schema by its published URL keeps loading to the same value, whatever commit it names."
      , check =
          S.Check.JournalCodec
            { corpus = "api-baseline/corpus/pinned/agents"
            , goldens = "api-baseline/goldens/pinned"
            }
      , freeze = S.Freeze.Declaration
      , enforcement = S.Enforcement.Enforce
      }
    , { name = "playbook-bundle-pinned"
      , owner = schemaPlan
      , stability = S.Stability.Stable
      , rule =
          "A bundle that imports shikigami-schema by its published URL keeps loading offline, whatever commit it names."
      , check =
          S.Check.DhallSchema
            { schema = "schema/Playbook.dhall"
            , hash = "sha256:70265746e04082423792bd58a83b13699eb36920341bc2b0b365b61c2e39dba2"
            , corpus = "api-baseline/corpus/pinned/playbooks"
            }
      , freeze = S.Freeze.Declaration
      , enforcement = S.Enforcement.Enforce
      }
    , { name = "local-operator-file"
      , owner = operatorPlan
      , stability = S.Stability.Stable
      , rule =
          "Every approvals file in the corpus keeps evaluating; a new field has a default."
      , check =
          S.Check.DhallSchema
            { schema = "schema/LocalOperator.dhall"
            , hash = "sha256:660e0f22751e33fcef585fb4237699d9d533c0d2d25ec0244eadb041414b1a6c"
            , corpus = "api-baseline/corpus/operator"
            }
      , freeze = S.Freeze.Declaration
      , enforcement = S.Enforcement.Enforce
      }
    , { name = "tools-ceiling"
      , owner = toolsPlan
      , -- Provisional at the declaration baseline: the ceiling catalog has one documented
      -- use and no second consumer yet (plan 136, Decision Log).
      stability = S.Stability.Provisional
      , rule =
          "Every tool ceiling in the corpus keeps evaluating; a new field has a default."
      , check =
          S.Check.DhallSchema
            { schema = "schema/Tools.dhall"
            , hash = "sha256:d0e2d66f6f8d09e1a4e5daccbc75071dfffdecfa3ad3d8313d38369f66be02ba"
            , corpus = "api-baseline/corpus/tools"
            }
      , freeze = S.Freeze.Declaration
      , enforcement = S.Enforcement.Enforce
      }
    , { name = "local-output-helper"
      , owner = portsPlan
      , stability = S.Stability.Stable
      , rule =
          "Local.report and Local.Format keep their names and meaning; a new format may be added."
      , check =
          S.Check.DhallSchema
            { schema = "schema/outputs/Local.dhall"
            , hash = "sha256:1bd12600ae092ea8189355ea3cf9ea0433e99e3bd7c4e23231c850422f95f6cb"
            , corpus = "api-baseline/corpus/outputs"
            }
      , freeze = S.Freeze.Declaration
      , enforcement = S.Enforcement.Enforce
      }
    , { name = "cli-shikigami-local"
      , owner = operatorPlan
      , -- Provisional while plan 150 settles the local plane's spellings; every
      -- verb now answers --help (FRIC-117).
      stability = S.Stability.Provisional
      , rule =
          "An option or command that existed keeps its name and meaning; new ones may be added."
      , check =
          S.Check.CliHelp
            { executable = "shikigami-local"
            , verbs = localVerbs
            , goldens = "api-baseline/goldens/cli"
            }
      , freeze = S.Freeze.Declaration
      , enforcement = S.Enforcement.Enforce
      }
    , { name = "http-api"
      , owner = baselinePlan
      , stability = S.Stability.Stable
      , rule =
          "No path, operation, response status, response property or response enumeration value is removed; no property changes type; no request property becomes required."
      , check =
          S.Check.OpenApi
            { current = "docs/api/openapi.json"
            , frozen = "api-baseline/frozen/openapi.json"
            }
      , freeze = S.Freeze.Kernel
      , enforcement = S.Enforcement.Enforce
      }
    , { name = "durable-wire"
      , owner = baselinePlan
      , stability = S.Stability.Stable
      , rule =
          "A workflow body, event or stored value changes only as docs/workflow-versioning.md allows."
      , -- The baseline itself: every later change to domain/ is compared with the
        -- tagged freeze commit (ADR-133).
        check = S.Check.KeiroGate { since = "api-baseline-v1" }
      , freeze = S.Freeze.Kernel
      , enforcement = S.Enforcement.Enforce
      }
    , { name = "cli-shikigami"
      , owner = baselinePlan
      , stability = S.Stability.Stable
      , rule =
          "An option or command that existed keeps its name and meaning; new ones may be added."
      , check =
          S.Check.CliHelp
            { executable = "shikigami"
            , verbs = adminVerbs
            , goldens = "api-baseline/goldens/cli"
            }
      , freeze = S.Freeze.Kernel
      , enforcement = S.Enforcement.Enforce
      }
    , { name = "flow-sdk"
      , owner = packPlan
      , stability = S.Stability.Stable
      , rule =
          "A name a flow body or a pack value can import stays exported with the same meaning; new names may be added."
      , check =
          S.Check.ExportList
            { component = "shikigami-core"
            , modules =
              [ "Shikigami.Agent.Delegate"
              , "Shikigami.Agent.Name"
              , "Shikigami.Decision.Contract"
              , "Shikigami.Flow.Decision"
              , "Shikigami.Flow.Delegate"
              , "Shikigami.Flow.Objectives"
              , "Shikigami.Flow.Sdk"
              , "Shikigami.Flow.Sdk.Program"
              , "Shikigami.Objective.Command"
              , "Shikigami.Objective.Operation"
              , "Shikigami.Objective.Types"
              , "Shikigami.Program.Decision"
              , "Shikigami.Program.Decision.Confidence"
              , "Shikigami.Router.Decision"
              ]
            , pinned = "api-baseline/goldens/exports/flow-sdk.txt"
            }
      , freeze = S.Freeze.Kernel
      , enforcement = S.Enforcement.Enforce
      }
    , { name = "pack-sdk"
      , owner = packPlan
      , stability = S.Stability.Stable
      , rule =
          "A name a pack interpreter can import stays exported with the same meaning; new names may be added."
      , check =
          S.Check.ExportList
            { component = "shikigami-core"
            , modules = [ "Shikigami.Pack.Sdk" ]
            , pinned = "api-baseline/goldens/exports/pack-sdk.txt"
            }
      , freeze = S.Freeze.Kernel
      , enforcement = S.Enforcement.Enforce
      }
    , { name = "kernel-ports"
      , owner = portsPlan
      , stability = S.Stability.Stable
      , rule =
          "A port type, constructor or function an adapter can name stays exported with the same meaning; new ones may be added."
      , check =
          S.Check.ExportList
            { component = "shikigami-core"
            , modules =
              [ "Shikigami.Approval.Channel"
              , "Shikigami.Authority"
              , "Shikigami.Authority.Adapter"
              , "Shikigami.Output"
              , "Shikigami.Output.Registration"
              , "Shikigami.Record"
              ]
            , pinned = "api-baseline/goldens/exports/kernel-ports.txt"
            }
      , freeze = S.Freeze.Kernel
      , enforcement = S.Enforcement.Enforce
      }
    , { name = "pack-service-ports"
      , owner = bindingPlan
      , stability = S.Stability.Stable
      , rule =
          "A tracker-provider or conversation-channel name a pack can implement stays exported with the same meaning; new ones may be added."
      , check =
          S.Check.ExportList
            { component = "shikigami-core"
            , modules =
              [ "Shikigami.Agent.Conversation.Channel"
              , "Shikigami.Agent.Conversation.Peer"
              , "Shikigami.Objective.Tracker.Provider"
              ]
            , pinned = "api-baseline/goldens/exports/pack-service-ports.txt"
            }
      , freeze = S.Freeze.Kernel
      , enforcement = S.Enforcement.Enforce
      }
    , { name = "kikan-output-helpers"
      , owner = bindingPlan
      , -- Provisional at the kernel baseline: owned by the Kikan binding, whose
      -- services' own APIs are still moving (plan 135).
      stability = S.Stability.Provisional
      , rule =
          "A typed Kikan output configuration or helper a flow body can import stays exported with the same meaning; new ones may be added."
      , check =
          S.Check.ExportList
            { component = "kikan-shikigami-binding:outputs"
            , modules = [ "Kikan.Shikigami.Binding.Outputs" ]
            , pinned = "api-baseline/goldens/exports/kikan-output-helpers.txt"
            }
      , freeze = S.Freeze.Kernel
      , enforcement = S.Enforcement.Enforce
      }
    , { name = "kikan-output-dhall"
      , owner = bindingPlan
      , -- Provisional at the kernel baseline, with the helpers it mirrors.
      stability = S.Stability.Provisional
      , rule =
          "A declaration that builds a Kikan output with the binding's Dhall helpers keeps loading; new helpers may be added."
      , check =
          S.Check.DhallSchema
            { schema = "packs/kikan-shikigami-binding/dhall/Outputs.dhall"
            , hash = "sha256:6595877baa3b7cb0e96ae9731e6db610eef3bdfcf5522b952af432a63b0d020f"
            , corpus = "api-baseline/corpus/kikan"
            }
      , freeze = S.Freeze.Kernel
      , enforcement = S.Enforcement.Enforce
      }
    , { name = "danwa-output-helpers"
      , owner = danwaPlan
      , stability = S.Stability.Provisional
      , rule =
          "A typed Danwa output configuration or helper a flow body can import stays exported with the same meaning; new ones may be added."
      , check =
          S.Check.ExportList
            { component = "danwa-pack:outputs"
            , modules = [ "DanwaPack.Outputs" ]
            , pinned = "api-baseline/goldens/exports/danwa-output-helpers.txt"
            }
      , freeze = S.Freeze.Kernel
      , enforcement = S.Enforcement.Report
      }
    , { name = "danwa-output-dhall"
      , owner = danwaPlan
      , -- Provisional, with the helpers it mirrors.
      stability = S.Stability.Provisional
      , rule =
          "A declaration that builds a Danwa output with the pack's Dhall helper keeps loading; new helpers may be added."
      , check =
          S.Check.DhallSchema
            { schema = "packs/danwa-pack/dhall/Outputs.dhall"
            , hash = "sha256:7b833de269941231199b876e9370e2e6e0d824c05fa33bc028d3bacb5607cb00"
            , corpus = "api-baseline/corpus/danwa"
            }
      , freeze = S.Freeze.Kernel
      , enforcement = S.Enforcement.Report
      }
    , { name = "pack-declaration-codec"
      , owner = masterPlan
      , stability = S.Stability.Stable
      , rule =
          "A journaled declaration that runs a pack's flow keeps decoding to the value its Dhall file loads to."
      , check =
          S.Check.JournalCodec
            { corpus = "api-baseline/corpus/packs"
            , goldens = "api-baseline/goldens/packs"
            }
      , freeze = S.Freeze.Kernel
      , enforcement = S.Enforcement.Enforce
      }
    , { name = "operations-socket"
      , owner =
          "docs/plans/167-serve-a-versioned-operator-contract-and-scoped-live-graphs.md"
      , stability = S.Stability.Provisional
      , rule = "Keep each named operations socket sequence compatible."
      , check =
          S.Check.JsonExamples
            { current = "contracts/operations/v1/socket.json"
            , frozen = "api-baseline/goldens/operations-socket.json"
            }
      , freeze = S.Freeze.Kernel
      , enforcement = S.Enforcement.Enforce
      }
    , { name = "operations-http"
      , owner =
          "docs/plans/167-serve-a-versioned-operator-contract-and-scoped-live-graphs.md"
      , stability = S.Stability.Provisional
      , rule = "Keep the versioned HTTP operations, responses and resource shapes compatible."
      , check =
          S.Check.OperationsOpenApi
            { current = "contracts/operations/v1/openapi.json"
            , frozen = "api-baseline/goldens/operations-http.json"
            }
      , freeze = S.Freeze.Kernel
      , enforcement = S.Enforcement.Enforce
      }
    , { name = "inspection-run-graphs"
      , owner =
          "docs/plans/166-serve-live-task-graphs-on-the-authenticated-inspection-listener.md"
      , stability = S.Stability.Provisional
      , rule =
          "Version 1 retains the normalized poll, snapshot, update, resync and error examples."
      , check =
          S.Check.JsonExamples
            { current = "api-baseline/corpus/inspection-graphs.json"
            , frozen = "api-baseline/goldens/inspection-graphs.json"
            }
      , freeze = S.Freeze.Kernel
      , enforcement = S.Enforcement.Report
      }
    , { name = "core-exposed-modules"
      , owner = baselinePlan
      , -- Provisional at the kernel baseline: the stable promise is the SDK and the
      -- ports. A module exposed only for a sibling package may still be hidden
      -- under a Decision Log entry.
      stability = S.Stability.Provisional
      , rule =
          "A module the core's main library exposes stays exposed; exposing another is a reviewed change."
      , check =
          S.Check.ExposedSet
            { cabal = "shikigami-core/shikigami-core.cabal"
            , pinned = "api-baseline/goldens/exposed/shikigami-core.txt"
            }
      , freeze = S.Freeze.Kernel
      , enforcement = S.Enforcement.Enforce
      }
    ]
