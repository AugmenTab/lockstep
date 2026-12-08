{-# LANGUAGE TypeFamilies #-}

{- | Server-managed sessions and the one-time launch grants that open them. Only
a SHA-256 digest of each secret token is stored.
-}
module Lockstep.Data.Session
  ( Session (..)
  , SessionId (..)
  , LaunchGrant (..)
  , LaunchGrantId (..)
  , TokenDigest
  , tokenDigest
  , tokenDigestFromText
  , tokenDigestToText
  , tokenDigestField
  ) where

import Crypto.Hash (SHA256 (SHA256), hashWith)
import Data.ByteArray.Encoding (Base (Base16), convertToBase)
import Data.Char qualified as C
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Time qualified as Time
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O

import Lockstep.Database.Entity qualified as Entity
import Lockstep.Kernel.Identity (HumanId, LaunchGrantId (..), SessionId (..))

data Session
  = Session
  { sessionHumanId :: HumanId
  , sessionTokenDigest :: TokenDigest
  , sessionExpiresAt :: Time.UTCTime
  , sessionRevokedAt :: Maybe Time.UTCTime
  }

type instance Entity.EntityKey Session = SessionId

data LaunchGrant
  = LaunchGrant
  { grantHumanId :: HumanId
  , grantTokenDigest :: TokenDigest
  , grantExpiresAt :: Time.UTCTime
  , grantConsumedAt :: Maybe Time.UTCTime
  }

type instance Entity.EntityKey LaunchGrant = LaunchGrantId

-- | Lowercase hexadecimal SHA-256.
newtype TokenDigest
  = TokenDigest T.Text
  deriving (Eq)

-- | The digest of a secret token; only digests are stored.
tokenDigest :: T.Text -> TokenDigest
tokenDigest token =
  TokenDigest (TE.decodeLatin1 (convertToBase Base16 (hashWith SHA256 (TE.encodeUtf8 token))))

tokenDigestFromText :: T.Text -> Either String TokenDigest
tokenDigestFromText t =
  if T.length t == 64 && T.all (\c -> C.isDigit c || (c >= 'a' && c <= 'f')) t
    then Right (TokenDigest t)
    else Left "not a token digest"

tokenDigestToText :: TokenDigest -> T.Text
tokenDigestToText (TokenDigest t) =
  t

tokenDigestField :: O.FieldDefinition O.NotNull TokenDigest
tokenDigestField =
  O.convertField
    (O.tryConvertSqlType tokenDigestToText tokenDigestFromText)
    (O.fixedTextField "token_digest" 64)
