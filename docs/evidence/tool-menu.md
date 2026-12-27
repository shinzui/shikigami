# Governed tool request sizes

Measured on 2026-12-27 UTC at the scripted API provider in
[ExecutionTranscriptSpec](../../shikigami-core/test-postgres/Shikigami/ExecutionTranscriptSpec.hs).
Reproduce from the repository root in the development shell.

```bash
cabal test shikigami-core-postgres-test --test-show-details=direct --test-options='--num-threads=1 -p governed'
```

Each cell of per-call figures follows request order. Bytes are Aeson encodings
of the messages, the offered tool definitions including guidance, and the
complete model context. The pinned estimator charges one unit per context
byte plus 256 per call. These estimates exclude output. The stub reports no
billable usage. No credentials or provider request headers enter the measurement.

## Search and invoke

The same declared printf observation runs once per task. The synthetic
schemas contain escaped quotes, newlines and Unicode. Both arms have a
131,072-token window and reserve 8,192 for output. The 128-binding ceiling
includes search, so 127 source tools is the largest paired comparison.

| Source tools | Menu | Calls | Messages | Definitions | Context | Total bytes | Estimated input tokens |
|---:|---|---:|---|---|---|---:|---:|
| 1 | Fixed | 2 | 181, 974 | 335, 335 | 595, 1388 | 1983 | 2495 |
| 16 | Fixed | 2 | 181, 974 | 4047, 4047 | 4307, 5100 | 9407 | 9919 |
| 16 | Discovery | 3 | 181, 920, 1713 | 256, 590, 256 | 516, 1589, 2048 | 4153 | 4921 |
| 127 | Fixed | 2 | 181, 974 | 31603, 31603 | 31863, 32656 | 64519 | 65031 |
| 127 | Discovery | 3 | 181, 920, 1713 | 256, 590, 256 | 516, 1589, 2048 | 4153 | 4921 |
| 128 | Fixed | 2 | 181, 974 | 31852, 31852 | 32112, 32905 | 65017 | 65529 |

At a 4,096-byte input allowance after framing and reserved output, the
127-tool fixed request was refused before a provider call. The discovery
request fit. For both arms the exact recorded size passed and one byte
less refused with zero sends. An additional one-tool run with 3,000
history characters and a 3,900-byte context ceiling sent 3,620, 3,666,
1,835 and 2,294 bytes. Its second call summarized with an empty menu.
The third offered the CLI selected by the single search.

Discovery adds one round trip. At 127 tools the whole task used about
94% fewer serialized bytes. The fixed one-tool task cost less than even
the three calls of the small discovery menu. Keep discovery opt-in.

## Recover two pages

The command writes a single long line and a multibyte tail. The fixed
control uses a 32,000-byte context ceiling. The combined run deliberately
lowers it to 10,240 bytes to force a summary between pages. This is a
recovery comparison with different ceilings, so it cannot isolate savings
from discovery. The summary is call four and has an empty schema array.
The following request contains the cursor and reader after losing the
source group. Only the final request contains the tail. Both runs launched
the command once across executor recreation.

| Menu | Calls | Messages | Definitions | Context | Total bytes | Estimated input tokens |
|---|---:|---|---|---|---:|---:|
| Fixed and reader | 4 | 181, 6450, 12282, 14756 | 587, 587, 587, 587 | 847, 7116, 12948, 15422 | 36333 | 37357 |
| Discovery and reader | 6 | 181, 924, 7193, 6127, 7625, 10099 | 508, 842, 508, 2, 508, 508 | 768, 1845, 7780, 6208, 8212, 10686 | 35499 | 37035 |
