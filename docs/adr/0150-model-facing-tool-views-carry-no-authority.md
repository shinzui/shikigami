# 0150. Model-facing tool views carry no authority

Date: 2026-12-27

Status: Proposed under [MasterPlan 27](../masterplans/27-make-governed-tools-easier-for-agents-to-use.md)


## Context

A durable Skill freezes its declared tool bindings at admission. Giving the model every schema can
consume much of a request budget. Giving it the full output of every operation can crowd out later
context. Search and paging can reduce both costs while keeping the admitted execution and its
protected evidence as the sources of authority.


## Decision

An admitted binding is eligible for selection. A model can request only a binding in the accepted
input that produced its reply. The execution store verifies that input at tool admission and the
runner verifies it before dispatch. Dispatch also requires the live binding and fresh authority under
[ADR 36](0036-external-agent-actions-require-fresh-exact-authorization.md) and
[ADR 127](0127-declared-tools-carry-their-authority-and-reach-each-host-through-one-decision.md).
Search can change a future request's menu. A summary carries no callable tools.

Model previews and pages are bounded views of a settled result. A cursor identifies a position in
retained output. The source capability, execution identity and fresh read authority govern access
even when the page was previously computed. Preview limits govern model context. Capture limits and
decode loss govern evidence completeness under
[ADR 147](0147-a-gate-decides-by-declared-checks-and-asks-only-when-one-fails.md). Expiring page access
leaves the protected operation evidence available to its replay owner under
[ADR 53](0053-execution-lifecycle-and-protected-replay-share-an-atomic-boundary.md).


The execution-helper/1 binding pins discovery semantics. The protected
request stores the selected definitions, their ordered bindings and a digest
of guidance. A committed search affects one ordinary request. Compaction
and retry preserve that choice. A repair starts from the required and
initial names. The reader follows the same binding cap as every other tool.

A provider must explicitly supply a capture lease for paging. The execution
owner records per-stream capture loss and keeps the latest cursors in the
accepted context independently of the original result group. Only typed
execution data can create these notices. At read and first delivery, the
worker checks the original action on the live authority port. Terminal
execution closes page access without deleting retained evidence.

## Alternatives rejected

Validating calls against the entire admitted catalog would allow calls to hidden tools. Reconstructing
a menu from a live provider registry would change the accepted input on replay. Treating a cursor as
a grant would let a copied cursor carry authority. Re-running the source to obtain later pages could
repeat an effect and return different evidence.


## Consequences

Deployment requires compatible readers before opt-in writers emit the new fields. The model budget
includes the selected schemas, guidance, preview and continuation metadata. A fixed-menu bridge can
adopt per-request discovery after it can enforce the same menu for listing and calls. Gates continue
to use owner evidence and refuse incomplete capture even after every available page has been read.
