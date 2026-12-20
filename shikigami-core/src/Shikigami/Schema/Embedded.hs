{-# LANGUAGE TemplateHaskell #-}

-- | The schema this binary was built with: the Dhall files of the @schema@
-- submodule (shikigami-schema at 'embeddedCommit'), embedded at compile time.
--
-- 'embeddedCommit' is checked in. @just schema-pin-check@ fails when it and
-- the submodule's recorded commit (@git ls-tree HEAD schema@) differ, so the
-- bytes here are, byte for byte, the files GitHub serves at that commit.
-- Bumping the schema always edits this module, which recompiles the splice;
-- only an uncommitted edit under @schema/@ needs a @touch@ of this file
-- before a build sees it.
module Shikigami.Schema.Embedded
  ( embeddedCommit,
    embeddedFiles,
    lookupEmbedded,
  )
where

import Data.ByteString (ByteString)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Text qualified as Text
import Language.Haskell.TH.Syntax (lift)
import Shikigami.Schema.Splice (embedSchemaDirectory)
import Shikigami.Schema.TrustRoot (SchemaCommit, SchemaPath, mkSchemaCommit, mkSchemaPath)

-- | The shikigami-schema commit this binary embeds.
embeddedCommit :: SchemaCommit
embeddedCommit =
  $( either
       (fail . Text.unpack)
       lift
       (mkSchemaCommit "f6651118e681ce088dadcbebccdf70b8ceb9cbac")
   )

-- | Every schema file under @schema/@, keyed by its path in the repository.
-- The published repository's own Mori registration (@mori.dhall@, @mori/@)
-- is not a schema file and is left out.
embeddedFiles :: Map SchemaPath ByteString
embeddedFiles =
  Map.fromList
    [ (either (error . Text.unpack) id (mkSchemaPath path), bytes)
    | (path, bytes) <- rawFiles
    ]

lookupEmbedded :: SchemaPath -> Maybe ByteString
lookupEmbedded path = Map.lookup path embeddedFiles

rawFiles :: [(FilePath, ByteString)]
rawFiles = $(embedSchemaDirectory "../schema")
