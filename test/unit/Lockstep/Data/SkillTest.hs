module Lockstep.Data.SkillTest
  ( tests
  ) where

import Data.List qualified as L
import Data.Text qualified as T
import Flipstone.Prelude
import Test.Tasty (TestTree, testGroup)
import Test.Tasty.HUnit (Assertion, assertBool, assertFailure, testCase, (@?=))

import Lockstep.Data.Skill
  ( Instructions (..)
  , Skill (..)
  , instructionsFor
  , instructionsLimit
  , seededSkills
  , skillProblems
  )
import Lockstep.Effects.Provider (instructionsAdded)
import Lockstep.Kernel.Engineering (Role (..))
import Lockstep.Kernel.Identity (ProjectId (..), SkillId (..), parseIdentity)
import Lockstep.Kernel.Provider (Options (..), noOptions)

-- | Fixed ids: two projects and four Skills.
data Ids
  = Ids
  { idHere :: ProjectId
  , idThere :: ProjectId
  , idSkills :: [SkillId]
  }

withIds :: (Ids -> Assertion) -> Assertion
withIds check =
  case ( parseIdentity (T.pack "0b6f4c1e-1d2a-4b3c-8d4e-5f6a7b8c9d01")
       , parseIdentity (T.pack "0b6f4c1e-1d2a-4b3c-8d4e-5f6a7b8c9d02")
       , traverse (parseIdentity . T.pack) ["3c7a1e52-4a51-4c1e-9b51-2a8a3c1d0e1" <> [c] | c <- "1234"]
       ) of
    (Just here, Just there, Just skills) -> check (Ids here there skills)
    _ -> assertFailure "a fixed id does not parse"

skill :: String -> [Role] -> Maybe ProjectId -> Skill
skill name roles project =
  Skill
    { skillName = T.pack name
    , skillDescription = T.empty
    , skillText = T.pack ("Instructions of " <> name <> ".")
    , skillEnabled = True
    , skillActivities = roles
    , skillProject = project
    , skillRevision = 2
    , skillUpdatedBy = Nothing
    , skillSeed = Nothing
    }

{- | Which Skills an activity is given: enabled, naming it, the installation's
(unless turned off here) and this project's own, by name.
-}
chosen :: Assertion
chosen =
  withIds $ \ids ->
    case idSkills ids of
      [a, b, c, d] -> do
        let
          skills =
            [ (a, skill "Zeta" [Implementer] Nothing)
            , (b, skill "alpha" [Implementer, Reviewer] (Just (idHere ids)))
            , (c, skill "Elsewhere" [Implementer] (Just (idThere ids)))
            , (d, (skill "Off" [Implementer] Nothing) {skillEnabled = False})
            ]
          given = instructionsFor Implementer (idHere ids) skills []
        instructionsSkills given @?= [T.pack "alpha (revision 2)", T.pack "Zeta (revision 2)"]
        assertBool "the text in order, each under its name" (T.pack "## alpha\nInstructions of alpha.\n\n## Zeta\nInstructions of Zeta." == instructionsText given)
        instructionsSkills (instructionsFor Planner (idHere ids) skills []) @?= []
        instructionsSkills (instructionsFor Implementer (idHere ids) skills [a]) @?= [T.pack "alpha (revision 2)"]
        -- Turning off is only for installation Skills: a project's own is not turned off by it.
        instructionsSkills (instructionsFor Reviewer (idHere ids) skills [b]) @?= [T.pack "alpha (revision 2)"]
      _ -> assertFailure "four skill ids"

-- | Past the bound, a Skill is left out and named; the text never goes past it.
bounded :: Assertion
bounded =
  withIds $ \ids ->
    case idSkills ids of
      [a, b, c, _] -> do
        let
          big name = (skill name [Implementer] Nothing) {skillText = T.replicate 5000 (T.pack "x")}
          given = instructionsFor Implementer (idHere ids) [(a, big "A"), (b, big "B"), (c, big "C")] []
        instructionsSkills given @?= [T.pack "A (revision 2)", T.pack "B (revision 2)"]
        instructionsLeftOut given @?= [T.pack "C (revision 2)"]
        assertBool "within the bound" (T.length (instructionsText given) <= instructionsLimit)
      _ -> assertFailure "four skill ids"

-- | What Lockstep provides can be saved as it is, and reaches engineering.
seeded :: Assertion
seeded = do
  fmap skillProblems seededSkills @?= [[], []]
  assertBool "for the Implementer" (L.all ((Implementer `L.elem`) . skillActivities) seededSkills)
  assertBool "Minimal implementation is one" (T.pack "Minimal implementation" `L.elem` fmap skillName seededSkills)

refused :: Assertion
refused = do
  let
    base = skill "A" [Implementer] Nothing
  assertBool "no name" (not (L.null (skillProblems base {skillName = T.pack "  "})))
  assertBool "no activity" (not (L.null (skillProblems base {skillActivities = []})))
  assertBool "no text" (not (L.null (skillProblems base {skillText = T.empty})))
  assertBool "too long" (not (L.null (skillProblems base {skillText = T.replicate 6001 (T.pack "x")})))

-- | Skills come before the person's guidance, each said to be below the role's instructions; none: nothing added.
added :: Assertion
added = do
  instructionsAdded T.empty noOptions @?= T.empty
  let
    both = instructionsAdded (T.pack "## A\nDo A.") noOptions {optionGuidance = T.pack "Be brief."}
  case (T.breakOn (T.pack "Do A.") both, T.breakOn (T.pack "Be brief.") both) of
    ((before, skillPart), (_, guidancePart)) -> do
      assertBool "the Skills are said not to override" (T.pack "never override" `T.isInfixOf` before)
      assertBool "the Skills come first" (T.length skillPart > T.length guidancePart && not (T.null guidancePart))

tests :: TestTree
tests =
  testGroup
    "Skills"
    [ testCase "an activity is given the enabled Skills that name it, of the installation and its project, by name" chosen
    , testCase "past the bound a Skill is left out and named" bounded
    , testCase "the Skills Lockstep provides are valid and reach engineering" seeded
    , testCase "a Skill without a name, activity or text, or too long, is refused" refused
    , testCase "Skills come before the guidance, below the role's instructions" added
    ]
