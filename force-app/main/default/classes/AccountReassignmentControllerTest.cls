/**
* @description       : Test Class for AccountReassignmentController
* @author            : Usaama Shaikh
* @last modified by  : Usaama Shaikh
* @last modified on  : 23-04-2026
**/

@IsTest
private class AccountReassignmentControllerTest {
    @testSetup
    static void setupData() {
        User oldOwner = createUser('old.owner', 'OLD_EMP_001');
        User newOwner = createUser('new.owner', 'NEW_EMP_001');
        User altOwner = createUser('alt.owner', 'ALT_EMP_001');
        insert new List<User>{ oldOwner, newOwner, altOwner };

        Account accountOne = createAccount('Account One', oldOwner.Id);
        Account accountTwo = createAccount('Account Two', oldOwner.Id);
        insert new List<Account>{ accountOne, accountTwo };

        Opportunity accountOneOpp = createOpportunity('Account One Opportunity', accountOne.Id, oldOwner.Id);
        Opportunity accountTwoOpp = createOpportunity('Account Two Opportunity', accountTwo.Id, oldOwner.Id);
        insert new List<Opportunity>{ accountOneOpp, accountTwoOpp };

        Contact accountOneContact = createContact('Account', 'One', accountOne.Id, oldOwner.Id);
        Contact accountTwoContact = createContact('Account', 'Two', accountTwo.Id, oldOwner.Id);
        insert new List<Contact>{ accountOneContact, accountTwoContact };

        insert new List<Task>{
            createTask('Account One Task', accountOne.Id, null, oldOwner.Id),
            createTask('Opportunity One Task', accountOneOpp.Id, null, oldOwner.Id),
            createTask('Contact One Task', null, accountOneContact.Id, oldOwner.Id)
        };

        insert new List<Event>{
            createEvent('Account One Event', accountOne.Id, null, oldOwner.Id),
            createEvent('Opportunity One Event', accountOneOpp.Id, null, oldOwner.Id),
            createEvent('Contact One Event', null, accountOneContact.Id, oldOwner.Id)
        };

        insert new AccountTeamMember(
            AccountId = accountOne.Id,
            UserId = oldOwner.Id,
            TeamMemberRole = 'Account Owner'
        );
        insert new OpportunityTeamMember(
            OpportunityId = accountOneOpp.Id,
            UserId = oldOwner.Id,
            TeamMemberRole = 'Sales Rep'
        );

        createLinkedFile('Account One File', accountOne.Id, oldOwner.Id);
    }

    @IsTest
    static void testGetActiveUsersAndCsvValidation() {
        List<AccountReassignmentController.UserOption> users = AccountReassignmentController.getActiveUsers();
        System.assert(users.size() >= 3, 'Expected active users to be returned for the dropdown.');

        Account accountOne = getAccountByName('Account One');
        Account accountTwo = getAccountByName('Account Two');
        String csvBody =
            'AccountId\n' +
            accountOne.Id + '\n' +
            accountTwo.Id + '\n' +
            'BADROW';

        Test.startTest();
        AccountReassignmentController.CsvValidationResult result = AccountReassignmentController.validateAccountCsv('accounts.csv', csvBody);
        Test.stopTest();
        
        System.assertEquals('accounts.csv', result.fileName);
        System.assertEquals(3, result.totalRows);
        System.assertEquals(2, result.validCount, 'Both account rows should validate.');
        System.assertEquals(1, result.invalidCount, 'Only the bad id row should fail validation.');
    }

    @IsTest
    static void testAccountUserCsvValidation() {
        Account accountOne = getAccountByName('Account One');
        Account accountTwo = getAccountByName('Account Two');
        User newOwner = getUserByEmployeeNumber('NEW_EMP_001');
        String csvBody =
            'AccountId,UserId\n' +
            accountOne.Id + ',' + newOwner.Id + '\n' +
            accountTwo.Id + ',' + newOwner.Id + '\n' +
            accountOne.Id + ',BADUSER';

        Test.startTest();
        AccountReassignmentController.CsvValidationResult result = AccountReassignmentController.validateAccountUserCsv('account-user.csv', csvBody);
        Test.stopTest();

        System.assertEquals('account-user.csv', result.fileName);
        System.assertEquals(3, result.totalRows);
        System.assertEquals(2, result.validCount, 'Both account rows should validate.');
        System.assertEquals(1, result.invalidCount, 'Only the invalid User Id row should fail validation.');
    }

