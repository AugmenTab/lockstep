{- | Where a remote repository is cloned from (R4): the HTTPS address of a
repository on a public Git host, and nothing else.

Lockstep keeps no credentials for Git hosts: the launcher clones on the
owner's computer with the owner's own Git sign-in, so a private repository
the owner can clone is cloned too. An address carrying a user name or
password is refused (it would put the secret in the project's configuration). Other transports
(SSH, @git://@, @file@, @ext::@ and the rest) are refused, as is anything
that names this computer or a private network (@localhost@, an IP address, a
single-label or @.local@, @.internal@, @.lan@ name), since the clone runs
inside Lockstep's own container. A public name can still resolve to a private
address; Git's own HTTPS checks (a certificate for the name) are what remains
then.
-}
module Lockstep.Data.CloneSource
  ( CloneSource
  , cloneSourceFromText
  , cloneSourceToText
  , cloneSourceSchema
  ) where

import Data.Char qualified as C
import Data.List qualified as L
import Data.Text qualified as T
import Fleece.Core qualified as FC
import Flipstone.Prelude
import Network.URI qualified as URI

newtype CloneSource
  = CloneSource T.Text
  deriving (Eq)

cloneSourceToText :: CloneSource -> T.Text
cloneSourceToText (CloneSource address) =
  address

cloneSourceSchema :: FC.Fleece t => FC.Schema t CloneSource
cloneSourceSchema =
  FC.validateNamed (FC.unqualifiedName "CloneSource") cloneSourceToText cloneSourceFromText FC.text

cloneSourceFromText :: T.Text -> Either String CloneSource
cloneSourceFromText raw
  | T.null trimmed = Left "Enter the repository's HTTPS address, such as https://github.com/owner/project.git."
  | T.length trimmed > 500 = Left "The repository's address is too long."
  | T.any (\c -> C.isSpace c || C.isControl c || not (C.isAscii c)) trimmed = Left "The repository's address can only contain plain ASCII characters, with no spaces."
  | otherwise =
      case URI.parseAbsoluteURI (T.unpack trimmed) of
        Nothing -> Left "That is not a web address, such as https://github.com/owner/project.git."
        Just uri -> checked uri
 where
  trimmed = T.strip raw
  checked uri =
    case URI.uriAuthority uri of
      _ | URI.uriScheme uri /= "https:" -> Left "Only https:// addresses can be cloned. SSH, git://, file and other transports are not supported."
      Nothing -> Left "The address must name the Git host, such as https://github.com/owner/project.git."
      Just authority
        | not (L.null (URI.uriUserInfo authority)) -> Left "The address cannot include a user name or password. Lockstep clones with this computer's own Git sign-in (for example gh auth login) and keeps no credentials."
        | not (L.null (URI.uriPort authority)) -> Left "The address cannot name a port: only the host's standard HTTPS port is used."
        | not (L.null (URI.uriQuery uri)) || not (L.null (URI.uriFragment uri)) -> Left "The address cannot have a ? or # part."
        | not (publicHost (T.pack (URI.uriRegName authority))) -> Left "The address must name a public Git host by its domain name, not this computer, an IP address or a private network name."
        | L.null (L.filter (not . T.null) segments) -> Left "The address must name the repository, not only the host."
        | T.pack ".." `L.elem` segments -> Left "The address cannot contain '..'."
        | otherwise -> Right (CloneSource trimmed)
   where
    segments = T.splitOn (T.pack "/") (T.pack (URI.uriPath uri))

{- | A domain name of the public DNS: at least two labels of letters, digits
and inner dashes, the last one letters only (so no IP address), and none of
the names reserved for this computer or private networks.
-}
publicHost :: T.Text -> Bool
publicHost host =
  let
    name = T.toLower host
    labels = T.splitOn (T.pack ".") name
    validLabel l =
      not (T.null l)
        && T.length l <= 63
        && T.all (\c -> C.isAsciiLower c || C.isDigit c || c == '-') l
        && not (T.isPrefixOf (T.pack "-") l)
        && not (T.isSuffixOf (T.pack "-") l)
    private = fmap T.pack ["localhost", "local", "internal", "lan", "home", "arpa", "test", "invalid", "example"]
  in
    case L.unsnoc labels of
      Just (_ : _, top) ->
        T.length name <= 253
          && L.all validLabel labels
          && T.all C.isAsciiLower top
          && top `L.notElem` private
      _ -> False
