# Bundle Update Log

## 2026-12-31

* **Addition**: FRIC-174 records slowdown tooling friction with https://github.com/anthropics/claude-code: Claude Code print mode sometimes hangs without sending anything


* **Update**: FRIC-173 promoted: Promoted to plan 181, which replaces the fixed one-second resume sleep with a loop that follows work and wakes on store notifications.


* **Update**: FRIC-171 logged: Seen again on 2026-12-30: an endpoint answered 400 to two agents' second turns, and both exchanges stopped with worker.conversation.accepted as the last line.


* **Addition**: FRIC-173 records slowdown interface friction with mori://shinzui/shikigami/packages/shikigami-core: A skill turn spends five one-second resume passes besides its model call


* **Addition**: FRIC-172 records detour interface friction with mori://shinzui/shikigami/packages/danwa-pack: A Danwa topic with a space loads and validates, and is refused only when the agent opens a thread


* **Addition**: FRIC-171 records slowdown interface friction with mori://shinzui/shikigami: A conversation turn whose model call fails ends with no reply and no log line

* **Addition**: FRIC-170 records slowdown interface friction with mori://shinzui/danwa: Danwa's typed client refuses Danwa's own 204 answers

## 2026-12-28

* **Update**: FRIC-169 accepted: Two consecutive probes completed using the same profile isolation and network checks.


* **Addition**: FRIC-169 records detour environment friction with mori://google/chrome: Desktop Chrome intermittently stalls before the loopback login


* **Update**: FRIC-168 accepted: The immediately repeated guest installed dependencies successfully without a trust change.


* **Addition**: FRIC-168 records detour environment friction with mori://apple/container: A fresh Apple guest lost an apt signature file during bootstrap


* **Update**: FRIC-167 resolved: All 115 watchdog tests pass without exposing private approval or cancellation writers to packs.


* **Addition**: FRIC-167 records detour tooling friction with mori://shinzui/shikigami: The watchdog suite recompiles core fixtures outside their package


* **Update**: FRIC-166 resolved: The workflow guard is available. Plan 171 still owns membership, authorization and mounted recovery.


* **Update**: FRIC-165 resolved: The workflow batch API is available. Plan 168 still owns integration and query counts.


* **Update**: FRIC-134 resolved: Kioku 0.16 admits Baikai 0.12, so the scoped allow-newer is removed.


## 2026-12-27

* **Update**: FRIC-166 promoted: Requested an owner generation guard composable with application receipt publication.


* **Addition**: FRIC-166 records blocked interface friction with mori://shinzui/keiro/packages/keiro: Reviewed generations cannot be held through a resource transaction


* **Update**: FRIC-165 promoted: Requested a bounded multi-key owner read for current headers and selected steps.


* **Addition**: FRIC-165 records blocked interface friction with mori://shinzui/keiro/packages/keiro: Fleet lifecycle reads require one workflow owner query per run


* **Update**: FRIC-164 accepted: Recorded the release-specific lookup for the pinned workflow owner API.


* **Addition**: FRIC-164 records detour tooling friction with mori://shinzui/keiro/packages/keiro: Local workflow instance fields differ from the released cohort


* **Update**: FRIC-163 promoted: Promoted the recurring idle cleanup stall across both children of MasterPlan 29 to IR-33.


* **Update**: FRIC-162 promoted: Promoted the recurring idle cleanup stall across both children of MasterPlan 29 to IR-33.


* **Addition**: FRIC-163 records detour tooling friction with mori://shinzui/shikigami: Idle CLI cleanup stalled the inspection acceptance suite


* **Update**: FRIC-162 accepted: Accepted the existing CLI fixture flake after the serial retry passed the idle check.


* **Addition**: FRIC-162 records detour tooling friction with mori://shinzui/shikigami: Idle CLI session test stalled during live graph qualification


* **Update**: FRIC-161 accepted: Confirmed both affected files are unchanged from the start of Plan 160.


* **Addition**: FRIC-161 records nuisance tooling friction with mori://shinzui/shikigami: The conventions check reports seven unrelated findings on the operator candidate


* **Update**: FRIC-160 accepted: Use serial qualification while fixtures contend for local execution time.

* **Addition**: FRIC-160 records slowdown environment friction with mori://shinzui/shikigami/packages/shikigami-core: Parallel decision fixtures time out during campaign recovery testing

## 2026-12-26

* **Update**: FRIC-159 accepted: Corrected duplicate triage because this recurrence cost a different plan two runs.


* **Update**: FRIC-159 duplicate: Recurrence of FRIC-143 in the translated controller. Preserve the verifier and rerun the complete gate.


* **Addition**: FRIC-159 records slowdown environment friction with mori://shinzui/en: Translated authorization intermittently refuses a fixture process before launch


* **Update**: FRIC-158 resolved: Make the CLI refusal test independent of ambient database configuration.


* **Addition**: FRIC-158 records detour environment friction with mori://shinzui/shikigami: The agent parking test requires an unrelated database setting


* **Update**: FRIC-157 resolved: Verified the semantic hashes and refreshed the three stale current pins.

* **Addition**: FRIC-157 records detour tooling friction with mori://shinzui/shikigami: Current schema fixtures still name the previous published commit

## 2026-12-23

* **Update**: FRIC-155 accepted: Status set to accepted.


* **Update**: FRIC-154 resolved: Status set to resolved.

* **Addition**: FRIC-156 records slowdown tooling friction with mori://shinzui/shikigami: CLI session tests flake and once hung the core suite

## 2026-12-22

* **Addition**: FRIC-155 records slowdown tooling friction with mori://shinzui/shikigami: The durable-wire baseline reports BREAKING for unstaged source edits

