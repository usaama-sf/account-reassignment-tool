import { LightningElement } from "lwc";
import { ShowToastEvent } from "lightning/platformShowToastEvent";
import validateAccountUserCsv from "@salesforce/apex/AccountReassignmentController.validateAccountUserCsv";
import startMoveAll from "@salesforce/apex/AccountReassignmentController.startMoveAll";
import startAccountUserMove from "@salesforce/apex/AccountReassignmentController.startAccountUserMove";
import getJobStatus from "@salesforce/apex/AccountReassignmentController.getJobStatus";
import getResultDownload from "@salesforce/apex/AccountReassignmentController.getResultDownload";

const STAGES = [
  { key: "ACCOUNTS", label: "Accounts" },
  { key: "OPPORTUNITIES", label: "Opportunities" },
  { key: "CONTACTS", label: "Contacts" },
  { key: "ACTIVITIES", label: "Activities" },
  { key: "NOTES", label: "Notes" },
  { key: "ACCOUNT_TEAMS", label: "Account Team Members" },
  { key: "OPPORTUNITY_TEAMS", label: "Opportunity Team Members" },
];

export default class AccountReassignmentTool extends LightningElement {
  modeOptions = [
    {
      label: "Move all eligible accounts from one Salesforce user to another",
      value: "ALL",
    },
    {
      label: "Move selected accounts from a CSV file with Account Id and User Id pairs",
      value: "ACCOUNT_USER_SELECTION",
    },
  ];

  selectedMode = "ALL";
  isWorking = false;

  oldOwnerId;
  newOwnerId;
  fileName;
  fileContents;
  validationResult;

  userFilter = {
    criteria: [
      {
        fieldPath: "IsActive",
        operator: "eq",
        value: true,
      },
    ],
  };

  jobKey;
  jobStatus = {
    status: "Queued",
    currentStage: "ACCOUNTS",
    currentStageLabel: "Accounts",
    completedStages: 0,
    totalStages: STAGES.length,
    percentComplete: 0,
    impactedAccountCount: 0,
    stageProcessedCounts: {},
    stageSuccessCounts: {},
    stageFailureCounts: {},
  };

  pollHandle;

  /**
   * Clears the polling timer when the component is removed from the page.
   */
  disconnectedCallback() {
    this.stopPolling();
  }

  get isMoveAll() {
    return this.selectedMode === "ALL";
  }

  get isAccountUserSelection() {
    return this.selectedMode === "ACCOUNT_USER_SELECTION";
  }

  get isValidateDisabled() {
    return this.isWorking || !this.fileContents;
  }

  get isStartDisabled() {
    if (this.isWorking || this.isJobRunning) {
      return true;
    }

    if (this.isMoveAll) {
      return !this.oldOwnerId || !this.newOwnerId;
    }

    return !this.fileContents || !this.validationResult || this.validationResult.invalidCount > 0;
  }

  get hasValidationIssues() {
    return this.validationResult && this.validationResult.invalidCount > 0;
  }

  get validationClass() {
    return `validation-panel ${this.hasValidationIssues ? "validation-error" : "validation-success"}`;
  }

  get progressValue() {
    return this.jobStatus && this.jobStatus.percentComplete
      ? this.jobStatus.percentComplete
      : 0;
  }

  get progressText() {
    const percent = Math.round(this.progressValue || 0);
    return `${percent}% complete`;
  }

  get currentStageLabel() {
    return this.jobStatus && this.jobStatus.currentStageLabel
      ? this.jobStatus.currentStageLabel
      : "Waiting";
  }

  get jobStatusLabel() {
    return this.jobStatus && this.jobStatus.status
      ? this.jobStatus.status
      : "Queued";
  }

  get canDownloadResult() {
    return (
      this.jobStatus &&
      this.jobStatus.status === "Completed" &&
      this.jobStatus.resultVersionId
    );
  }

  get isJobRunning() {
    return (
      this.jobKey &&
      this.jobStatus &&
      (this.jobStatus.status === "Running" ||
        this.jobStatus.status === "Queued")
    );
  }

  get hasImpactedAccountCount() {
    return this.jobStatus && this.jobStatus.impactedAccountCount;
  }

  get hasJobMessage() {
    return this.jobStatus && this.jobStatus.message;
  }

  get stageItems() {
    const currentStage = this.jobStatus ? this.jobStatus.currentStage : null;
    const processedCounts =
      this.jobStatus && this.jobStatus.stageProcessedCounts
        ? this.jobStatus.stageProcessedCounts
        : {};
    const successCounts =
      this.jobStatus && this.jobStatus.stageSuccessCounts
        ? this.jobStatus.stageSuccessCounts
        : {};
    const failureCounts =
      this.jobStatus && this.jobStatus.stageFailureCounts
        ? this.jobStatus.stageFailureCounts
        : {};
    const currentIndex = STAGES.findIndex(
      (stage) => stage.key === currentStage,
    );

    return STAGES.map((stage, index) => {
      const processed = processedCounts[stage.key] || 0;
      const success = successCounts[stage.key] || 0;
      const failure = failureCounts[stage.key] || 0;

      let className = "stage-item";
      if (
        (this.jobStatus && this.jobStatus.status === "Completed") ||
        index < currentIndex
      ) {
        className += " completed";
      } else if (
        index === currentIndex &&
        this.jobStatus &&
        this.jobStatus.status === "Running"
      ) {
        className += " current";
      }

      return {
        key: stage.key,
        label: stage.label,
        processed,
        success,
        failure,
        className,
      };
    });
  }

