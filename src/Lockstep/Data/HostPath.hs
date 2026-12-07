{- | An absolute directory path on the owner's computer. Lockstep's service runs
in a container that sees only the directories the owner authorized, mounted at
these same paths; the launcher checks each again on the host before mounting.
-}
module Lockstep.Data.HostPath
  ( HostPath
  , hostPathFromText
  , hostPathToText
  , hostPathToFilePath
  , hostPathChild
  , authorizableDirectory
  , hostPathsOverlap
  , hostPathField
  , hostPathValidator
  ) where

import Control.Monad ((>=>))
import Data.Char qualified as C
import Data.List qualified as L
import Data.Text qualified as T
import Flipstone.Prelude
import Orb qualified
import Orville.PostgreSQL qualified as O
import System.IO (FilePath)

import Lockstep.Validation qualified as V

newtype HostPath
  = HostPath T.Text
  deriving (Eq, Ord)

{- | Absolute; a leading @~/@ is the owner's home when it is known. Repeated
and trailing slashes are dropped; @.@ and @..@ segments and control characters
are refused, so the path means what it says.
-}
hostPathFromText :: Maybe T.Text -> T.Text -> Either String HostPath
hostPathFromText home raw =
  let
    stripped = T.strip raw
    expanded =
      case (T.stripPrefix (T.pack "~/") stripped, home) of
        (Just rest, Just h) -> Right (h <> T.pack "/" <> rest)
        (Just _, Nothing) -> Left "Use the folder's full path, beginning with /."
        (Nothing, _) -> Right stripped
    segments = L.filter (not . T.null) . T.splitOn (T.pack "/")
  in
    do
      path <- expanded
      if not (T.pack "/" `T.isPrefixOf` path)
        then Left "Use the folder's full path, beginning with /."
        else
          if T.any C.isControl path
            then Left "The path contains characters that are not allowed."
            else
              if L.any (`L.elem` [T.pack ".", T.pack ".."]) (segments path)
                then Left "The path cannot contain . or .. segments."
                else
                  if T.length path > 1024
                    then Left "The path is too long."
                    else Right (HostPath (T.pack "/" <> T.intercalate (T.pack "/") (segments path)))

hostPathToText :: HostPath -> T.Text
hostPathToText (HostPath path) =
  path

hostPathToFilePath :: HostPath -> FilePath
hostPathToFilePath =
  T.unpack . hostPathToText

-- | The directory's child of that name; Nothing for a name that is not one plain segment.
hostPathChild :: HostPath -> T.Text -> Maybe HostPath
hostPathChild (HostPath parent) name =
  if T.null name || T.any (\c -> c == '/' || C.isControl c) name || name `L.elem` [T.pack ".", T.pack ".."]
    then Nothing
    else Just (HostPath (if parent == T.pack "/" then T.pack "/" <> name else parent <> T.pack "/" <> name))

{- | Whether a project directory may be authorized: never the filesystem's
root, the owner's home or a directory containing it.
-}
authorizableDirectory :: Maybe T.Text -> HostPath -> Either String HostPath
authorizableDirectory home path@(HostPath p)
  | p == T.pack "/" = Left "The whole filesystem cannot be given to a project. Choose the project's own folder."
  | Just h <- home, p == h = Left "Your home folder cannot be given to a project. Choose the project's own folder."
  | Just h <- home, (p <> T.pack "/") `T.isPrefixOf` h = Left "This folder contains your home folder. Choose the project's own folder."
  | otherwise = Right path

-- | Whether one directory is the other or contains it.
hostPathsOverlap :: HostPath -> HostPath -> Bool
hostPathsOverlap (HostPath a) (HostPath b) =
  let
    within inner outer = inner == outer || outer == T.pack "/" || (outer <> T.pack "/") `T.isPrefixOf` inner
  in
    within a b || within b a

hostPathField :: String -> O.FieldDefinition O.NotNull HostPath
hostPathField name =
  O.convertField
    (O.tryConvertSqlType hostPathToText (hostPathFromText Nothing))
    (O.boundedTextField name 1024)

hostPathValidator :: Maybe T.Text -> V.Validator Orb.FormField HostPath
hostPathValidator home =
  V.text `V.chain` V.eitherValidator (hostPathFromText home >=> authorizableDirectory home)
