{- | The local owner and their sessions.

The launcher asks the service for a one-time launch grant and opens the
browser with the grant's token in the address's fragment, which browsers
never send to a server. The page posts it once; the grant is consumed and
exchanged for a server-managed session whose token lives only in an
HttpOnly, SameSite=Strict cookie. Only SHA-256 digests of tokens are stored.
Reaching the service from this computer grants nothing by itself.
-}
module Lockstep.Session
  ( Owner (..)
  , ensureOwner
  , findOwner
  , mintLaunchGrant
  , redeemLaunchGrant
  , sessionForToken
  , revokeSessions
  , sessionCookieName
  , sessionCookie
  , expiredSessionCookie
  , setCookieHeader
  , launchGrantLifetime
  , sessionLifetime
  ) where

import Crypto.Random (getRandomBytes)
import Data.ByteArray.Encoding (Base (Base64URLUnpadded), convertToBase)
import Data.ByteString qualified as BS
import Data.ByteString.Builder qualified as Builder
import Data.ByteString.Lazy qualified as LBS
import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.String (fromString)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Time qualified as Time
import Flipstone.Prelude
import Network.HTTP.Types qualified as HTTP
import Orville.PostgreSQL qualified as O
import Web.Cookie qualified as Cookie

import Lockstep.Data.HostPath (HostPath)
import Lockstep.Data.Human qualified as Human
import Lockstep.Data.Session qualified as Session
import Lockstep.Data.Workspace qualified as Workspace
import Lockstep.Database qualified as DB

-- | The authenticated person and the workspace they own.
data Owner
  = Owner
  { ownerHuman :: DB.Entity Human.Human
  , ownerWorkspace :: DB.Entity Workspace.Workspace
  }

launchGrantLifetime :: Time.NominalDiffTime
launchGrantLifetime =
  120

-- | Thirty days; opening Lockstep again starts a new session.
sessionLifetime :: Time.NominalDiffTime
sessionLifetime =
  30 * 24 * 60 * 60

{- | The installation's owner and workspace, created on first use with names
the owner can change in Settings.
-}
ensureOwner :: O.MonadOrville m => HostPath -> m Owner
ensureOwner projectsDirectory =
  O.withTransaction $ do
    existing <- findOwner
    case existing of
      Just owner -> pure owner
      Nothing -> do
        human <- O.insertAndReturnEntity DB.humanTable (Human.newHuman Human.defaultDisplayName)
        workspace <-
          O.insertAndReturnEntity DB.workspaceTable $
            Workspace.Workspace
              { Workspace.workspaceName = Workspace.defaultWorkspaceName
              , Workspace.workspaceOwnerId = DB.entityKey human
              , Workspace.workspaceProjectsDirectory = projectsDirectory
              , Workspace.workspaceSetupPreference = Workspace.AskEachTime
              }
        pure (Owner human workspace)

-- | The installation's workspace: this release has one local owner.
findOwner :: O.MonadOrville m => m (Maybe Owner)
findOwner = do
  mbWorkspace <- O.findFirstEntityBy DB.workspaceTable (O.orderBy (O.orderByField DB.insertedAtField O.ascendingOrder))
  case mbWorkspace of
    Nothing -> pure Nothing
    Just workspace -> do
      mbHuman <- O.findEntity DB.humanTable (Workspace.workspaceOwnerId (DB.entity workspace))
      pure (fmap (`Owner` workspace) mbHuman)

newToken :: IO T.Text
newToken = do
  bytes <- getRandomBytes 32 :: IO BS.ByteString
  pure (TE.decodeLatin1 (convertToBase Base64URLUnpadded bytes))

-- | A one-time grant for the owner; the token is returned once and never stored.
mintLaunchGrant :: O.MonadOrville m => Owner -> m T.Text
mintLaunchGrant owner = do
  now <- liftIO Time.getCurrentTime
  token <- liftIO newToken
  _ <-
    O.insertAndReturnEntity DB.launchGrantTable $
      Session.LaunchGrant
        { Session.grantHumanId = DB.entityKey (ownerHuman owner)
        , Session.grantTokenDigest = Session.tokenDigest token
        , Session.grantExpiresAt = Time.addUTCTime launchGrantLifetime now
        , Session.grantConsumedAt = Nothing
        }
  pure token

