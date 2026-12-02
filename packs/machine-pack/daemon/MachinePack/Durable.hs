-- | Crash-safe publication of the daemon's state files: the identity
-- (plan 119) and the ledger (plan 120).
--
-- A file is written as @<name>.tmp-<random>@ in its target directory,
-- synced, renamed over the final name, and the directory is synced. A
-- reader therefore sees the old file or the new one, never a torn write.
module MachinePack.Durable
  ( publishFile,
    syncDirectory,
    isTemporaryName,
  )
where

import Control.Exception (bracket)
import Data.ByteString (ByteString)
import Data.ByteString.Unsafe (unsafeUseAsCStringLen)
import Data.List (isInfixOf)
import Data.Word (Word64)
import Foreign.Ptr (castPtr, plusPtr)
import Numeric (showHex)
import System.FilePath ((</>))
import System.Posix.Files (rename, setFileMode)
import System.Posix.IO (OpenMode (..), cloexec, closeFd, creat, defaultFileFlags, exclusive, fdWriteBuf, openFd)
import System.Posix.Types (Fd)
import System.Posix.Unistd (fileSynchronise)
import System.Random (randomIO)

-- | Write @name@ in @directory@ durably, with mode 0600.
publishFile :: FilePath -> FilePath -> ByteString -> IO ()
publishFile directory name bytes = do
  suffix <- randomIO :: IO Word64
  let temporary = directory </> (name <> ".tmp-" <> showHex suffix "")
      target = directory </> name
  bracket (openFd temporary WriteOnly defaultFileFlags {creat = Just 0o600, exclusive = True, cloexec = True}) closeFd \fd -> do
    writeAll fd bytes
    fileSynchronise fd
  setFileMode temporary 0o600
  rename temporary target
  syncDirectory directory

-- | Sync a directory, so a rename or removal in it survives a crash.
syncDirectory :: FilePath -> IO ()
syncDirectory directory = bracket (openFd directory ReadOnly defaultFileFlags {cloexec = True}) closeFd fileSynchronise

-- | A leftover temporary file of 'publishFile'.
isTemporaryName :: FilePath -> Bool
isTemporaryName name = ".tmp-" `isInfixOf` name

writeAll :: Fd -> ByteString -> IO ()
writeAll fd bytes = unsafeUseAsCStringLen bytes \(pointer, size) -> go (castPtr pointer) size
  where
    go _ 0 = pure ()
    go pointer remaining = do
      written <- fromIntegral <$> fdWriteBuf fd pointer (fromIntegral remaining)
      go (pointer `plusPtr` written) (remaining - written)