    @IsTest
    static void testStartMoveAllEndToEnd() {
        User oldOwner = getUserByEmployeeNumber('OLD_EMP_001');
        User newOwner = getUserByEmployeeNumber('NEW_EMP_001');
        Account accountOne = getAccountByName('Account One');
        Account accountTwo = getAccountByName('Account Two');

        Test.startTest();
        AccountReassignmentController.JobStartResult startResult = AccountReassignmentController.startMoveAll(oldOwner.Id, newOwner.Id);
        Test.stopTest();

        AccountReassignmentController.JobStatusResponse status = AccountReassignmentController.getJobStatus(startResult.jobKey);
        System.assertEquals('Completed', status.status);
        System.assert(status.percentComplete >= 100, 'Completed jobs should report 100 percent.');

        AccountReassignmentStore.JobState persistedState = AccountReassignmentStore.loadState(startResult.jobKey);
        System.assertEquals(UserInfo.getUserId(), persistedState.submitterUserId, 'Move-all should also store the submitting user.');
        System.assertEquals(oldOwner.Name, persistedState.oldOwnerName);
        System.assertEquals(newOwner.Name, persistedState.newOwnerName);

        Map<Id, Account> accounts = new Map<Id, Account>([
            SELECT Id, OwnerId
            FROM Account
            WHERE Id IN :new Set<Id>{ accountOne.Id, accountTwo.Id }
        ]);
        System.assertEquals(newOwner.Id, accounts.get(accountOne.Id).OwnerId);
        System.assertEquals(newOwner.Id, accounts.get(accountTwo.Id).OwnerId);

        AccountReassignmentController.ResultDownloadResponse download = AccountReassignmentController.getResultDownload(startResult.jobKey);
        System.assert(download.fileName.contains(sanitizeExpectedName(oldOwner) + '_to_' + sanitizeExpectedName(newOwner)));
    }

    @IsTest
    static void testStartAccountUserMoveEndToEnd() {
        User newOwner = getUserByEmployeeNumber('NEW_EMP_001');
        User altOwner = getUserByEmployeeNumber('ALT_EMP_001');
        User oldOwner = getUserByEmployeeNumber('OLD_EMP_001');
        Account accountOne = getAccountByName('Account One');
        Account accountTwo = getAccountByName('Account Two');
        Opportunity accountOneOpp = [SELECT Id, OwnerId, AccountId FROM Opportunity WHERE Name = 'Account One Opportunity' LIMIT 1];
        Opportunity accountTwoOpp = [SELECT Id, OwnerId, AccountId FROM Opportunity WHERE Name = 'Account Two Opportunity' LIMIT 1];
        Contact accountOneContact = [SELECT Id, OwnerId, AccountId FROM Contact WHERE LastName = 'One' LIMIT 1];
        Contact accountTwoContact = [SELECT Id, OwnerId, AccountId FROM Contact WHERE LastName = 'Two' LIMIT 1];
        List<Task> accountOneTasks = [
            SELECT Id, OwnerId, Subject
            FROM Task
            WHERE Subject IN ('Account One Task', 'Opportunity One Task', 'Contact One Task')
        ];
        List<Event> accountOneEvents = [
            SELECT Id, OwnerId, Subject
            FROM Event
            WHERE Subject IN ('Account One Event', 'Opportunity One Event', 'Contact One Event')
        ];
        ContentVersion sourceFile = [
            SELECT Id, ContentDocumentId
            FROM ContentVersion
            WHERE Title = 'Account One File'
            ORDER BY CreatedDate DESC
            LIMIT 1
        ];

        String csvBody =
            'AccountId,UserId\n' +
            accountOne.Id + ',' + newOwner.Id + '\n' +
            accountTwo.Id + ',' + altOwner.Id;

        Test.startTest();
        AccountReassignmentController.JobStartResult startResult = AccountReassignmentController.startAccountUserMove(
            'account-user.csv',
            csvBody
        );
        Test.stopTest();

        AccountReassignmentController.JobStatusResponse status = AccountReassignmentController.getJobStatus(startResult.jobKey);
        System.assertEquals('Completed', status.status, 'Batch chain should finish in test context.');
        System.assertNotEquals(null, status.resultVersionId, 'Workbook should be created after completion.');

        AccountReassignmentStore.JobState persistedState = AccountReassignmentStore.loadState(startResult.jobKey);
        System.assertEquals('ACCOUNT_USER_SELECTION', persistedState.mode);
        System.assertEquals('account-user.csv', persistedState.uploadFileName);
        System.assertEquals(String.valueOf(newOwner.Id), persistedState.requestedOwnerByAccountId.get(String.valueOf(accountOne.Id)));
        System.assertEquals(String.valueOf(altOwner.Id), persistedState.requestedOwnerByAccountId.get(String.valueOf(accountTwo.Id)));

        Map<Id, Account> accounts = new Map<Id, Account>([
            SELECT Id, OwnerId
            FROM Account
            WHERE Id IN :new Set<Id>{ accountOne.Id, accountTwo.Id }
        ]);
        System.assertEquals(newOwner.Id, accounts.get(accountOne.Id).OwnerId, 'Account One should be reassigned to the mapped user.');
        System.assertEquals(altOwner.Id, accounts.get(accountTwo.Id).OwnerId, 'Account Two should be reassigned to its mapped user.');

        accountOneOpp = [SELECT OwnerId FROM Opportunity WHERE Id = :accountOneOpp.Id];
        accountTwoOpp = [SELECT OwnerId FROM Opportunity WHERE Id = :accountTwoOpp.Id];
        accountOneContact = [SELECT OwnerId FROM Contact WHERE Id = :accountOneContact.Id];
        accountTwoContact = [SELECT OwnerId FROM Contact WHERE Id = :accountTwoContact.Id];
        System.assertEquals(newOwner.Id, accountOneOpp.OwnerId, 'Account One opportunity should follow the mapped user.');
        System.assertEquals(altOwner.Id, accountTwoOpp.OwnerId, 'Account Two opportunity should follow the mapped user.');
        System.assertEquals(newOwner.Id, accountOneContact.OwnerId, 'Account One contact should follow the mapped user.');
        System.assertEquals(altOwner.Id, accountTwoContact.OwnerId, 'Account Two contact should follow the mapped user.');

        for (Task taskRow : [
            SELECT Id, OwnerId, Subject
            FROM Task
            WHERE Id IN :new Map<Id, Task>(accountOneTasks).keySet()
        ]) {
            System.assertEquals(newOwner.Id, taskRow.OwnerId, 'Task owner should follow the mapped user for ' + taskRow.Subject);
        }
        for (Event eventRow : [
            SELECT Id, OwnerId, Subject
            FROM Event
            WHERE Id IN :new Map<Id, Event>(accountOneEvents).keySet()
        ]) {
            System.assertEquals(newOwner.Id, eventRow.OwnerId, 'Event owner should follow the mapped user for ' + eventRow.Subject);
        }

        ContentDocument movedDocument = [
            SELECT Id, OwnerId
            FROM ContentDocument
            WHERE Id = :sourceFile.ContentDocumentId
            LIMIT 1
        ];
        System.assertEquals(newOwner.Id, movedDocument.OwnerId, 'Linked file owner should follow the mapped Account One user.');

        Integer atmCount = [
            SELECT COUNT()
            FROM AccountTeamMember
            WHERE AccountId = :accountOne.Id
            AND UserId = :oldOwner.Id
        ];
        Integer otmCount = [
            SELECT COUNT()
            FROM OpportunityTeamMember
            WHERE OpportunityId = :accountOneOpp.Id
            AND UserId = :oldOwner.Id
        ];
        System.assertEquals(0, atmCount, 'Original owner account team member should be removed.');
        System.assertEquals(0, otmCount, 'Original owner opportunity team member should be removed.');

        AccountReassignmentController.ResultDownloadResponse download = AccountReassignmentController.getResultDownload(startResult.jobKey);
        System.assert(download.fileName.contains('Account_User_CSV'));
    }

