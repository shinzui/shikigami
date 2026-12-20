{-# LANGUAGE MultiWayIf #-}

-- | Compile-time helpers for "Shikigami.Schema.Embedded". A splice cannot call
-- a function defined in its own module, so they live here.
module Shikigami.Schema.Splice
  ( embedSchemaDirectory,
  )
where

import Data.FileEmbed (embedFile, makeRelativeToProject)
import Data.List (isPrefixOf, isSuffixOf, sort)
import Language.Haskell.TH (Exp (..), Q, runIO)
import Language.Haskell.TH.Syntax (lift)
import Shikigami.Schema.TrustRoot (mkSchemaPath)
import System.Directory (doesDirectoryExist, doesFileExist, listDirectory)
import System.FilePath ((</>))

-- | @[(FilePath, ByteString)]@: every schema file of the directory, relative
-- to the package, keyed by its @/@-separated path. Fails the build when the
-- directory holds no @Agent.dhall@, which is what an uninitialized submodule
-- looks like.
embedSchemaDirectory :: FilePath -> Q Exp
embedSchemaDirectory relativeToPackage = do
  root <- makeRelativeToProject relativeToPackage
  paths <- runIO (schemaFiles root)
  if "Agent.dhall" `notElem` paths
    then fail ("schema/ is empty (" <> root <> "): run git submodule update --init")
    else case [path | path <- paths, Left _ <- [mkSchemaPath path]] of
      invalid : _ -> fail ("schema/" <> invalid <> " is not a valid schema file path")
      [] -> ListE <$> traverse (embedOne root) paths

-- | The @.dhall@ files under a directory, relative, @/@-separated and sorted,
-- skipping hidden entries (the submodule's @.git@) and the published
-- repository's own Mori registration (@mori.dhall@, @mori/@).
schemaFiles :: FilePath -> IO [FilePath]
schemaFiles root = do
  exists <- doesDirectoryExist root
  if exists then sort <$> go "" else pure []
  where
    go relative = do
      entries <- listDirectory (root </> relative)
      concat <$> traverse (visit relative) entries
    visit relative entry = do
      let child = if null relative then entry else relative <> "/" <> entry
      isDirectory <- doesDirectoryExist (root </> child)
      isFile <- doesFileExist (root </> child)
      if
        | "." `isPrefixOf` entry -> pure []
        | child == "mori" || child == "mori.dhall" -> pure []
        | isDirectory -> go child
        | isFile && ".dhall" `isSuffixOf` entry -> pure [child]
        | otherwise -> pure []

embedOne :: FilePath -> FilePath -> Q Exp
embedOne root path = do
  bytes <- embedFile (root </> path)
  name <- lift path
  pure (TupE [Just name, Just bytes])