{- | Consumes an unexpired, unused grant (at most once, even when two requests
race: the update succeeds only while the grant is unused) and opens a session
for its person. The session's token, for the cookie.
-}
redeemLaunchGrant :: O.MonadOrville m => T.Text -> m (Maybe T.Text)
redeemLaunchGrant token = do
  now <- liftIO Time.getCurrentTime
  let
    digest = Session.tokenDigest token
  O.withTransaction $ do
    mbGrant <-
      O.findFirstEntityBy DB.launchGrantTable . O.where_ $
        O.fieldEquals DB.grantTokenDigestField digest
    case mbGrant of
      Just grant
        | Session.grantExpiresAt (DB.entity grant) > now -> do
            consumed <-
              O.updateFieldsAndReturnRowCount
                DB.launchGrantTable
                (O.setField DB.grantConsumedAtField (Just now) :| [])
                (Just (O.fieldEquals DB.grantTokenDigestField digest `O.andExpr` O.fieldIsNull DB.grantConsumedAtField))
            if consumed /= 1
              then pure Nothing
              else do
                sessionToken <- liftIO newToken
                _ <-
                  O.insertAndReturnEntity DB.sessionTable $
                    Session.Session
                      { Session.sessionHumanId = Session.grantHumanId (DB.entity grant)
                      , Session.sessionTokenDigest = Session.tokenDigest sessionToken
                      , Session.sessionExpiresAt = Time.addUTCTime sessionLifetime now
                      , Session.sessionRevokedAt = Nothing
                      }
                pure (Just sessionToken)
      _ -> pure Nothing

-- | The owner of the live session the token names; nothing if it is expired, revoked or unknown.
sessionForToken :: O.MonadOrville m => T.Text -> m (Maybe Owner)
sessionForToken token = do
  now <- liftIO Time.getCurrentTime
  mbSession <-
    O.findFirstEntityBy DB.sessionTable . O.where_ $
      O.fieldEquals DB.sessionTokenDigestField (Session.tokenDigest token)
        `O.andExpr` O.fieldIsNull DB.sessionRevokedAtField
  case mbSession of
    Just session
      | Session.sessionExpiresAt (DB.entity session) > now -> do
          owner <- findOwner
          pure $ case owner of
            Just o | DB.entityKey (ownerHuman o) == Session.sessionHumanId (DB.entity session) -> Just o
            _ -> Nothing
    _ -> pure Nothing

-- | Ends every session of the person.
revokeSessions :: O.MonadOrville m => Human.HumanId -> m ()
revokeSessions human = do
  now <- liftIO Time.getCurrentTime
  O.updateFields
    DB.sessionTable
    (O.setField DB.sessionRevokedAtField (Just now) :| [])
    (Just (O.fieldEquals DB.humanIdField human `O.andExpr` O.fieldIsNull DB.sessionRevokedAtField))

sessionCookieName :: BS.ByteString
sessionCookieName =
  TE.encodeUtf8 (T.pack "lockstep_session")

-- | The @Set-Cookie@ value for a new session.
sessionCookie :: T.Text -> BS.ByteString
sessionCookie token =
  cookieHeader (TE.encodeUtf8 token) (round sessionLifetime)

-- | The @Set-Cookie@ value that removes the session cookie.
expiredSessionCookie :: BS.ByteString
expiredSessionCookie =
  cookieHeader BS.empty 0

-- | The name of the response header that carries these values.
setCookieHeader :: HTTP.HeaderName
setCookieHeader =
  fromString "Set-Cookie"

cookieHeader :: BS.ByteString -> Integer -> BS.ByteString
cookieHeader value maxAge =
  LBS.toStrict . Builder.toLazyByteString $
    Cookie.renderSetCookie
      Cookie.defaultSetCookie
        { Cookie.setCookieName = sessionCookieName
        , Cookie.setCookieValue = value
        , Cookie.setCookiePath = Just (TE.encodeUtf8 (T.pack "/"))
        , Cookie.setCookieHttpOnly = True
        , Cookie.setCookieSameSite = Just Cookie.sameSiteStrict
        , Cookie.setCookieMaxAge = Just (fromInteger maxAge)
        }
