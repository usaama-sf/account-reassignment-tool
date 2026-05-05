# Account Reassignment Tool

Reusable Salesforce project structure for an Account Reassignment Tool built with Apex and LWC.

## Overview

This packaged project is centered around two public reassignment modes:

- `Move All`
  Move all accounts from one old owner to one new owner.
- `Account/User CSV Move`
  Upload a CSV of `Account Id, User Id` pairs so each account can move to a different target user.

The packaged source is intentionally generic. It does not assume Sold-To / Ship-To relationships, account-role hierarchies, or SAP-based expansion logic.

## Project Structure

```text
account-reassignment-tool/
├── README.md
├── sfdx-project.json
├── manifest/
│   └── package.xml
├── docs/
│   └── Functional and Technical Doc.docx
└── force-app/
    └── main/
        └── default/
            ├── classes/
            │   ├── AccountReassignmentBatch.cls
            │   ├── AccountReassignmentBatch.cls-meta.xml
            │   ├── AccountReassignmentController.cls
            │   ├── AccountReassignmentController.cls-meta.xml
            │   ├── AccountReassignmentControllerTest.cls
            │   ├── AccountReassignmentControllerTest.cls-meta.xml
            │   ├── AccountReassignmentStore.cls
            │   ├── AccountReassignmentStore.cls-meta.xml
            │   ├── AccountReassignmentStoreTest.cls
            │   └── AccountReassignmentStoreTest.cls-meta.xml
            └── lwc/
                └── accountReassignmentTool/
                    ├── accountReassignmentTool.css
                    ├── accountReassignmentTool.html
                    ├── accountReassignmentTool.js
                    └── accountReassignmentTool.js-meta.xml
```

## Key Components

### Apex

- `AccountReassignmentController.cls`
  - validates uploaded CSV content
  - starts async reassignment jobs
  - returns progress status
  - returns workbook download details

- `AccountReassignmentBatch.cls`
  - processes reassignment in stages
  - updates accounts, opportunities, contacts, activities, linked files, and owner-aligned team rows
  - supports both single-target and per-account target-user mapping

- `AccountReassignmentStore.cls`
  - persists job state in `ContentVersion`
  - stores row-level stage results
  - builds the final multi-tab Excel workbook
  - emails the workbook to the submitting user

### LWC

- `accountReassignmentTool`
  - exposes the two public reassignment modes
  - validates uploads before start
  - polls async batch progress
  - swaps the top action area from `Start Reassignment` to `Download Result Workbook` once the workbook is ready

### Tests

- `AccountReassignmentControllerTest.cls`
  - covers validation, move-all flow, and account/user CSV flow
- `AccountReassignmentStoreTest.cls`
  - covers persisted state, workbook generation, and email/workbook lifecycle

## Generic Design Notes

- The packaged implementation treats the reassignment set as explicit accounts rather than as a hierarchy-specific account model.
- Child records move only when their ownership matches the original account-owner relationship captured before account reassignment.
- Account Team Members and Opportunity Team Members are removed only when they still point to the original owner being replaced.
- The batch does not automatically expand uploaded rows into other related accounts. If an org needs hierarchy expansion, that should be added as a separate configurable rule layer.

## Edge Cases Covered

- invalid Account Id format in CSV
- invalid User Id format in CSV
- inactive or missing target users
- duplicate account rows mapped to different users in account/user CSV mode
- accounts already owned by the target user
- jobs with no impacted records after account-stage filtering
- workbook tabs with no success or failure rows
- large-volume reassignment handled through staged async batch execution instead of synchronous LWC chaining

## Assumptions

- the org allows ownership changes for the target records
- the running user has access to the affected accounts and related records
- any org-specific validation rules or required fields on related objects are already understood and tested in the destination org
- an org-wide email address is available for outbound workbook delivery, based on the current implementation in `AccountReassignmentStore.cls`

## Suggestions For Broader Reuse

- move email configuration into custom metadata or custom settings
- externalize any org-specific record filters into a helper or strategy class
- add an optional extension point for parent-child account expansion if some orgs need hierarchy behavior
- add more negative tests for org-specific validation rules if the target org has required custom fields on related objects
- if desired, remove the internal one-owner CSV methods from the controller and keep only the two public modes documented here

## Deployment

Deploy source:

```bash
sf project deploy start --source-dir force-app
```

Run tests:

```bash
sf apex run test --tests AccountReassignmentControllerTest,AccountReassignmentStoreTest --result-format human
```

## Documentation

Detailed functional and technical notes are included in:

- `docs/Functional and Technical Doc.docx`
