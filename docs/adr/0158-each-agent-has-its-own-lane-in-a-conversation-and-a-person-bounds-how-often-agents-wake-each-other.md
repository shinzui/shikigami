# 0158. Each agent has its own lane in a conversation, and a person bounds how often agents wake each other

Date: 2026-12-30

Status: accepted.


## Context

A conversation was one workflow and one session, whoever was addressed in it. Every agent that
listened for a channel's event answered every message, and two agents in one thread would have
shared a journal, a session and a reply identity.

Agents that can address each other also need an end. A reply that wakes a peer, whose reply
wakes the first agent, is a loop that spends model calls until someone notices. Neither agent
can be trusted to stop it, because what an agent writes is not an authority
([ADR 0112](0112-kernel-invariants-are-closed-adts-and-injected-context-is-evidence.md)).


## Decision

**Each agent has a lane of its own in a conversation.** A lane has its own workflow id, session
and epochs. At most one lane per conversation keeps the ids conversations had before, so a
conversation that already exists continues under its old workflow id for its original agent.

**The operator says who may address whom.** A channel may have a peer directory: each agent's
participant and the agents it may address. The Danwa pack reads it from `sinks.danwa.peers`.
With a directory, only the agent whose participant was addressed runs. Without one, agents are
matched on event type as before, and no reply wakes anyone.

**A line of a reply that begins with `@name` is a proposal.** Only the directory grants it. A
name that is not permitted stays plain text and is logged.

**A person's message opens a round, and a round has a fixed number of wakes.** Every reply is
counted once, in the round it belongs to. Its peers are all woken or none are. A reply that
would pass the limit is still posted, and wakes nobody. Anyone the directory does not list is a
person.

**The decision is stored before the reply.** It is keyed by the conversation, the message
answered and the agent, and holds the names. A repeat after a crash reads it, so it uses no
second wake, and a setting changed in between cannot make the mentions differ from what was
counted.


## Alternatives considered

- **Let agents decide when to stop.** The skills ask them to, and that is a courtesy. One agent
  that always answers is enough to defeat it.
- **Limit each agent, or each hour.** Neither matches what a person wants to know, which is how
  much one question can cost. A limit per round is that number.
- **Wake as many peers as the limit still allows.** The reply would then say it asked someone
  who never heard of it, and which of them is arbitrary.
- **Put the agent in every conversation's workflow id.** It is simpler, and it would abandon
  every conversation that is waiting for its next message.
- **Delegation between agents.** It gives one parent one result. It has no thread that a person
  can read or join.


## Consequences

- One question costs at most one turn for each agent the person addressed, plus the limit.
- An agent from another deployment that is not in the directory counts as a person and opens
  rounds. List every agent that posts in the channel.
- A message that opens a thread is outside the limit, because no round exists yet. It wakes
  only permitted peers, and their replies are counted.
- `shikigami admin conversations show` explains why an exchange stopped. It prints no message
  text.
- A woken agent reads the thread's latest messages from the chat service. If the service cannot
  be reached, the turn waits.