* **Addition**: FRIC-154 records detour tooling friction with mori://shinzui/shikigami: The agent test suite hangs under load because it is not threaded

## 2026-12-20

* **Update**: FRIC-153 accepted: Accepted at plan 150's completion: a narrower diff needs the scaffolder to report its outputs


* **Addition**: FRIC-153 records slowdown tooling friction with mori://shinzui/shikigami: keiro-gate reports durable-wire BREAKING for any unstaged edit under shikigami-core/src


* **Update**: FRIC-117 resolved: Resolved by plan 150 M2: the local plane's commands all carry a help option


* **Update**: FRIC-152 resolved: Status set to resolved.


* **Addition**: FRIC-152 records slowdown tooling friction with mori://shinzui/shikigami: export-cohort.py defaults to a Cabal index path this machine does not use


* **Update**: FRIC-151 accepted: Accept: the hook does what it should and the retry is mechanical.


* **Update**: FRIC-150 accepted: Accept: the workaround costs one reordering and FRIC-6 already tracks the cause.


* **Addition**: FRIC-151 records nuisance tooling friction with mori://shinzui/shikigami: The treefmt pre-commit hook reformats and aborts the commit


* **Addition**: FRIC-150 records nuisance tooling friction with mori://shinzui/shikigami: keiro-scaffold fails on any uncommitted core source edit

* **Addition**: FRIC-149 records detour environment friction with mori://shinzui/shikigami/packages/shikigami-core: Parallel core tests time out their decision-provider fixtures beside a Nix build

## 2026-12-16

* **Update**: FRIC-148 accepted: Recorded the bounded invocation in the plan so the full suite remains reproducible.


* **Update**: FRIC-147 accepted: Recorded the staging requirement beside this plan's baseline command.


* **Addition**: FRIC-148 records detour environment friction with mori://shinzui/shikigami: Default core Postgres test parallelism exhausts fixture connections

* **Addition**: FRIC-147 records detour tooling friction with mori://shinzui/shikigami: Keiro scaffold reports unstaged handwritten source as generated drift

## 2026-12-15

* **Update**: FRIC-146 accepted: Retain the socket workaround for native standalone qualification.

* **Addition**: FRIC-146 records detour environment friction with mori://shinzui/shikigami/packages/shikigami-agent: Disposable macOS PostgreSQL trial stalled over loopback TCP

## 2026-12-03

* **Addition**: FRIC-145 records slowdown environment friction with mori://shinzui/shikigami/packages/shikigami-workers: The workers suite still exhausts the PostgreSQL fixture's clients at default parallelism


* **Update**: FRIC-143 accepted: Correction: it has recurred only under plan 121 so far; plan 122 Milestone 4's --machine-relay mode is exposed to it.


* **Update**: FRIC-143 accepted: Accepted at plan 121's completion: on 2026-12-03 it cost three --workspace-gates runs and one --git run before 22 and 13 passes; recurring across plans 121 and 122.


* **Update**: FRIC-144 resolved: Resolved within plan 121: the next machine-case failures (cancellation, reboot) were each named on their first run.


* **Update**: FRIC-141 resolved: Resolved at plan 121's completion: --prototype, --git, --workspace-gates and --machine all built and passed on 2026-12-03.


* **Addition**: FRIC-144 records detour tooling friction with mori://shinzui/shikigami: The Linux machine fixture hid its failures, so each diagnosis cost a runtime rebuild


* **Update**: FRIC-143 logged: Cause diagnosed: the 1 ms default Biscuit authorizer limit in En's restriction check, not the 30-second proof lifetime.

* **Addition**: FRIC-143 records slowdown environment friction with mori://shinzui/shikigami: run-apple --workspace-gates intermittently fails one case on a rejected 30-second fixture authority proof

## 2026-12-02

* **Update**: FRIC-142 accepted: Status set to accepted.


* **Update**: FRIC-138 resolved: Status set to resolved.


* **Addition**: FRIC-142 records detour environment friction with mori://shinzui/shikigami: The remote Nix builder's disk filled and failed the frozen dependency build


* **Addition**: FRIC-141 records detour tooling friction with mori://shinzui/shikigami: The frozen Nix cohort omitted the Kikan binding the workspace fixture links, so run-apple could not build


* **Addition**: FRIC-140 records detour tooling friction with mori://shinzui/shikigami: api-baseline reports durable-wire BREAKING for any uncommitted source edit


* **Addition**: FRIC-139 records slowdown environment friction with mori://shinzui/shikigami/packages/shikigami-core: The full shikigami-core unit suite fails 18 load-sensitive cases


* **Addition**: FRIC-138 records slowdown tooling friction with mori://shinzui/shikigami/packages/workspace-linux-fixture: The workspace prototype's Adaptive.hs no longer compiles, so cabal build all fails


* **Addition**: FRIC-137 records slowdown environment friction with mori://shinzui/shikigami/packages/shikigami-workers: The worker inspection tests hang before their listener starts, also at HEAD


* **Update**: FRIC-136 accepted: Recurred under plan 120; accepted with FRIC-6's staging rule


* **Update**: FRIC-135 promoted: Recurred under plans 119 and 120; promoted to IR-28 so the gate passes at HEAD


* **Addition**: FRIC-136 records detour tooling friction with mori://shinzui/shikigami: keiro-gate fails on any unstaged edit under shikigami-core/src

* **Addition**: FRIC-135 records slowdown tooling friction with mori://shinzui/shikigami: just haskell-conventions fails at HEAD on files outside the change

## 2026-12-01

