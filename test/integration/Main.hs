module Main
  ( main
  ) where

import Flipstone.Prelude
import Test.Tasty (defaultMain, testGroup)

import Lockstep.ActivityBrowserTest qualified as ActivityBrowserTest
import Lockstep.ActivityPageTest qualified as ActivityPageTest
import Lockstep.AppShellTest qualified as AppShellTest
import Lockstep.AuthoritativeBasisTest qualified as AuthoritativeBasisTest
import Lockstep.BacklogReviewTest qualified as BacklogReviewTest
import Lockstep.BacklogTest qualified as BacklogTest
import Lockstep.BoundaryHoldTest qualified as BoundaryHoldTest
import Lockstep.BrowserFormTest qualified as BrowserFormTest
import Lockstep.CancelLivenessTest qualified as CancelLivenessTest
import Lockstep.CommandCenterTest qualified as CommandCenterTest
import Lockstep.ControlBrowserTest qualified as ControlBrowserTest
import Lockstep.ControlHelperTest qualified as ControlHelperTest
import Lockstep.ControlPaneTest qualified as ControlPaneTest
import Lockstep.ConversationTest qualified as ConversationTest
import Lockstep.DecisionsBrowserTest qualified as DecisionsBrowserTest
import Lockstep.DecisionsPageTest qualified as DecisionsPageTest
import Lockstep.DecisionsTest qualified as DecisionsTest
import Lockstep.DispatchReviewTest qualified as DispatchReviewTest
import Lockstep.DispatchTest qualified as DispatchTest
import Lockstep.DispatcherTest qualified as DispatcherTest
import Lockstep.EndToEndTest qualified as EndToEndTest
import Lockstep.EngineAttemptPageTest qualified as EngineAttemptPageTest
import Lockstep.EngineCandidateTest qualified as EngineCandidateTest
import Lockstep.EngineHelperPathTest qualified as EngineHelperPathTest
import Lockstep.EngineHumanTest qualified as EngineHumanTest
import Lockstep.EngineImplementTest qualified as EngineImplementTest
import Lockstep.EngineOwnershipTest qualified as EngineOwnershipTest
import Lockstep.EnginePageTest qualified as EnginePageTest
import Lockstep.EngineRecoveryTest qualified as EngineRecoveryTest
import Lockstep.EngineRecoveryTwoTest qualified as EngineRecoveryTwoTest
import Lockstep.EngineTest qualified as EngineTest
import Lockstep.ExecutionBrowserTest qualified as ExecutionBrowserTest
import Lockstep.ExecutionPageTest qualified as ExecutionPageTest
import Lockstep.ExecutionTest qualified as ExecutionTest
import Lockstep.ExecutorTest qualified as ExecutorTest
import Lockstep.FaultPlanTest qualified as FaultPlanTest
import Lockstep.FirstUseJourneyTest qualified as FirstUseJourneyTest
import Lockstep.FolderHelperTest qualified as FolderHelperTest
import Lockstep.GateCRemediationAddendumTest qualified as GateCRemediationAddendumTest
import Lockstep.GateCRemediationBrowserTest qualified as GateCRemediationBrowserTest
import Lockstep.GateCRemediationFolderRaceTest qualified as GateCRemediationFolderRaceTest
import Lockstep.GateCRemediationFolderTest qualified as GateCRemediationFolderTest
import Lockstep.GateCRemediationIdentityTest qualified as GateCRemediationIdentityTest
import Lockstep.GateCRemediationPageTest qualified as GateCRemediationPageTest
import Lockstep.GateCRemediationRetainTest qualified as GateCRemediationRetainTest
import Lockstep.GateCRemediationTest qualified as GateCRemediationTest
import Lockstep.GateDBrowserTest qualified as GateDBrowserTest
import Lockstep.GateDPagesTest qualified as GateDPagesTest
import Lockstep.GateDRecoveryTest qualified as GateDRecoveryTest
import Lockstep.GateDScenariosTest qualified as GateDScenariosTest
import Lockstep.GateDThreeUnitTest qualified as GateDThreeUnitTest
import Lockstep.GitSupervisorTest qualified as GitSupervisorTest
import Lockstep.HandoverTest qualified as HandoverTest
import Lockstep.HelperRunnerTest qualified as HelperRunnerTest
import Lockstep.InboxPageTest qualified as InboxPageTest
import Lockstep.InboxReviewTest qualified as InboxReviewTest
import Lockstep.InboxTest qualified as InboxTest
import Lockstep.InstallBrowserTest qualified as InstallBrowserTest
import Lockstep.InstallHelperTest qualified as InstallHelperTest
import Lockstep.InstallPaneTest qualified as InstallPaneTest
import Lockstep.LauncherTest qualified as LauncherTest
import Lockstep.LedgerTest qualified as LedgerTest
import Lockstep.LedgerTraceTest qualified as LedgerTraceTest
import Lockstep.LifecycleBrowserTest qualified as LifecycleBrowserTest
import Lockstep.LifecycleHelperTest qualified as LifecycleHelperTest
import Lockstep.LifecyclePaneTest qualified as LifecyclePaneTest
import Lockstep.LiveAdapterTest qualified as LiveAdapterTest
import Lockstep.MigrationDbTest qualified as MigrationDbTest
import Lockstep.OperatorCommandTest qualified as OperatorCommandTest
import Lockstep.OperatorLedgerTest qualified as OperatorLedgerTest
import Lockstep.OperatorTrustTest qualified as OperatorTrustTest
import Lockstep.PhaseGateInvariantTest qualified as PhaseGateInvariantTest
import Lockstep.PhaseGateTest qualified as PhaseGateTest
import Lockstep.PhaseGateWideTest qualified as PhaseGateWideTest
import Lockstep.PhaseSignoffTest qualified as PhaseSignoffTest
import Lockstep.PlanPageTest qualified as PlanPageTest
import Lockstep.PlanProfileTest qualified as PlanProfileTest
import Lockstep.PlanReviewTest qualified as PlanReviewTest
import Lockstep.PlanTest qualified as PlanTest
import Lockstep.ProcessRunnerTest qualified as ProcessRunnerTest
import Lockstep.ProcessTest qualified as ProcessTest
import Lockstep.ProfileFloorTest qualified as ProfileFloorTest
import Lockstep.ProfileParityReviewTest qualified as ProfileParityReviewTest
import Lockstep.ProfileParityTest qualified as ProfileParityTest
import Lockstep.ProfileRegistryTest qualified as ProfileRegistryTest
import Lockstep.ProgressPageTest qualified as ProgressPageTest
import Lockstep.ProjectChecksBrowserTest qualified as ProjectChecksBrowserTest
import Lockstep.ProjectChecksPageTest qualified as ProjectChecksPageTest
import Lockstep.ProjectChecksTest qualified as ProjectChecksTest
import Lockstep.ProjectsBrowserTest qualified as ProjectsBrowserTest
import Lockstep.ProjectsPageTest qualified as ProjectsPageTest
import Lockstep.ProjectsTest qualified as ProjectsTest
import Lockstep.ProposalIntegrityTest qualified as ProposalIntegrityTest
import Lockstep.ProposalReviewTest qualified as ProposalReviewTest
import Lockstep.ProposalTest qualified as ProposalTest
import Lockstep.ProvisionalReviewTest qualified as ProvisionalReviewTest
import Lockstep.ProvisionalTest qualified as ProvisionalTest
import Lockstep.R5AdmissionTest qualified as R5AdmissionTest
import Lockstep.ReconciliationTest qualified as ReconciliationTest
import Lockstep.RemediationFinalReviewTest qualified as RemediationFinalReviewTest
import Lockstep.RemediationReviewTest qualified as RemediationReviewTest
import Lockstep.RemediationTest qualified as RemediationTest
import Lockstep.RemediationThirdReviewTest qualified as RemediationThirdReviewTest
import Lockstep.RepositoryOwnershipTest qualified as RepositoryOwnershipTest
import Lockstep.RolesTest qualified as RolesTest
import Lockstep.ServeWorkerTest qualified as ServeWorkerTest
import Lockstep.ServiceDbTest qualified as ServiceDbTest
import Lockstep.SnapshotBoundsTest qualified as SnapshotBoundsTest
import Lockstep.StabilizationReproductionTest qualified as StabilizationReproductionTest
import Lockstep.StabilizationReviewTest qualified as StabilizationReviewTest
import Lockstep.StabilizationSessionTest qualified as StabilizationSessionTest
import Lockstep.StaleAuthorityTest qualified as StaleAuthorityTest
import Lockstep.SummaryReviewTest qualified as SummaryReviewTest
import Lockstep.SummaryTest qualified as SummaryTest
import Lockstep.SupervisorAttestationTest qualified as SupervisorAttestationTest
import Lockstep.TasksBrowserTest qualified as TasksBrowserTest
import Lockstep.TasksPageTest qualified as TasksPageTest
import Lockstep.TasksTest qualified as TasksTest
import Lockstep.UpdateThreeReviewTest qualified as UpdateThreeReviewTest
import Lockstep.UpdateTwoReviewTest qualified as UpdateTwoReviewTest
import Lockstep.UsageEvidenceTest qualified as UsageEvidenceTest

