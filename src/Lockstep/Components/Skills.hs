{-# LANGUAGE OverloadedStrings #-}

{- | The Skills a person manages: the installation's (Settings, Engineering &
Skills) and one project's (its Settings), and what each activity is given.
-}
module Lockstep.Components.Skills
  ( installationSkills
  , projectSkills
  ) where

import Brigid.HTML.Attributes qualified as A
import Brigid.HTML.Elements qualified as E
import Brigid.Types qualified as B
import Data.List qualified as L
import Data.Maybe (isNothing)
import Data.Text qualified as T
import Flipstone.Prelude
import Text.Show (show)

import Lockstep.Capacity (overridableRoles)
import Lockstep.Components.Attributes (classes, submitType)
import Lockstep.Components.Common (Choice (..), areaField, checkList, pill, postForm, summaryRow, textField)
import Lockstep.Data.Skill (Instructions (..), Skill (..), SkillOff (..), instructionsFor, instructionsLimit, skillTextLimit)
import Lockstep.Database qualified as DB
import Lockstep.Fields qualified as F
import Lockstep.Kernel.Engineering (Role, activityLabel, roleText)
import Lockstep.Kernel.Identity (ProjectId, SkillId)
import Lockstep.Routes.Common (SkillAction (..), SkillUse (..))
import Lockstep.Routes.Common qualified as Common

type Child grandparent = E.ChildHTML E.Division grandparent

{- | Settings, Engineering & Skills: what a Skill is and is not, every
installation Skill to change or turn off, and a new one.
-}
installationSkills :: [DB.Entity Skill] -> [Child E.Division]
installationSkills skills =
  let
    installation = L.filter (isNothing . skillProject . DB.entity) skills
  in
    [ E.section
        [classes "panel"]
        [ E.h2 [] [E.text "Skills"]
        , E.p
            [classes "settings-intro"]
            [ E.text
                "A Skill is instruction text you write for the activities you choose. It is added below each activity's fixed instructions and cannot change them, the Contract, the protected tests, the tools an activity is given or the shape of its answer; it grants nothing. A run keeps the Skills it started with: a change applies to work that starts after it."
            ]
        , summaryRow "Each activity is given at most" (number instructionsLimit <> " characters of Skills, by name; a Skill past that is left out and said to be")
        ]
    ]
      <> fmap (skillPanel Nothing) installation
      <> [newSkillPanel Common.skillsLink "Add a Skill for every project"]

{- | A project's Skills on its Settings: the installation's, each used or not
by this project; its own; and what each activity is given now.
-}
projectSkills :: ProjectId -> [DB.Entity Skill] -> [DB.Entity SkillOff] -> [Child E.Division]
projectSkills project skills offs =
  let
    off = [offSkill o | o <- fmap DB.entity offs, offProject o == project]
    installation = L.filter (isNothing . skillProject . DB.entity) skills
    own = L.filter ((== Just project) . skillProject . DB.entity) skills
    given role = instructionsFor role project [(DB.entityKey s, DB.entity s) | s <- skills] off
  in
    [ E.div [classes "section"] [E.h2 [] [E.text "Skills"]]
    , E.div
        [classes "panel"]
        ( E.p [classes "settings-intro"] [E.text "What each activity of this project's Engineer is given now, below its fixed instructions. Runs already started keep what they started with."]
            : fmap (activityRow . (\role -> (role, given role))) overridableRoles
        )
    , E.div
        [classes "panel"]
        ( E.h2 [] [E.text "Installation Skills"]
            : if L.null installation
              then [E.p [classes "small"] [E.text "There are none; add them in Settings, Engineering & Skills."]]
              else fmap (useRow project off) installation
        )
    ]
      <> fmap (skillPanel (Just project)) own
      <> [newSkillPanel (Common.projectSkillsLink project) "Add a Skill for this project only"]

activityRow :: (Role, Instructions) -> Child grandparent
activityRow (role, instructions) =
  summaryRow
    (activityLabel role)
    ( (if L.null (instructionsSkills instructions) then "No Skills" else T.intercalate ", " (instructionsSkills instructions))
        <> (if L.null (instructionsLeftOut instructions) then "" else " \183 left out, past the bound: " <> T.intercalate ", " (instructionsLeftOut instructions))
    )

-- | An installation Skill as this project uses it, and the control to change that.
useRow :: ProjectId -> [SkillId] -> DB.Entity Skill -> Child grandparent
useRow project off entity =
  let
    skill = DB.entity entity
    skipped = DB.entityKey entity `L.elem` off
  in
    E.div
      [classes "setup-summary-row"]
      [ E.span [] [E.text (skillName skill), if skillEnabled skill then E.noElement else pill "paused" "Turned off for every project"]
      , postForm
          (Common.projectSkillUseLink project (DB.entityKey entity) (if skipped then UseSkill else SkipSkill))
          [ E.button
              [submitType, classes "outline"]
              [E.text (if skipped then "Not used here \183 Use it" else "Used here \183 Don't use it")]
          ]
      ]

-- | One Skill: what it says and is for, to change; and turning it on or off.
skillPanel :: Maybe ProjectId -> DB.Entity Skill -> Child grandparent
skillPanel scope entity =
  let
    skill = DB.entity entity
    key = DB.entityKey entity
  in
    E.div
      [classes "panel"]
      [ E.div
          [classes "run-top"]
          [ E.h2 [] [E.text (skillName skill)]
          , if skillEnabled skill then pill "ok" "On" else pill "paused" "Off"
          ]
      , summaryRow
          "Revision"
          ( number (skillRevision skill)
              <> maybe "" (const " \183 provided by Lockstep") (skillSeed skill)
              <> maybe "" (const " \183 for this project only") scope
          )
      , E.form
          [A.customAttribute "method" "post", A.action (Common.skillActionLink key SaveSkillAction)]
          [ E.div
              [classes "setting-fields"]
              (skillFields (skillName skill) (skillDescription skill) (skillText skill) (skillActivities skill))
          , E.button [submitType] [E.text "Save the Skill"]
          ]
      , postForm
          (Common.skillActionLink key (if skillEnabled skill then DisableSkillAction else EnableSkillAction))
          [E.button [submitType, classes "outline"] [E.text (if skillEnabled skill then "Turn off" else "Turn on")]]
      ]

newSkillPanel :: B.RelativeURL B.Post -> T.Text -> Child grandparent
newSkillPanel link title =
  E.section
    [classes "panel"]
    [ E.h2 [] [E.text title]
    , E.form
        [A.customAttribute "method" "post", A.action link]
        [ E.div [classes "setting-fields"] (skillFields "" "" "" [])
        , E.button [submitType] [E.text "Add the Skill"]
        ]
    ]

skillFields :: T.Text -> T.Text -> T.Text -> [Role] -> [Child E.Form]
skillFields name description text activities =
  [ textField F.skillNameField "Name" name "" "" [A.required]
  , textField F.skillDescriptionField "What it is for" description "One sentence, shown where it is listed." "" []
  , areaField F.skillTextField "Instructions" text ("At most " <> number skillTextLimit <> " characters. Plain instructions; they cannot grant tools or change limits.") "" [A.required, A.rows 6]
  , checkList
      F.activitiesField
      [ Choice
          { choiceValue = roleText role
          , choiceTitle = activityLabel role
          , choiceHint = ""
          , choiceSelected = role `L.elem` activities
          , choiceAvailable = True
          }
      | role <- overridableRoles
      ]
  ]

number :: Integral a => a -> T.Text
number n =
  T.pack (show (toInteger n))
