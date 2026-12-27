{-# LANGUAGE DataKinds #-}

-- | Positions address UTF-8 bytes in immutable protected text. The wire
-- budget is separate: JSON escaping can cost more than the original bytes.
module Shikigami.Execution.ResultPage where

import Data.Aeson qualified as A
import Data.ByteString qualified as BS
import Data.ByteString.Lazy qualified as Lazy
import Data.Text qualified as T
import Data.Text.Encoding qualified as T
import Data.Text.Encoding.Error (lenientDecode)
import Numeric.Natural (Natural)
import Shikigami.Decision.Contract (versionedDigest)
import Shikigami.Execution.Coordinate
import Shikigami.Execution.Identity (OperationId)
import Shikigami.FormatVersion (FormatVersion (V1))
import Shikigami.Prelude

data Encoding = Utf8 | CutCharacter | InvalidEncoding | UnknownEncoding
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

data Stream = Stdout | Stderr | TextResult
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON, FromJSON)

data Capture = Capture
  { body :: !Text,
    encoding :: !Encoding,
    capturedBytes :: !Int,
    droppedBytes :: !(Maybe Natural)
  }
  deriving stock (Eq, Generic)
  deriving anyclass (ToJSON, FromJSON)

-- A valid prefix cut by the capture limit can still be paged. Never
-- interpret a replacement character as proof of the original encoding.
capture :: BS.ByteString -> Maybe Natural -> Capture
capture bytes dropped =
  case T.decodeUtf8' bytes of
    Right text -> make text Utf8
    Left _ | maybe False (> 0) dropped, T.Some text suffix _ <- T.streamDecodeUtf8With lenientDecode bytes, T.encodeUtf8 text <> suffix == bytes, not (BS.null suffix) -> make text CutCharacter
    Left _ -> make (T.decodeUtf8Lenient bytes) InvalidEncoding
  where
    make text encoding = Capture text encoding (BS.length bytes) dropped

-- The protected store allows 1 MiB per receipt, including the result,
-- references and continuation. Share one million encoded bytes between
-- stream bodies, lending unused space to the longer stream. Compute loss
-- in raw UTF-8 bytes, never in escaped JSON bytes.
fitCapturePair :: Capture -> Capture -> (Capture, Capture)
fitCapturePair out err = (fit (budget - min half errSize) outSize out, fit (budget - min half outSize) errSize err)
  where
    budget = 1000000
    half = budget `div` 2
    outSize = fromIntegral (Lazy.length (A.encode out.body))
    errSize = fromIntegral (Lazy.length (A.encode err.body))
    fit :: Int -> Int -> Capture -> Capture
    fit limit size original
      | size <= limit = original
      | otherwise =
          let body = prefix limit original.body
              removed = BS.length (T.encodeUtf8 original.body) - BS.length (T.encodeUtf8 body)
              droppedBytes = case original.encoding of
                Utf8 -> (+ fromIntegral removed) <$> original.droppedBytes
                CutCharacter -> (+ fromIntegral removed) <$> original.droppedBytes
                _ -> Nothing
           in original {body, droppedBytes}

data Reference = Reference
  { format :: !(FormatVersion "tool-result"),
    execution :: !ExecutionId,
    operation :: !OperationId,
    stream :: !Stream,
    digest :: !Text,
    retainedBytes :: !Int
  }
  deriving stock (Eq, Generic)
  deriving anyclass (ToJSON, FromJSON)

data Cursor = Cursor
  { source :: !Reference,
    offset :: !Int,
    checksum :: !Text
  }
  deriving stock (Eq, Generic)
  deriving anyclass (ToJSON, FromJSON)

data Retained = Retained
  { reference :: !Reference,
    content :: !Capture
  }
  deriving stock (Eq, Generic)
  deriving anyclass (ToJSON, FromJSON)

data Result = Result
  { exitCode :: !(Maybe Int),
    timedOut :: !Bool,
    streams :: ![Retained]
  }
  deriving stock (Eq, Generic)
  deriving anyclass (ToJSON, FromJSON)

data Page = Page
  { stream :: !Stream,
    start :: !Int,
    end :: !Int,
    text :: !Text,
    capturedBytes :: !Int,
    droppedBytes :: !(Maybe Natural),
    encoding :: !Encoding,
    complete :: !Bool,
    next :: !(Maybe Cursor)
  }
  deriving stock (Eq, Generic)
  deriving anyclass (ToJSON, FromJSON)

retain :: ExecutionId -> OperationId -> Stream -> Capture -> Retained
retain execution operation stream content =
  Retained (Reference V1 execution operation stream (versionedDigest "shikigami.retained-stream/1" content) (BS.length (T.encodeUtf8 content.body))) content

cursor :: Reference -> Int -> Cursor
cursor source offset = Cursor source offset (versionedDigest "shikigami.stream-cursor/1" (source, offset))

-- Binary search on a short Unicode prefix. Each character costs at least
-- one encoded byte, so even a single very long line has bounded work.
prefix :: Int -> Text -> Text
prefix budget text = go 0 (T.length candidate)
  where
    candidate = T.take budget text
    go lo hi
      | lo >= hi = T.take lo candidate
      | Lazy.length (A.encode (T.take mid candidate)) <= fromIntegral budget = go mid hi
      | otherwise = go lo (mid - 1)
      where
        mid = (lo + hi + 1) `div` 2

page :: Int -> Retained -> Int -> Maybe Page
page budget (Retained ref content) start = do
  guard (start >= 0 && start <= ref.retainedBytes)
  remaining <- either (const Nothing) Just (T.decodeUtf8' (BS.drop start (T.encodeUtf8 content.body)))
  let text = prefix budget remaining
      end = start + BS.length (T.encodeUtf8 text)
      readable = content.encoding `elem` [Utf8, CutCharacter]
      next = if readable && end < ref.retainedBytes then Just (cursor ref end) else Nothing
  guard (T.null remaining || end > start)
  pure (Page ref.stream start end text content.capturedBytes content.droppedBytes content.encoding (content.encoding == Utf8 && content.droppedBytes == Just 0) next)

resume :: Cursor -> Retained -> Maybe Page
resume wanted retained = do
  let ref = retained.reference
  guard (wanted == cursor ref wanted.offset && wanted.offset > 0 && wanted.offset < ref.retainedBytes)
  guard (retained.content.encoding `elem` [Utf8, CutCharacter] && retained == retain ref.execution ref.operation ref.stream retained.content)
  page 4096 retained wanted.offset

render :: (ToJSON a) => a -> Text
render = T.decodeUtf8 . Lazy.toStrict . A.encode

preview :: Int -> Result -> Maybe (Text, [Cursor])
preview budget result = do
  pages <- traverse (\stream -> page budget stream 0) result.streams
  pure (render (A.object ["exitCode" A..= result.exitCode, "timedOut" A..= result.timedOut, "streams" A..= pages]), [c | p <- pages, Just c <- [p.next]])

notice :: [Cursor] -> Text
notice cursors = "Retained output. Pass a cursor to read_tool_result: " <> render cursors
