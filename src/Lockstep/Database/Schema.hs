module Lockstep.Database.Schema
  ( lockstepSchema
  ) where

import Orville.PostgreSQL.AutoMigration (SchemaItem (..))

import Lockstep.Database.Functions qualified as Functions
import Lockstep.Database.Schema.Bard (briefingCoverTable, briefingTable, checkpointTable, eventCounterTable, projectEventTable)
import Lockstep.Database.Schema.Conversation (decisionTable, messageTable, noticeReadTable, noticeTable, planTable, requirementsTable)
import Lockstep.Database.Schema.Engineering (artifactTable, checkResultTable, contractTable, invocationTable, providerSettingTable, runTable)
import Lockstep.Database.Schema.Human (humanTable, workspaceTable)
import Lockstep.Database.Schema.Project (engineerTable, mountRequestSequence, projectTable, repositoryTable)
import Lockstep.Database.Schema.Review (deliveryTable, reviewCommentTable, reviewMarkTable)
import Lockstep.Database.Schema.Schedule (installationLimitTable, providerAccountTable, verifierLeaseTable)
import Lockstep.Database.Schema.Session (launchGrantTable, sessionTable)
import Lockstep.Database.Schema.Skill (skillOffTable, skillTable)
import Lockstep.Database.Schema.WorkUnit (dependencyTable, workUnitTable)

lockstepSchema :: [SchemaItem]
lockstepSchema =
  [ SchemaFunction Functions.updateUpdatedAtFunction
  , SchemaTable humanTable
  , SchemaTable workspaceTable
  , SchemaTable sessionTable
  , SchemaTable launchGrantTable
  , SchemaTable projectTable
  , SchemaTable engineerTable
  , SchemaTable repositoryTable
  , SchemaSequence mountRequestSequence
  , SchemaTable workUnitTable
  , SchemaTable dependencyTable
  , SchemaTable installationLimitTable
  , SchemaTable providerAccountTable
  , SchemaTable verifierLeaseTable
  , SchemaTable runTable
  , SchemaTable contractTable
  , SchemaTable messageTable
  , SchemaTable invocationTable
  , SchemaTable checkResultTable
  , SchemaTable artifactTable
  , SchemaTable providerSettingTable
  , SchemaTable requirementsTable
  , SchemaTable decisionTable
  , SchemaTable planTable
  , SchemaTable noticeTable
  , SchemaTable noticeReadTable
  , SchemaTable skillTable
  , SchemaTable skillOffTable
  , SchemaTable reviewCommentTable
  , SchemaTable reviewMarkTable
  , SchemaTable deliveryTable
  , SchemaTable eventCounterTable
  , SchemaTable projectEventTable
  , SchemaTable briefingTable
  , SchemaTable briefingCoverTable
  , SchemaTable checkpointTable
  ]
