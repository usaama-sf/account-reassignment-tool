/**
* @description       : Batch class that executes the Account Reassignment Tool reference implementation in controlled stages for Accounts, Opportunities, Contacts, Activities, Notes and team cleanup.
* @author            : Usaama Shaikh
* @last modified by  : Usaama Shaikh
* @last modified on  : 23-04-2026
**/

public without sharing class AccountReassignmentBatch implements Database.Batchable<SObject>, Database.Stateful {
    public static final String STAGE_ACCOUNTS = 'ACCOUNTS';
    public static final String STAGE_OPPORTUNITIES = 'OPPORTUNITIES';
    public static final String STAGE_CONTACTS = 'CONTACTS';
    public static final String STAGE_ACTIVITIES = 'ACTIVITIES';
    public static final String STAGE_NOTES = 'NOTES';
    public static final String STAGE_ACCOUNT_TEAMS = 'ACCOUNT_TEAMS';
    public static final String STAGE_OPPORTUNITY_TEAMS = 'OPPORTUNITY_TEAMS';

    private final String jobKey;
    private final String stageKey;

    private Integer chunkNumber = 0;
    private Integer successCount = 0;
    private Integer failureCount = 0;
    private Integer processedCount = 0;

    private Map<String, String> originalOwnerByAccountId = new Map<String, String>();
    private Map<String, String> accountNameById = new Map<String, String>();
    private Map<String, String> targetOwnerByAccountId = new Map<String, String>();
    private Set<Id> impactedAccountIds = new Set<Id>();

    public AccountReassignmentBatch(String jobKey, String stageKey) {
        this.jobKey = jobKey;
        this.stageKey = stageKey;
    }

    //Builds the batch scope for the current stage and reloads persisted job context before execution begins.
    public Database.QueryLocator start(Database.BatchableContext bc) {
        AccountReassignmentStore.JobState state = AccountReassignmentStore.loadState(jobKey);
        state.status = 'Running';
        state.currentStage = stageKey;
        state.currentAsyncJobId = bc.getJobId();
        AccountReassignmentStore.saveState(state);

        if (stageKey == STAGE_ACCOUNTS) {
            if (state.mode == 'ALL') {
                return Database.getQueryLocator([
                    SELECT Id, Name, OwnerId
                    FROM Account
                    WHERE OwnerId = :state.oldOwnerId
                ]);
            }
            
            Set<Id> requestedIds = state.requestedAccountIds == null
                ? new Set<Id>()
                : new Set<Id>(state.requestedAccountIds);

            return Database.getQueryLocator([
                SELECT Id, Name, OwnerId
                FROM Account
                WHERE Id IN :requestedIds
            ]);
        }

        Set<Id> impactedIds = state.impactedAccountIds == null ? new Set<Id>() : new Set<Id>(state.impactedAccountIds);
        originalOwnerByAccountId = state.originalOwnerByAccountId == null
            ? new Map<String, String>()
            : state.originalOwnerByAccountId;
        accountNameById = state.accountNameById == null
            ? new Map<String, String>()
            : state.accountNameById;
        targetOwnerByAccountId = state.targetOwnerByAccountId == null
            ? new Map<String, String>()
            : state.targetOwnerByAccountId;

        return Database.getQueryLocator([
            SELECT Id, Name
            FROM Account
            WHERE Id IN :impactedIds
        ]);
    }

    //Processes one chunk for the active stage and saves row-level results for later workbook generation.
    public void execute(Database.BatchableContext bc, List<SObject> scope) {
        try {
            List<AccountReassignmentStore.ResultRow> chunkRows = new List<AccountReassignmentStore.ResultRow>();
            List<Account> accountScope = (List<Account>) scope;

            if (stageKey == STAGE_ACCOUNTS) {
                processAccounts(accountScope, chunkRows);
            } else if (stageKey == STAGE_OPPORTUNITIES) {
                processOpportunities(accountScope, chunkRows);
            } else if (stageKey == STAGE_CONTACTS) {
                processContacts(accountScope, chunkRows);
            } else if (stageKey == STAGE_ACTIVITIES) {
                processActivities(accountScope, chunkRows);
            } else if (stageKey == STAGE_NOTES) {
                processNotes(accountScope, chunkRows);
            } else if (stageKey == STAGE_ACCOUNT_TEAMS) {
                processAccountTeams(accountScope, chunkRows);
            } else if (stageKey == STAGE_OPPORTUNITY_TEAMS) {
                processOpportunityTeams(accountScope, chunkRows);
            }

            processedCount += chunkRows.size();
            chunkNumber++;
            AccountReassignmentStore.saveResultChunk(jobKey, stageKey, chunkNumber, chunkRows);
        } catch (Exception ex) {
            AccountReassignmentStore.markFailed(jobKey, ex);
            throw ex;
        }
    }

    //Saves stage totals, chains the next stage, or builds the final workbook when the last stage completes.
    public void finish(Database.BatchableContext bc) {
        AccountReassignmentStore.JobState state = AccountReassignmentStore.loadState(jobKey);
        if (state == null || state.status == 'Failed') {
            return;
        }
        Integer stageIndex = AccountReassignmentStore.getStageIndex(stageKey);
        if (state.stageProcessedCounts == null) {
            state.stageProcessedCounts = new Map<String, Integer>();
        }
        if (state.stageSuccessCounts == null) {
            state.stageSuccessCounts = new Map<String, Integer>();
        }
        if (state.stageFailureCounts == null) {
            state.stageFailureCounts = new Map<String, Integer>();
        }
        state.completedStages = stageIndex + 1;
        state.currentAsyncJobId = null;
        state.stageProcessedCounts.put(stageKey, processedCount);
        state.stageSuccessCounts.put(stageKey, successCount);
        state.stageFailureCounts.put(stageKey, failureCount);

        if (stageKey == STAGE_ACCOUNTS) {
            state.impactedAccountIds = new List<Id>(impactedAccountIds);
            state.originalOwnerByAccountId = originalOwnerByAccountId;
            state.accountNameById = accountNameById;
            state.targetOwnerByAccountId = targetOwnerByAccountId;

            if (state.impactedAccountIds.isEmpty()) {
                state.status = 'Completed';
                state.finishedOn = System.now();
                AccountReassignmentStore.saveState(state);
                AccountReassignmentStore.buildWorkbookAndSave(jobKey);
                return;
            }
        }

        AccountReassignmentStore.saveState(state);

        if (stageIndex == AccountReassignmentStore.STAGE_ORDER.size() - 1) {
            AccountReassignmentStore.buildWorkbookAndSave(jobKey);
            return;
        }

        String nextStage = AccountReassignmentStore.STAGE_ORDER[stageIndex + 1];
        Id nextJobId = Database.executeBatch(new AccountReassignmentBatch(jobKey, nextStage), 100);
        state = AccountReassignmentStore.loadState(jobKey);
        state.currentStage = nextStage;
        state.currentAsyncJobId = nextJobId;
        state.status = 'Running';
        AccountReassignmentStore.saveState(state);
    }

    //Reassigns Accounts in scope and captures the original owner snapshot used by downstream child stages.
    private void processAccounts(List<Account> scope, List<AccountReassignmentStore.ResultRow> chunkRows) {
        AccountReassignmentStore.JobState state = AccountReassignmentStore.loadState(jobKey);
        List<Account> updates = new List<Account>();
        List<SObject> pendingRecords = new List<SObject>();

        for (Account acc : scope) {
            Id targetOwnerId = resolveTargetOwnerIdForAccount(acc, state);
            if (targetOwnerId == null) {
                failureCount++;
                chunkRows.add(buildRow(stageKey, 'Failed', acc.Id, acc.Name, acc.Id, acc.Name, 'No target owner mapping was found for this account.'));
                continue;
            }

            impactedAccountIds.add(acc.Id);
            originalOwnerByAccountId.put(String.valueOf(acc.Id), String.valueOf(acc.OwnerId));
            accountNameById.put(String.valueOf(acc.Id), acc.Name);
            targetOwnerByAccountId.put(String.valueOf(acc.Id), String.valueOf(targetOwnerId));

            if (acc.OwnerId == targetOwnerId) {
                chunkRows.add(buildRow(stageKey, 'Skipped', acc.Id, acc.Name, acc.Id, acc.Name, 'Account is already owned by the target user.'));
                continue;
            }

            updates.add(new Account(Id = acc.Id, OwnerId = targetOwnerId));
            pendingRecords.add(acc);
        }

        handleUpdateResults(
            Database.update(updates, false),
            pendingRecords,
            chunkRows,
            null
        );
    }

    //Reassigns open Opportunities when their owner matched the original Account owner before reassignment.
    private void processOpportunities(List<Account> scope, List<AccountReassignmentStore.ResultRow> chunkRows) {
        AccountReassignmentStore.JobState state = AccountReassignmentStore.loadState(jobKey);
        Set<Id> accountIds = new Map<Id, Account>(scope).keySet();
        List<Opportunity> updates = new List<Opportunity>();
        List<SObject> pendingRecords = new List<SObject>();

        for (Opportunity opp : [
            SELECT Id, Name, OwnerId, AccountId, IsClosed
            FROM Opportunity
            WHERE AccountId IN :accountIds
            AND IsClosed = false
        ]) {
            String originalOwner = originalOwnerByAccountId.get(String.valueOf(opp.AccountId));
            Id targetOwnerId = resolveTargetOwnerIdForAccountId(opp.AccountId, state);
            if (String.isBlank(originalOwner)) {
                continue;
            }
            if (targetOwnerId == null) {
                failureCount++;
                chunkRows.add(buildRow(stageKey, 'Failed', opp.Id, opp.Name, opp.AccountId, accountNameById.get(String.valueOf(opp.AccountId)), 'No target owner mapping was found for this opportunity.'));
                continue;
            }

            if (String.valueOf(opp.OwnerId) == originalOwner && opp.OwnerId != targetOwnerId) {
                updates.add(new Opportunity(Id = opp.Id, OwnerId = targetOwnerId));
                pendingRecords.add(opp);
            } else {
                chunkRows.add(buildRow( stageKey, 'Skipped', opp.Id, opp.Name, opp.AccountId, accountNameById.get(String.valueOf(opp.AccountId)), 'Opportunity did not require reassignment or did not match the original account owner.'));
            }
        }

        handleUpdateResults(Database.update(updates, false), pendingRecords, chunkRows, null);
    }

    //Reassigns Contacts only when they followed the original Account owner relationship.
    private void processContacts(List<Account> scope, List<AccountReassignmentStore.ResultRow> chunkRows) {
        AccountReassignmentStore.JobState state = AccountReassignmentStore.loadState(jobKey);
        Set<Id> accountIds = new Map<Id, Account>(scope).keySet();
        List<Contact> updates = new List<Contact>();
        List<SObject> pendingRecords = new List<SObject>();

        for (Contact con : [
            SELECT Id, Name, OwnerId, AccountId
            FROM Contact
            WHERE AccountId IN :accountIds
        ]) {
            String originalOwner = originalOwnerByAccountId.get(String.valueOf(con.AccountId));
            Id targetOwnerId = resolveTargetOwnerIdForAccountId(con.AccountId, state);
            if (String.isBlank(originalOwner)) {
                continue;
            }
            if (targetOwnerId == null) {
                failureCount++;
                chunkRows.add(buildRow(stageKey, 'Failed', con.Id, con.Name, con.AccountId, accountNameById.get(String.valueOf(con.AccountId)), 'No target owner mapping was found for this contact.'));
                continue;
            }

            if (String.valueOf(con.OwnerId) == originalOwner && con.OwnerId != targetOwnerId) {
                updates.add(new Contact(Id = con.Id, OwnerId = targetOwnerId));
                pendingRecords.add(con);
            } else {
                chunkRows.add(buildRow(stageKey, 'Skipped', con.Id, con.Name, con.AccountId, accountNameById.get(String.valueOf(con.AccountId)), 'Contact did not require reassignment or did not match the original account owner.'));
            }
        }

        handleUpdateResults(Database.update(updates, false), pendingRecords, chunkRows, null);
    }

    //Reassigns Tasks and Events by resolving each activity back to its owning Account through Account, Contact, or Opportunity links.
    private void processActivities(List<Account> scope, List<AccountReassignmentStore.ResultRow> chunkRows) {
        AccountReassignmentStore.JobState state = AccountReassignmentStore.loadState(jobKey);
        Set<Id> accountIds = new Map<Id, Account>(scope).keySet();
        Map<Id, Id> contactToAccountId = new Map<Id, Id>();
        Map<Id, Id> opportunityToAccountId = new Map<Id, Id>();

        for (Contact con : [SELECT Id, AccountId FROM Contact WHERE AccountId IN :accountIds]) {
            contactToAccountId.put(con.Id, con.AccountId);
        }
        for (Opportunity opp : [SELECT Id, AccountId FROM Opportunity WHERE AccountId IN :accountIds]) {
            opportunityToAccountId.put(opp.Id, opp.AccountId);
        }

        Set<Id> contactIds = contactToAccountId.keySet();
        Set<Id> opportunityIds = opportunityToAccountId.keySet();

        List<Task> taskUpdates = new List<Task>();
        List<SObject> pendingTasks = new List<SObject>();
        for (Task taskRecord : [
            SELECT Id, Subject, OwnerId, WhatId, WhoId, Status
            FROM Task
            WHERE Status != 'Completed'
            AND (WhatId IN :accountIds OR WhatId IN :opportunityIds OR WhoId IN :contactIds)
        ]) {
            Id accountId = resolveAccountId(taskRecord.WhatId, taskRecord.WhoId, contactToAccountId, opportunityToAccountId);
            String originalOwner = accountId == null ? null : originalOwnerByAccountId.get(String.valueOf(accountId));
            Id targetOwnerId = accountId == null ? null : resolveTargetOwnerIdForAccountId(accountId, state);
            if (accountId == null || String.isBlank(originalOwner)) {
                continue;
            }
            if (targetOwnerId == null) {
                failureCount++;
                chunkRows.add(buildRow(stageKey, 'Failed', taskRecord.Id, taskRecord.Subject, accountId, accountNameById.get(String.valueOf(accountId)), 'No target owner mapping was found for this task.'));
                continue;
            }

            if (String.valueOf(taskRecord.OwnerId) == originalOwner && taskRecord.OwnerId != targetOwnerId) {
                taskUpdates.add(new Task(Id = taskRecord.Id, OwnerId = targetOwnerId));
                pendingTasks.add(taskRecord);
            } else {
                chunkRows.add(buildRow(stageKey, 'Skipped', taskRecord.Id, taskRecord.Subject, accountId, accountNameById.get(String.valueOf(accountId)), 'Task did not require reassignment or did not match the original account owner.'));
            }
        }

        List<Event> eventUpdates = new List<Event>();
        List<SObject> pendingEvents = new List<SObject>();
        for (Event eventRecord : [
            SELECT Id, Subject, OwnerId, WhatId, WhoId
            FROM Event
            WHERE WhatId IN :accountIds OR WhatId IN :opportunityIds OR WhoId IN :contactIds
        ]) {
            Id accountId = resolveAccountId(eventRecord.WhatId, eventRecord.WhoId, contactToAccountId, opportunityToAccountId);
            String originalOwner = accountId == null ? null : originalOwnerByAccountId.get(String.valueOf(accountId));
            Id targetOwnerId = accountId == null ? null : resolveTargetOwnerIdForAccountId(accountId, state);
            if (accountId == null || String.isBlank(originalOwner)) {
                continue;
            }
            if (targetOwnerId == null) {
                failureCount++;
                chunkRows.add(buildRow(stageKey, 'Failed', eventRecord.Id, eventRecord.Subject, accountId, accountNameById.get(String.valueOf(accountId)), 'No target owner mapping was found for this event.'));
                continue;
            }

            if (String.valueOf(eventRecord.OwnerId) == originalOwner && eventRecord.OwnerId != targetOwnerId) {
                eventUpdates.add(new Event(Id = eventRecord.Id, OwnerId = targetOwnerId));
                pendingEvents.add(eventRecord);
            } else {
                chunkRows.add(buildRow(stageKey, 'Skipped', eventRecord.Id, eventRecord.Subject, accountId, accountNameById.get(String.valueOf(accountId)), 'Event did not require reassignment or did not match the original account owner.'));
            }
        }

        handleUpdateResults(Database.update(taskUpdates, false), pendingTasks, chunkRows, contactToAccountId, opportunityToAccountId);
        handleUpdateResults(Database.update(eventUpdates, false), pendingEvents, chunkRows, contactToAccountId, opportunityToAccountId);
    }

    //Reassigns file ownership when the file is linked to both a moved business record and the original owner.
    private void processNotes(List<Account> scope, List<AccountReassignmentStore.ResultRow> chunkRows) {
        AccountReassignmentStore.JobState state = AccountReassignmentStore.loadState(jobKey);
        Set<Id> accountIds = new Map<Id, Account>(scope).keySet();
        Map<Id, Id> contactToAccountId = new Map<Id, Id>();
        Map<Id, Id> opportunityToAccountId = new Map<Id, Id>();

        for (Contact con : [SELECT Id, AccountId FROM Contact WHERE AccountId IN :accountIds]) {
            contactToAccountId.put(con.Id, con.AccountId);
        }
        for (Opportunity opp : [SELECT Id, AccountId FROM Opportunity WHERE AccountId IN :accountIds]) {
            opportunityToAccountId.put(opp.Id, opp.AccountId);
        }

        Set<Id> entityIds = new Set<Id>();
        entityIds.addAll(accountIds);
        entityIds.addAll(contactToAccountId.keySet());
        entityIds.addAll(opportunityToAccountId.keySet());

        Map<Id, Set<Id>> docToEntityIds = new Map<Id, Set<Id>>();
        Map<Id, String> docTitles = new Map<Id, String>();
        for (ContentDocumentLink link : [
            SELECT ContentDocumentId, LinkedEntityId, ContentDocument.Title
            FROM ContentDocumentLink
            WHERE LinkedEntityId IN :entityIds
        ]) {
            if (!docToEntityIds.containsKey(link.ContentDocumentId)) {
                docToEntityIds.put(link.ContentDocumentId, new Set<Id>());
            }
            docToEntityIds.get(link.ContentDocumentId).add(link.LinkedEntityId);
            docTitles.put(link.ContentDocumentId, link.ContentDocument.Title);
        }
        if (docToEntityIds.isEmpty()) {
            return;
        }

        Set<Id> originalOwnerIds = new Set<Id>();
        for (String ownerId : originalOwnerByAccountId.values()) {
            originalOwnerIds.add((Id) ownerId);
        }

        Map<Id, Set<Id>> docToUserIds = new Map<Id, Set<Id>>();
        for (ContentDocumentLink userLink : [
            SELECT ContentDocumentId, LinkedEntityId
            FROM ContentDocumentLink
            WHERE ContentDocumentId IN :docToEntityIds.keySet()
            AND LinkedEntityId IN :originalOwnerIds
        ]) {
            if (!docToUserIds.containsKey(userLink.ContentDocumentId)) {
                docToUserIds.put(userLink.ContentDocumentId, new Set<Id>());
            }
            docToUserIds.get(userLink.ContentDocumentId).add(userLink.LinkedEntityId);
        }

        List<ContentDocument> updates = new List<ContentDocument>();
        Map<Id, String> accountByDocumentId = new Map<Id, String>();
        Map<Id, String> titleByDocumentId = new Map<Id, String>();

        for (Id documentId : docToEntityIds.keySet()) {
            Id targetAccountId;
            for (Id entityId : docToEntityIds.get(documentId)) {
                Id accountId = entityId;
                if (entityId.getSObjectType() == Contact.SObjectType) {
                    accountId = contactToAccountId.get(entityId);
                } else if (entityId.getSObjectType() == Opportunity.SObjectType) {
                    accountId = opportunityToAccountId.get(entityId);
                }

                String originalOwner = accountId == null ? null : originalOwnerByAccountId.get(String.valueOf(accountId));
                if (accountId != null && !String.isBlank(originalOwner) &&
                    docToUserIds.containsKey(documentId) &&
                    docToUserIds.get(documentId).contains((Id) originalOwner)) {
                    targetAccountId = accountId;
                    break;
                }
            }

            if (targetAccountId == null) {
                chunkRows.add(buildRow( stageKey, 'Skipped', documentId, docTitles.get(documentId), null, null, 'No matching original owner link was found for this file.'));
                continue;
            }

            Id targetOwnerId = resolveTargetOwnerIdForAccountId(targetAccountId, state);
            if (targetOwnerId == null) {
                failureCount++;
                chunkRows.add(buildRow(stageKey, 'Failed', documentId, docTitles.get(documentId), targetAccountId, accountNameById.get(String.valueOf(targetAccountId)), 'No target owner mapping was found for this file.'));
                continue;
            }

            updates.add(new ContentDocument(Id = documentId, OwnerId = targetOwnerId));
            accountByDocumentId.put(documentId, String.valueOf(targetAccountId));
            titleByDocumentId.put(documentId, docTitles.get(documentId));
        }

        List<Database.SaveResult> results = Database.update(updates, false);
        Integer index = 0;
        for (Database.SaveResult saveResult : results) {
            ContentDocument pendingDoc = updates[index];
            Id accountId = accountByDocumentId.containsKey(pendingDoc.Id) ? (Id) accountByDocumentId.get(pendingDoc.Id) : null;
            String accountName = accountId == null ? null : accountNameById.get(String.valueOf(accountId));
            if (saveResult.isSuccess()) {
                successCount++;
                chunkRows.add(buildRow(stageKey, 'Success', pendingDoc.Id, titleByDocumentId.get(pendingDoc.Id), accountId, accountName, 'File owner reassigned.'));
            } else {
                failureCount++;
                chunkRows.add(buildRow(stageKey, 'Failed', pendingDoc.Id, titleByDocumentId.get(pendingDoc.Id), accountId, accountName, collectErrors(saveResult.getErrors())));
            }
            index++;
        }
    }

    //Removes Account Team Member rows that represent the original owner after reassignment.
    private void processAccountTeams(List<Account> scope, List<AccountReassignmentStore.ResultRow> chunkRows) {
        Set<Id> accountIds = new Map<Id, Account>(scope).keySet();
        Set<Id> originalOwnerIds = new Set<Id>();
        for (String ownerId : originalOwnerByAccountId.values()) {
            originalOwnerIds.add((Id) ownerId);
        }

        List<AccountTeamMember> deletes = new List<AccountTeamMember>();
        List<SObject> pendingRecords = new List<SObject>();
        for (AccountTeamMember teamMember : [
            SELECT Id, UserId, AccountId, User.Name
            FROM AccountTeamMember
            WHERE AccountId IN :accountIds
            AND UserId IN :originalOwnerIds
        ]) {
            String originalOwner = originalOwnerByAccountId.get(String.valueOf(teamMember.AccountId));
            if (String.valueOf(teamMember.UserId) == originalOwner) {
                deletes.add(teamMember);
                pendingRecords.add(teamMember);
            } else {
                chunkRows.add(buildRow(stageKey, 'Skipped', teamMember.Id, teamMember.User.Name, teamMember.AccountId, accountNameById.get(String.valueOf(teamMember.AccountId)), 'Account team member did not match the original account owner.'));
            }
        }

        handleDeleteResults(Database.delete(deletes, false), pendingRecords, chunkRows);
    }

    //Removes Opportunity Team Member rows that still point to the original owner after reassignment.
    private void processOpportunityTeams(List<Account> scope, List<AccountReassignmentStore.ResultRow> chunkRows) {
        Set<Id> accountIds = new Map<Id, Account>(scope).keySet();
        Set<Id> originalOwnerIds = new Set<Id>();
        for (String ownerId : originalOwnerByAccountId.values()) {
            originalOwnerIds.add((Id) ownerId);
        }

        Map<Id, Id> opportunityToAccountId = new Map<Id, Id>();
        for (Opportunity opp : [SELECT Id, AccountId FROM Opportunity WHERE AccountId IN :accountIds]) {
            opportunityToAccountId.put(opp.Id, opp.AccountId);
        }

        List<OpportunityTeamMember> deletes = new List<OpportunityTeamMember>();
        List<SObject> pendingRecords = new List<SObject>();
        for (OpportunityTeamMember teamMember : [
            SELECT Id, UserId, OpportunityId, Opportunity.AccountId, User.Name
            FROM OpportunityTeamMember
            WHERE OpportunityId IN :opportunityToAccountId.keySet()
            AND UserId IN :originalOwnerIds
        ]) {
            Id accountId = opportunityToAccountId.get(teamMember.OpportunityId);
            String originalOwner = accountId == null ? null : originalOwnerByAccountId.get(String.valueOf(accountId));
            if (!String.isBlank(originalOwner) && String.valueOf(teamMember.UserId) == originalOwner) {
                deletes.add(teamMember);
                pendingRecords.add(teamMember);
            } else {
                chunkRows.add(buildRow(stageKey, 'Skipped', teamMember.Id, teamMember.User.Name, accountId, accountId == null ? null : accountNameById.get(String.valueOf(accountId)), 'Opportunity team member did not match the original account owner.'));
            }
        }

        handleDeleteResults(Database.delete(deletes, false), pendingRecords, chunkRows);
    }

    //Convenience overload for update-result handling when only contact-to-account mapping is needed.
    private void handleUpdateResults(
        List<Database.SaveResult> results,
        List<SObject> pendingRecords,
        List<AccountReassignmentStore.ResultRow> chunkRows,
        Map<Id, Id> contactToAccountId
    ) {
        handleUpdateResults(results, pendingRecords, chunkRows, contactToAccountId, new Map<Id, Id>());
    }

    //Converts DML update results into workbook rows while preserving record-to-result ordering.
    private void handleUpdateResults(
        List<Database.SaveResult> results,
        List<SObject> pendingRecords,
        List<AccountReassignmentStore.ResultRow> chunkRows,
        Map<Id, Id> contactToAccountId,
        Map<Id, Id> opportunityToAccountId
    ) {
        if (results == null) {
            return;
        }

        Integer index = 0;
        for (Database.SaveResult saveResult : results) {
            SObject pending = pendingRecords[index];
            Id accountId = resolveAccountForPendingRecord(pending, contactToAccountId, opportunityToAccountId);
            String accountName = accountId == null ? null : accountNameById.get(String.valueOf(accountId));
            String recordName = extractRecordName(pending);
            if (saveResult.isSuccess()) {
                successCount++;
                chunkRows.add(buildRow(stageKey, 'Success', (Id) pending.get('Id'), recordName, accountId, accountName, 'Ownership updated successfully.'));
            } else {
                failureCount++;
                chunkRows.add(buildRow(stageKey, 'Failed', (Id) pending.get('Id'), recordName, accountId, accountName, collectErrors(saveResult.getErrors())));
            }
            index++;
        }
    }

    //Converts DML delete results into workbook rows for team-member cleanup stages.
    private void handleDeleteResults(
        List<Database.DeleteResult> results,
        List<SObject> pendingRecords,
        List<AccountReassignmentStore.ResultRow> chunkRows
    ) {
        if (results == null) {
            return;
        }

        Integer index = 0;
        for (Database.DeleteResult deleteResult : results) {
            SObject pending = pendingRecords[index];
            Id accountId;
            String recordName;
            Id recordId;

            if (pending instanceof AccountTeamMember) {
                AccountTeamMember teamMember = (AccountTeamMember) pending;
                accountId = teamMember.AccountId;
                recordName = teamMember.User.Name;
                recordId = teamMember.Id;
            } else {
                OpportunityTeamMember teamMember = (OpportunityTeamMember) pending;
                accountId = teamMember.Opportunity.AccountId;
                recordName = teamMember.User.Name;
                recordId = teamMember.Id;
            }

            if (deleteResult.isSuccess()) {
                successCount++;
                chunkRows.add(buildRow(stageKey, 'Success', recordId, recordName, accountId, accountNameById.get(String.valueOf(accountId)), 'Team member removed.'));
            } else {
                failureCount++;
                chunkRows.add(buildRow(stageKey, 'Failed', recordId, recordName, accountId, accountNameById.get(String.valueOf(accountId)), collectErrors(deleteResult.getErrors())));
            }
            index++;
        }
    }

    //Resolves a Task or Event reference path back to its owning Account Id.
    private Id resolveAccountId(Id whatId, Id whoId, Map<Id, Id> contactToAccountId, Map<Id, Id> opportunityToAccountId) {
        if (whatId != null && whatId.getSObjectType() == Account.SObjectType) {
            return whatId;
        }
        if (whatId != null && whatId.getSObjectType() == Opportunity.SObjectType) {
            return opportunityToAccountId.get(whatId);
        }
        if (whoId != null && whoId.getSObjectType() == Contact.SObjectType) {
            return contactToAccountId.get(whoId);
        }
        return null;
    }

    //Resolves the target owner for one account row based on the active reassignment mode.
    private Id resolveTargetOwnerIdForAccount(Account acc, AccountReassignmentStore.JobState state) {
        if (state == null) {
            return null;
        }
        if (state.mode == 'ACCOUNT_USER_SELECTION') {
            return resolveMappedOwnerIdByAccount(acc.Id, state);
        }
        return state.newOwnerId;
    }

    //Resolves the target owner for downstream child stages using the saved impacted-account map from the account stage.
    private Id resolveTargetOwnerIdForAccountId(Id accountId, AccountReassignmentStore.JobState state) {
        if (accountId == null) {
            return null;
        }
        if (targetOwnerByAccountId != null && targetOwnerByAccountId.containsKey(String.valueOf(accountId))) {
            return (Id) targetOwnerByAccountId.get(String.valueOf(accountId));
        }
        if (state != null && state.mode == 'ACCOUNT_USER_SELECTION') {
            return resolveMappedOwnerIdByAccount(accountId, state);
        }
        return state == null ? null : state.newOwnerId;
    }

    //Resolves a mapped owner directly from the validated account-to-user selections stored in job state.
    private Id resolveMappedOwnerIdByAccount(Id accountId, AccountReassignmentStore.JobState state) {
        if (accountId == null || state == null || state.requestedOwnerByAccountId == null) {
            return null;
        }
        String ownerId = state.requestedOwnerByAccountId.get(String.valueOf(accountId));
        return String.isBlank(ownerId) ? null : (Id) ownerId;
    }

    //Resolves the parent Account for a pending record so the result workbook can show business context.
    private Id resolveAccountForPendingRecord(SObject pending, Map<Id, Id> contactToAccountId, Map<Id, Id> opportunityToAccountId) {
        if (pending instanceof Account) {
            return ((Account) pending).Id;
        }
        if (pending instanceof Opportunity) {
            return ((Opportunity) pending).AccountId;
        }
        if (pending instanceof Contact) {
            return ((Contact) pending).AccountId;
        }
        if (pending instanceof Task) {
            Task taskRecord = (Task) pending;
            return resolveAccountId(taskRecord.WhatId, taskRecord.WhoId, contactToAccountId, opportunityToAccountId);
        }
        if (pending instanceof Event) {
            Event eventRecord = (Event) pending;
            return resolveAccountId(eventRecord.WhatId, eventRecord.WhoId, contactToAccountId, opportunityToAccountId);
        }
        return null;
    }

    //Extracts the display name/subject used in the generated result workbook.
    private String extractRecordName(SObject recordRow) {
        if (recordRow instanceof Account) {
            return ((Account) recordRow).Name;
        }
        if (recordRow instanceof Opportunity) {
            return ((Opportunity) recordRow).Name;
        }
        if (recordRow instanceof Contact) {
            return ((Contact) recordRow).Name;
        }
        if (recordRow instanceof Task) {
            return ((Task) recordRow).Subject;
        }
        if (recordRow instanceof Event) {
            return ((Event) recordRow).Subject;
        }
        return String.valueOf(recordRow.Id);
    }

    //Flattens one or more DML errors into a readable workbook message.
    private String collectErrors(List<Database.Error> errors) {
        List<String> messages = new List<String>();
        for (Database.Error dbError : errors) {
            messages.add(dbError.getMessage());
        }
        return String.join(messages, ' | ');
    }

    //Builds a normalized result row consumed later by the consolidated workbook.
    private AccountReassignmentStore.ResultRow buildRow(
        String stageKey,
        String status,
        Id recordId,
        String recordName,
        Id accountId,
        String accountName,
        String message
    ) {
        AccountReassignmentStore.ResultRow row = new AccountReassignmentStore.ResultRow();
        row.stageKey = stageKey;
        row.status = status;
        row.recordId = recordId == null ? null : String.valueOf(recordId);
        row.recordName = recordName;
        row.accountId = accountId == null ? null : String.valueOf(accountId);
        row.accountName = accountName;
        row.message = message;
        return row;
    }
}

