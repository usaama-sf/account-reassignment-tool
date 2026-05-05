/**
* @description       : Test Class for AccountReassignmentStore
* @author            : Usaama Shaikh
* @last modified by  : Usaama Shaikh
* @last modified on  : 23-04-2026
**/

@IsTest
private class AccountReassignmentStoreTest {
    @testSetup
    static void setupData() {
        Account workbookAccount = new Account(
            Name = 'Workbook Account',
            BillingCountry = 'United States',
            BillingState = 'California',
            BillingCity = 'San Francisco',
            BillingStreet = '1 Market St',
            BillingPostalCode = '94105',
            AccountSource = 'Social - LinkedIn'
        );
        insert workbookAccount;

        Contact workbookContact = new Contact(
            FirstName = 'Workbook',
            LastName = 'Contact',
            AccountId = workbookAccount.Id,
            LeadSource = 'Referral - Client'
        );
        insert workbookContact;
    }

    @IsTest
    static void testSaveLoadAndWorkbookLifecycle() {
        Account workbookAccount = [
            SELECT Id, Name
            FROM Account
            WHERE Name = 'Workbook Account'
            LIMIT 1
        ];
        Contact workbookContact = [
            SELECT Id, Name, AccountId
            FROM Contact
            WHERE LastName = 'Contact'
            LIMIT 1
        ];

        AccountReassignmentStore.JobState state = new AccountReassignmentStore.JobState();
        state.jobKey = 'JOB-001';
        state.mode = 'ACCOUNT_USER_SELECTION';
        state.status = 'Running';
        state.currentStage = 'CONTACTS';
        state.completedStages = 2;
        state.totalStages = AccountReassignmentStore.STAGE_ORDER.size();
        state.submitterUserId = UserInfo.getUserId();
        state.startedOn = System.now();
        state.stageProcessedCounts = new Map<String, Integer>{ 'CONTACTS' => 3 };
        state.stageSuccessCounts = new Map<String, Integer>{ 'CONTACTS' => 2 };
        state.stageFailureCounts = new Map<String, Integer>{ 'CONTACTS' => 1 };
        state.validationErrors = new List<String>{ 'Row 4 failed validation' };
        state.impactedAccountIds = new List<Id>{ workbookAccount.Id };

        AccountReassignmentStore.saveState(state);

        AccountReassignmentStore.JobState loaded = AccountReassignmentStore.loadState('JOB-001');
        System.assertEquals('ACCOUNT_USER_SELECTION', loaded.mode);
        System.assertEquals('CONTACTS', loaded.currentStage);
        System.assertEquals(3, loaded.stageProcessedCounts.get('CONTACTS'));

        AccountReassignmentStore.ResultRow resultRow = new AccountReassignmentStore.ResultRow();
        resultRow.stageKey = 'CONTACTS';
        resultRow.status = 'Success';
        resultRow.recordId = workbookContact.Id;
        resultRow.recordName = workbookContact.Name;
        resultRow.accountId = workbookAccount.Id;
        resultRow.accountName = workbookAccount.Name;
        resultRow.message = 'Updated';

        AccountReassignmentStore.saveResultChunk('JOB-001', 'CONTACTS', 1, new List<AccountReassignmentStore.ResultRow>{ resultRow });

        Test.startTest();
        Id workbookVersionId = AccountReassignmentStore.buildWorkbookAndSave('JOB-001');
        Integer emailInvocations = Limits.getEmailInvocations();
        Test.stopTest();
        System.assertNotEquals(null, workbookVersionId, 'Workbook file should be created.');
        System.assert(emailInvocations > 0, 'Workbook generation should attempt to email the submitting user.');

        AccountReassignmentStore.JobState completedState = AccountReassignmentStore.loadState('JOB-001');
        System.assertEquals('Completed', completedState.status);
        System.assertNotEquals(null, completedState.resultVersionId);
        System.assertNotEquals(null, completedState.resultFileName);
        System.assert(completedState.resultFileName.contains('AccountReassignment_Account_User_CSV_'));
        System.assert(completedState.resultFileName.endsWith('.xls'));

        ContentVersion workbookVersion = [
            SELECT Id, Title, PathOnClient, VersionData
            FROM ContentVersion
            WHERE Id = :workbookVersionId
            LIMIT 1
        ];
        
        String workbookBody = workbookVersion.VersionData.toString();
        System.assert(workbookBody.contains('<Workbook'));
        System.assert(workbookBody.contains('Worksheet ss:Name="Summary"'));
        System.assert(workbookBody.contains('Worksheet ss:Name="Validation"'));
        System.assert(workbookBody.contains('Worksheet ss:Name="Contacts"'));
        System.assert(workbookBody.contains('<Column ss:AutoFitWidth="0" ss:Width="360"/>'));
        System.assert(workbookBody.contains('Workbook Contact'));
        System.assert(workbookBody.contains('Row 4 failed validation'));
        System.assert(!workbookBody.contains('No success or failure rows were generated for this stage.'));
    }

    @IsTest
    static void testMarkFailedAndStageHelpers() {
        AccountReassignmentStore.JobState state = new AccountReassignmentStore.JobState();
        state.jobKey = 'JOB-FAIL';
        state.mode = 'ALL';
        state.status = 'Running';
        state.currentStage = 'ACCOUNTS';
        state.completedStages = 0;
        state.totalStages = AccountReassignmentStore.STAGE_ORDER.size();
        state.stageProcessedCounts = new Map<String, Integer>();
        state.stageSuccessCounts = new Map<String, Integer>();
        state.stageFailureCounts = new Map<String, Integer>();
        state.validationErrors = new List<String>();
        AccountReassignmentStore.saveState(state);

        AccountReassignmentStore.markFailed('JOB-FAIL', new AuraHandledException('Forced failure'));
        AccountReassignmentStore.JobState failedState = AccountReassignmentStore.loadState('JOB-FAIL');

        System.assertEquals('Activities', AccountReassignmentStore.getStageLabel('ACTIVITIES'));
        System.assertEquals(0, AccountReassignmentStore.getStageIndex('ACCOUNTS'));
    }
}
