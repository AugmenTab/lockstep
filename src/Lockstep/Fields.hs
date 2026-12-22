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
  , cloneSourceField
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
  , progressNoticesField
  , quietFromField
  , quietUntilField
  , briefingTimeField

    -- * Engineering
  , answerField
  , correctionField
  , runField
  , resultField
  , contractRevisionField
  , episodeField
  , renewUsageField
  , modelField
  , effortField
  , attemptsField
  , supersessionsField
  , unreadableField
  , tokensField
  , codeField
  , signInField
  , allowWriteField
  , reviewedField

    -- * Shared capacity
  , engineersField
  , verifiersField
  , cpusField
  , memoryField
  , diskField
  , concurrencyField
  , allowanceField
  , renewAllowanceField
  , deliveryKindField
  , fileField
  , fileIdentityField
  , sideField
  , lineField
  , decidedField
  , confirmField
  , topicField
  , skillNameField
  , skillDescriptionField
  , skillTextField
  , activitiesField
  , accountNameField
  , accountLabelField
  , accountProviderField
  , authKindField
  , spendLimitField
  , invocationCapField
  , defaultField
  , roleAccountField
  , roleFallbackField
  , roleContextField
  , roleCompactField
  , roleOutputField
  , roleVerbosityField
  , roleGuidanceField
  , roleModelField
  , roleEffortField

    -- * Requirements, plans and the conversation (R4)
  , bodyField
  , draftField
  , editsField
  , shownRequirementsField
  , shownDecisionField
  , fileNameField
  , decisionField
  , supersedesField
  , indexField
  , unitKeyField
  , phaseField
  , subphaseField
  , requiresField
  , requiresApprovalField
  , unitField
  , messageField
  , proposalField
  , submissionField
  , noticeField
  , filterField
  , scopeField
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

cloneSourceField :: B.Name
cloneSourceField = name 'c' "lone_from"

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

-- | Where routine progress reaches the person (Settings, Notifications).
progressNoticesField :: B.Name
progressNoticesField = name 'p' "rogress_notices"

quietFromField :: B.Name
quietFromField = name 'q' "uiet_from"

quietUntilField :: B.Name
quietUntilField = name 'q' "uiet_until"

briefingTimeField :: B.Name
briefingTimeField = name 'b' "riefing_time"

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

-- | The moment the question answered began (its run's stage start): an answer binds to it alone.
episodeField :: B.Name
episodeField = name 'e' "pisode"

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

-- | The sign-in a code is for: the one the page showed it from.
signInField :: B.Name
signInField = name 's' "ign_in"

allowWriteField :: B.Name
allowWriteField = name 'a' "llow_write"

reviewedField :: B.Name
reviewedField = name 'r' "eviewed"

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

-- | Which delivery is prepared ('Lockstep.Data.Review.DeliveryKind').
deliveryKindField :: B.Name
deliveryKindField = name 'd' "elivery_kind"

-- | A changed file's place in its result's list (feedback on its line).
fileField :: B.Name
fileField = name 'f' "ile"

-- | The whole identity of the file's change the page showed ('Lockstep.Kernel.Review.fileIdentity').
fileIdentityField :: B.Name
fileIdentityField = name 'f' "ile_identity"

-- | The side of a change a line is on.
sideField :: B.Name
sideField = name 's' "ide"

-- | A line's number on its side.
lineField :: B.Name
lineField = name 'l' "ine"

-- | One result of a group, as @run:result@ (repeated).
decidedField :: B.Name
decidedField = name 'd' "ecided"

-- | The person's explicit confirmation of what is listed.
confirmField :: B.Name
confirmField = name 'c' "onfirm"

-- | A focused question for the Bard.
topicField :: B.Name
topicField = name 't' "opic"

-- | A Skill's name.
skillNameField :: B.Name
skillNameField = name 's' "kill_name"

-- | What a Skill is for, in a sentence.
skillDescriptionField :: B.Name
skillDescriptionField = name 's' "kill_description"

-- | A Skill's instructions.
skillTextField :: B.Name
skillTextField = name 's' "kill_text"

-- | The activities a Skill is given to (repeated).
activitiesField :: B.Name
activitiesField = name 'a' "ctivities"

-- | A new provider account's short name (its runtime's, fixed).
accountNameField :: B.Name
accountNameField = name 'a' "ccount_name"