* **Update**: FRIC-133 resolved: Resolved by the producer's 0.1.0.1 release, adopted in plan 142's cohort.


* **Addition**: FRIC-134 records detour interface friction with mori://shinzui/kioku/packages/kioku-core: Kioku 0.14.0.0 caps the Baikai family below 0.11

* **Addition**: FRIC-133 records blocked interface friction with mori://shinzui/baikai/packages/baikai-mcp: baikai-mcp 0.1.0.0 does not build against crypton 1.1

## 2026-11-30

* **Update**: FRIC-132 accepted: The bounded run cleared connection exhaustion across the core PostgreSQL suite.


* **Addition**: FRIC-132 records detour environment friction with mori://shinzui/keiro/packages/keiro-test-support: Parallel qualification suites exhausted the shared PostgreSQL fixture


* **Update**: FRIC-131 accepted: Accepted the solver boundary because the tests can use their owning worker, pack, and distribution suites.

* **Addition**: FRIC-131 records detour tooling friction with mori://shinzui/shikigami/packages/shikigami-workers: The examples pack cannot be linked into the workers test target

## 2026-11-28

* **Update**: FRIC-130 accepted: Accept bounded validation concurrency for the cold packaging rehearsal.


* **Addition**: FRIC-130 records detour environment friction with mori://shinzui/shikigami/packages/shikigami-core: Concurrent cold packaging starves timing-sensitive core fixtures


* **Addition**: FRIC-129 records blocked interface friction with mori://shinzui/baikai/packages/baikai-agent: Published baikai-agent limits Shikigami to Settei 0.2


* **Update**: FRIC-128 accepted: Qualify both the embedded-package skip and the second scan with the installed Mori release.


* **Update**: FRIC-127 accepted: Keep Seihou's optional team default in the dedicated campaign configuration.


* **Addition**: FRIC-128 records detour interface friction with mori://shinzui/mori: Mori registry views root apiSource paths at the consuming project

* **Addition**: FRIC-127 records detour interface friction with mori://shinzui/seihou-modules/templates/openapi-typescript-client-dir: Seihou validates an explicit empty optional team as a team name

## 2026-11-20

* **Addition**: FRIC-126 records cosmetic interface friction with mori://shinzui/shikigami: A coding-agent step reported the run's changes as its own

* **Addition**: FRIC-125 records detour interface friction with mori://shinzui/shikigami: One keiro-upgrade edge's guidance did not fit a coding-agent prompt

## 2026-11-19

* **Addition**: FRIC-124 records detour interface friction with mori://shinzui/shikigami: A coding agent that exited 1 fed its error to the next approval

* **Addition**: FRIC-123 records detour interface friction with mori://shinzui/shikigami: A run kept the in-place lock of every other repository it worked in

* **Addition**: FRIC-122 records detour interface friction with mori://shinzui/shikigami: A multi-repository playbook probed and checked the run's workspace for every item

## 2026-11-18

* **Addition**: FRIC-121 records detour interface friction with mori://shinzui/shikigami: A declaration's grant digest depended on how its path was spelled (resolved in 77933ad0)


* **Update**: FRIC-103 resolved: Status set to resolved.


* **Update**: FRIC-102 resolved: Status set to resolved.


* **Addition**: FRIC-120 records detour tooling friction with mori://shinzui/shikigami: The OpenApi baseline entry names a current file the check never reads


* **Update**: FRIC-115 resolved: Status set to resolved.


* **Update**: FRIC-114 resolved: Status set to resolved.


* **Update**: FRIC-113 resolved: Status set to resolved.


* **Update**: FRIC-115 resolved: Status set to resolved.


* **Update**: FRIC-114 resolved: Status set to resolved.


* **Update**: FRIC-113 resolved: Status set to resolved.


* **Update**: FRIC-105 resolved: Status set to resolved.


* **Update**: FRIC-104 resolved: Status set to resolved.


* **Update**: FRIC-101 resolved: Status set to resolved.


* **Update**: FRIC-100 resolved: Status set to resolved.


* **Addition**: FRIC-119 records nuisance interface friction with mori://shinzui/shikigami: A worktree run that changes nothing leaves its worktree and run branch behind


* **Addition**: FRIC-118 records detour tooling friction with mori://shinzui/shikigami: The DhallSchema check evaluated non-agent corpora instead of loading them as the runtime does


* **Addition**: FRIC-117 records nuisance interface friction with mori://shinzui/shikigami: Several shikigami-local verbs refuse --help


* **Addition**: FRIC-116 records detour tooling friction with mori://shinzui/shikigami: api-baseline-pin rewrites every entry that shares the old hash text


* **Addition**: FRIC-115 records detour interface friction with mori://shinzui/shikigami: The Reflect step quotes the whole test output and exceeds the 64 KiB prompt limit


* **Addition**: FRIC-114 records detour interface friction with mori://shinzui/shikigami: The campaign's test probe runs bare cabal test all, which a repository's database suites cannot pass


* **Addition**: FRIC-113 records slowdown process friction with mori://shinzui/shikigami: Each migration edge pays for two cold coding-agent sessions and a redundant build probe

* **Addition**: FRIC-112 records detour interface friction with mori://shinzui/shikigami: The campaign quoted a whole multi-edge migration window into one 64 KiB coding-agent prompt

## 2026-11-17

* **Addition**: FRIC-111 records nuisance interface friction with mori://shinzui/shikigami: A campaign coding agent follows the operator's own Claude Code hooks and instructions


* **Addition**: FRIC-110 records nuisance tooling friction with https://cabal.readthedocs.io/: A Tasty pattern with spaces cannot be passed through cabal test --test-options


