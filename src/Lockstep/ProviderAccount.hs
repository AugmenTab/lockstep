{- | A provider account's sign-in, as Settings shows and changes it: whether
its CLI (Claude Code or Codex) is signed in, signing in with the CLI's own
flow, and signing out.

Each account has its own runtime: a provider container over its own
credentials volume, serving its own folder of the exchange
("Lockstep.Effects.Provider"). Each check, sign-in or sign-out is one
invocation there; the service only reads what the CLI printed, and never sees
a credential. The latest check's and sign-in's names are kept in the state
directory per account (the main account's under the names R2 gave them), so
the page finds them again. A sign-in or sign-out is begun only by
'Lockstep.Capacity.beginAuthChange', which names it and commits it on the
account, once the one before it was closed (a person's new sign-in first ends
one still running, 'endAuth'), and only then published
('Lockstep.Capacity.publishAuthChange'); an ended one's files are removed.
-}
module Lockstep.ProviderAccount
  ( runtimeOf
  , Account (..)
  , Check (..)
  , SignedIn (..)
  , readAccount
  , signedInOf
  , withoutEscapes
  , checkSignIn
  , checkBridge
  , statusConfirms
  , signInConfirmed
  , AuthOperation (..)
  , authName
  , launchAuth
  , exchangeOf
  , authProgress
  , authEnded
  , endAuth
  , awaitAuth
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
import System.Directory (doesFileExist)
import System.IO (FilePath)

import Lockstep.Data.Schedule (ProviderAccount, accountRuntime)
import Lockstep.Database qualified as DB
import Lockstep.Effects.Provider (Ending (..), Exchange (..), Login (..), cancelInvocation, endingConfirmed, exchangeDirectory, invocationEnding, prepareBridgeCheck, prepareLogin, prepareLogout, prepareStatus, rawOutput, removeInvocation, sendLoginCode)
import Lockstep.Kernel.Provider (AuthKind (..), AuthProgress (..), Provider, Runtime (..), mainRuntime, signInMatches)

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
  , signedInKeySource :: T.Text
  -- ^ where its key comes from, when its method is a key (the Console's own: @/login managed key@)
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

{- | The status's JSON answer (Claude Code's own, or the invoker's for Codex),
from a status that exited successfully: whatever a failed one printed says
nothing.
-}
signedInOf :: Check -> Maybe SignedIn
signedInOf check =
  -- The JSON object printed: from its first brace to its last (any warning on standard error follows it).
  case (checkEnding check, Aeson.decodeStrict (TE.encodeUtf8 (jsonPart (checkOutput check)))) of
    (Just (EndedExited 0), Just (Aeson.Object o)) ->
      Just
        SignedIn
          { signedIn = KeyMap.lookup (Key.fromString "loggedIn") o == Just (Aeson.Bool True)
          , signedInMethod = textAt "authMethod" o
          , signedInKeySource = textAt "apiKeySource" o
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

{- | Asks the account's CLI whether it is signed in, and waits for that
check's own answer (30 seconds at most): Right True only when it ended
successfully saying the CLI is signed in with the method the account is
authorized for ('statusConfirms'); an answer that does not come, cannot be
read, or says otherwise is Right False. Each check reads its own invocation,
never whichever check is recorded last: two checks at once never take each
other's answer. (The page shows the last one begun.)
-}
checkSignIn :: FilePath -> Runtime -> AuthKind -> IO (Either T.Text Bool)
checkSignIn stateDirectory runtime kind = do
  let
    file = statusFile stateDirectory runtime
  removeEnded file runtime
  name <- freshName "status-"
  let
    exchange = exchangeOf runtime name
  prepared <- prepareStatus exchange
  case prepared of
    Left problem -> pure (Left problem)
    Right () -> do
      record file name
      ended <- awaitEnding (60 :: Int) exchange
      if ended
        then do
          check <- Check name . withoutEscapes <$> rawOutput exchange <*> invocationEnding exchange
          pure (Right (statusConfirms (runtimeProvider runtime) kind (signedInOf check)))
        else pure (Right False)

checkBridge :: Runtime -> IO Bool
checkBridge runtime = do
  name <- freshName "bridge-"
  let
    exchange = exchangeOf runtime name
  prepared <- prepareBridgeCheck exchange
  case prepared of
    Left _ -> pure False
    Right () -> do
      ended <- awaitEnding (50 :: Int) exchange
      if ended
        then do
          outcome <- invocationEnding exchange
          removeInvocation exchange
          pure (outcome == Just (EndedExited 0))
        else cancelInvocation exchange >> pure False

{- | Whether a status says the CLI is signed in with the method the account
is authorized for ('signInMatches'): a subscription account signed in to the
Console, or one whose status could not be read, is not.
-}
statusConfirms :: Provider -> AuthKind -> Maybe SignedIn -> Bool
statusConfirms provider kind status =
  case status of
    Just s -> signedIn s && signInMatches provider kind (signedInMethod s) (signedInKeySource s)
    Nothing -> False

-- | 'statusConfirms', of the last check begun.
signInConfirmed :: Provider -> AuthKind -> Account -> Bool
signInConfirmed provider kind =
  statusConfirms provider kind . accountSignedIn

{- | A name for a new sign-in or sign-out, as 'Lockstep.Capacity.beginAuthChange'
records it before it is handed to the provider.
-}
authName :: AuthOperation -> IO T.Text
authName operation =
  freshName $ case operation of
    SigningIn -> "signin-"
    SigningOut -> "signout-"

-- | What changes an account's credentials.
data AuthOperation
  = SigningIn
  | SigningOut

{- | Hands the sign-in or sign-out of that name to the account's runtime: the
CLI's own sign-in for the account's kind (Claude Code prints the address to
open and reads the code the page shows; Codex prints an address and a code to
enter there; a metered Claude Code account signs in to the Claude Console, a
metered Codex account cannot be signed in to,
'Lockstep.Kernel.Provider.authSupported'), or its sign-out (only its own
credentials). Published only by 'Lockstep.Capacity.publishAuthChange', once
its authority is committed and while it is the account's open last one; the
one before it was closed: its files are removed if it ended, nothing is
cancelled.
-}
launchAuth :: FilePath -> Runtime -> AuthKind -> AuthOperation -> T.Text -> IO (Either T.Text ())
launchAuth stateDirectory runtime kind operation name = do
  let
    file = signInFile stateDirectory runtime
  removeEnded file runtime
  prepared <-
    case operation of
      SigningIn -> prepareLogin (case kind of Subscription -> LoginSubscription; Metered -> LoginMetered) (exchangeOf runtime name)
      SigningOut -> prepareLogout (exchangeOf runtime name)
  case prepared of
    Left problem -> pure (Left problem)
    Right () -> Right () <$ record file name

{- | Where the sign-in or sign-out of that name stands in the exchange: its
receipt confirms it ended; or its request is not there (never published, or
removed once it had ended); or it may run. Whether an unpublished one may
still be published is the account's to say ('Lockstep.Capacity.closeAuthChange').
-}
authProgress :: Runtime -> T.Text -> IO AuthProgress
authProgress runtime name = do
  let
    exchange = exchangeOf runtime name
  ending <- invocationEnding exchange
  published <- doesFileExist (exchangeDirectory exchange <> "/request.json")
  pure $ case ending of
    Just how | endingConfirmed how -> AuthEnded
    _
      | published -> AuthRunning
      | otherwise -> AuthUnpublished

-- | Whether the sign-in or sign-out of that name is not running: ended, confirmed, or not published.
authEnded :: Runtime -> T.Text -> IO Bool
authEnded runtime name =
  (/= AuthRunning) <$> authProgress runtime name

{- | Ends the sign-in or sign-out of that name if it has not ended: cancelled,
then waited for (30 seconds at most). Whether it has ended, confirmed: until
it has, no other begins.
-}
endAuth :: Runtime -> T.Text -> IO Bool
endAuth runtime name = do
  done <- authEnded runtime name
  if done
    then pure True
    else do
      cancelInvocation (exchangeOf runtime name)
      awaitAuth runtime name

-- | Waits for the sign-in or sign-out of that name to end (30 seconds at most); whether it has, confirmed.
awaitAuth :: Runtime -> T.Text -> IO Bool
awaitAuth runtime name =
  go (60 :: Int)
 where
  go tries
    | tries <= 0 = pure False
    | otherwise = do
        done <- authEnded runtime name
        if done then pure True else threadDelay 500000 >> go (tries - 1)

{- | The code the sign-in page showed, for the sign-in it was shown for (the
one the page named): given only to that sign-in, while it still runs and is
the account's last; then waited for, as it ends moments after its code.
-}
sendSignInCode :: Runtime -> Maybe T.Text -> T.Text -> T.Text -> IO (Either T.Text ())
sendSignInCode runtime current name code
  | T.null (T.strip code) = pure (Left (T.pack "Paste the code the sign-in page showed."))
  | T.any (\c -> c == '\n' || c == '\r') (T.strip code) || T.length code > 4096 = pure (Left (T.pack "That is not a sign-in code."))
  | current /= Just name || not (T.pack "signin-" `T.isPrefixOf` name) = pure (Left (T.pack "That sign-in is not the account's current one. Start signing in again."))
  | otherwise = do
      let
        exchange = exchangeOf runtime name
      ending <- invocationEnding exchange
      case ending of
        Nothing -> do
          sendLoginCode exchange code
          Right () <$ awaitAuth runtime name
        Just _ -> pure (Left (T.pack "That sign-in has ended. Start signing in again."))

awaitEnding :: Int -> Exchange -> IO Bool
awaitEnding tries exchange
  | tries <= 0 = pure False
  | otherwise = do
      ending <- invocationEnding exchange
      case ending of
        Just _ -> pure True
        Nothing -> threadDelay 500000 >> awaitEnding (tries - 1) exchange

{- | The invocation recorded in the file is removed if it has ended; one that
has not is left as it is (nothing is cancelled under another's feet).
-}
removeEnded :: FilePath -> Runtime -> IO ()
removeEnded file runtime = do
  current <- recorded file
  for_ current $ \name -> do
    let
      exchange = exchangeOf runtime name
    ending <- invocationEnding exchange
    for_ ending (const (removeInvocation exchange))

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
