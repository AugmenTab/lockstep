{- | A Git branch name that Lockstep accepts from a person: a plain name Git
accepts as a branch, such as @main@ or @release/2.0@.
-}
module Lockstep.Data.BranchName
  ( BranchName
  , branchNameFromText
  , branchNameToText
  , branchNameSchema
  ) where

import Data.Char qualified as C
import Data.List qualified as L
import Data.Text qualified as T
import Fleece.Core qualified as FC
import Flipstone.Prelude

newtype BranchName
  = BranchName T.Text
  deriving (Eq)

{- | At most 100 characters; no spaces or control characters, none of
@~^:?*[\\@, no @..@ or @\@{@, not starting with @-@ or @/@, not ending with
@/@, @.@ or @.lock@.
-}
branchNameFromText :: T.Text -> Either String BranchName
branchNameFromText raw =
  let
    branch = T.strip raw
    forbidden c = C.isSpace c || C.isControl c || c `L.elem` ("~^:?*[\\" :: String)
  in
    if T.null branch
      || T.length branch > 100
      || T.any forbidden branch
      || T.pack ".." `T.isInfixOf` branch
      || T.pack "@{" `T.isInfixOf` branch
      || T.pack "-" `T.isPrefixOf` branch
      || T.pack "/" `T.isPrefixOf` branch
      || T.pack "/" `T.isSuffixOf` branch
      || T.pack ".lock" `T.isSuffixOf` branch
      || T.pack "." `T.isSuffixOf` branch
      then Left "Enter a valid branch name, such as main, or leave it blank."
      else Right (BranchName branch)

branchNameToText :: BranchName -> T.Text
branchNameToText (BranchName branch) =
  branch

branchNameSchema :: FC.Fleece t => FC.Schema t BranchName
branchNameSchema =
  FC.validateNamed (FC.unqualifiedName "BranchName") branchNameToText branchNameFromText FC.text