* **Addition**: FRIC-109 records nuisance tooling friction with mori://shinzui/shikigami: keiro-gate reports the generated layer stale whenever shikigami-core/src has uncommitted edits


* **Addition**: FRIC-108 records slowdown tooling friction with mori://shinzui/shikigami: A capacity-deferred execution delivery is silent


* **Addition**: FRIC-107 records nuisance documentation friction with mori://shinzui/shikigami: Playbook runs report a stub model provider and an unexplained minute budget


* **Addition**: FRIC-106 records nuisance interface friction with mori://shinzui/shikigami: A probe's output in a step template carries its exit line


* **Addition**: FRIC-105 records detour interface friction with mori://shinzui/shikigami: A foreground run exits before its approval ask reaches the local inbox


* **Addition**: FRIC-104 records slowdown interface friction with mori://shinzui/shikigami: A run's environment failures are stored as learnings and recalled by later runs


* **Addition**: FRIC-103 records detour interface friction with mori://shinzui/shikigami: Workspace placement cannot be chosen at the grant prompt or declared by a campaign


* **Addition**: FRIC-102 records detour interface friction with mori://shinzui/shikigami: A declaration grant can be confirmed only by a run in a terminal


* **Addition**: FRIC-101 records detour environment friction with mori://shinzui/shikigami: The Baikai provider-argument ceiling refuses a coding agent only after the run's probes


* **Addition**: FRIC-100 records detour tooling friction with mori://shinzui/shikigami: A local playbook run finds a missing helper executable only when a step runs it


* **Update**: FRIC-99 resolved: A capacity deadlock, not a missing wake. ADR-132 makes a stopped process instance release its runtime permits, and the scenario passes at capacity one.


* **Update**: FRIC-98 accepted: Accepted at EP-10 completion: the by-name build is the documented workaround and recurred once more.


* **Addition**: FRIC-99 records detour tooling friction with mori://shinzui/shikigami: The objective continuity scenario strands its run after the injected worker kill


* **Addition**: FRIC-98 records detour tooling friction with https://cabal.readthedocs.io/: cabal build all leaves test suites unbuilt, so cabal list-bin runs stale test binaries


* **Addition**: FRIC-97 records nuisance tooling friction with mori://shinzui/shikigami: A worker logs light-command approval timers as unknown timer kinds


* **Addition**: FRIC-96 records nuisance environment friction with mori://shinzui/shikigami: shikigami-worker's default health port collides with process-compose on this Mac


* **Addition**: FRIC-95 records detour interface friction with mori://shinzui/shikigami: workspace.read is an overlay of the light commands only; a worker dead-letters it

* **Addition**: FRIC-94 records detour process friction with mori://shinzui/shikigami/plans/133-give-the-kernel-its-own-action-record-output-approval-and-trigger-contracts-with-local-adapters: EP-8 M3 named a kawa.digest default that M2 had deferred to EP-10

## 2026-11-16

* **Update**: FRIC-93 resolved: Triage at plan 131 completion: resolved.


* **Update**: FRIC-92 resolved: Triage at plan 131 completion: resolved for the guide.


* **Update**: FRIC-91 resolved: Triage at plan 131 completion: resolved for the vocabulary.


* **Update**: FRIC-90 resolved: Triage at plan 131 completion: resolved.


* **Update**: FRIC-89 resolved: Triage at plan 131 completion: resolved.


* **Update**: FRIC-84 resolved: Triage at plan 131 completion: resolved.


* **Addition**: FRIC-93 records blocked interface friction with mori://shinzui/shikigami: No real root can fund a recurring mandate


* **Addition**: FRIC-92 records slowdown documentation friction with mori://shinzui/shikigami: The mandate guide's request example does not decode, and the CLI hides why


* **Addition**: FRIC-91 records detour interface friction with mori://shinzui/shikigami: Adaptive validation names no rule, and the vocabulary omits that changes must be non-empty


* **Addition**: FRIC-90 records detour interface friction with mori://shinzui/shikigami: Any admin verb that checks a principal hung forever when a directory was configured


* **Addition**: FRIC-89 records detour interface friction with mori://shinzui/shikigami: The adaptive proposal vocabulary did not say the proposal is flat, that laterEvidence is a key, or how an assignment id is written


* **Addition**: FRIC-88 records detour interface friction with mori://shinzui/shikigami: No stock executable can give a run a resource root, so adaptive delivery cannot be started from one


* **Addition**: FRIC-87 records nuisance interface friction with mori://shinzui/shikigami: The scheduler logs an error for every memory-session timer it does not own


* **Addition**: FRIC-86 records detour interface friction with mori://shinzui/shikigami: The worker's resume loop re-enters a run its job loop is still driving, so a step slower than a second runs twice


* **Addition**: FRIC-85 records detour tooling friction with mori://shinzui/shikigami: No operator command provisions a sanctioned execution profile, so the shipped reviewer manifest cannot run on a fresh database


* **Addition**: FRIC-84 records detour interface friction with mori://shinzui/shikigami: The router prompt did not say a selection's expertise is an array, so the first real routing call was undecodable


* **Addition**: FRIC-83 records detour environment friction with mori://shinzui/shikigami: A worker given a scratch database in its config file attached to the development database


* **Addition**: FRIC-82 records detour environment friction with mori://shinzui/shikigami: The development shell acts on whatever directory it is entered from


* **Update**: FRIC-81 promoted: Status set to promoted.


* **Addition**: FRIC-81 records detour interface friction with mori://shinzui/keiro: A pack cannot list the labels its flow journals without PostgreSQL