main :: IO ()
main =
  defaultMain $
    testGroup
      "lockstep-integration"
      [ ProcessTest.tests
      , MigrationDbTest.tests
      , ServiceDbTest.tests
      , OperatorTrustTest.tests
      , OperatorCommandTest.tests
      , DispatcherTest.tests
      , CommandCenterTest.tests
      , FaultPlanTest.tests
      , BrowserFormTest.tests
      , RepositoryOwnershipTest.tests
      , ProfileRegistryTest.tests
      , LedgerTest.tests
      , ExecutorTest.tests
      , ReconciliationTest.tests
      , OperatorLedgerTest.tests
      , LedgerTraceTest.tests
      , RemediationTest.tests
      , RemediationReviewTest.tests
      , RemediationThirdReviewTest.tests
      , RemediationFinalReviewTest.tests
      , ControlPaneTest.tests
      , ControlHelperTest.tests
      , ControlBrowserTest.tests
      , LauncherTest.tests
      , LifecycleHelperTest.tests
      , LifecyclePaneTest.tests
      , LifecycleBrowserTest.tests
      , InstallHelperTest.tests
      , InstallPaneTest.tests
      , InstallBrowserTest.tests
      , AppShellTest.tests
      , HandoverTest.tests
      , ProjectsTest.tests
      , ProjectsPageTest.tests
      , FolderHelperTest.tests
      , ProjectsBrowserTest.tests
      , TasksTest.tests
      , TasksPageTest.tests
      , TasksBrowserTest.tests
      , ProjectChecksTest.tests
      , ProjectChecksPageTest.tests
      , ProjectChecksBrowserTest.tests
      , DecisionsTest.tests
      , DecisionsPageTest.tests
      , DecisionsBrowserTest.tests
      , ActivityPageTest.tests
      , ActivityBrowserTest.tests
      , FirstUseJourneyTest.tests
      , GateCRemediationTest.tests
      , GateCRemediationPageTest.tests
      , GateCRemediationFolderTest.tests
      , GateCRemediationBrowserTest.tests
      , GateCRemediationAddendumTest.tests
      , GateCRemediationFolderRaceTest.tests
      , GateCRemediationIdentityTest.tests
      , GateCRemediationRetainTest.tests
      , ExecutionTest.tests
      , ExecutionPageTest.tests
      , ExecutionBrowserTest.tests
      , ConversationTest.tests
      , ProcessRunnerTest.tests
      , HelperRunnerTest.tests
      , GitSupervisorTest.tests
      , RolesTest.tests
      , EngineTest.tests
      , EngineCandidateTest.tests
      , EngineImplementTest.tests
      , EngineHumanTest.tests
      , EnginePageTest.tests
      , EndToEndTest.tests
      , ServeWorkerTest.tests
      , EngineRecoveryTest.tests
      , EngineHelperPathTest.tests
      , SnapshotBoundsTest.tests
      , EngineAttemptPageTest.tests
      , EngineRecoveryTwoTest.tests
      , EngineOwnershipTest.tests
      , LiveAdapterTest.tests
      , StabilizationReproductionTest.tests
      , StabilizationReviewTest.tests
      , StabilizationSessionTest.tests
      , BacklogTest.tests
      , BacklogReviewTest.tests
      , ProgressPageTest.tests
      , InboxTest.tests
      , InboxPageTest.tests
      , InboxReviewTest.tests
      , PlanTest.tests
      , PlanPageTest.tests
      , PlanReviewTest.tests
      , DispatchTest.tests
      , DispatchReviewTest.tests
      , ProfileParityTest.tests
      , ProfileParityReviewTest.tests
      , ProvisionalTest.tests
      , ProvisionalReviewTest.tests
      , SummaryTest.tests
      , SummaryReviewTest.tests
      , ProposalTest.tests
      , ProposalReviewTest.tests
      , AuthoritativeBasisTest.tests
      , PlanProfileTest.tests
      , StaleAuthorityTest.tests
      , ProfileFloorTest.tests
      , UsageEvidenceTest.tests
      , ProposalIntegrityTest.tests
      , PhaseGateTest.tests
      , GateDThreeUnitTest.tests
      , GateDScenariosTest.tests
      , GateDPagesTest.tests
      , UpdateTwoReviewTest.tests
      , CancelLivenessTest.tests
      , PhaseGateInvariantTest.tests
      , GateDRecoveryTest.tests
      , GateDBrowserTest.tests
      , BoundaryHoldTest.tests
      , R5AdmissionTest.tests
      , SupervisorAttestationTest.tests
      , UpdateThreeReviewTest.tests
      , PhaseGateInvariantTest.invariantGaps
      , PhaseGateWideTest.tests
      , PhaseSignoffTest.tests
      ]
