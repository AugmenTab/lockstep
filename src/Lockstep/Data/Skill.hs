{-# LANGUAGE TypeFamilies #-}

{- | Skills: reusable instruction material a person writes and manages, for the
installation or one project, and for the activities it names.

A Skill is text only. It is added below an activity's fixed instructions, and
never above them, the Contract, the protected tests, the tools the activity
was given or the shape of its answer: it cannot grant a tool, choose an
account or model, change a limit or let anything else write. Which Skills an
activity uses is decided here, deterministically: the enabled Skills that name
the activity, of the installation (unless the project turned one off) and of
the project, ordered by name, within a bound.
-}
module Lockstep.Data.Skill
  ( Skill (..)
  , SkillId (..)
  , SkillOff (..)
  , SkillOffId (..)
  , skillNameLimit
  , skillDescriptionLimit
  , skillTextLimit
  , instructionsLimit
  , skillProblems
  , Instructions (..)
  , instructionsFor
  , instructionsWithin
  , skillLabel
  , seededSkills
  ) where

import Data.List qualified as L
import Data.Text qualified as T
import Flipstone.Prelude
import Text.Show (show)

import Lockstep.Database.Entity qualified as Entity
import Lockstep.Kernel.Engineering (Role (..))
import Lockstep.Kernel.Identity (HumanId, ProjectId, SkillId (..), SkillOffId (..))

data Skill
  = Skill
  { skillName :: T.Text
  , skillDescription :: T.Text
  , skillText :: T.Text
  , skillEnabled :: Bool
  , skillActivities :: [Role]
  -- ^ the activities it is given to
  , skillProject :: Maybe ProjectId
  -- ^ one project's own Skill; none: every project's
  , skillRevision :: Int32
  -- ^ 1 when added; each saved change of its text, name or activities adds one
  , skillUpdatedBy :: Maybe HumanId
  -- ^ who last changed it; none: one Lockstep provided
  , skillSeed :: Maybe T.Text
  -- ^ the key of a Skill Lockstep provided, so it is provided once
  }

type instance Entity.EntityKey Skill = SkillId

-- | A project does not use this installation-wide Skill.
data SkillOff
  = SkillOff
  { offSkill :: SkillId
  , offProject :: ProjectId
  }

type instance Entity.EntityKey SkillOff = SkillOffId

skillNameLimit :: Int
skillNameLimit =
  80

skillDescriptionLimit :: Int
skillDescriptionLimit =
  300

skillTextLimit :: Int
skillTextLimit =
  6000

-- | The most Skill text one activity is given, all its Skills together.
instructionsLimit :: Int
instructionsLimit =
  12000

-- | Why the Skill cannot be saved as it is, or nothing.
skillProblems :: Skill -> [T.Text]
skillProblems skill =
  [ problem
  | (bad, problem) <-
      [ (T.null (T.strip (skillName skill)), T.pack "Give the Skill a name.")
      , (T.length (skillName skill) > skillNameLimit, T.pack ("A Skill's name can be at most " <> show skillNameLimit <> " characters."))
      , (T.length (skillDescription skill) > skillDescriptionLimit, T.pack ("A Skill's description can be at most " <> show skillDescriptionLimit <> " characters."))
      , (T.null (T.strip (skillText skill)), T.pack "Write the Skill's instructions.")
      , (T.length (skillText skill) > skillTextLimit, T.pack ("A Skill's instructions can be at most " <> show skillTextLimit <> " characters."))
      , (L.null (skillActivities skill), T.pack "Choose at least one activity the Skill is for.")
      ]
  , bad
  ]

-- | What one activity is given: the text, exactly, and the Skills it came from.
data Instructions
  = Instructions
  { instructionsText :: T.Text
  , instructionsSkills :: [T.Text]
  -- ^ each Skill's name and revision
  , instructionsLeftOut :: [T.Text]
  -- ^ Skills that would have gone past the bound, so were not given
  }

-- | A Skill as provenance names it: its name and revision.
skillLabel :: Skill -> T.Text
skillLabel skill =
  skillName skill <> T.pack (" (revision " <> show (skillRevision skill) <> ")")

{- | The instructions of the activity for the project: its enabled Skills, the
installation's (those the project turned off left out) and the project's own,
by name; a Skill that would take the text past 'instructionsLimit' is left out
and named.
-}
instructionsFor :: Role -> ProjectId -> [(SkillId, Skill)] -> [SkillId] -> Instructions
instructionsFor role project =
  instructionsWithin role (Just project)

{- | As 'instructionsFor'; with no project (the Bard of all projects), only
the installation's Skills apply.
-}
instructionsWithin :: Role -> Maybe ProjectId -> [(SkillId, Skill)] -> [SkillId] -> Instructions
instructionsWithin role project skills off =
  let
    applies (key, s) =
      skillEnabled s
        && role `L.elem` skillActivities s
        && maybe (key `L.notElem` off) ((== project) . Just) (skillProject s)
    chosen = L.sortOn (T.toLower . skillName) (fmap snd (L.filter applies skills))
    section s = T.pack "## " <> skillName s <> T.pack "\n" <> T.strip (skillText s)
    step (kept, size) s =
      let
        length' = T.length (section s) + 2
      in
        if size + length' > instructionsLimit then (kept <> [Left s], size) else (kept <> [Right s], size + length')
    (taken, _) = L.foldl' step ([], 0) chosen
    given = rights taken
  in
    Instructions
      { instructionsText = T.intercalate (T.pack "\n\n") (fmap section given)
      , instructionsSkills = fmap skillLabel given
      , instructionsLeftOut = fmap skillLabel (lefts taken)
      }

{- | The Skills Lockstep provides once, enabled, for a person to read, change or
turn off: default engineering instructions, and minimal-implementation
guidance in the spirit of Ponytail ("the least code that does the job").
-}
seededSkills :: [Skill]
seededSkills =
  [ Skill
      { skillName = T.pack "Engineering defaults"
      , skillDescription = T.pack "How every Engineer works: follow the project's conventions, keep changes explainable, and leave evidence."
      , skillText =
          T.unlines
            [ T.pack "- Follow the conventions, structure and tools the project already uses; read before you write."
            , T.pack "- Prefer clear names and small functions a reviewer can follow without asking you."
            , T.pack "- Every behavior change has a test that fails without it and passes with it."
            , T.pack "- Say plainly what you could not do or check, rather than claiming it."
            ]
      , skillEnabled = True
      , skillActivities = [Planner, Implementer, Reviewer]
      , skillProject = Nothing
      , skillRevision = 1
      , skillUpdatedBy = Nothing
      , skillSeed = Just (T.pack "engineering-defaults")
      }
  , Skill
      { skillName = T.pack "Minimal implementation"
      , skillDescription = T.pack "Ponytail-inspired: the least code that fully does what was asked, and nothing speculative."
      , skillText =
          T.unlines
            [ T.pack "- Write the smallest change that fully meets the Contract; no features, options or abstractions nobody asked for."
            , T.pack "- Reuse what the project and its libraries already provide before adding anything new."
            , T.pack "- Do not refactor, rename or reformat code the work does not need to touch."
            , T.pack "- Remove what your change makes unused; do not leave commented-out code or placeholders."
            , T.pack "- When reviewing, call out code that goes beyond what was asked as a finding."
            ]
      , skillEnabled = True
      , skillActivities = [Planner, Implementer, Reviewer]
      , skillProject = Nothing
      , skillRevision = 1
      , skillUpdatedBy = Nothing
      , skillSeed = Just (T.pack "minimal-implementation")
      }
  ]
