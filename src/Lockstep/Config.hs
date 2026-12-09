{- | The service's configuration file, named by @LOCKSTEP_CONFIG@ and written by
the launcher. It holds the database password, so it must not be readable or
writable by group or others. Unknown keys are refused rather than ignored.
-}
module Lockstep.Config
  ( Secret
  , revealSecret
  , Port
  , mkPort
  , portNumber
  , DatabaseConfig (..)
  , ServerConfig (..)
  , SystemConfig (..)
  , ConfigError (..)
  , renderConfigError
  , decodeSystemConfig
  , loadSystemConfig
  , connectionOptions
  , publicOrigin
  , publicAuthorities
  ) where

import Control.Exception (IOException, try)
import Data.Bits ((.&.), (.|.))
import Data.ByteString.Lazy qualified as LBS
import Data.List qualified as L
import Data.Map.Strict qualified as Map
import Data.Text qualified as T
import Fleece.Aeson qualified as FA
import Fleece.Core ((#+))
import Fleece.Core qualified as FC
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O
import System.IO (FilePath)
import System.Posix.Files (fileMode, getFileStatus, groupModes, otherModes)
import Text.Show (Show (show))

import Lockstep.Effects.Vm (VmAllocation (..), allocationProblem, defaultAllocation)

-- | A secret value. 'show' never reveals it.
newtype Secret
  = Secret T.Text

instance Show Secret where
  show _ = "<redacted>"

revealSecret :: Secret -> T.Text
revealSecret (Secret value) =
  value

-- | A TCP port in 1..65535.
newtype Port
  = Port Int
  deriving (Eq, Show)

mkPort :: Integer -> Maybe Port
mkPort n =
  if n >= 1 && n <= 65535
    then Just (Port (fromInteger n))
    else Nothing

portNumber :: Port -> Int
portNumber (Port n) =
  n

data DatabaseConfig
  = DatabaseConfig
  { dbHost :: T.Text
  , dbPort :: Port
  , dbName :: T.Text
  , dbUser :: T.Text
  , dbPassword :: Secret
  }
  deriving (Show)

data ServerConfig
  = ServerConfig
  { listenPort :: Port
  -- ^ the port the service listens on inside its container
  , publicPort :: Port
  -- ^ the port the browser reaches on 127.0.0.1
  , stateDirectory :: FilePath
  -- ^ where the service and the launcher exchange the folder access list
  , hostHome :: Maybe T.Text
  -- ^ the owner's home directory on the host, which is never mounted whole
  , vmAllocation :: VmAllocation
  -- ^ what each development VM and the verifier get (bounded by 'allocationProblem')
  }
  deriving (Show)

data SystemConfig
  = SystemConfig
  { databaseConfig :: DatabaseConfig
  , serverConfig :: ServerConfig
  }
  deriving (Show)

data ConfigError
  = ConfigUnreadable String
  | ConfigInvalid String
  | ConfigUnknownKeys [T.Text]
  | ConfigInsecurePermissions FilePath
  deriving (Eq, Show)

renderConfigError :: ConfigError -> String
renderConfigError err =
  case err of
    ConfigUnreadable reason ->
      "configuration file cannot be read: " <> reason
    ConfigInvalid reason ->
      "configuration file is invalid: " <> reason
    ConfigUnknownKeys keys ->
      "configuration file has unknown keys: " <> L.intercalate ", " (fmap T.unpack keys)
    ConfigInsecurePermissions path ->
      "configuration file " <> path <> " is readable or writable by group or others; its permissions must be 0600"

data RawDatabase
  = RawDatabase
  { rawHost :: T.Text
  , rawPort :: Integer
  , rawName :: T.Text
  , rawUser :: T.Text
  , rawPassword :: T.Text
  , rawDatabaseExtra :: Map.Map T.Text FC.AnyJSON
  }

data RawServer
  = RawServer
  { rawListenPort :: Integer
  , rawPublicPort :: Integer
  , rawStateDirectory :: T.Text
  , rawHostHome :: Maybe T.Text
  , rawVm :: Maybe RawVm
  , rawServerExtra :: Map.Map T.Text FC.AnyJSON
  }

data RawVm
  = RawVm
  { rawCpus :: Integer
  , rawMemoryMib :: Integer
  , rawDiskGib :: Integer
  , rawVmExtra :: Map.Map T.Text FC.AnyJSON
  }

rawVmSchema :: FC.Fleece t => FC.Schema t RawVm
rawVmSchema =
  FC.object $
    FC.additional
      ( FC.constructor RawVm
          #+ FC.required "cpus" rawCpus FC.integer
          #+ FC.required "memory_mib" rawMemoryMib FC.integer
          #+ FC.required "disk_gib" rawDiskGib FC.integer
      )
      (FC.additionalFields rawVmExtra FC.anyJSON)

data RawSystem
  = RawSystem
  { rawDatabase :: RawDatabase
  , rawServer :: RawServer
  , rawSystemExtra :: Map.Map T.Text FC.AnyJSON
  }

rawDatabaseSchema :: FC.Fleece t => FC.Schema t RawDatabase
rawDatabaseSchema =
  FC.object $
    FC.additional
      ( FC.constructor RawDatabase
          #+ FC.required "host" rawHost FC.text
          #+ FC.required "port" rawPort FC.integer
          #+ FC.required "name" rawName FC.text
          #+ FC.required "username" rawUser FC.text
          #+ FC.required "password" rawPassword FC.text
      )
      (FC.additionalFields rawDatabaseExtra FC.anyJSON)

rawServerSchema :: FC.Fleece t => FC.Schema t RawServer
rawServerSchema =
  FC.object $
    FC.additional
      ( FC.constructor RawServer
          #+ FC.required "listen_port" rawListenPort FC.integer
          #+ FC.required "public_port" rawPublicPort FC.integer
          #+ FC.required "state_directory" rawStateDirectory FC.text
          #+ FC.optional "host_home" rawHostHome FC.text
          #+ FC.optional "vm" rawVm rawVmSchema
      )
      (FC.additionalFields rawServerExtra FC.anyJSON)

rawSystemSchema :: FC.Fleece t => FC.Schema t RawSystem
rawSystemSchema =
  FC.object $
    FC.additional
      ( FC.constructor RawSystem
          #+ FC.required "database" rawDatabase rawDatabaseSchema
          #+ FC.required "server" rawServer rawServerSchema
      )
      (FC.additionalFields rawSystemExtra FC.anyJSON)

decodeSystemConfig :: LBS.ByteString -> Either ConfigError SystemConfig
decodeSystemConfig bytes =
  case FA.decode rawSystemSchema bytes of
    Left reason -> Left (ConfigInvalid reason)
    Right raw -> validate raw

validate :: RawSystem -> Either ConfigError SystemConfig
validate raw =
  let
    db = rawDatabase raw
    server = rawServer raw
    unknown extra =
      if Map.null extra
        then Right ()
        else Left (ConfigUnknownKeys (Map.keys extra))
    port name n =
      maybe (Left (ConfigInvalid (name <> " must be between 1 and 65535"))) Right (mkPort n)
  in
    do
      unknown (rawSystemExtra raw)
      unknown (rawDatabaseExtra db)
      unknown (rawServerExtra server)
      databasePort <- port "database.port" (rawPort db)
      listen <- port "server.listen_port" (rawListenPort server)
      public <- port "server.public_port" (rawPublicPort server)
      allocation <-
        case rawVm server of
          Nothing -> Right defaultAllocation
          Just vm -> do
            unknown (rawVmExtra vm)
            let
              inInt n = if n >= 0 && n <= 1048576 then Just (fromInteger n) else Nothing
              chosen = VmAllocation <$> inInt (rawCpus vm) <*> inInt (rawMemoryMib vm) <*> inInt (rawDiskGib vm)
            case chosen of
              Nothing -> Left (ConfigInvalid "server.vm is out of range")
              Just a -> maybe (Right a) (\problem -> Left (ConfigInvalid ("server.vm: " <> T.unpack problem))) (allocationProblem a)
      pure
        SystemConfig
          { databaseConfig =
              DatabaseConfig
                { dbHost = rawHost db
                , dbPort = databasePort
                , dbName = rawName db
                , dbUser = rawUser db
                , dbPassword = Secret (rawPassword db)
                }
          , serverConfig =
              ServerConfig
                { listenPort = listen
                , publicPort = public
                , stateDirectory = T.unpack (rawStateDirectory server)
                , hostHome = rawHostHome server
                , vmAllocation = allocation
                }
          }

loadSystemConfig :: FilePath -> IO (Either ConfigError SystemConfig)
loadSystemConfig path = do
  statusOrErr <- try (getFileStatus path)
  case statusOrErr of
    Left err ->
      pure (Left (ConfigUnreadable (show (err :: IOException))))
    Right status ->
      if fileMode status .&. (groupModes .|. otherModes) /= 0
        then pure (Left (ConfigInsecurePermissions path))
        else do
          bytesOrErr <- try (LBS.readFile path)
          pure $
            case bytesOrErr of
              Left err -> Left (ConfigUnreadable (show (err :: IOException)))
              Right bytes -> decodeSystemConfig bytes

-- | Orville's pool options; the conninfo string holds the password, so it is never logged.
connectionOptions :: DatabaseConfig -> O.ConnectionOptions
connectionOptions config =
  let
    quote value =
      let
        escapeChar c =
          case c of
            '\'' -> "\\'"
            '\\' -> "\\\\"
            _ -> [c]
      in
        "'" <> foldMap escapeChar value <> "'"
    opt key value =
      key <> "=" <> quote value
  in
    O.ConnectionOptions
      { O.connectionString =
          L.unwords
            [ opt "host" (T.unpack (dbHost config))
            , opt "port" (show (portNumber (dbPort config)))
            , opt "dbname" (T.unpack (dbName config))
            , opt "user" (T.unpack (dbUser config))
            , opt "password" (T.unpack (revealSecret (dbPassword config)))
            , opt "connect_timeout" "3"
            , opt "application_name" "lockstep"
            ]
      , O.connectionNoticeReporting = O.DisableNoticeReporting
      , O.connectionPoolStripes = O.OneStripePerCapability
      , O.connectionPoolLingerTime = 10
      , O.connectionPoolMaxConnections = O.MaxConnectionsPerStripe 2
      }

-- | The exact @Origin@ a browser sends for this application's pages.
publicOrigin :: ServerConfig -> T.Text
publicOrigin server =
  T.pack ("http://127.0.0.1:" <> show (portNumber (publicPort server)))

-- | The @Host@ values a browser may send for this application.
publicAuthorities :: ServerConfig -> [T.Text]
publicAuthorities server =
  let
    p = show (portNumber (publicPort server))
  in
    fmap T.pack ["127.0.0.1:" <> p, "localhost:" <> p]
