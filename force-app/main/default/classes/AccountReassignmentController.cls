/**
* @description       : Controller class for the Account Reassignment Tool reference implementation that validates input, starts the async reassignment flow, returns job progress and exposes the final workbook download.
* @author            : Usaama Shaikh
* @last modified by  : Usaama Shaikh
* @last modified on  : 23-04-2026
**/

public without sharing class AccountReassignmentController {

    //Returns active Salesforce users for the old-owner and new-owner dropdowns in the LWC.
    @AuraEnabled(cacheable=true)
    public static List<UserOption> getActiveUsers() {
        List<UserOption> options = new List<UserOption>();
        for (User usr : [
            SELECT Id, Name, Email, EmployeeNumber
            FROM User
            WHERE IsActive = true
            ORDER BY Name
            LIMIT 2000
        ]) {
            String descriptor = String.isBlank(usr.EmployeeNumber)
                ? usr.Email
                : usr.EmployeeNumber + ' | ' + usr.Email;
            options.add(new UserOption(usr.Id, usr.Name + ' (' + descriptor + ')'));
        }
        return options;
    }

    //Validates the uploaded CSV before the reassignment job is started from the UI.
    @AuraEnabled
    public static CsvValidationResult validateAccountCsv(String fileName, String csvBody) {
        return validateSelectionCsvInternal(fileName, csvBody);
    }

    //Validates the uploaded Account and User CSV before the account-specific reassignment job is started from the UI.
    @AuraEnabled
    public static CsvValidationResult validateAccountUserCsv(String fileName, String csvBody) {
        return validateAccountUserCsvInternal(fileName, csvBody);
    }

    //Starts the move-all flow by capturing job state and queueing the first batch stage.
    @AuraEnabled
    public static JobStartResult startMoveAll(Id oldOwnerId, Id newOwnerId) {
        validateUserInputs(oldOwnerId, newOwnerId, true);
        Map<Id, User> selectedUsers = getUsersById(new Set<Id>{ oldOwnerId, newOwnerId });

        Integer eligibleCount = [
            SELECT COUNT()
            FROM Account
            WHERE OwnerId = :oldOwnerId
        ];
        if (eligibleCount == 0) {
            throw new AuraHandledException('No accounts were found for the selected old owner.');
        }

        AccountReassignmentStore.JobState state = new AccountReassignmentStore.JobState();
        state.jobKey = createJobKey();
        state.mode = 'ALL';
        state.status = 'Queued';
        state.currentStage = AccountReassignmentBatch.STAGE_ACCOUNTS;
        state.completedStages = 0;
        state.totalStages = AccountReassignmentStore.STAGE_ORDER.size();
        state.oldOwnerId = oldOwnerId;
        state.newOwnerId = newOwnerId;
        state.oldOwnerName = selectedUsers.get(oldOwnerId).Name;
        state.newOwnerName = selectedUsers.get(newOwnerId).Name;
        state.submitterUserId = UserInfo.getUserId();
        state.startedOn = System.now();
        state.stageProcessedCounts = new Map<String, Integer>();
        state.stageSuccessCounts = new Map<String, Integer>();
        state.stageFailureCounts = new Map<String, Integer>();
        state.validationErrors = new List<String>();

        AccountReassignmentStore.saveState(state);
        Id batchJobId = Database.executeBatch(new AccountReassignmentBatch(state.jobKey, AccountReassignmentBatch.STAGE_ACCOUNTS), 100);
        state.currentAsyncJobId = batchJobId;
        state.status = 'Running';
        AccountReassignmentStore.saveState(state);

        return new JobStartResult(state.jobKey, 'Reassignment job submitted successfully.');
    }

    //Starts the selective reassignment flow using validated Account Ids from the uploaded CSV.
    @AuraEnabled
    public static JobStartResult startSelectiveMove(String fileName, String csvBody, Id newOwnerId) {
        validateUserInputs(null, newOwnerId, false);
        Map<Id, User> selectedUsers = getUsersById(new Set<Id>{ newOwnerId });

        CsvValidationResult validation = validateSelectionCsvInternal(fileName, csvBody);
        if (validation.invalidCount > 0) {
            throw new AuraHandledException('Please fix the invalid account rows in the CSV before starting the reassignment.');
        }
        if (validation.validAccountIds.isEmpty()) {
            throw new AuraHandledException('No valid accounts were found in the uploaded CSV.');
        }

        AccountReassignmentStore.JobState state = new AccountReassignmentStore.JobState();
        state.jobKey = createJobKey();
        state.mode = 'SELECTION';
        state.status = 'Queued';
        state.currentStage = AccountReassignmentBatch.STAGE_ACCOUNTS;
        state.completedStages = 0;
        state.totalStages = AccountReassignmentStore.STAGE_ORDER.size();
        state.newOwnerId = newOwnerId;
        state.newOwnerName = selectedUsers.get(newOwnerId).Name;
        state.submitterUserId = UserInfo.getUserId();
        state.startedOn = System.now();
        state.uploadFileName = fileName;
        state.requestedAccountIds = validation.validAccountIds;
        state.validSelectionCount = validation.validCount;
        state.validationErrors = validation.invalidMessages;
        state.stageProcessedCounts = new Map<String, Integer>();
        state.stageSuccessCounts = new Map<String, Integer>();
        state.stageFailureCounts = new Map<String, Integer>();

        AccountReassignmentStore.saveState(state);
        Id batchJobId = Database.executeBatch(new AccountReassignmentBatch(state.jobKey, AccountReassignmentBatch.STAGE_ACCOUNTS), 100);
        state.currentAsyncJobId = batchJobId;
        state.status = 'Running';
        AccountReassignmentStore.saveState(state);

        return new JobStartResult(state.jobKey, 'Reassignment job submitted successfully.');
    }

    //Starts the account-specific selective reassignment flow using validated Account Id and User Id pairs from the uploaded CSV.
    @AuraEnabled
    public static JobStartResult startAccountUserMove(String fileName, String csvBody) {
        CsvValidationResult validation = validateAccountUserCsvInternal(fileName, csvBody);
        if (validation.invalidCount > 0) {
            throw new AuraHandledException('Please fix the invalid account or user rows in the CSV before starting the reassignment.');
        }
        if (validation.validAccountIds.isEmpty()) {
            throw new AuraHandledException('No valid account and user assignments were found in the uploaded CSV.');
        }

        AccountReassignmentStore.JobState state = new AccountReassignmentStore.JobState();
        state.jobKey = createJobKey();
        state.mode = 'ACCOUNT_USER_SELECTION';
        state.status = 'Queued';
        state.currentStage = AccountReassignmentBatch.STAGE_ACCOUNTS;
        state.completedStages = 0;
        state.totalStages = AccountReassignmentStore.STAGE_ORDER.size();
        state.submitterUserId = UserInfo.getUserId();
        state.startedOn = System.now();
        state.uploadFileName = fileName;
        state.requestedAccountIds = validation.validAccountIds;
        state.validSelectionCount = validation.validCount;
        state.validationErrors = validation.invalidMessages;
        state.requestedOwnerByAccountId = validation.validOwnerByAccountId;
        state.stageProcessedCounts = new Map<String, Integer>();
        state.stageSuccessCounts = new Map<String, Integer>();
        state.stageFailureCounts = new Map<String, Integer>();

        AccountReassignmentStore.saveState(state);
        Id batchJobId = Database.executeBatch(new AccountReassignmentBatch(state.jobKey, AccountReassignmentBatch.STAGE_ACCOUNTS), 100);
        state.currentAsyncJobId = batchJobId;
        state.status = 'Running';
        AccountReassignmentStore.saveState(state);

        return new JobStartResult(state.jobKey, 'Reassignment job submitted successfully.');
    }

    //Returns a lightweight job snapshot that the LWC polls to render stage progress and percent complete.
    @AuraEnabled(cacheable=false)
    public static JobStatusResponse getJobStatus(String jobKey) {
        AccountReassignmentStore.JobState state = AccountReassignmentStore.loadState(jobKey);
        if (state == null) {
            throw new AuraHandledException('The reassignment job could not be found.');
        }

        JobStatusResponse response = new JobStatusResponse();
        response.jobKey = state.jobKey;
        response.status = state.status;
        response.currentStage = state.currentStage;
        response.currentStageLabel = AccountReassignmentStore.getStageLabel(state.currentStage);
        response.completedStages = state.completedStages;
        response.totalStages = state.totalStages;
        response.message = state.lastError;
        response.resultVersionId = state.resultVersionId;
        response.resultFileName = state.resultFileName;
        response.impactedAccountCount = state.impactedAccountIds == null ? 0 : state.impactedAccountIds.size();
        response.stageProcessedCounts = state.stageProcessedCounts;
        response.stageSuccessCounts = state.stageSuccessCounts;
        response.stageFailureCounts = state.stageFailureCounts;
        response.validationErrors = state.validationErrors;

        Decimal completed = Decimal.valueOf(state.completedStages);
        Decimal total = Decimal.valueOf(Math.max(1, state.totalStages));
        Decimal stageProgress = 0;

        if (state.status == 'Running' && !String.isBlank(state.currentAsyncJobId)) {
            List<AsyncApexJob> asyncJobs = [
                SELECT Id, Status, JobItemsProcessed, TotalJobItems, NumberOfErrors
                FROM AsyncApexJob
                WHERE Id = :state.currentAsyncJobId
                LIMIT 1
            ];
            if (!asyncJobs.isEmpty()) {
                AsyncApexJob asyncJob = asyncJobs[0];
                if (asyncJob.TotalJobItems > 0) {
                    stageProgress = Decimal.valueOf(asyncJob.JobItemsProcessed) / Decimal.valueOf(asyncJob.TotalJobItems);
                }
                if (asyncJob.Status == 'Failed' && String.isBlank(response.message)) {
                    response.message = 'The batch job reported a failure. Please review the generated workbook for details.';
                }
            }
        } else if (state.status == 'Completed') {
            completed = total;
        }

        response.percentComplete = ((completed + stageProgress) / total) * 100;
        if (response.percentComplete > 100) {
            response.percentComplete = 100;
        }
        return response;
    }

    //Returns the generated ContentVersion reference once the reassignment workbook is ready for download.
    @AuraEnabled(cacheable=false)
    public static ResultDownloadResponse getResultDownload(String jobKey) {
        AccountReassignmentStore.JobState state = AccountReassignmentStore.loadState(jobKey);
        if (state == null || String.isBlank(state.resultVersionId)) {
            throw new AuraHandledException('The result workbook is not ready yet.');
        }

        ResultDownloadResponse response = new ResultDownloadResponse();
        response.versionId = state.resultVersionId;
        response.fileName = state.resultFileName;
        return response;
    }

    //Performs common input validation for both move-all and selective move entry points.
    private static void validateUserInputs(Id oldOwnerId, Id newOwnerId, Boolean isMoveAll) {
        if (newOwnerId == null) {
            throw new AuraHandledException('Please select a new Salesforce user.');
        }
        if (isMoveAll && oldOwnerId == null) {
            throw new AuraHandledException('Please select the old Salesforce user.');
        }
        if (isMoveAll && oldOwnerId == newOwnerId) {
            throw new AuraHandledException('Old Salesforce user and new Salesforce user cannot be the same.');
        }

        Set<Id> userIds = new Set<Id>{ newOwnerId };
        if (oldOwnerId != null) {
            userIds.add(oldOwnerId);
        }

        Map<Id, User> users = getUsersById(userIds);
        for (Id userId : userIds) {
            if (!users.containsKey(userId) || !users.get(userId).IsActive) {
                throw new AuraHandledException('Please select active Salesforce users for the reassignment.');
            }
        }
    }

    //Loads active-check and display-name details for the selected Salesforce users.
    private static Map<Id, User> getUsersById(Set<Id> userIds) {
        return userIds == null || userIds.isEmpty()
            ? new Map<Id, User>()
            : new Map<Id, User>([
                SELECT Id, Name, IsActive
                FROM User
                WHERE Id IN :userIds
            ]);
    }

    //Validates CSV Account Ids and confirms that each uploaded Account exists in Salesforce.
    private static CsvValidationResult validateSelectionCsvInternal(String fileName, String csvBody) {
        CsvValidationResult result = new CsvValidationResult();
        result.fileName = fileName;
        result.invalidMessages = new List<String>();
        result.validAccountIds = new List<Id>();
        result.validOwnerByAccountId = new Map<String, String>();

        List<String> tokens = extractAccountTokens(csvBody);
        result.totalRows = tokens.size();

        Set<Id> candidateAccountIds = new Set<Id>();
        Integer rowNumber = 1;
        for (String token : tokens) {
            if (!looksLikeAccountId(token)) {
                result.invalidMessages.add('Row ' + rowNumber + ': "' + token + '" is not a valid Salesforce Account Id.');
            } else {
                candidateAccountIds.add((Id) token);
            }
            rowNumber++;
        }

        Map<Id, Account> accountMap = candidateAccountIds.isEmpty()
            ? new Map<Id, Account>()
            : new Map<Id, Account>([
                SELECT Id, Name
                FROM Account
                WHERE Id IN :candidateAccountIds
            ]);

        Set<Id> validIds = new Set<Id>();
        rowNumber = 1;
        for (String token : tokens) {
            if (!looksLikeAccountId(token)) {
                rowNumber++;
                continue;
            }

            Id accountId = (Id) token;
            if (!accountMap.containsKey(accountId)) {
                result.invalidMessages.add('Row ' + rowNumber + ': Account ' + token + ' was not found.');
                rowNumber++;
                continue;
            }

            validIds.add(accountMap.get(accountId).Id);
            rowNumber++;
        }

        result.validAccountIds.addAll(validIds);
        result.validCount = result.validAccountIds.size();
        result.invalidCount = result.invalidMessages.size();
        result.message = result.invalidCount == 0
            ? 'CSV validated successfully.'
            : 'CSV validation found ' + result.invalidCount + ' invalid row(s).';
        return result;
    }

    //Validates CSV Account Id and User Id pairs and confirms that both uploaded records exist and can be used.
    private static CsvValidationResult validateAccountUserCsvInternal(String fileName, String csvBody) {
        CsvValidationResult result = new CsvValidationResult();
        result.fileName = fileName;
        result.invalidMessages = new List<String>();
        result.validAccountIds = new List<Id>();
        result.validOwnerByAccountId = new Map<String, String>();

        List<CsvAssignmentRow> rows = extractAccountUserRows(csvBody);
        result.totalRows = rows.size();

        Set<Id> accountIds = new Set<Id>();
        Set<Id> userIds = new Set<Id>();

        for (CsvAssignmentRow row : rows) {
            if (!looksLikeAccountId(row.accountToken)) {
                result.invalidMessages.add('Row ' + row.rowNumber + ': "' + row.accountToken + '" is not a valid Salesforce Account Id.');
                continue;
            }
            if (!looksLikeUserId(row.userToken)) {
                result.invalidMessages.add('Row ' + row.rowNumber + ': "' + row.userToken + '" is not a valid Salesforce User Id.');
                continue;
            }

            accountIds.add((Id) row.accountToken);
            userIds.add((Id) row.userToken);
        }

        Map<Id, Account> accountMap = accountIds.isEmpty()
            ? new Map<Id, Account>()
            : new Map<Id, Account>([
                SELECT Id, Name
                FROM Account
                WHERE Id IN :accountIds
            ]);
        Map<Id, User> userMap = getUsersById(userIds);

        Set<Id> validIds = new Set<Id>();
        Map<String, String> validOwnerByAccountId = new Map<String, String>();

        for (CsvAssignmentRow row : rows) {
            if (!looksLikeAccountId(row.accountToken) || !looksLikeUserId(row.userToken)) {
                continue;
            }

            Id accountId = (Id) row.accountToken;
            Id userId = (Id) row.userToken;

            if (!accountMap.containsKey(accountId)) {
                result.invalidMessages.add('Row ' + row.rowNumber + ': Account ' + row.accountToken + ' was not found.');
                continue;
            }
            if (!userMap.containsKey(userId) || !userMap.get(userId).IsActive) {
                result.invalidMessages.add('Row ' + row.rowNumber + ': User ' + row.userToken + ' was not found or is not active.');
                continue;
            }

            String existingUserId = validOwnerByAccountId.get(String.valueOf(accountId));
            if (!String.isBlank(existingUserId) && existingUserId != String.valueOf(userId)) {
                result.invalidMessages.add(
                    'Row ' + row.rowNumber + ': ' + accountMap.get(accountId).Name +
                    ' is assigned to multiple target users in the CSV. Keep only one User Id per Account Id.'
                );
                continue;
            }

            validIds.add(accountId);
            validOwnerByAccountId.put(String.valueOf(accountId), String.valueOf(userId));
        }

        result.validAccountIds.addAll(validIds);
        result.validOwnerByAccountId.putAll(validOwnerByAccountId);
        result.validCount = result.validAccountIds.size();
        result.invalidCount = result.invalidMessages.size();
        result.message = result.invalidCount == 0
            ? 'CSV validated successfully.'
            : 'CSV validation found ' + result.invalidCount + ' invalid row(s).';
        return result;
    }

    //Extracts the first-column values from the uploaded CSV and skips a user-friendly header row when present.
    private static List<String> extractAccountTokens(String csvBody) {
        List<String> tokens = new List<String>();
        if (String.isBlank(csvBody)) {
            return tokens;
        }

        Boolean headerSkipped = false;
        for (String rawLine : csvBody.replace('\r', '').split('\n')) {
            if (String.isBlank(rawLine)) {
                continue;
            }

            List<String> columns = rawLine.split(',');
            if (columns.isEmpty()) {
                continue;
            }

            String token = normalizeCsvValue(columns[0]);
            if (String.isBlank(token)) {
                continue;
            }

            if (!headerSkipped && token.toLowerCase().contains('account')) {
                headerSkipped = true;
                continue;
            }

            tokens.add(token);
            headerSkipped = true;
        }
        return tokens;
    }

    //Extracts Account Id and User Id pairs from the uploaded CSV and skips a user-friendly header row when present.
    private static List<CsvAssignmentRow> extractAccountUserRows(String csvBody) {
        List<CsvAssignmentRow> rows = new List<CsvAssignmentRow>();
        if (String.isBlank(csvBody)) {
            return rows;
        }

        Integer rowNumber = 0;
        for (String rawLine : csvBody.replace('\r', '').split('\n')) {
            if (String.isBlank(rawLine)) {
                continue;
            }

            rowNumber++;
            List<String> columns = rawLine.split(',');
            if (columns.isEmpty()) {
                continue;
            }

            String accountToken = normalizeCsvValue(columns[0]);
            String userToken = columns.size() > 1 ? normalizeCsvValue(columns[1]) : null;
            if (String.isBlank(accountToken) && String.isBlank(userToken)) {
                continue;
            }

            if (rowNumber == 1 && isAccountUserHeaderRow(accountToken, userToken)) {
                continue;
            }

            rows.add(new CsvAssignmentRow(rowNumber, accountToken, userToken));
        }
        return rows;
    }

    //Identifies a friendly CSV header row for Account Id and User Id uploads.
    private static Boolean isAccountUserHeaderRow(String accountToken, String userToken) {
        String accountValue = String.isBlank(accountToken) ? '' : accountToken.toLowerCase();
        String userValue = String.isBlank(userToken) ? '' : userToken.toLowerCase();
        return accountValue.contains('account') && (userValue.contains('user') || userValue.contains('owner'));
    }

    //Normalizes an individual CSV cell by trimming whitespace and stripping wrapping quotes.
    private static String normalizeCsvValue(String value) {
        if (String.isBlank(value)) {
            return null;
        }
        String normalized = value.trim();
        if (normalized.startsWith('"') && normalized.endsWith('"') && normalized.length() > 1) {
            normalized = normalized.substring(1, normalized.length() - 1);
        }
        return normalized.trim();
    }

    //Performs a lightweight Account Id format check before querying Salesforce.
    private static Boolean looksLikeAccountId(String value) {
        if (String.isBlank(value)) {
            return false;
        }
        String trimmed = value.trim();
        return (trimmed.length() == 15 || trimmed.length() == 18) && trimmed.startsWith('001');
    }

    //Performs a lightweight User Id format check before querying Salesforce.
    private static Boolean looksLikeUserId(String value) {
        if (String.isBlank(value)) {
            return false;
        }
        String trimmed = value.trim();
        return (trimmed.length() == 15 || trimmed.length() == 18) && trimmed.startsWith('005');
    }

    //Creates a compact unique key used to store job state and result artifacts.
    private static String createJobKey() {
        String seed = UserInfo.getUserId() + ':' + String.valueOf(System.now().getTime());
        return EncodingUtil.convertToHex(Crypto.generateDigest('MD5', Blob.valueOf(seed)));
    }

    public class UserOption {
        @AuraEnabled public String value;
        @AuraEnabled public String label;

        public UserOption(String value, String label) {
            this.value = value;
            this.label = label;
        }
    }

    public class CsvValidationResult {
        @AuraEnabled public String fileName;
        @AuraEnabled public Integer totalRows;
        @AuraEnabled public Integer validCount;
        @AuraEnabled public Integer invalidCount;
        @AuraEnabled public String message;
        @AuraEnabled public List<String> invalidMessages;
        @AuraEnabled public List<Id> validAccountIds;
        public Map<String, String> validOwnerByAccountId;
    }

    public class JobStartResult {
        @AuraEnabled public String jobKey;
        @AuraEnabled public String message;

        public JobStartResult(String jobKey, String message) {
            this.jobKey = jobKey;
            this.message = message;
        }
    }

    public class JobStatusResponse {
        @AuraEnabled public String jobKey;
        @AuraEnabled public String status;
        @AuraEnabled public String currentStage;
        @AuraEnabled public String currentStageLabel;
        @AuraEnabled public Decimal percentComplete;
        @AuraEnabled public Integer completedStages;
        @AuraEnabled public Integer totalStages;
        @AuraEnabled public String message;
        @AuraEnabled public String resultVersionId;
        @AuraEnabled public String resultFileName;
        @AuraEnabled public Integer impactedAccountCount;
        @AuraEnabled public Map<String, Integer> stageProcessedCounts;
        @AuraEnabled public Map<String, Integer> stageSuccessCounts;
        @AuraEnabled public Map<String, Integer> stageFailureCounts;
        @AuraEnabled public List<String> validationErrors;
    }

    public class ResultDownloadResponse {
        @AuraEnabled public String versionId;
        @AuraEnabled public String fileName;
    }

    public class CsvAssignmentRow {
        public Integer rowNumber;
        public String accountToken;
        public String userToken;

        public CsvAssignmentRow(Integer rowNumber, String accountToken, String userToken) {
            this.rowNumber = rowNumber;
            this.accountToken = accountToken;
            this.userToken = userToken;
        }
    }
}
