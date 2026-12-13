{- | The review of an adopted folder without Git (R4): what the folder holds,
what the first commit would hold and what stays out of it, and the owner's
choice to start version control there. Nothing has been written when this is
shown.
-}
module Lockstep.Components.Inventory
  ( inventoryReview
  ) where

import Brigid.HTML.Attributes qualified as A
import Brigid.HTML.Elements qualified as E
import Data.List qualified as L
import Data.Text qualified as T
import Flipstone.Prelude
import Text.Show (show)

import Lockstep.Components.Attributes (classes, submitType)
import Lockstep.Components.Common (hiddenField, summaryRow)
import Lockstep.Fields qualified as F
import Lockstep.Kernel.Identity (ProjectId)
import Lockstep.Kernel.Inventory (EntryKind (..), FolderInventory, InventoryEntry (..), excluded, included, leftOutText)
import Lockstep.Routes.Common qualified as Common

-- | At most this many entries of each list are shown; the counts are always whole.
shownEntries :: Int
shownEntries =
  300

{- | The review, for the folder reviewed under the given request (which the
owner's choice names, so a later review is never allowed by an earlier page).
-}
inventoryReview :: ProjectId -> Int64 -> FolderInventory -> [E.ChildHTML E.Section grandparent]
inventoryReview project reviewed inventory =
  let
    files = L.filter ((/= Folder) . entryKind) (included inventory)
    left = excluded inventory
    total = L.sum (fmap entryBytes files)
    more n = [E.li [classes "small"] [E.text (T.pack ("\8230and " <> show (n - shownEntries) <> " more"))] | n > shownEntries]
  in
    [ E.p [] [E.text (T.pack "This folder is not under version control yet. Review what it holds: Lockstep starts version control here only if you allow it. Nothing in the folder has been written or changed.")]
    , summaryRow (T.pack "Files in the first commit") (count (L.length files))
    , summaryRow (T.pack "Their size") (size total)
    , summaryRow (T.pack "Left out") (count (L.length left))
    , if L.null left
        then E.p [classes "small"] [E.text (T.pack "Nothing in the folder looks like a secret, generated content, a large file or another repository.")]
        else
          E.details
            [A.open]
            [ E.summary [] [E.text (T.pack "Left out of the first commit (" <> count (L.length left) <> T.pack ")")]
            , E.ul
                []
                ( fmap (\(entry, reason) -> E.li [] [E.code [] [E.text (entryPath entry)], E.text (T.pack " \8212 " <> leftOutText reason)]) (L.take shownEntries left)
                    <> more (L.length left)
                )
            ]
    , E.details
        []
        [ E.summary [] [E.text (T.pack "Files in the first commit (" <> count (L.length files) <> T.pack ")")]
        , E.ul [] (fmap (\entry -> E.li [] [E.code [] [E.text (entryPath entry)]]) (L.take shownEntries files) <> more (L.length files))
        ]
    , E.p
        [classes "small"]
        [ E.text (T.pack "Files your own .gitignore lists stay out too. Left-out files stay exactly as they are; they are listed in .git/info/exclude, so they also stay out of later commits. ")
        , E.text (T.pack "Allowing this also lets Lockstep write its own development branch here, which you can stop in Settings. Your files, and anything you change later, are never changed by Lockstep, and nothing is pushed.")
        ]
    , E.div
        [classes "actions"]
        [ E.form
            [classes "inline-form", A.customAttribute (T.pack "method") (T.pack "post"), A.action (Common.repositoryVersionControlLink project)]
            [ hiddenField F.reviewedField (T.pack (show reviewed))
            , E.button [submitType, classes "primary"] [E.text (T.pack "Start version control here")]
            ]
        , E.a [classes "outline", A.href (Common.projectConfigurationLink project)] [E.text (T.pack "Choose another folder")]
        ]
    ]
 where
  count n = T.pack (show n)
  size bytes
    | bytes < 1024 = T.pack (show bytes <> " bytes")
    | bytes < 1048576 = T.pack (show (bytes `div` 1024) <> " KiB")
    | otherwise = T.pack (show (bytes `div` 1048576) <> " MiB")
