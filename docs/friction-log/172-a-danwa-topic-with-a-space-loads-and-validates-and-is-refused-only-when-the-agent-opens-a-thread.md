---
type: Friction Entry
title: "A Danwa topic with a space loads and validates, and is refused only when the agent opens a thread"
description: "The topic doubles as the authorization target, which allows no whitespace, but nothing says so until a run's output is refused."
generated:
  by: "claude-code/claude-opus-5-6"
  at: "2026-12-31T03:43:42Z"
frictionId: FRIC-172
status: logged
impact: detour
kind: interface
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/shikigami/packages/danwa-pack"
plan: "docs/plans/178-let-agents-hold-bounded-peer-conversations-through-danwa.md"
workaround: "Use a topic without spaces, such as release-planning. docs/user/sinks.md now says so."
---
# A Danwa topic with a space loads and validates, and is refused only when the agent opens a thread

## Attempted

Declared the example peers with outputs = [ D.danwaConversation { topic = "release planning" } ] and enqueued a run of planner so that it opened a thread.

## Encountered

The declaration loaded, replies in existing threads were delivered, and only the run that opened a thread ended with sink.result outcome authorization_failed: invalid coordinates: output target segment must not contain whitespace or control characters.

## Workaround

Use a topic without spaces, such as release-planning. docs/user/sinks.md now says so.
