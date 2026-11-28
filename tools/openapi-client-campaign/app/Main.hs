module Main (main) where

import Campaign.Apply (apply)
import Campaign.State (settings)
import Campaign.Sweep (SweepResult (..), assess, sweep)
import Control.Monad (unless)
import Data.Aeson (encode)
import Data.ByteString.Lazy.Char8 qualified as Lazy
import Data.Text (Text)
import Options.Applicative
import System.Exit (exitFailure)

data Command = Discover | Sweep (Maybe Text) | Apply Text

main :: IO ()
main = do
  selected <- execParser (info (commands <**> helper) fullDesc)
  config <- settings
  case selected of
    Discover -> Lazy.putStrLn . encode =<< assess config
    Sweep identifier -> do
      results <- sweep config identifier
      Lazy.putStrLn (encode results)
      unless (all (\row -> row.disposition `elem` ["completed", "existing", "no-openapi", "busy"]) results) exitFailure
    Apply identifier -> apply config identifier
  where
    commands =
      hsubparser
        ( command "discover" (info (flag' Discover (long "json" <> help "Report JSON") <|> pure Discover) (progDesc "Assess the Kikan API portfolio"))
            <> command
              "sweep"
              ( info
                  (Sweep <$> optional (strOption (long "only" <> metavar "JOB_ID")) <* switch (long "json" <> help "Report JSON"))
                  (progDesc "Run or recover eligible jobs through Shikigami")
              )
            <> command "apply" (info (Apply <$> strArgument (metavar "JOB_ID")) (progDesc "Run the recorded job after Shikigami admission"))
        )