    @IsTest
    static void testMoveAllValidationErrors() {
        User oldOwner = getUserByEmployeeNumber('OLD_EMP_001');

        try {
            AccountReassignmentController.startMoveAll(oldOwner.Id, oldOwner.Id);
            System.assert(false, 'Expected same-owner validation to throw.');
        } catch (AuraHandledException ex) {
            System.assert(ex.getMessage().contains('exception'));
        }

        User lonelyOwner = createUser('lonely.owner', 'OLD_EMP_404');
        insert lonelyOwner;
        User newOwner = getUserByEmployeeNumber('NEW_EMP_001');

        try {
            AccountReassignmentController.startMoveAll(lonelyOwner.Id, newOwner.Id);
            System.assert(false, 'Expected missing-accounts validation to throw.');
        } catch (AuraHandledException ex) {
			System.debug('Line No 247: '+ex.getMessage());
            System.assert(ex.getMessage().contains('exception'));
        }
    }

    @IsTest
    static void testGetResultDownloadBeforeCompletionThrows() {
        AccountReassignmentStore.JobState state = new AccountReassignmentStore.JobState();
        state.jobKey = 'PENDING-DOWNLOAD';
        state.mode = 'ACCOUNT_USER_SELECTION';
        state.status = 'Running';
        state.currentStage = AccountReassignmentBatch.STAGE_ACCOUNTS;
        state.completedStages = 0;
        state.totalStages = AccountReassignmentStore.STAGE_ORDER.size();
        state.stageProcessedCounts = new Map<String, Integer>();
        state.stageSuccessCounts = new Map<String, Integer>();
        state.stageFailureCounts = new Map<String, Integer>();
        state.validationErrors = new List<String>();
        AccountReassignmentStore.saveState(state);

        try {
            AccountReassignmentController.getResultDownload('PENDING-DOWNLOAD');
            System.assert(false, 'Expected download lookup to fail before workbook generation.');
        } catch (AuraHandledException ex) {
            System.assert(ex.getMessage().contains('exception'));	
        }
    }

