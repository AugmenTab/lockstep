{- | Small attribute helpers shared by the components.

Brigid 0.4 does not escape quotes in the values of @value@, @placeholder@,
@content@ and @aria-label@, so a person's text there (a title with a @"@)
would end the attribute early. These four are therefore always written
through 'A.customAttribute', which escapes them.
-}
module Lockstep.Components.Attributes
  ( classes
  , elementId
  , idSelector
  , buttonType
  , submitType
  , hx
  , valueText
  , placeholderText
  , contentText
  , ariaLabel
  ) where

import Brigid.HTML.Attributes qualified as A
import Brigid.HTML.Types qualified as HTML
import Brigid.Types qualified as B
import Data.NonEmptyText qualified as NET
import Data.Text qualified as T
import Flipstone.Prelude

classes :: String -> A.Attribute tag
classes =
  A.class_ . HTML.Class . T.pack

-- | An element id; the first character is given separately so it is never empty.
elementId :: Char -> String -> B.Id
elementId first rest =
  B.Id (NET.new first (T.pack rest))

idSelector :: B.Id -> T.Text
idSelector i =
  T.pack "#" <> B.idToText i

-- | @type="button"@: a button that submits nothing.
buttonType :: A.Attribute tag
buttonType =
  A.customAttribute (T.pack "type") (T.pack "button")

submitType :: A.Attribute tag
submitType =
  A.customAttribute (T.pack "type") (T.pack "submit")

-- | An htmx attribute by name (@hx-target@, @hx-select@ …).
hx :: String -> T.Text -> A.Attribute tag
hx name =
  A.customAttribute (T.pack ("hx-" <> name))

valueText :: T.Text -> A.Attribute tag
valueText =
  A.customAttribute (T.pack "value")

placeholderText :: T.Text -> A.Attribute tag
placeholderText =
  A.customAttribute (T.pack "placeholder")

contentText :: T.Text -> A.Attribute tag
contentText =
  A.customAttribute (T.pack "content")

ariaLabel :: T.Text -> A.Attribute tag
ariaLabel =
  A.customAttribute (T.pack "aria-label")
