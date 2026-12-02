# 0137. Machines prove an Ed25519 key per session over a pinned gateway certificate

Date: 2026-12-01

Status: accepted


## Context

[MasterPlan 21](../masterplans/21-execute-governed-work-through-enrolled-machine-daemons.md)
lets a second computer join a deployment as an enrolled machine
([ADR 0135](0135-machine-daemons-ship-as-a-pack-behind-a-kernel-workspace-site-port.md)).
The machine's daemon connects outbound to a central gateway, so central reaches a
laptop behind NAT without opening a port on it. Before central sends a governed
command, it must know which machine holds the session. The machine must also know
that the peer is the deployment's gateway and not something else on the network.

Plan
[119](../plans/119-enroll-machines-and-hold-outbound-daemon-sessions-with-revocable-identities.md)
fixes both identities and how a session binds them. The vocabulary and the wire
protocol are in `packs/machine-pack/protocol` (`MachinePack.Types` and
`MachinePack.Protocol`).


## Decision

- **A machine is its Ed25519 key.**
  - The daemon generates the key pair on enrollment. The private half never leaves
    the machine's state directory.
  - The registry stores the public key and its fingerprint: the lowercase hex SHA-256
    of the raw key.
  - An operator approves a machine by comparing that fingerprint with the one the
    machine's owner reads out. The approval verb requires the fingerprint.
- **The gateway is its pinned certificate, not a certificate authority.**
  - The daemon's settings carry the SHA-256 of the gateway's DER certificate.
  - The daemon refuses any TLS peer whose certificate has a different digest, before
    it sends a frame.
  - A self-signed certificate is therefore enough. Rotating the certificate means
    updating each machine's setting.
- **Every session proves possession of the key over a fresh challenge, not with
  mutual TLS.**
  - The gateway answers every well-formed `Hello` with a fresh 32-byte nonce.
  - The daemon signs this domain-separated message:
    `"shikigami-machine-session/1" 0x00 nonce subject 0x00 certificate-digest`.
    The subject is the machine ID, or the enrollment offer ID while enrolling.
  - The message binds the proof to this challenge, this identity and this gateway's
    certificate. A proof cannot be replayed to another gateway or reused for another
    session.
- **Nothing is revealed or recorded before a valid proof.**
  - The gateway always issues a challenge.
  - Every failure before a valid signature, including a wrong, expired or reused
    enrollment code, is the same `NotAccepted` refusal and changes no registry row.
  - The specific refusals (pending approval, revoked, unknown key) are sent only
    after a valid proof. An unauthenticated peer cannot probe which machines exist.
- **The enrollment code is a one-time secret that is never stored.** It is 16
  random bytes, printed once by `machines offer`. The registry keeps only its
  SHA-256, and the type has no `Show` or JSON instance.
- **A machine holds one session at a time.** A newer authenticated session supersedes
  the older one, which is closed with `SessionSuperseded`.
- **Revocation is terminal.**
  - `Revoked` is a final registry status.
  - The gateway closes a revoked machine's live session within one heartbeat and
    refuses its key on every later connection with the distinct `SessionRevoked`
    answer.
  - Re-admitting the computer means enrolling a new key as a new machine.
- **Frames are bounded by phase.** A frame before authentication is at most 16 KiB.
  A frame after authentication is at most 2 MiB. Both lengths are checked before
  parsing.


## Alternatives rejected

- **Mutual TLS with client certificates.**
  - It needs a certificate authority, or per-machine certificates the operator
    issues and rotates.
  - A signed challenge inside the TLS session gives the same possession proof with one
    key type, and keeps machine identity in the registry instead of in a CA.
- **A bearer token issued at enrollment.** A copied token impersonates the machine
  until it is revoked. A private key that never leaves the machine cannot be
  replayed from a log or a backup of central.
- **Trusting the system certificate store for the gateway.** It needs a public name
  and a CA-issued certificate for a deployment that may be a laptop on a LAN.
  Pinning works for both.
- **Refusing an unknown machine before the challenge.** It saves one round trip, but
  it tells any peer which machine IDs exist.


## Consequences

- An operator distributes two values to a new machine out of band: the enrollment
  code and the gateway certificate fingerprint. The operations guide,
  `docs/operations/machines.md` (plan 119, Milestone 3), documents both.
- Losing a machine's state directory loses its identity, so the computer is enrolled
  again as a new machine. This is intended: a lost key is treated like a stolen one.
- Later children of MasterPlan 21 add commands, receipts and fences to the same
  authenticated session and never re-authenticate per command. Their authority is the
  session's machine identity combined with the command's binding.