  /**
   * Resets transient UI state when the user switches between move-all and selective mode.
   */
  handleModeChange(event) {
    this.selectedMode = event.detail.value;
    this.jobKey = null;
    this.jobStatus = {
      status: "Queued",
      currentStage: "ACCOUNTS",
      currentStageLabel: "Accounts",
      completedStages: 0,
      totalStages: STAGES.length,
      percentComplete: 0,
      impactedAccountCount: 0,
      stageProcessedCounts: {},
      stageSuccessCounts: {},
      stageFailureCounts: {},
    };
    this.validationResult = null;
    this.fileName = null;
    this.fileContents = null;
    this.oldOwnerId = null;
    this.newOwnerId = null;
    this.stopPolling();
  }

  /**
   * Captures the selected old owner from the record picker.
   */
  handleOldOwnerChange(event) {
    this.oldOwnerId = event.detail.recordId || null;
  }

  /**
   * Captures the selected new owner from the record picker.
   */
  handleNewOwnerChange(event) {
    this.newOwnerId = event.detail.recordId || null;
  }

  /**
   * Reads the uploaded CSV file into browser memory so it can be validated and sent to Apex.
   */
  handleFileChange(event) {
    const files = event.target.files;
    const file = files && files.length ? files[0] : null;
    this.validationResult = null;
    this.fileName = null;
    this.fileContents = null;

    if (!file) {
      return;
    }

    this.fileName = file.name;
    const reader = new FileReader();
    reader.onload = () => {
      this.fileContents = reader.result;
      this.showToast(`${file.name} uploaded successfully.`, "success");
    };
    reader.onerror = () => {
      this.showToast("The CSV file could not be read.", "error");
    };
    reader.readAsText(file);
  }

  /**
   * Calls Apex validation before the reassignment job starts so users can fix input issues early.
   */
  async handleValidate() {
    this.isWorking = true;
    try {
      this.validationResult = await validateAccountUserCsv({
        fileName: this.fileName,
        csvBody: this.fileContents,
      });
      this.showToast(
        this.validationResult.message,
        this.validationResult.invalidCount > 0 ? "warning" : "success",
      );
    } catch (error) {
      this.showToast(this.normalizeError(error), "error");
    } finally {
      this.isWorking = false;
    }
  }

  /**
   * Starts the correct Apex entry point based on the selected reassignment mode.
   */
  async handleStart() {
    this.isWorking = true;
    try {
      let response;
      if (this.isMoveAll) {
        response = await startMoveAll({
          oldOwnerId: this.oldOwnerId,
          newOwnerId: this.newOwnerId,
        });
      } else {
        response = await startAccountUserMove({
          fileName: this.fileName,
          csvBody: this.fileContents,
        });
      }

      this.jobKey = response.jobKey;
      this.showToast(response.message, "success");
      await this.refreshStatus();
      this.startPolling();
    } catch (error) {
      this.showToast(this.normalizeError(error), "error");
    } finally {
      this.isWorking = false;
    }
  }

  /**
   * Refreshes the job snapshot from Apex and stops polling once the async flow has finished.
   */
  async refreshStatus() {
    if (!this.jobKey) {
      return;
    }

    this.jobStatus = await getJobStatus({ jobKey: this.jobKey });
    if (
      this.jobStatus.status === "Completed" ||
      this.jobStatus.status === "Failed"
    ) {
      this.stopPolling();
    }
  }

  /**
   * Starts a lightweight polling loop so the progress bar stays in sync with the server-side batch chain.
   */
  startPolling() {
    this.stopPolling();
    this.pollHandle = window.setInterval(async () => {
      try {
        await this.refreshStatus();
      } catch (error) {
        this.stopPolling();
        this.showToast(this.normalizeError(error), "error");
      }
    }, 3000);
  }

  /**
   * Clears the browser polling timer if one is currently running.
   */
  stopPolling() {
    if (this.pollHandle) {
      window.clearInterval(this.pollHandle);
      this.pollHandle = null;
    }
  }

  /**
   * Opens the generated workbook by using the ContentVersion id returned from Apex.
   */
  async handleDownload() {
    try {
      const download = await getResultDownload({ jobKey: this.jobKey });
      window.open(
        `/sfc/servlet.shepherd/version/download/${download.versionId}`,
        "_blank",
      );
    } catch (error) {
      this.showToast(this.normalizeError(error), "error");
    }
  }

  /**
   * Normalizes different Apex and browser error shapes into one toast-friendly message string.
   */
  normalizeError(error) {
    if (error && error.body && error.body.message) {
      return error.body.message;
    }
    if (error && error.message) {
      return error.message;
    }
    return "An unexpected error occurred.";
  }

  /**
   * Displays a toast message for success, warning, or error feedback in the UI.
   */
  showToast(message, variant) {
    this.dispatchEvent(
      new ShowToastEvent({
        title: variant === "error" ? "Error" : "Account Reassignment",
        message,
        variant,
      }),
    );
  }
}