* **Addition**: FRIC-80 records nuisance tooling friction with mori://shinzui/shikigami: The local operator cannot cancel a parked agent run


* **Update**: FRIC-79 resolved: Status set to resolved.


* **Update**: FRIC-78 resolved: Status set to resolved.


* **Addition**: FRIC-79 records detour interface friction with mori://shinzui/shikigami: A playbook run never recalled learnings written by an earlier run


* **Addition**: FRIC-78 records blocked interface friction with mori://shinzui/shikigami: A coding agent refuses a local checkout whose file identity is longer than 128 characters


* **Update**: FRIC-77 resolved: Status set to resolved.

* **Addition**: FRIC-77 records slowdown interface friction with mori://shinzui/shikigami: A declaration with declared tools fails late with a bare MissingCapabilityIdentity

## 2026-11-15

* **Update**: FRIC-76 accepted: Recorded the likely cause and the group-level reproduction.


* **Update**: FRIC-76 accepted: Status set to accepted.


* **Update**: FRIC-75 resolved: Status set to resolved.


* **Addition**: FRIC-76 records slowdown tooling friction with mori://shinzui/shikigami: workers integration test fails under parallel tasty threads


* **Addition**: FRIC-75 records slowdown tooling friction with mori://shinzui/shikigami: shikigami-agent launch tests hang under parallel tasty threads


* **Update**: FRIC-74 accepted: EP-1 complete: the workaround is permanent in the checkout resolver


* **Addition**: FRIC-74 records detour interface friction with mori://shinzui/mori: mori status --json exits 1 whenever the project has health issues


* **Addition**: FRIC-73 records slowdown tooling friction with mori://shinzui/shikigami: keiro-gate refuses any uncommitted change under shikigami-core/src


* **Addition**: FRIC-72 records nuisance tooling friction with mori://shinzui/shikigami: A 100 ms judgment deadline test fails under full-suite load

* **Addition**: FRIC-71 records slowdown tooling friction with mori://shinzui/shikigami: Migration checksum lock was stale again at the baseline

## 2026-11-13

* **Update**: FRIC-70 accepted: Accept the configured-builder fallback after successful native lifecycle qualification; preserve both failed Apple startup attempts and credential cleanup evidence.


* **Addition**: FRIC-70 records detour environment friction with https://github.com/apple/container: Apple container startup stalls before a fixture becomes inspectable

* **Addition**: FRIC-69 records blocked interface friction with mori://shinzui/baikai/docs/cli-providers: Released batch response adapters lack reporter execution bounds

## 2026-11-12

* **Update**: FRIC-68 resolved: Resolve stale expected schema after native regeneration and full smoke acceptance.

* **Addition**: FRIC-68 records detour tooling friction with mori://shinzui/shikigami: Reviewed schema snapshot omits recurring mandate tables

## 2026-11-09
* **Update**: FRIC-67 resolved: Retain the completed immutable cache and passing final native fixture evidence.
* **Addition**: FRIC-67 records slowdown tooling friction with mori://shinzui/shikigami: Current baseline requires a cold native dependency cache
* **Update**: FRIC-66 resolved: Resume plan 86 provider integration with restored dependency lookup.
* **Addition**: FRIC-66 records blocked environment friction with mori://shinzui/mori: Mori registry unavailable through configured PostgreSQL tunnel
* **Update**: FRIC-65 accepted: Accept the bounded artifact-restoration workaround for this implementation; all worker assertions passed.
* **Addition**: FRIC-65 records detour tooling friction with mori://shinzui/shikigami: Full worker suite rewrites another plan’s retained acceptance evidence

## 2026-11-06
* **Update**: FRIC-64 resolved: The documented validation command now matches the existing file-only CLI contract.
* **Addition**: FRIC-64 records nuisance documentation friction with mori://shinzui/shikigami/plans/112-run-the-watchdog-as-a-scheduled-flow-agent-with-its-own-principal-allowance-and-sinks: The agent validator accepts a file while the watchdog plan prescribes a directory
* **Update**: FRIC-63 resolved: The documented smoke-suite sequence regenerates and verifies the schema; the unit suite cannot perform that work.
* **Addition**: FRIC-63 records detour documentation friction with mori://shinzui/shikigami/plans/109-observe-active-work-through-bounded-lock-free-reads-under-a-watchdog-grant: Plan 109 points schema regeneration at the unit suite

## 2026-11-05
* **Update**: FRIC-62 resolved: Repaired the stale fixture constructors without enabling initiative behavior.
* **Update**: FRIC-61 accepted: Accepted shared-worktree concurrency with scoped staging and committed-input qualification.
* **Addition**: FRIC-62 records detour tooling friction with mori://shinzui/shikigami: Workspace prototype fixtures omit the initiative dependency
* **Addition**: FRIC-61 records detour environment friction with mori://shinzui/shikigami: Concurrent dependency edits invalidate ambient qualification
* **Update**: FRIC-59 accepted: Status set to accepted.
* **Update**: FRIC-58 resolved: Status set to resolved.
* **Update**: FRIC-57 accepted: Status set to accepted.
* **Addition**: FRIC-60 records detour tooling friction with https://www.haskell.org/ghc/: Constructing AgentRunDeps in an optimized test module crashes the collector
* **Addition**: FRIC-59 records slowdown tooling friction with mori://shinzui/shikigami/plans/115-assess-candidates-with-a-registered-typed-decision-whose-output-cannot-select-repository-authority-or-recipient: Full test suites are not runnable together and git workspace cases race under parallelism
* **Addition**: FRIC-58 records slowdown tooling friction with mori://shinzui/shikigami/plans/114-bound-observation-with-observer-allowances-source-adapters-a-deterministic-pre-filter-and-the-proposal-ledger: Migration checksum lock was stale at the baseline
* **Addition**: FRIC-57 records nuisance documentation friction with mori://shinzui/shikigami/plans/114-bound-observation-with-observer-allowances-source-adapters-a-deterministic-pre-filter-and-the-proposal-ledger: Plan test filters use a pattern syntax tasty refuses