-- | A provider account's label, as people read it.
accountLabelField :: B.Name
accountLabelField = name 'a' "ccount_label"

-- | A new provider account's CLI: Claude Code or Codex.
accountProviderField :: B.Name
accountProviderField = name 'a' "ccount_provider"

-- | How a new provider account pays: subscription or metered.
authKindField :: B.Name
authKindField = name 'a' "uth"

-- | A metered account's daily spending limit, in dollars.
spendLimitField :: B.Name
spendLimitField = name 's' "pend_limit"

-- | What one invocation of a metered account may spend at most, in dollars.
invocationCapField :: B.Name
invocationCapField = name 'i' "nvocation_cap"

-- | One activity's own account (blank: inherited).
defaultField :: String -> B.Name
defaultField part = name 'd' ("efault_" <> part)

roleAccountField :: Role -> B.Name
roleAccountField role = name 'a' ("ccount_" <> T.unpack (roleText role))

-- | One activity's fallback account, used only while its own cannot take work.
roleFallbackField :: Role -> B.Name
roleFallbackField role = name 'f' ("allback_" <> T.unpack (roleText role))

-- | One activity's context window, in tokens (blank: inherited).
roleContextField :: Role -> B.Name
roleContextField role = name 'c' ("ontext_" <> T.unpack (roleText role))

-- | Where one activity's context is compacted, in tokens (blank: inherited).
roleCompactField :: Role -> B.Name
roleCompactField role = name 'c' ("ompact_" <> T.unpack (roleText role))

-- | One activity's output limit per response, in tokens (blank: inherited).
roleOutputField :: Role -> B.Name
roleOutputField role = name 'o' ("utput_" <> T.unpack (roleText role))

-- | One activity's verbosity (blank: inherited).
roleVerbosityField :: Role -> B.Name
roleVerbosityField role = name 'v' ("erbosity_" <> T.unpack (roleText role))

-- | One activity's own guidance, added below its fixed instructions (blank: inherited).
roleGuidanceField :: Role -> B.Name
roleGuidanceField role = name 'g' ("uidance_" <> T.unpack (roleText role))

-- | One activity's own model (blank: inherited).
roleModelField :: Role -> B.Name
roleModelField role = name 'm' ("odel_" <> T.unpack (roleText role))

-- | One activity's own effort (blank: inherited).
roleEffortField :: Role -> B.Name
roleEffortField role = name 'e' ("ffort_" <> T.unpack (roleText role))

-- | A document's text, or a message's.
bodyField :: B.Name
bodyField = name 'b' "ody"

-- | The draft a change is made to, as the page showed it.
draftField :: B.Name
draftField = name 'd' "raft"

-- | The draft's edit count, as the page showed it.
editsField :: B.Name
editsField = name 'e' "dits"

-- | The approved requirements revision the page showed (none: there was none).
shownRequirementsField :: B.Name
shownRequirementsField = name 's' "hown_requirements"

-- | Each agreed decision the page showed.
shownDecisionField :: B.Name
shownDecisionField = name 's' "hown_decision"

-- | The name of the file a document was imported from.
fileNameField :: B.Name
fileNameField = name 'f' "ile_name"

decisionField :: B.Name
decisionField = name 'd' "ecision"

supersedesField :: B.Name
supersedesField = name 's' "upersedes"

-- | A plan unit's place in the draft.
indexField :: B.Name
indexField = name 'i' "ndex"

-- | A plan unit's stable identifier.
unitKeyField :: B.Name
unitKeyField = name 'u' "nit_key"

phaseField :: B.Name
phaseField = name 'p' "hase"

subphaseField :: B.Name
subphaseField = name 's' "ubphase"

-- | Plan units that must be technically accepted first.
requiresField :: B.Name
requiresField = name 'r' "equires"

-- | Plan units a person must accept first.
requiresApprovalField :: B.Name
requiresApprovalField = name 'r' "equires_approval"

unitField :: B.Name
unitField = name 'u' "nit"

messageField :: B.Name
messageField = name 'm' "essage"

-- | One of a reply's proposals, by its place.
proposalField :: B.Name
proposalField = name 'p' "roposal"

-- | A form's one-time key, so a form sent twice is one message.
submissionField :: B.Name
submissionField = name 's' "ubmission"

noticeField :: B.Name
noticeField = name 'n' "otice"

filterField :: B.Name
filterField = name 'f' "ilter"

scopeField :: B.Name
scopeField = name 's' "cope"
