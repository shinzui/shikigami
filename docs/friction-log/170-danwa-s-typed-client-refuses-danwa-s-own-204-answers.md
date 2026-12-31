---
type: Friction Entry
title: "Danwa's typed client refuses Danwa's own 204 answers"
description: "danwa-client reads every route through servant's MultiVerb, which requires a content type. Danwa's server sends 204 without one, so joinConversation and every other empty operation fails with UnsupportedContentType after the server has applied it."
generated:
  by: "claude-code/claude-opus-5-6"
  at: "2026-12-31T02:07:26Z"
frictionId: FRIC-170
status: logged
impact: slowdown
kind: interface
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/danwa"
plan: "docs/plans/180-run-a-danwa-agent-without-kikan.md"
workaround: "danwa-pack treats that one answer to a join as success"
---
# Danwa's typed client refuses Danwa's own 204 answers

## Attempted

Join a participant through Danwa.Client.joinConversation at b71cc77

## Encountered

UnsupportedContentType application/octet-stream for a 204 with an empty body

```text
curl -i against danwa-server shows 204 No Content with no Content-Type; packs/danwa-pack/src/DanwaPack/Output/Client.hs, startJoinedConversation
```

## Workaround

danwa-pack treats that one answer to a join as success
