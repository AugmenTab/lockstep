-- | The prototype's line icons, as inline SVG.
module Lockstep.Components.Icon
  ( Icon (..)
  , icon
  , logo
  ) where

import Brigid.HTML.Elements qualified as E
import Data.Text qualified as T
import Flipstone.Prelude

data Icon
  = Home
  | Inbox
  | EngineerIcon
  | SettingsIcon
  | Chat
  | Sun
  | Moon
  | Plus
  | Arrow
  | External
  | Close
  | Check

icon :: Icon -> E.ChildHTML parent grandparent
icon i =
  E.rawHTML $
    T.pack "<svg class=\"ico\" viewBox=\"0 0 24 24\" aria-hidden=\"true\">"
      <> T.pack (paths i)
      <> T.pack "</svg>"

paths :: Icon -> String
paths i =
  case i of
    Home -> "<path d=\"m3 10 9-7 9 7v10H3z\"/><path d=\"M9 20v-7h6v7\"/>"
    Inbox -> "<rect x=\"3\" y=\"4\" width=\"18\" height=\"16\" rx=\"2\"/><path d=\"M3 13h5l2 3h4l2-3h5\"/>"
    EngineerIcon -> "<rect x=\"5\" y=\"5\" width=\"14\" height=\"14\" rx=\"2\"/><path d=\"M9 9h6v6H9zM9 2v3m6-3v3M9 19v3m6-3v3M2 9h3m-3 6h3m14-6h3m-3 6h3\"/>"
    SettingsIcon -> "<circle cx=\"12\" cy=\"12\" r=\"3\"/><path d=\"m10 2 4 0 1 4 3 2 4 1v6l-4 1-3 2-1 4h-4l-1-4-3-2-4-1V9l4-1 3-2z\"/>"
    Chat -> "<path d=\"M21 11a8 8 0 0 1-8 8H8l-5 3 1-6a8 8 0 0 1 7-13h2a8 8 0 0 1 8 8z\"/>"
    Sun -> "<circle cx=\"12\" cy=\"12\" r=\"4\"/><path d=\"M12 2v2m0 16v2M2 12h2m16 0h2M5 5l1.5 1.5m11 11L19 19M5 19l1.5-1.5m11-11L19 5\"/>"
    Moon -> "<path d=\"M20 15A9 9 0 0 1 9 4 9 9 0 1 0 20 15Z\"/>"
    Plus -> "<path d=\"M12 5v14M5 12h14\"/>"
    Arrow -> "<path d=\"m9 6 6 6-6 6\"/>"
    External -> "<path d=\"M13 5h6v6M19 5l-9 9M10 5H5v14h14v-5\"/>"
    Close -> "<path d=\"m6 6 12 12M6 18 18 6\"/>"
    Check -> "<path d=\"m5 12 4 4L19 6\"/>"

-- | The Lockstep mark.
logo :: E.ChildHTML parent grandparent
logo =
  E.rawHTML . T.pack $
    "<svg viewBox=\"0 0 24 24\" width=\"24\" height=\"24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\" aria-hidden=\"true\"><path d=\"M4 3v17h10M10 3v11h10\"/><path d=\"M16 3v5h4v12\" opacity=\".65\"/></svg>"
