-- | A model-free example of consuming committed repository evidence.
module FlowPack.Examples.Body.RepositoryReview (repositoryReview, reviewSites, firstReviewFile) where

import Data.Aeson (Value, object, (.=))
import Data.Text (Text)
import Shikigami.Flow.Sdk

reviewSites :: [Text]
reviewSites = ["examples-review-first", "examples-review-second", "examples-review-third"]

firstReviewFile :: (RepositoryEvidence :> es) => Eff es (Either EvidenceRefusal EvidenceFile)
firstReviewFile = readRepositoryFile "examples-review-first" "reviews/first.md"

repositoryReview :: (RepositoryEvidence :> es) => Value -> Eff es Value
repositoryReview _ = do
  first <- firstReviewFile
  second <- readRepositoryFile "examples-review-second" "reviews/second.md"
  third <- readRepositoryFile "examples-review-third" "reviews/third.md"
  pure case sequence [first, second, third] of
    Left refusal -> object ["refusal" .= refusalCode refusal]
    Right files -> object ["references" .= map (.reference) files]