## 2026-11-04
* **Addition**: FRIC-56 records slowdown tooling friction with mori://shinzui/shikigami: Resuming adaptive qualification rebuilds the frozen native graph
* **Addition**: FRIC-55 records detour tooling friction with mori://shinzui/shikigami: Cold native qualification build interrupted before output publication
* **Addition**: FRIC-54 records slowdown tooling friction with mori://shinzui/shikigami: Qualification runtime rebuild repeats the entire frozen Cabal graph
* **Update**: FRIC-53 resolved: Resolve fresh external ingestion patch loss for delegated, session and adaptive native children without rewriting historical snapshots.
* **Update**: FRIC-52 resolved: Resolve the child association gap through the native owner and qualify pinned descendant admission.
* **Update**: FRIC-51 accepted: Document and accept the qualified local test concurrency; the bounded suites pass.

## 2026-11-03
* **Addition**: FRIC-53 records detour interface friction with mori://shinzui/shikigami: External native ingestion bypasses fresh workflow patch snapshots
* **Addition**: FRIC-52 records detour interface friction with mori://shinzui/shikigami: Continuing-worker child admission drops its objective association
* **Addition**: FRIC-51 records detour tooling friction with mori://shinzui/shikigami: Default parallel test execution exhausts PostgreSQL clients and fixture deadlines
* **Update**: FRIC-50 resolved: Status set to resolved.
* **Addition**: FRIC-50 records detour environment friction with mori://shinzui/shikigami: Native operator qualification omitted its manifest directory
* **Update**: FRIC-49 resolved: Resolve the pre-transport judgment-streaming blocker after verifying tagged Hackage descriptors and the real public provider through the application wrapper; broader plan acceptance remains separate.
* **Update**: FRIC-49 promoted: Filed Shikumi IR-5 for public judgment streaming, settings-aware typed derivation, atomic structured events and acknowledged attempt evidence; complete/stream acceptance remains blocked on a qualifying release.
* **Addition**: FRIC-49 records blocked interface friction with mori://shinzui/shikumi/packages/shikumi: Released Shikumi rejects streaming decision outputs before transport
* **Update**: FRIC-48 resolved: Verified Hackage descriptors and v0.12.0.2 tag at 5a62c3ef29cad50543f7bae97126e0431225998d, then solved the application against the fixed 2026-11-03T02:59:02Z index without new bounds overrides.
* **Addition**: FRIC-48 records blocked interface friction with mori://shinzui/kioku/packages/kioku-core: Published Kioku excludes the new Shikumi compatibility release
* **Update**: FRIC-46 resolved: Verified Hackage descriptors and upstream release tags, then reproduced a successful Shikumi 0.5/Baikai 0.10 solve at index-state 2026-11-03T02:09:47Z.
* **Update**: FRIC-47 accepted: Corrected plan 80 regression commands after reproducing the earlier Git-fixture contention and parallel PostgreSQL too-many-clients failures; serial rerun is the accepted qualification path.
* **Addition**: FRIC-47 records detour tooling friction with mori://shinzui/shikigami: Plan 80 regression command repeats the parallel Git fixture deadline failure
* **Addition**: FRIC-46 records blocked interface friction with mori://shinzui/shikumi/packages/shikumi: Published Shikumi descriptors exclude the required Baikai release

## 2026-11-02
* **Update**: FRIC-45 accepted: Accept the repeated cohort rebuild cost while preserving final native acceptance.
* **Addition**: FRIC-45 records slowdown tooling friction with mori://shinzui/shikigami: Corrected successor fixture recompiles the complete runtime cohort
* **Update**: FRIC-44 resolved: Match the native database environment to the current UUIDv7 allocator requirement.
* **Addition**: FRIC-44 records detour environment friction with mori://shinzui/shikigami: Apple fixture selects PostgreSQL 17 for an allocator requiring 18
* **Update**: FRIC-43 accepted: Triage the observed qualification constraint with its retained bounded workaround.
* **Update**: FRIC-31 accepted: Triage the observed qualification constraint with its retained bounded workaround.
* **Update**: FRIC-30 accepted: Triage the observed qualification constraint with its retained bounded workaround.
* **Update**: FRIC-29 accepted: Triage the observed qualification constraint with its retained bounded workaround.
* **Update**: FRIC-26 accepted: Triage the observed qualification constraint with its retained bounded workaround.
* **Update**: FRIC-24 accepted: Triage the observed qualification constraint with its retained bounded workaround.
* **Update**: FRIC-23 accepted: Triage the observed qualification constraint with its retained bounded workaround.
* **Update**: FRIC-22 accepted: Triage the observed qualification constraint with its retained bounded workaround.
* **Update**: FRIC-21 accepted: Triage the observed qualification constraint with its retained bounded workaround.
* **Update**: FRIC-19 accepted: Triage the observed qualification constraint with its retained bounded workaround.
* **Update**: FRIC-18 accepted: Triage the observed qualification constraint with its retained bounded workaround.
* **Update**: FRIC-17 accepted: Triage the observed qualification constraint with its retained bounded workaround.
* **Addition**: FRIC-43 records slowdown tooling friction with mori://shinzui/shikigami: Joint successor qualification waits for a cold frozen runtime build
* **Update**: FRIC-42 resolved: Restore final qualification against the current source without changing deployed SQL.
* **Addition**: FRIC-42 records detour tooling friction with mori://shinzui/shikigami: Checked migration and diagram artifacts lag the current source
* **Update**: FRIC-41 accepted: Accept the isolated launcher workaround; no upstream repository changes are needed for this qualification.
* **Addition**: FRIC-41 records detour environment friction with mori://shinzui/rei: A foreign dev shell installs hooks in the caller checkout
* **Update**: FRIC-40 resolved: Resolved the helper assumption and qualified recovery through the actual conversation workflow.
* **Addition**: FRIC-40 records detour tooling friction with mori://shinzui/shikigami: Execution fixture driver counted superseded attempts
* **Update**: FRIC-39 resolved: Fix migration scaffolding to preserve deployed filename gaps.
* **Addition**: FRIC-39 records detour tooling friction with mori://shinzui/shikigami: Migration scaffolder refuses the existing manifest gap

