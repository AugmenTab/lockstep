{- | The Skills a person manages ("Lockstep.Data.Skill"): adding, changing,
turning them on and off, a project turning an installation Skill off, and the
instructions each activity of a new run (or a reply) is given. A run keeps
the instructions it started with; a change applies to work that starts after.
-}
module Lockstep.Skills
  ( seedSkills
  , allSkills
  , allSkillsOff
  , projectSkillsOff
  , withSkills
  , instructionsOf
  , installationInstructions
  , SkillInput (..)
  , addSkill
  , saveSkill
  , enableSkill
  , turnOffForProject
  ) where

import Data.Foldable (for_)
import Data.List qualified as L
import Data.Maybe (isJust, isNothing)
import Data.Text qualified as T
import Flipstone.Prelude
import Orville.PostgreSQL qualified as O

import Lockstep.Data.Schedule qualified as S
import Lockstep.Data.Skill (Instructions (..), Skill (..), SkillOff (..), instructionsFor, instructionsWithin, seededSkills, skillProblems)
import Lockstep.Database qualified as DB
import Lockstep.Kernel.Engineering (Role)
import Lockstep.Kernel.Identity (HumanId, ProjectId, SkillId)

-- | The Skills Lockstep provides, each added once (a person may change or turn it off after).
seedSkills :: O.MonadOrville m => m ()
seedSkills =
  for_ seededSkills $ \skill -> do
    found <- O.findFirstEntityBy DB.skillTable (O.where_ (O.fieldEquals DB.skillSeedField (skillSeed skill)))
    when (isNothing found) (O.insertEntity DB.skillTable skill)

-- | Every Skill, the installation's and every project's, by name.
allSkills :: O.MonadOrville m => m [DB.Entity Skill]
allSkills =
  L.sortOn (T.toLower . skillName . DB.entity) <$> O.findEntitiesBy DB.skillTable mempty

-- | Every project's choices not to use an installation Skill.
allSkillsOff :: O.MonadOrville m => m [DB.Entity SkillOff]
allSkillsOff =
  O.findEntitiesBy DB.skillOffTable mempty

-- | The installation Skills the project turned off.
projectSkillsOff :: O.MonadOrville m => ProjectId -> m [SkillId]
projectSkillsOff project =
  fmap (offSkill . DB.entity) <$> O.findEntitiesBy DB.skillOffTable (O.where_ (O.fieldEquals DB.skillOffProjectField project))

-- | The instructions the activity is given for the project now.
instructionsOf :: O.MonadOrville m => ProjectId -> Role -> m Instructions
instructionsOf project role = do
  skills <- allSkills
  off <- projectSkillsOff project
  pure (instructionsFor role project [(DB.entityKey s, DB.entity s) | s <- skills] off)

-- | The instructions the activity is given with no project in question: the installation's Skills only.
installationInstructions :: O.MonadOrville m => Role -> m Instructions
installationInstructions role = do
  skills <- allSkills
  pure (instructionsWithin role Nothing [(DB.entityKey s, DB.entity s) | s <- skills] [])

-- | Each activity's configuration with the Skills it is given for the project now.
withSkills :: O.MonadOrville m => ProjectId -> [S.RoleConfig] -> m [S.RoleConfig]
withSkills project configs = do
  skills <- allSkills
  off <- projectSkillsOff project
  let
    given config =
      let
        instructions = instructionsFor (S.configRole config) project [(DB.entityKey s, DB.entity s) | s <- skills] off
      in
        config
          { S.configInstructions = if T.null (instructionsText instructions) then Nothing else Just (instructionsText instructions)
          , S.configSkills = if L.null (instructionsSkills instructions) then Nothing else Just (instructionsSkills instructions)
          }
  pure (fmap given configs)

-- | A Skill as a person typed it.
data SkillInput
  = SkillInput
  { inputName :: T.Text
  , inputDescription :: T.Text
  , inputText :: T.Text
  , inputActivities :: [Role]
  }

-- | A new Skill, enabled, for the installation or one project.
addSkill :: O.MonadOrville m => HumanId -> Maybe ProjectId -> SkillInput -> m (Either T.Text SkillId)
addSkill human project input =
  let
    skill =
      Skill
        { skillName = T.strip (inputName input)
        , skillDescription = T.strip (inputDescription input)
        , skillText = T.strip (inputText input)
        , skillEnabled = True
        , skillActivities = L.nub (inputActivities input)
        , skillProject = project
        , skillRevision = 1
        , skillUpdatedBy = Just human
        , skillSeed = Nothing
        }
  in
    case skillProblems skill of
      [] -> Right . DB.entityKey <$> O.insertAndReturnEntity DB.skillTable skill
      problems -> pure (Left (T.unwords problems))

{- | A person changes the Skill; its revision grows when what an activity
would be given changes (its name, text or activities). Its scope is kept.
-}
saveSkill :: O.MonadOrville m => HumanId -> SkillId -> SkillInput -> m (Either T.Text ())
saveSkill human key input =
  O.withTransaction $ do
    found <- O.findEntity DB.skillTable key
    case found of
      Nothing -> pure (Left (T.pack "That Skill no longer exists."))
      Just row ->
        let
          before = DB.entity row
          after =
            before
              { skillName = T.strip (inputName input)
              , skillDescription = T.strip (inputDescription input)
              , skillText = T.strip (inputText input)
              , skillActivities = L.nub (inputActivities input)
              , skillUpdatedBy = Just human
              }
          changed = skillName after /= skillName before || skillText after /= skillText before || skillActivities after /= skillActivities before
        in
          case skillProblems after of
            [] -> Right () <$ O.updateEntity DB.skillTable key after {skillRevision = skillRevision before + (if changed then 1 else 0)}
            problems -> pure (Left (T.unwords problems))

enableSkill :: O.MonadOrville m => HumanId -> SkillId -> Bool -> m ()
enableSkill human key enabled = do
  found <- O.findEntity DB.skillTable key
  for_ found $ \row ->
    O.updateEntity DB.skillTable key (DB.entity row) {skillEnabled = enabled, skillUpdatedBy = Just human}

-- | The project stops (or starts again) using an installation Skill; a project's own Skill is turned off instead.
turnOffForProject :: O.MonadOrville m => ProjectId -> SkillId -> Bool -> m (Either T.Text ())
turnOffForProject project key off = do
  found <- O.findEntity DB.skillTable key
  existing <- O.findFirstEntityBy DB.skillOffTable (O.where_ (O.andExpr (O.fieldEquals DB.skillOffSkillField key) (O.fieldEquals DB.skillOffProjectField project)))
  case found of
    Just row
      | isNothing (skillProject (DB.entity row)) ->
          Right ()
            <$ if off
              then when (isNothing existing) (O.insertEntity DB.skillOffTable (SkillOff key project))
              else for_ existing (O.deleteEntity DB.skillOffTable . DB.entityKey)
    Just row | isJust (skillProject (DB.entity row)) -> pure (Left (T.pack "That is the project's own Skill: turn it off instead."))
    _ -> pure (Left (T.pack "That Skill no longer exists."))