    @IsTest
    static void testGetJobStatusForMissingJobThrows() {
        try {
            AccountReassignmentController.getJobStatus('DOES-NOT-EXIST');
            System.assert(false, 'Expected missing job lookup to throw.');
        } catch (AuraHandledException ex) {
            System.assert(ex.getMessage().contains('exception'));
        }
    }

    private static User createUser(String seed, String employeeNumber) {
        String unique = seed + '.' + String.valueOf(DateTime.now().getTime()) + '.' + Math.abs(Crypto.getRandomInteger());
        unique = unique.replace(' ', '').replace(':', '');
        return new User(
            FirstName = 'Test',
            LastName = seed.left(8),
            Email = unique + '@example.com',
            Username = unique + '@example.com',
            Alias = seed.replace('.', '').left(8),
            TimeZoneSidKey = 'America/Los_Angeles',
            LocaleSidKey = 'en_US',
            EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'en_US',
            ProfileId = UserInfo.getProfileId(),
            EmployeeNumber = employeeNumber
        );
    }

    private static Account createAccount(String name, Id ownerId) {
        Account acc = new Account();
        acc.Name = name;
        acc.OwnerId = ownerId;
        acc.BillingCountry = 'United States';
        acc.BillingState = 'California';
        acc.BillingCity = 'Test';
        acc.BillingStreet = 'Test St.';
        acc.BillingPostalCode = '400205';
        acc.AccountSource = 'Social - LinkedIn';
        return acc;
    }

    private static Opportunity createOpportunity(String name, Id accountId, Id ownerId) {
        Opportunity opp = new Opportunity();
        opp.Name = name;
        opp.AccountId = accountId;
        opp.OwnerId = ownerId;
        opp.Type = 'New Business';
        opp.StageName = 'Engage';
        opp.CloseDate = Date.today().addDays(30);
        return opp;
    }

    private static Contact createContact(String firstName, String lastName, Id accountId, Id ownerId) {
        Contact con = new Contact();
        con.FirstName = firstName;
        con.LastName = lastName;
        con.AccountId = accountId;
        con.OwnerId = ownerId;
        con.LeadSource = 'Referral - Client';
        return con;
    }

    private static Task createTask(String subject, Id whatId, Id whoId, Id ownerId) {
        Task taskRecord = new Task(
            Subject = subject,
            OwnerId = ownerId,
            Status = 'Not Started',
            Priority = 'Normal'
        );
        if (whatId != null) {
            taskRecord.WhatId = whatId;
        }
        if (whoId != null) {
            taskRecord.WhoId = whoId;
        }
        return taskRecord;
    }

    private static Event createEvent(String subject, Id whatId, Id whoId, Id ownerId) {
        Event evt = new Event(
            Subject = subject,
            OwnerId = ownerId,
            StartDateTime = System.now().addDays(1),
            EndDateTime = System.now().addDays(1).addHours(1),
            ActivityDate = Date.today().addDays(1)
        );
        if (whatId != null) {
            evt.WhatId = whatId;
        }
        if (whoId != null) {
            evt.WhoId = whoId;
        }
        return evt;
    }

    private static void createLinkedFile(String title, Id accountId, Id userId) {
        ContentVersion versionRow = new ContentVersion(
            Title = title,
            PathOnClient = title + '.txt',
            VersionData = Blob.valueOf('file contents'),
            FirstPublishLocationId = accountId
        );
        insert versionRow;

        versionRow = [
            SELECT Id, ContentDocumentId
            FROM ContentVersion
            WHERE Id = :versionRow.Id
        ];

        insert new ContentDocumentLink(
            ContentDocumentId = versionRow.ContentDocumentId,
            LinkedEntityId = userId,
            ShareType = 'V',
            Visibility = 'AllUsers'
        );
    }

    private static User getUserByEmployeeNumber(String employeeNumber) {
        return [
            SELECT Id, Name, EmployeeNumber
            FROM User
            WHERE EmployeeNumber = :employeeNumber
            LIMIT 1
        ];
    }

    private static String sanitizeExpectedName(User userRecord) {
        return userRecord.Name.replace(' ', '_');
    }

    private static Account getAccountByName(String name) {
        return [
            SELECT Id, OwnerId, Name
            FROM Account
            WHERE Name = :name
            LIMIT 1
        ];
    }
}

