{- | A provider account's sign-in, as Settings shows and changes it: whether
its CLI (Claude Code or Codex) is signed in, signing in with the CLI's own
flow, and signing out.

Each account has its own runtime: a provider container over its own
credentials volume, serving its own folder of the exchange
("Lockstep.Effects.Provider"). Each check, sign-in or sign-out is one
invocation there; the service only reads what the CLI printed, and never sees
a credential. The latest check's and sign-in's names are kept in the state
directory per account (the main account's under the names R2 gave them), so
the page finds them again. A previous sign-in still running is cancelled
before a new one starts; an ended one is removed.
-}
module Lockstep.ProviderAccount
  ( runtimeOf
  , Account (..)
  , Check (..)
  , SignedIn (..)
  , readAccount
  , withoutEscapes
  , checkStatus
  , checkSignIn
  , signInConfirmed
  , startSignIn
  , sendSignInCode
  , signOut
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

import Lockstep.Data.Schedule (ProviderAccount, accountRuntime)
import Lockstep.Database qualified as DB
import Lockstep.Effects.Provider (Ending (..), Exchange (..), Login (..), cancelInvocation, invocationEnding, prepareLogin, prepareLogout, prepareStatus, rawOutput, removeInvocation, sendLoginCode)
import Lockstep.Kernel.Provider (AuthKind (..), Provider, Runtime (..), mainRuntime, signInMatches)

runtimeOf :: DB.Entity ProviderAccount -> Runtime
runtimeOf account =
  accountRuntime (DB.entityKey account) (DB.entity account)

exchangeOf :: Runtime -> T.Text -> Exchange
exchangeOf runtime =
  Exchange (runtimeName runtime) (runtimeProvider runtime)

-- | One check or sign-in: what the CLI printed so far, and how it ended (Nothing while it runs).
data Check
  = Check
  { checkName :: T.Text
  , checkOutput :: T.Text
  , checkEnding :: Maybe Ending
  }

{- | What the latest status check says, when it could be read: the invoker
gives both CLIs' answers in the same form, without the account's e-mail
address.
-}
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

-- | The main account keeps the names R2 gave its records.
stateFile :: String -> FilePath -> Runtime -> FilePath
stateFile kind stateDirectory runtime
  | runtimeName runtime == mainRuntime = stateDirectory <> "/provider-" <> kind
  | otherwise = stateDirectory <> "/provider-" <> kind <> "-" <> T.unpack (runtimeName runtime)

statusFile :: FilePath -> Runtime -> FilePath
statusFile =
  stateFile "status"

signInFile :: FilePath -> Runtime -> FilePath
signInFile =
  stateFile "signin"

readAccount :: FilePath -> Runtime -> IO Account
readAccount stateDirectory runtime = do
  status <- traverse look =<< recorded (statusFile stateDirectory runtime)
  signIn <- traverse look =<< recorded (signInFile stateDirectory runtime)
  pure
    Account
      { accountStatus = status
      , accountSignedIn = status >>= signedInOf
      , accountSignIn = signIn
      }
 where
  look name = Check name . withoutEscapes <$> rawOutput (exchangeOf runtime name) <*> invocationEnding (exchangeOf runtime name)

{- | What a CLI printed, without its terminal control sequences (colours and
cursor moves; Codex colours its sign-in address and code): a control
sequence introducer (ESC [), its parameter and intermediate bytes and its
final byte, or ESC and the one character after it. Shown on a page, they
would be noise, and an address wrapped in them would not be recognized.
-}
withoutEscapes :: T.Text -> T.Text
withoutEscapes output =
  case T.breakOn (T.singleton '\ESC') output of
    (before, rest)
      | T.null rest -> before
      | otherwise -> before <> withoutEscapes (afterEscape (T.drop 1 rest))
 where
  afterEscape rest =
    case T.uncons rest of
      Just ('[', sequence') -> T.drop 1 (T.dropWhile (\c -> c >= ' ' && c <= '?') sequence')
      _ -> T.drop 1 rest

-- | The status's JSON answer (Claude Code's own, or the invoker's for Codex).
signedInOf :: Check -> Maybe SignedIn
signedInOf check =
  -- The JSON object printed: from its first brace to its last (any warning on standard error follows it).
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

-- | Asks the account's CLI whether it is signed in; the previous check's record is removed.
checkStatus :: FilePath -> Runtime -> IO (Either T.Text ())
checkStatus stateDirectory runtime =
  replaceWith (statusFile stateDirectory runtime) "status-" runtime prepareStatus

{- | Asks the account's CLI whether it is signed in and waits for its answer
(30 seconds at most): Right True only when the CLI says it is signed in with
the method the account is authorized for ('signInConfirmed'); an answer that
does not come, cannot be read, or says otherwise is Right False.
-}
checkSignIn :: FilePath -> Runtime -> AuthKind -> IO (Either T.Text Bool)
checkSignIn stateDirectory runtime kind = do
  asked <- checkStatus stateDirectory runtime
  case asked of
    Left problem -> pure (Left problem)
    Right () -> do
      current <- recorded (statusFile stateDirectory runtime)
      ended <- maybe (pure False) (awaitEnding (60 :: Int) . exchangeOf runtime) current
      if ended
        then Right . signInConfirmed (runtimeProvider runtime) kind <$> readAccount stateDirectory runtime
        else pure (Right False)

{- | Whether the latest status says the CLI is signed in with the method the
account is authorized for ('signInMatches'): a subscription account signed in
to the Console, or one whose status could not be read, is not.
-}
signInConfirmed :: Provider -> AuthKind -> Account -> Bool
signInConfirmed provider kind account =
  case accountSignedIn account of
    Just s -> signedIn s && signInMatches provider kind (signedInMethod s)
    Nothing -> False

{- | Starts the CLI's own sign-in for the account's kind: Claude Code prints
the address to open and reads the code the page shows; Codex prints an
address and a code to enter there. A metered Claude Code account signs in to
the Claude Console; a metered Codex account cannot be signed in to
('Lockstep.Kernel.Provider.authSupported').
-}
startSignIn :: FilePath -> Runtime -> AuthKind -> IO (Either T.Text ())
startSignIn stateDirectory runtime kind =
  replaceWith (signInFile stateDirectory runtime) "signin-" runtime (prepareLogin login)
 where
  login =
    case kind of
      Subscription -> LoginSubscription
      Metered -> LoginMetered

-- | Signs the account's CLI out: only its own credentials; then whether it is signed in is checked.
signOut :: FilePath -> Runtime -> IO (Either T.Text ())
signOut stateDirectory runtime = do
  done <- replaceWith (signInFile stateDirectory runtime) "signout-" runtime prepareLogout
  case done of
    Left problem -> pure (Left problem)
    Right () -> do
      current <- recorded (signInFile stateDirectory runtime)
      ended <- maybe (pure False) (awaitEnding (60 :: Int) . exchangeOf runtime) current
      if ended then checkStatus stateDirectory runtime else pure (Right ())

replaceWith :: FilePath -> String -> Runtime -> (Exchange -> IO (Either T.Text ())) -> IO (Either T.Text ())
replaceWith file prefix runtime prepare = do
  replaceInvocation file runtime
  name <- freshName prefix
  prepared <- prepare (exchangeOf runtime name)
  case prepared of
    Left problem -> pure (Left problem)
    Right () -> Right () <$ record file name

-- | The code the sign-in page showed, for the account's running sign-in.
sendSignInCode :: FilePath -> Runtime -> T.Text -> IO (Either T.Text ())
sendSignInCode stateDirectory runtime code
  | T.null (T.strip code) = pure (Left (T.pack "Paste the code the sign-in page showed."))
  | T.any (\c -> c == '\n' || c == '\r') (T.strip code) || T.length code > 4096 = pure (Left (T.pack "That is not a sign-in code."))
  | otherwise = do
      current <- recorded (signInFile stateDirectory runtime)
      case current of
        Nothing -> pure (Left (T.pack "Start signing in first."))
        Just name -> do
          let
            exchange = exchangeOf runtime name
          ending <- invocationEnding exchange
          case ending of
            Nothing -> do
              sendLoginCode exchange code
              -- The page answers with the result: the sign-in ends moments after its code, and then whether the CLI is signed in is checked.
              ended <- awaitEnding (60 :: Int) exchange
              if ended then checkStatus stateDirectory runtime else pure (Right ())
            Just _ -> pure (Left (T.pack "That sign-in has ended. Start signing in again."))

awaitEnding :: Int -> Exchange -> IO Bool
awaitEnding tries exchange
  | tries <= 0 = pure False
  | otherwise = do
      ending <- invocationEnding exchange
      case ending of
        Just _ -> pure True
        Nothing -> threadDelay 500000 >> awaitEnding (tries - 1) exchange

{- | The invocation recorded in the file is given up: cancelled while it runs
(the provider removes nothing; its directory stays until it has ended and the
next replacement), removed once it has ended.
-}
replaceInvocation :: FilePath -> Runtime -> IO ()
replaceInvocation file runtime = do
  current <- recorded file
  for_ current $ \name -> do
    let
      exchange = exchangeOf runtime name
    ending <- invocationEnding exchange
    case ending of
      Nothing -> cancelInvocation exchange
      Just _ -> removeInvocation exchange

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
