/**
* @description       : Utility class that persists Account Reassignment Tool job state, stores stage result chunks, and builds the final downloadable workbook.
* @test class		 : AccountReassignmentStoreTest
* @author            : Usaama Shaikh
* @last modified by  : Usaama Shaikh
* @last modified on  : 23-04-2026
**/

public without sharing class AccountReassignmentStore {
    public static final List<String> STAGE_ORDER = new List<String>{
        'ACCOUNTS',
        'OPPORTUNITIES',
        'CONTACTS',
        'ACTIVITIES',
        'NOTES',
        'ACCOUNT_TEAMS',
        'OPPORTUNITY_TEAMS'
    };

    private static final Map<String, String> STAGE_LABELS = new Map<String, String>{
        'ACCOUNTS' => 'Accounts',
        'OPPORTUNITIES' => 'Opportunities',
        'CONTACTS' => 'Contacts',
        'ACTIVITIES' => 'Activities',
        'NOTES' => 'Notes',
        'ACCOUNT_TEAMS' => 'Account Team Members',
        'OPPORTUNITY_TEAMS' => 'Opportunity Team Members'
    };

    //Saves the latest job-state snapshot as JSON so the UI and later stages can reload progress.
    public static void saveState(JobState state) {
        insert new ContentVersion(
            Title = getStatusTitle(state.jobKey),
            PathOnClient = getStatusTitle(state.jobKey) + '.json',
            VersionData = Blob.valueOf(JSON.serialize(state))
        );
    }

    //Loads the most recent saved state for a reassignment job.
    public static JobState loadState(String jobKey) {
        String statusTitle = getStatusTitle(jobKey);
        List<ContentVersion> versions = [
            SELECT Id, VersionData
            FROM ContentVersion
            WHERE Title = :statusTitle
            ORDER BY CreatedDate DESC
            LIMIT 1
        ];
        if (versions.isEmpty()) {
            return null;
        }
        return (JobState) JSON.deserialize(versions[0].VersionData.toString(), JobState.class);
    }

    //Persists one chunk of row-level stage results for later workbook assembly.
    public static void saveResultChunk(String jobKey, String stageKey, Integer chunkNumber, List<ResultRow> rows) {
        if (rows == null || rows.isEmpty()) {
            return;
        }

        insert new ContentVersion(
            Title = getResultChunkTitle(jobKey, stageKey, chunkNumber),
            PathOnClient = getResultChunkTitle(jobKey, stageKey, chunkNumber) + '.json',
            VersionData = Blob.valueOf(JSON.serialize(rows))
        );
    }

    //Marks a persisted job as failed and stores the surfaced exception message.
    public static void markFailed(String jobKey, Exception ex) {
        JobState state = loadState(jobKey);
        if (state == null) {
            return;
        }
        state.status = 'Failed';
        state.lastError = ex == null ? 'Unexpected error.' : ex.getMessage();
        state.finishedOn = System.now();
        saveState(state);
    }

    //Returns the user-friendly label for a technical stage key.
    public static String getStageLabel(String stageKey) {
        return STAGE_LABELS.containsKey(stageKey) ? STAGE_LABELS.get(stageKey) : stageKey;
    }

    //Returns the ordered position of a stage in the overall reassignment pipeline.
    public static Integer getStageIndex(String stageKey) {
        return STAGE_ORDER.indexOf(stageKey);
    }

    //Builds and saves the final Excel-friendly workbook after all stage results have been persisted.
    public static Id buildWorkbookAndSave(String jobKey) {
        JobState state = loadState(jobKey);
        String workbook = buildWorkbookBody(state, loadAllResultRows(jobKey));
        String fileName = buildWorkbookFileName(state);
        Blob workbookBlob = Blob.valueOf(workbook);

        ContentVersion workbookVersion = new ContentVersion(
            Title = getWorkbookTitle(jobKey),
            PathOnClient = fileName,
            VersionData = workbookBlob
        );
        insert workbookVersion;

        state.resultVersionId = workbookVersion.Id;
        state.resultFileName = fileName;
        state.status = 'Completed';
        state.currentAsyncJobId = null;
        state.finishedOn = System.now();
        sendWorkbookEmail(state, fileName, workbookBlob);
        saveState(state);

        return workbookVersion.Id;
    }

    //Loads every saved result chunk for a job and merges them into one in-memory collection.
    private static List<ResultRow> loadAllResultRows(String jobKey) {
        List<ResultRow> rows = new List<ResultRow>();
        String titlePrefix = getResultPrefix(jobKey) + '%';
        for (ContentVersion versionRow : [
            SELECT Id, Title, VersionData
            FROM ContentVersion
            WHERE Title LIKE :titlePrefix
            ORDER BY Title
        ]) {
            rows.addAll(deserializeRows(versionRow.VersionData.toString()));
        }
        return rows;
    }

    //Rehydrates JSON chunk data into strongly shaped ResultRow objects.
    private static List<ResultRow> deserializeRows(String jsonText) {
        List<ResultRow> rows = new List<ResultRow>();
        if (String.isBlank(jsonText)) {
            return rows;
        }

        List<Object> rawRows = (List<Object>) JSON.deserializeUntyped(jsonText);
        for (Object rawRow : rawRows) {
            Map<String, Object> rawMap = (Map<String, Object>) rawRow;
            ResultRow row = new ResultRow();
            row.stageKey = (String) rawMap.get('stageKey');
            row.status = (String) rawMap.get('status');
            row.recordId = (String) rawMap.get('recordId');
            row.recordName = (String) rawMap.get('recordName');
            row.accountId = (String) rawMap.get('accountId');
            row.accountName = (String) rawMap.get('accountName');
            row.message = (String) rawMap.get('message');
            rows.add(row);
        }
        return rows;
    }

    //Builds the HTML workbook body that Salesforce can download as an Excel-readable file.
    private static String buildWorkbookBody(JobState state, List<ResultRow> rows) {
        Map<String, List<ResultRow>> rowsByStage = new Map<String, List<ResultRow>>();
        for (String stageKey : STAGE_ORDER) {
            rowsByStage.put(stageKey, new List<ResultRow>());
        }
        for (ResultRow row : rows) {
            if (row.status == 'Skipped') {
                continue;
            }
            if (!rowsByStage.containsKey(row.stageKey)) {
                rowsByStage.put(row.stageKey, new List<ResultRow>());
            }
            rowsByStage.get(row.stageKey).add(row);
        }

        String builder = '';
        builder += '<?xml version="1.0"?>';
        builder += '<?mso-application progid="Excel.Sheet"?>';
        builder += '<Workbook xmlns="urn:schemas-microsoft-com:office:spreadsheet"';
        builder += ' xmlns:o="urn:schemas-microsoft-com:office:office"';
        builder += ' xmlns:x="urn:schemas-microsoft-com:office:excel"';
        builder += ' xmlns:ss="urn:schemas-microsoft-com:office:spreadsheet"';
        builder += ' xmlns:html="http://www.w3.org/TR/REC-html40">';
        builder += buildWorkbookStyles();
        builder += buildSummaryWorksheet(state);
        if (state.validationErrors != null && !state.validationErrors.isEmpty()) {
            builder += buildValidationWorksheet(state.validationErrors);
        }
        for (String stageKey : STAGE_ORDER) {
            builder += buildStageWorksheet(getStageLabel(stageKey), rowsByStage.get(stageKey));
        }
        builder += '</Workbook>';
        return builder;
    }

    //Builds the shared spreadsheet styles used by the Excel XML workbook.
    private static String buildWorkbookStyles() {
        String styles = '';
        styles += '<Styles>';
        styles += '<Style ss:ID="Header">';
        styles += '<Font ss:Bold="1" ss:Color="#FFFFFF"/>';
        styles += '<Interior ss:Color="#16325C" ss:Pattern="Solid"/>';
        styles += '<Alignment ss:Horizontal="Center" ss:Vertical="Center"/>';
        styles += '</Style>';
        styles += '<Style ss:ID="SubHeader">';
        styles += '<Font ss:Bold="1"/>';
        styles += '<Interior ss:Color="#DCE6F1" ss:Pattern="Solid"/>';
        styles += '</Style>';
        styles += '<Style ss:ID="Cell">';
        styles += '<Alignment ss:Vertical="Top" ss:WrapText="1"/>';
        styles += '</Style>';
        styles += '</Styles>';
        return styles;
    }

    //Builds the summary worksheet that shows high-level job details and per-stage totals.
    private static String buildSummaryWorksheet(JobState state) {
        String sheet = '';
        sheet += '<Worksheet ss:Name="Summary"><Table>';
        sheet += buildColumnDefinitions(new List<Integer>{180, 240});
        sheet += buildRow(
            new List<String>{'Item', 'Value'},
            'Header'
        );
        sheet += buildRow(new List<String>{'Status', String.valueOf(state.status)}, 'Cell');
        sheet += buildRow(new List<String>{'Mode', String.valueOf(state.mode)}, 'Cell');
        sheet += buildRow(
            new List<String>{'Impacted Accounts', String.valueOf(state.impactedAccountIds == null ? 0 : state.impactedAccountIds.size())},
            'Cell'
        );
        sheet += buildRow(new List<String>{'Started', String.valueOf(state.startedOn)}, 'Cell');
        sheet += buildRow(new List<String>{'Finished', String.valueOf(state.finishedOn)}, 'Cell');
        sheet += buildBlankRow();
        sheet += buildRow(new List<String>{'Stage', 'Success', 'Failure'}, 'Header');
        for (String stageKey : STAGE_ORDER) {
            sheet += buildRow(
                new List<String>{
                    getStageLabel(stageKey),
                    String.valueOf(getCount(state.stageSuccessCounts, stageKey)),
                    String.valueOf(getCount(state.stageFailureCounts, stageKey))
                },
                'Cell'
            );
        }
        sheet += '</Table></Worksheet>';
        return sheet;
    }

    //Builds a worksheet that lists validation messages captured before async processing started.
    private static String buildValidationWorksheet(List<String> validationErrors) {
        String sheet = '';
        sheet += '<Worksheet ss:Name="Validation"><Table>';
        sheet += buildColumnDefinitions(new List<Integer>{520});
        sheet += buildRow(new List<String>{'Validation Message'}, 'Header');
        for (String validationMessage : validationErrors) {
            sheet += buildRow(new List<String>{validationMessage}, 'Cell');
        }
        sheet += '</Table></Worksheet>';
        return sheet;
    }

    //Builds one worksheet per business stage so the report opens with separate tabs for Accounts, Contacts, Opportunities, and related objects.
    private static String buildStageWorksheet(String stageLabel, List<ResultRow> rows) {
        String sheet = '';
        sheet += '<Worksheet ss:Name="' + escapeXml(sanitizeWorksheetName(stageLabel)) + '"><Table>';
        sheet += buildColumnDefinitions(new List<Integer>{90, 130, 210, 130, 210, 360});
        sheet += buildRow(
            new List<String>{'Status', 'Record Id', 'Record Name', 'Account Id', 'Account Name', 'Message'},
            'Header'
        );
        if (rows != null && !rows.isEmpty()) {
            for (ResultRow row : rows) {
                sheet += buildRow(
                    new List<String>{
                        row.status,
                        row.recordId,
                        row.recordName,
                        row.accountId,
                        row.accountName,
                        row.message
                    },
                    'Cell'
                );
            }
        }
        sheet += '</Table></Worksheet>';
        return sheet;
    }

    //Builds fixed-width spreadsheet columns so workbook tabs open with readable, fitted layouts.
    private static String buildColumnDefinitions(List<Integer> widths) {
        String columns = '';
        if (widths == null) {
            return columns;
        }

        for (Integer width : widths) {
            columns += '<Column ss:AutoFitWidth="0" ss:Width="' + String.valueOf(width) + '"/>';
        }
        return columns;
    }

    //Builds a single worksheet row with a consistent style.
    private static String buildRow(List<String> values, String styleId) {
        String rowText = '<Row>';
        for (String value : values) {
            rowText += '<Cell ss:StyleID="' + styleId + '"><Data ss:Type="String">' + escapeXml(value) + '</Data></Cell>';
        }
        rowText += '</Row>';
        return rowText;
    }

    //Inserts a blank spacer row between workbook sections.
    private static String buildBlankRow() {
        return '<Row><Cell><Data ss:Type="String"></Data></Cell></Row>';
    }

    //Safely returns a stage count value from a possibly empty count map.
    private static Integer getCount(Map<String, Integer> values, String key) {
        return values != null && values.containsKey(key) ? values.get(key) : 0;
    }

    //Escapes special characters before they are written into the generated HTML workbook.
    private static String escapeXml(String value) {
        if (value == null) {
            return '';
        }
        return value
            .replace('&', '&amp;')
            .replace('<', '&lt;')
            .replace('>', '&gt;')
            .replace('"', '&quot;')
            .replace('\'', '&#39;');
    }

    //Removes unsupported characters and trims worksheet names to Excel's sheet-name limit.
    private static String sanitizeWorksheetName(String value) {
        String safeValue = value == null ? 'Sheet' : value;
        safeValue = safeValue.replace(':', ' ');
        safeValue = safeValue.replace('\\', ' ');
        safeValue = safeValue.replace('/', ' ');
        safeValue = safeValue.replace('?', ' ');
        safeValue = safeValue.replace('*', ' ');
        safeValue = safeValue.replace('[', ' ');
        safeValue = safeValue.replace(']', ' ');
        safeValue = safeValue.trim();
        if (String.isBlank(safeValue)) {
            safeValue = 'Sheet';
        }
        return safeValue.length() > 31 ? safeValue.substring(0, 31) : safeValue;
    }

    //Emails the completed workbook as an attachment to the user who submitted the reassignment request.
    private static void sendWorkbookEmail(JobState state, String fileName, Blob workbookBlob) {
        
        if (state == null || state.submitterUserId == null) {
            return;
        }
        
        try {
            User submitter = [
                SELECT Id, Email, Name
                FROM User
                WHERE Id = :state.submitterUserId
                LIMIT 1
            ];
            
            if (String.isBlank(submitter.Email)) {
                return;
            }
            
            //Fetch a verified Org-Wide Email Address
            List<OrgWideEmailAddress> oweList = [
                SELECT Id, Address, DisplayName 
                FROM OrgWideEmailAddress 
                WHERE IsAllowAllProfiles = true 
            ];
            
            Messaging.EmailFileAttachment attachment = new Messaging.EmailFileAttachment();
            attachment.setFileName(fileName);
            attachment.setBody(workbookBlob);
            attachment.setContentType('application/vnd.ms-excel');
            
            Messaging.SingleEmailMessage emailMessage = new Messaging.SingleEmailMessage();
            emailMessage.setTargetObjectId(submitter.Id);
            emailMessage.setTreatTargetObjectAsRecipient(true);
            emailMessage.setSubject(buildEmailSubject(state));
            emailMessage.setPlainTextBody(buildEmailBody(state, submitter.Name, fileName));
            emailMessage.setFileAttachments(new List<Messaging.EmailFileAttachment>{ attachment });
            emailMessage.setSaveAsActivity(false);
            
            //Set Org-Wide Email Address to avoid sending as the user
            if (!oweList.isEmpty()) {
                emailMessage.setOrgWideEmailAddressId(oweList[0].Id);
            }
            
            Messaging.SendEmailResult[] sendResults = Messaging.sendEmail(
                new List<Messaging.SingleEmailMessage>{ emailMessage },
                false
            );
            
            if (sendResults == null || sendResults.isEmpty() || !sendResults[0].isSuccess()) {
                String emailError = 'Unknown email error.';
                if (sendResults != null && !sendResults.isEmpty()
                    && sendResults[0].getErrors() != null
                    && !sendResults[0].getErrors().isEmpty()) {
                        emailError = sendResults[0].getErrors()[0].getMessage();
                    }
                state.lastError = 'Workbook generated, but email delivery failed: ' + emailError;
            }
            
        } catch (Exception ex) {
            state.lastError = 'Workbook generated, but email delivery failed: ' + ex.getMessage();
        }
    }

    //Returns the ContentVersion title used for persisted job-state snapshots.
    private static String getStatusTitle(String jobKey) {
        return 'ACCOUNT_REASSIGN_STATUS_' + jobKey;
    }

    //Returns the shared title prefix used for row-level result chunks for a job.
    private static String getResultPrefix(String jobKey) {
        return 'ACCOUNT_REASSIGN_RESULT_' + jobKey + '_';
    }

    //Returns the unique ContentVersion title for a single stage result chunk.
    private static String getResultChunkTitle(String jobKey, String stageKey, Integer chunkNumber) {
        return getResultPrefix(jobKey) + stageKey + '_' + String.valueOf(chunkNumber);
    }

    //Returns the workbook title used for the final downloadable result file.
    private static String getWorkbookTitle(String jobKey) {
        return 'ACCOUNT_REASSIGN_WORKBOOK_' + jobKey;
    }

    //Builds a context-rich workbook file name using the selected owner names and a short job-key suffix.
    private static String buildWorkbookFileName(JobState state) {
        String jobSuffix = state != null && !String.isBlank(state.jobKey) && state.jobKey.length() >= 8
            ? state.jobKey.substring(0, 8)
            : String.valueOf(Datetime.now().getTime());

        String fileBase;
        if (state != null && state.mode == 'ALL') {
            fileBase =
                'AccountReassignment_' +
                sanitizeFileNameSegment(state.oldOwnerName) +
                '_to_' +
                sanitizeFileNameSegment(state.newOwnerName);
        } else if (state != null && state.mode == 'ACCOUNT_USER_SELECTION') {
            fileBase = 'AccountReassignment_Account_User_CSV';
        } else {
            fileBase =
                'AccountReassignment_to_' +
                sanitizeFileNameSegment(state == null ? null : state.newOwnerName);
        }
        return fileBase + '_' + jobSuffix + '.xls';
    }

    //Builds a short email subject that reflects the reassignment context shown in the workbook file name.
    private static String buildEmailSubject(JobState state) {
        if (state != null && state.mode == 'ALL') {
            return
                'Account Reassignment Report - ' +
                safeDisplayValue(state.oldOwnerName) +
                ' to ' +
                safeDisplayValue(state.newOwnerName);
        }
        if (state != null && state.mode == 'ACCOUNT_USER_SELECTION') {
            return 'Account Reassignment Report - Account/User CSV';
        }
        return 'Account Reassignment Report - ' + safeDisplayValue(state == null ? null : state.newOwnerName);
    }

    //Builds a short plain-text email body for the submitting user with the attached workbook context.
    private static String buildEmailBody(JobState state, String submitterName, String fileName) {
        String greetingName = String.isBlank(submitterName) ? 'User' : submitterName;
        String scopeLine;
        if (state != null && state.mode == 'ALL') {
            scopeLine = 'Reassignment completed for ' + safeDisplayValue(state.oldOwnerName) + ' to ' + safeDisplayValue(state.newOwnerName) + '.';
        } else if (state != null && state.mode == 'ACCOUNT_USER_SELECTION') {
            scopeLine = 'Account and User CSV reassignment completed.';
        } else {
            scopeLine = 'Selective reassignment completed for ' + safeDisplayValue(state == null ? null : state.newOwnerName) + '.';
        }
        return
            'Hello ' + greetingName + ',\n\n' +
            scopeLine + '\n\n' +
            'The report workbook "' + fileName + '" is attached.\n\n' +
            'Regards,\nSalesforce Admin';
    }

    //Normalizes user names into file-safe segments for workbook file naming.
    private static String sanitizeFileNameSegment(String value) {
        String cleaned = safeDisplayValue(value)
            .replace(' ', '_')
            .replace('\\', '_')
            .replace('/', '_')
            .replace(':', '_')
            .replace('*', '_')
            .replace('?', '_')
            .replace('"', '_')
            .replace('<', '_')
            .replace('>', '_')
            .replace('|', '_');
        while (cleaned.contains('__')) {
            cleaned = cleaned.replace('__', '_');
        }
        cleaned = cleaned.trim();
        return String.isBlank(cleaned) ? 'Unknown_User' : cleaned;
    }

    //Returns a readable fallback label when a display value is missing.
    private static String safeDisplayValue(String value) {
        return String.isBlank(value) ? 'Unknown User' : value.trim();
    }

    public class JobState {
        public String jobKey;
        public String mode;
        public String status;
        public String currentStage;
        public Integer completedStages;
        public Integer totalStages;
        public Id oldOwnerId;
        public Id newOwnerId;
        public String oldOwnerName;
        public String newOwnerName;
        public Id submitterUserId;
        public List<Id> requestedAccountIds;
        public Map<String, String> requestedOwnerByAccountId;
        public List<Id> impactedAccountIds;
        public Map<String, String> originalOwnerByAccountId;
        public Map<String, String> targetOwnerByAccountId;
        public Map<String, String> accountNameById;
        public Map<String, Integer> stageProcessedCounts;
        public Map<String, Integer> stageSuccessCounts;
        public Map<String, Integer> stageFailureCounts;
        public List<String> validationErrors;
        public String uploadFileName;
        public Integer validSelectionCount;
        public String currentAsyncJobId;
        public String resultVersionId;
        public String resultFileName;
        public String lastError;
        public Datetime startedOn;
        public Datetime finishedOn;
    }

    public class ResultRow {
        public String stageKey;
        public String status;
        public String recordId;
        public String recordName;
        public String accountId;
        public String accountName;
        public String message;
    }
}