## 2026-11-01
* **Update**: FRIC-38 accepted: Accepted serial worker qualification as the reproducible existing fixture execution profile, without widening runtime deadlines.
* **Update**: FRIC-37 accepted: Accepted the existing Git metadata rebuild cost with a single final source boundary; changing version embedding is outside this type migration.
* **Update**: FRIC-36 accepted: Accepted the bounded existing compiler gate without expanding this domain migration into a compiler-harness rewrite.
* **Addition**: FRIC-38 records detour tooling friction with mori://shinzui/shikigami: Parallel worker acceptance exceeds Git fixture deadlines
* **Addition**: FRIC-37 records slowdown tooling friction with mori://shinzui/shikigami: Embedded Git metadata rebuilds the runtime closure at audit checkpoints

## 2026-10-31
* **Addition**: FRIC-36 records slowdown tooling friction with mori://shinzui/shikigami: Compiler boundary suite starts Cabal separately for every probe
* **Update**: FRIC-35 accepted: Retain native 0.22 ownership headers, keep generated output outside formatting, and reject fake generated banners in hand-owned paths.

## 2026-10-30
* **Addition**: FRIC-35 records detour documentation friction with mori://shinzui/keiro-runtime-patterns/docs/architecture-vertical-slice-modules: The generated firewall guide names a banner the released emitter no longer writes
* **Update**: FRIC-34 accepted: Accepted the narrow kiroku-cli TLS exception after compiled listener qualification.
* **Addition**: FRIC-34 records detour interface friction with mori://shinzui/kiroku/packages/kiroku-cli: Kiroku metrics 0.4 pulls a CLI with a stale TLS upper bound
* **Update**: FRIC-33 accepted: Baseline and current strict validation outputs compare byte-for-byte equal; retain the inherited eight diagnostics as a known qualification limit.
* **Addition**: FRIC-33 records detour process friction with mori://shinzui/shikigami: Strict request-bundle validation has inherited recommended-field failures
* **Update**: FRIC-32 resolved: Resolve the formatter/generator conflict through explicit ownership exclusions, verified with nix fmt on a generated module and the package definition.
* **Addition**: FRIC-32 records detour tooling friction with mori://shinzui/shikigami: Pre-commit formatting conflicts with deterministic Keiro generation
* **Addition**: FRIC-31 records detour tooling friction with mori://shinzui/shikigami: Batch qualification retains open stdin in a fake unattended vendor
* **Addition**: FRIC-30 records slowdown tooling friction with mori://shinzui/shikigami: Fixture-only corrections rebuild the qualified Linux dependency cohort
* **Addition**: FRIC-29 records slowdown tooling friction with mori://shinzui/shikigami: Expanded workspace gates wait for another frozen cohort rebuild
* **Update**: FRIC-28 resolved: Qualify UTF-8 controller setup without changing the repository payload environment.
* **Addition**: FRIC-28 records detour environment friction with mori://shinzui/shikigami: Linux fixture locale rejects the UTF-8 declaration schema
* **Update**: FRIC-27 resolved: Qualify the guest manager/local-filesystem startup retry before package and fixture IO.
* **Addition**: FRIC-27 records detour environment friction with mori://shinzui/shikigami: Apple fixture reaches systemctl before the guest manager is ready
* **Addition**: FRIC-26 records slowdown tooling friction with mori://shinzui/shikigami: Normal workflow qualification waits for a complete runtime rebuild
* **Update**: FRIC-25 resolved: Add a guest local-filesystem startup barrier before package setup; retain signature verification.
* **Addition**: FRIC-25 records slowdown environment friction with mori://shinzui/shikigami: Fresh Apple guests lose the package signature temporary file
* **Addition**: FRIC-24 records detour environment friction with mori://apple/container: Apple guest clock synchronization cancels absolute deadline guards
* **Addition**: FRIC-23 records slowdown tooling friction with mori://shinzui/shikigami: Frozen runtime rebuilds the full dependency graph for each fixture edit
* **Addition**: FRIC-22 records detour environment friction with mori://apple/container: Translated amd64 commands fail inside the qualified private workspace profile

