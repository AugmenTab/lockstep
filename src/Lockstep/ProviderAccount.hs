{- | The provider account, as Settings shows and changes it: whether Claude
Code is signed in (with the owner's Claude subscription; there is no API key
and no other way in), and signing in with the CLI's own flow.

Each check or sign-in is one invocation in the exchange
("Lockstep.Effects.Provider"), run by the provider container where the
credentials live; the service only reads what the CLI printed. The latest
check's and sign-in's names are kept in the state directory, so the page
finds them again. A previous sign-in still running is cancelled before a new
one starts; an ended one is removed.
-}
module Lockstep.ProviderAccount
  ( Account (..)
  , Check (..)
  , SignedIn (..)
  , readAccount
  , checkStatus
  , startSignIn
  , sendSignInCode
  ) where

import Control.Concurrent (threadDelay)
import Control.Exception (IOException, try)
import Crypto.Random (getRandomBytes)
import Data.Aeson qualified as Aeson
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteArray.Encoding (Base (Base16), convertToBase)
import Data.ByteString qualified as BS
import Data.Foldable (for_)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Text.Encoding.Error (lenientDecode)
import Flipstone.Prelude
import System.IO (FilePath)

import Lockstep.Effects.Provider (Ending (..), cancelInvocation, invocationEnding, prepareLogin, prepareStatus, rawOutput, removeInvocation, sendLoginCode)

-- | One check or sign-in: what the CLI printed so far, and how it ended (Nothing while it runs).
data Check
  = Check
  { checkName :: T.Text
  , checkOutput :: T.Text
  , checkEnding :: Maybe Ending
  }

-- | What the latest status check says, when it could be read.
data SignedIn
  = SignedIn
  { signedIn :: Bool
  , signedInMethod :: T.Text
  , signedInSubscription :: T.Text
  }

data Account
  = Account
  { accountStatus :: Maybe Check
  , accountSignedIn :: Maybe SignedIn
  , accountSignIn :: Maybe Check
  }

statusFile :: FilePath -> FilePath
statusFile stateDirectory =
  stateDirectory <> "/provider-status"

signInFile :: FilePath -> FilePath
signInFile stateDirectory =
  stateDirectory <> "/provider-signin"

readAccount :: FilePath -> IO Account
readAccount stateDirectory = do
  status <- traverse look =<< recorded (statusFile stateDirectory)
  signIn <- traverse look =<< recorded (signInFile stateDirectory)
  pure
    Account
      { accountStatus = status
      , accountSignedIn = status >>= signedInOf
      , accountSignIn = signIn
      }
 where
  look name = Check name <$> rawOutput name <*> invocationEnding name

-- | @auth status --json@'s answer, without the account's e-mail address.
signedInOf :: Check -> Maybe SignedIn
signedInOf check =
  -- The JSON object the CLI printed: from its first brace to its last (any warning on standard error follows it).
  case (checkEnding check, Aeson.decodeStrict (TE.encodeUtf8 (jsonPart (checkOutput check)))) of
    (Just (EndedExited _), Just (Aeson.Object o)) ->
      Just
        SignedIn
          { signedIn = KeyMap.lookup (Key.fromString "loggedIn") o == Just (Aeson.Bool True)
          , signedInMethod = textAt "authMethod" o
          , signedInSubscription = textAt "subscriptionType" o
          }
    _ -> Nothing
 where
  textAt key o =
    case KeyMap.lookup (Key.fromString key) o of
      Just (Aeson.String t) -> t
      _ -> T.empty
  jsonPart output =
    T.dropWhileEnd (/= '}') (T.dropWhile (/= '{') output)

-- | Asks the CLI whether it is signed in; the previous check's record is removed.
checkStatus :: FilePath -> IO (Either T.Text ())
checkStatus stateDirectory = do
  replaceInvocation (statusFile stateDirectory)
  name <- freshName "status-"
  prepared <- prepareStatus name
  case prepared of
    Left problem -> pure (Left problem)
    Right () -> Right () <$ record (statusFile stateDirectory) name

-- | Starts the CLI's sign-in with a Claude subscription; it prints the address to open.
startSignIn :: FilePath -> IO (Either T.Text ())
startSignIn stateDirectory = do
  replaceInvocation (signInFile stateDirectory)
  name <- freshName "signin-"
  prepared <- prepareLogin name
  case prepared of
    Left problem -> pure (Left problem)
    Right () -> Right () <$ record (signInFile stateDirectory) name

-- | The code the sign-in page showed, for the running sign-in.
sendSignInCode :: FilePath -> T.Text -> IO (Either T.Text ())
sendSignInCode stateDirectory code
  | T.null (T.strip code) = pure (Left (T.pack "Paste the code the sign-in page showed."))
  | T.any (\c -> c == '\n' || c == '\r') (T.strip code) || T.length code > 4096 = pure (Left (T.pack "That is not a sign-in code."))
  | otherwise = do
      current <- recorded (signInFile stateDirectory)
      case current of
        Nothing -> pure (Left (T.pack "Start signing in first."))
        Just name -> do
          ending <- invocationEnding name
          case ending of
            Nothing -> do
              sendLoginCode name code
              -- The page answers with the result: the sign-in ends moments after its code, and then whether Claude Code is signed in is checked.
              ended <- awaitEnding (60 :: Int) name
              if ended then checkStatus stateDirectory else pure (Right ())
            Just _ -> pure (Left (T.pack "That sign-in has ended. Start signing in again."))
 where
  awaitEnding tries name
    | tries <= 0 = pure False
    | otherwise = do
        ending <- invocationEnding name
        case ending of
          Just _ -> pure True
          Nothing -> threadDelay 500000 >> awaitEnding (tries - 1) name

{- | The invocation recorded in the file is given up: cancelled while it runs
(the provider removes nothing; its directory stays until it has ended and the
next replacement), removed once it has ended.
-}
replaceInvocation :: FilePath -> IO ()
replaceInvocation file = do
  current <- recorded file
  for_ current $ \name -> do
    ending <- invocationEnding name
    case ending of
      Nothing -> cancelInvocation name
      Just _ -> removeInvocation name

recorded :: FilePath -> IO (Maybe T.Text)
recorded file = do
  read' <- try (BS.readFile file)
  pure $ case read' of
    Left (_ :: IOException) -> Nothing
    Right bytes ->
      let
        name = T.strip (TE.decodeUtf8With lenientDecode bytes)
      in
        if T.null name then Nothing else Just name

record :: FilePath -> T.Text -> IO ()
record file name =
  BS.writeFile file (TE.encodeUtf8 name)

freshName :: String -> IO T.Text
freshName prefix = do
  bytes <- getRandomBytes 8 :: IO BS.ByteString
  pure (T.pack prefix <> TE.decodeUtf8With lenientDecode (convertToBase Base16 bytes))
