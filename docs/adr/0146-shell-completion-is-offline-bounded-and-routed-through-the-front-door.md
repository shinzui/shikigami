# 0146. Shell completion is offline, bounded, and routed through the front door

Date: 2026-12-19

Status: accepted. Amends [ADR 72](0072-public-cli-input-is-explicit-and-diagnostics-are-offline.md)
(a `completions` verb, and dynamic completion of local names). Builds on
[ADR 145](0145-one-front-door-routes-planes-and-each-plane-keeps-its-executable.md).

## Context

ADR 72 made optparse-applicative's native shell completion a discovery surface, but every
executable answered for itself, and once `shikigami` became a front door that runs some
planes in process and replaces itself with others, no single parser knew the whole command
line. Shell scripts that parse a command's grammar go stale with every new verb. A
completion request runs on every Tab press, in the user's shell, with whatever is on the
command line, which can include a token.

## Decision

`shikigami completions bash|zsh|fish` prints a static script, and the built-in
`--bash-completion-script`, `--zsh-completion-script` and `--fish-completion-script`
options print the same ones. Each script only asks the program, through optparse's
completion protocol (`--bash-completion-index`, `--bash-completion-word`, and for zsh and
fish `--bash-completion-enriched`), what to offer, so the scripts never change when a verb
is added. Function names derive from the program's first word with every character outside
`[A-Za-z0-9]` mapped to `_`, so a distribution named `kikan-shikigami` gets valid names.

The front door routes a request:

- On the root or a group's child it answers itself, from its own table: the planes, the
  group's commands, its own verbs and options, with summaries when enriched.
- Past a leaf it rewrites the request for that leaf (the index less the route words, the
  first word the extended program name) and runs the native parser or replaces itself with
  the plane binary, exactly as a run would.
- A legacy administration verb or leading option goes unchanged to the administration
  command, as a run would.
- Completion never prints an error and always exits 0; a plane that is not installed
  completes nothing.

A completer, which lists names for an argument, reads one directory and checks file types,
and nothing else: no file is opened, no Dhall evaluated, no configuration resolved, no
socket, database or process. Routine agent names, declaration files and waiting approval
asks are completed. Run ids, MCP server names and administration names are not: the first
and last need a database or a service, and MCP names need the tools file's Dhall
evaluated. Every completer is built with `offlineCompleter`, which runs the listing on its
own thread under a budget of 150 ms and 200 candidates and offers nothing when the listing
throws or misses the deadline.

When `SHIKIGAMI_COMPLETION_TRACE` names a file, each request appends one JSON line: the
time, the route words the front door consumed (words of its own table), the cursor index,
the number of words, how it was handled and, when answered by the front door, the elapsed
milliseconds; each completer appends its name, candidate count, elapsed milliseconds and
whether it hit the deadline. A trace never holds a word the person typed beyond the route
words. Failure to write it is ignored.

ADR 72's exclusion of alias expansion, fuzzy selection and interactive pickers stands.

## Consequences

Tab works the same through the front door and through each plane's own executable, and a
verb added to any parser completes without a script change. A routine agent on a slow or
unusual file system completes nothing rather than freezing the shell. Adding a completer
that needs anything beyond a directory listing, such as run ids from the run index,
requires a new record. The trace is safe to ask a user for.

## References

- [ExecPlan 149](../plans/149-complete-commands-options-and-names-from-the-shell-through-the-front-door.md)
- [MasterPlan 24](../masterplans/24-unify-the-shikigami-cli-behind-one-front-door-with-shell-completion.md)
- `shikigami-core/src/Shikigami/App/Cli/Completions.hs`,
  `shikigami-core/src/Shikigami/App/Cli/FrontDoor.hs`,
  `shikigami-agent/src/Shikigami/Agent/Command/Completers.hs`