## 2026-10-29
* **Update**: FRIC-21 logged: Two-core retry is not a reliable workaround; the same configure/defunct-helper symptom recurred during the profile/primitives build.
* **Update**: FRIC-21 logged: Record the successful two-core Apple build without claiming a cause or a general fix.
* **Update**: FRIC-20 resolved: Verified the corrected locale through the complete Linux runtime build.
* **Addition**: FRIC-21 records detour tooling friction with https://github.com/haskell/cabal: Cabal configure stayed blocked after its strip helper exited
* **Addition**: FRIC-20 records detour tooling friction with mori://shinzui/shikigami: Frozen Linux runtime omitted the UTF-8 build locale
* **Addition**: FRIC-19 records detour tooling friction with mori://shinzui/shikigami: Workflow scaffold gate includes handwritten core diffs
* **Addition**: FRIC-18 records detour interface friction with mori://systemd/systemd: Systemd timeout evidence can omit numeric wait status
* **Addition**: FRIC-17 records detour environment friction with mori://shinzui/shikigami: Full PostgreSQL suite exceeds shared fixture connection capacity
* **Update**: FRIC-16 resolved: Align the implementation plan with the enforced package boundary.
* **Addition**: FRIC-16 records detour documentation friction with mori://shinzui/shikigami: Workspace allocation placement conflicts with core package boundary

## 2026-10-28
* **Update**: FRIC-15 resolved: Isolate authorization fixture registry keys and verify the parallel core suite
* **Addition**: FRIC-15 records detour tooling friction with mori://shinzui/shikigami: Authorization tests share a process-global model provider key
* **Update**: FRIC-14 resolved: Restore upstream dependency source and verify the baseline core build
* **Addition**: FRIC-14 records blocked environment friction with mori://shinzui/shikigami: Configured Kikan authorization packages are absent
* **Update**: FRIC-13 accepted: Accept the qualified module-local O0 workaround after all 1057 tests, full build, compatible evolution/conformance and schema isolation passed.
* **Update**: FRIC-13 logged: Replace the disproven narrow transform workaround with the module-local unoptimized boundary that passed the complete capability group; full-suite qualification pending.
* **Update**: FRIC-13 logged: Full-suite recurrence invalidated acceptance of the provisional transform exclusion; reopen investigation.
* **Update**: FRIC-13 accepted: Accept the narrow compiler workaround after clean-build failure and passing controlled transform-disabled replay.
* **Addition**: FRIC-13 records detour tooling friction with https://www.haskell.org/ghc/: Expanded Flow registry crashes during garbage collection under GHC worker-wrapper
* **Update**: FRIC-12 accepted: EP-3 qualifies generation-bound message and timer publication and accepts the composition cost.
* **Addition**: FRIC-12 records detour interface friction with mori://shinzui/keiro/packages/keiro: Awakeable repair requires an explicit publishing-generation transaction
* **Update**: FRIC-11 resolved: Record the separately affected EP-2 occurrence after the producer was identified during EP-3.
* **Addition**: FRIC-11 records detour tooling friction with mori://shinzui/shikigami: Selection migration inherited executable output from the recipe comment
* **Update**: FRIC-10 resolved: The isolated migration recipe probe passed; applied migration bytes are unchanged.
* **Addition**: FRIC-10 records detour tooling friction with mori://shinzui/shikigami: Migration template executes the schema check inside SQL
* **Update**: FRIC-9 accepted: Accept the versioned codec solution and document the worker-before-producer rollout in ADR 0051.
* **Update**: FRIC-8 accepted: Retain the validated isolated-source workaround.
* **Addition**: FRIC-9 records detour interface friction with mori://shinzui/keiro/packages/keiro-dsl: Queue payload additions have no optional compatibility policy
* **Addition**: FRIC-8 records detour environment friction with mori://shinzui/kikan-en: Resource-ledger baseline needs isolated Kikan sources

## 2026-10-26
* **Update**: FRIC-7 resolved: Resolved the handler-hook gap using existing released APIs; no owner callback or release is required. ADR 0050 records the retention condition.

## 2026-10-25
* **Update**: FRIC-7 promoted: IR-10 and plan 91 retain the automatic-disposition acceptance gate as an explicit owner-release prerequisite.
* **Addition**: FRIC-7 records blocked interface friction with mori://shinzui/keiro: Automatic PGMQ exhaustion bypasses the domain disposition hook
* **Update**: FRIC-6 accepted: The complete keiro gate passes with zero durable-contract findings.
* **Addition**: FRIC-6 records detour tooling friction with mori://shinzui/shikigami: Keiro scaffold drift check includes hand-owned core edits
* **Update**: FRIC-5 accepted: Serial execution verified the full suite without exceeding connection capacity.
* **Update**: FRIC-4 accepted: Catalog validation completed through the existing local override.
* **Addition**: FRIC-5 records detour tooling friction with mori://shinzui/shikigami: Parallel PostgreSQL suite exhausts ephemeral connection capacity
* **Addition**: FRIC-4 records detour environment friction with mori://shinzui/shikigami: Default Cabal project points at missing Kikan packages
* **Update**: FRIC-3 accepted: The HTTPS archive cache fill bypassed the 403 without changing package selection.
* **Addition**: FRIC-3 records detour environment friction with https://hackage.haskell.org/package/hw-kafka-streamly-0.2.0.0: Legacy Cabal package mirror rejects a required source archive
* **Update**: FRIC-2 accepted: Serial test scheduling passed all 208 PostgreSQL cases without changing the fixture server or application pools.
* **Addition**: FRIC-2 records detour tooling friction with mori://shinzui/shikigami: Default PostgreSQL test parallelism exhausts fixture connections
* **Update**: FRIC-1 accepted: The upstream packages are available; use an isolated source checkout to validate without mutating the older local dependency checkout.
* **Addition**: FRIC-1 records blocked environment friction with mori://shinzui/kikan-en: Baseline build references absent Kikan action packages
* **Adoption**: Adopt the `friction-log` profile (`coordination.frictionLog`) from https://raw.githubusercontent.com/shinzui/okf-profiles/v0.23.0/package.dhall.
