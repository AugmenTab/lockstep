{-# LANGUAGE TemplateHaskell #-}

{- | The static assets, embedded in the binary and served from this list only.
Pico, htmx, _hyperscript and SortableJS are vendored at pinned versions (see
THIRD_PARTY_LICENSES.md); nothing is fetched from a network.
-}
module Lockstep.Static
  ( StaticAsset (..)
  , lookupAsset
  , picoCss
  , lockstepCss
  , themeJs
  , htmxJs
  , hyperscriptJs
  , sortableJs
  , lockstepJs
  , sessionJs
  ) where

import Data.ByteString qualified as BS
import Data.FileEmbed qualified as FileEmbed
import Data.List qualified as L
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Flipstone.Prelude

data StaticAsset
  = StaticAsset
  { assetName :: T.Text
  , assetContentType :: BS.ByteString
  , assetBody :: BS.ByteString
  }

css :: String -> BS.ByteString -> StaticAsset
css name =
  StaticAsset (T.pack name) (TE.encodeUtf8 (T.pack "text/css; charset=utf-8"))

js :: String -> BS.ByteString -> StaticAsset
js name =
  StaticAsset (T.pack name) (TE.encodeUtf8 (T.pack "text/javascript; charset=utf-8"))

picoCss :: StaticAsset
picoCss = css "pico.min.css" $(FileEmbed.embedFile "static/pico.min.css")

lockstepCss :: StaticAsset
lockstepCss = css "lockstep.css" $(FileEmbed.embedFile "static/lockstep.css")

themeJs :: StaticAsset
themeJs = js "theme.js" $(FileEmbed.embedFile "static/theme.js")

htmxJs :: StaticAsset
htmxJs = js "htmx.min.js" $(FileEmbed.embedFile "static/htmx.min.js")

hyperscriptJs :: StaticAsset
hyperscriptJs = js "_hyperscript.min.js" $(FileEmbed.embedFile "static/_hyperscript.min.js")

sortableJs :: StaticAsset
sortableJs = js "Sortable.min.js" $(FileEmbed.embedFile "static/Sortable.min.js")

lockstepJs :: StaticAsset
lockstepJs = js "lockstep.js" $(FileEmbed.embedFile "static/lockstep.js")

sessionJs :: StaticAsset
sessionJs = js "session.js" $(FileEmbed.embedFile "static/session.js")

-- | The asset served at @/static/<name>@, if it is one of these.
lookupAsset :: T.Text -> Maybe StaticAsset
lookupAsset name =
  L.find
    ((== name) . assetName)
    [picoCss, lockstepCss, themeJs, htmxJs, hyperscriptJs, sortableJs, lockstepJs, sessionJs]
