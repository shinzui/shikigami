-- | Every number the machine protocol and its users check, in one place
-- (MasterPlan 21, Integration Points). Later children import these instead of
-- writing a number.
module MachinePack.Bounds
  ( preAuthFrameBytes,
    frameBytes,
    contentBytes,
    ledgerRecordBytes,
    handshakeSeconds,
    heartbeatSecondsRange,
    maxSessionsRange,
    offerMinutesRange,
    registryPageRows,
    receiptQueueDepth,
    backoffSecondsRange,
  )
where

-- | A frame before the session is authenticated: a Hello, a Challenge, a
-- Proof or a refusal. Small, so an unauthenticated peer can make the gateway
-- buffer little.
preAuthFrameBytes :: Int
preAuthFrameBytes = 16384

-- | Any frame after authentication, checked before parsing. A maximal receipt
-- (1 MiB of content as base64 plus its envelope) fits.
frameBytes :: Int
frameBytes = 2097152

-- | Raw bounded content per receipt in total (read bytes, diff bytes, stdout
-- and stderr prefixes), and UTF-8 content per file replacement.
contentBytes :: Int
contentBytes = 1048576

-- | One record of the machine's ledger (plan 120).
ledgerRecordBytes :: Int
ledgerRecordBytes = 2097152

-- | How long each handshake step may take.
handshakeSeconds :: Int
handshakeSeconds = 10

-- | The accepted heartbeat interval, inclusive.
heartbeatSecondsRange :: (Int, Int)
heartbeatSecondsRange = (5, 300)

-- | The accepted per-instance session ceiling, inclusive.
maxSessionsRange :: (Int, Int)
maxSessionsRange = (1, 1024)

-- | The accepted lifetime of an enrollment offer, in minutes, inclusive.
offerMinutesRange :: (Int, Int)
offerMinutesRange = (1, 1440)

-- | Rows in one registry inspection page.
registryPageRows :: Int
registryPageRows = 64

-- | Receipts a daemon holds for sending before 'sendReceipt' blocks.
receiptQueueDepth :: Int
receiptQueueDepth = 1024

-- | The daemon's reconnection backoff, initial and ceiling, in seconds.
backoffSecondsRange :: (Int, Int)
backoffSecondsRange = (1, 300)
