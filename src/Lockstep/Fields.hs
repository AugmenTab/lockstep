{- | The names of form fields, shared by the pages that render an input and the
validators that read it (Artificer's pattern), so the two cannot disagree.
-}
module Lockstep.Fields
  ( -- * Session
    tokenField

    -- * Project setup
  , kindField
  , nameField
  , descriptionField
  , repositoryField
  , locationField
  , branchField
  , sourcesField
  , providerField
  , environmentField
  , constraintsField
  , buildField
  , testField
  , deliveryField
  , rememberField
  , modeField
  , stepField
  , actionField

    -- * Work Units
  , titleField
  , acceptanceField
  , columnField
  , positionField
  , revisionField
  , queueRevisionField
  , prerequisiteField
  , dependencyKindField
  , returnField

    -- * Settings
  , projectsDirectoryField
  , setupPreferenceField
  , workspaceNameField
  , displayNameField

    -- * Engineering
  , answerField
  , correctionField
  , runField
  , resultField
  , contractRevisionField
  , renewUsageField
  , modelField
  , effortField
  , attemptsField
  , supersessionsField
  , unreadableField
  , tokensField
  , codeField
  , allowWriteField

    -- * Shared capacity
  , engineersField
  , verifiersField
  , cpusField
  , memoryField
  , diskField
  , concurrencyField
  , allowanceField
  , renewAllowanceField
  , roleModelField
  , roleEffortField
  ) where

import Brigid.Types qualified as B
import Data.NonEmptyText qualified as NET
import Data.Text qualified as T
import Flipstone.Prelude

import Lockstep.Kernel.Engineering (Role, roleText)

name :: Char -> String -> B.Name
name first rest =
  B.Name (NET.new first (T.pack rest))

tokenField :: B.Name
tokenField = name 't' "oken"

kindField :: B.Name
kindField = name 'k' "ind"

nameField :: B.Name
nameField = name 'n' "ame"

descriptionField :: B.Name
descriptionField = name 'd' "escription"

repositoryField :: B.Name
repositoryField = name 'r' "epository"

locationField :: B.Name
locationField = name 'l' "ocation"

branchField :: B.Name
branchField = name 'b' "ranch"

sourcesField :: B.Name
sourcesField = name 's' "ources"

providerField :: B.Name
providerField = name 'p' "rovider"

environmentField :: B.Name
environmentField = name 'e' "nvironment"

constraintsField :: B.Name
constraintsField = name 'c' "onstraints"

buildField :: B.Name
buildField = name 'b' "uild"

testField :: B.Name
testField = name 't' "est"

deliveryField :: B.Name
deliveryField = name 'd' "elivery"

rememberField :: B.Name
rememberField = name 'r' "emember"

modeField :: B.Name
modeField = name 'm' "ode"

stepField :: B.Name
stepField = name 's' "tep"

actionField :: B.Name
actionField = name 'a' "ction"

titleField :: B.Name
titleField = name 't' "itle"

acceptanceField :: B.Name
acceptanceField = name 'a' "cceptance"

columnField :: B.Name
columnField = name 'c' "olumn"

positionField :: B.Name
positionField = name 'p' "osition"

revisionField :: B.Name
revisionField = name 'r' "evision"

queueRevisionField :: B.Name
queueRevisionField = name 'q' "ueue_revision"

prerequisiteField :: B.Name
prerequisiteField = name 'p' "rerequisite"

dependencyKindField :: B.Name
dependencyKindField = name 'd' "ependency_kind"

-- | Which page a moved card returns to.
returnField :: B.Name
returnField = name 'r' "eturn"

projectsDirectoryField :: B.Name
projectsDirectoryField = name 'p' "rojects_directory"

setupPreferenceField :: B.Name
setupPreferenceField = name 's' "etup_preference"

workspaceNameField :: B.Name
workspaceNameField = name 'w' "orkspace_name"

displayNameField :: B.Name
displayNameField = name 'd' "isplay_name"

answerField :: B.Name
answerField = name 'a' "nswer"

correctionField :: B.Name
correctionField = name 'c' "orrection"

-- | The run whose result a decision is about.
runField :: B.Name
runField = name 'r' "un"

-- | The result revision (commit) a decision is about.
resultField :: B.Name
resultField = name 'r' "esult"

-- | The Contract revision an approval is about.
contractRevisionField :: B.Name
contractRevisionField = name 'c' "ontract_revision"

-- | A person authorizes a new allowance although some of the run's usage is unknown.
renewUsageField :: B.Name
renewUsageField = name 'r' "enew_usage"

modelField :: B.Name
modelField = name 'm' "odel"

effortField :: B.Name
effortField = name 'e' "ffort"

attemptsField :: B.Name
attemptsField = name 'a' "ttempts"

supersessionsField :: B.Name
supersessionsField = name 's' "upersessions"

unreadableField :: B.Name
unreadableField = name 'u' "nreadable"

tokensField :: B.Name
tokensField = name 't' "okens"

codeField :: B.Name
codeField = name 'c' "ode"

allowWriteField :: B.Name
allowWriteField = name 'a' "llow_write"

engineersField :: B.Name
engineersField = name 'e' "ngineers"

verifiersField :: B.Name
verifiersField = name 'v' "erifiers"

cpusField :: B.Name
cpusField = name 'c' "pus"

memoryField :: B.Name
memoryField = name 'm' "emory"

diskField :: B.Name
diskField = name 'd' "isk"

-- | Invocations of a provider account at once.
concurrencyField :: B.Name
concurrencyField = name 'c' "oncurrency"

-- | Tokens a provider account may use (blank: no limit of its own).
allowanceField :: B.Name
allowanceField = name 'a' "llowance"

-- | Counts the account's use from now.
renewAllowanceField :: B.Name
renewAllowanceField = name 'r' "enew_allowance"

-- | One activity's own model (blank: inherited).
roleModelField :: Role -> B.Name
roleModelField role = name 'm' ("odel_" <> T.unpack (roleText role))

-- | One activity's own effort (blank: inherited).
roleEffortField :: Role -> B.Name
roleEffortField role = name 'e' ("ffort_" <> T.unpack (roleText role))
