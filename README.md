# Account Reassignment Tool

🚀 Reusable Salesforce project structure for a bulk Account Reassignment Tool built with Apex and LWC.

## Overview

This packaged project is centered around two public reassignment modes:

- `Move All`
  Move all Accounts from one old owner to one new owner.
- `Account/User CSV Move`
  Upload a CSV of `Account Id, User Id` pairs so each Account can move to a different target user.

The packaged source is intentionally generic. It does not assume Sold-To / Ship-To relationships, account-role hierarchies, or SAP-based expansion logic.

## Repository

GitHub: [usaama-sf/account-reassignment-tool](https://github.com/usaama-sf/account-reassignment-tool)

## Project Structure

```text
account-reassignment-tool/
|-- README.md
|-- sfdx-project.json
|-- manifest/
|   `-- package.xml
|-- docs/
|   `-- Functional and Technical Doc.docx
`-- force-app/
    `-- main/
        `-- default/
            |-- classes/
            |   |-- AccountReassignmentBatch.cls
            |   |-- AccountReassignmentBatch.cls-meta.xml
            |   |-- AccountReassignmentController.cls
            |   |-- AccountReassignmentController.cls-meta.xml
            |   |-- AccountReassignmentControllerTest.cls
            |   |-- AccountReassignmentControllerTest.cls-meta.xml
            |   |-- AccountReassignmentStore.cls
            |   |-- AccountReassignmentStore.cls-meta.xml
            |   |-- AccountReassignmentStoreTest.cls
            |   `-- AccountReassignmentStoreTest.cls-meta.xml
            |-- lwc/
            |   `-- accountReassignmentTool/
            |       |-- accountReassignmentTool.css
            |       |-- accountReassignmentTool.html
            |       |-- accountReassignmentTool.js
            |       `-- accountReassignmentTool.js-meta.xml
```

## Key Components

### Apex

- `AccountReassignmentController.cls`
  Validates uploaded CSV content, starts async reassignment jobs, returns progress status, and returns workbook download details.

- `AccountReassignmentBatch.cls`
  Processes reassignment in stages and updates Accounts, Opportunities, Contacts, Activities, linked files, and owner-aligned team rows.

- `AccountReassignmentStore.cls`
  Persists job state in `ContentVersion`, stores stage results, builds the final multi-tab Excel workbook, and emails the workbook to the submitting user.

### LWC

- `accountReassignmentTool`
  Exposes the two public reassignment modes, validates uploads before start, polls async batch progress, and swaps the top action area from `Start Reassignment` to `Download Result Workbook` once the workbook is ready.
  The component can be used through a Lightning Component Tab, on a Lightning App Page, or by dragging it onto a Lightning page in App Builder.

### Tests

- `AccountReassignmentControllerTest.cls`
  Covers validation, move-all flow, and account/user CSV flow.
- `AccountReassignmentStoreTest.cls`
  Covers persisted state, workbook generation, and email/workbook lifecycle.

## Generic Design Notes

- The packaged implementation treats the reassignment set as explicit Accounts rather than a hierarchy-specific account model.
- Child records move only when their ownership matches the original account-owner relationship captured before Account reassignment.
- Account Team Members and Opportunity Team Members are removed only when they still point to the original owner being replaced.
- The batch does not automatically expand uploaded rows into other related Accounts. If an org needs hierarchy expansion, that should be added as a separate configurable rule layer.

## Edge Cases Covered

- Invalid Account Id format in CSV.
- Invalid User Id format in CSV.
- Inactive or missing target users.
- Duplicate Account rows mapped to different users in account/user CSV mode.
- Accounts already owned by the target user.
- Jobs with no impacted records after account-stage filtering.
- Workbook tabs with no success or failure rows.
- Large-volume reassignment handled through staged async batch execution instead of synchronous LWC chaining.

## Org Prerequisites

Before using the tool in a target Salesforce org, confirm these features are enabled:

- `Account Teams`
- `Opportunity Teams`

These features are important because the reassignment batch also evaluates and cleans up owner-aligned Account Team Member and Opportunity Team Member rows.

## Access Setup

After deployment, create a custom Lightning tab in Salesforce Setup and make sure the users who will open the tool have access to it.

The component can also be exposed without a tab by adding it to a `Lightning App Page`, `Home Page`, or another supported Lightning page through App Builder drag-and-drop.

You can grant this through either:

- a `Profile`
- a `Permission Set`

Recommended Salesforce setup steps:

1. Deploy the project source or manifest.
2. Go to `Setup -> Tabs`.
3. In `Lightning Component Tabs`, click `New`.
4. Select the `accountReassignmentTool` Lightning component.
5. Enter the label `Account Reassignment Tool`.
6. Choose a tab style and save.
7. Go to `Setup -> Permission Sets` or `Setup -> Profiles`.
8. Open the target Permission Set or Profile.
9. Go to `Custom Tab Settings`.
10. Find `Account Reassignment Tool`.
11. Set the tab to `Default On` or `Available`.
12. Add the tab to the target Lightning App navigation if needed.

Without tab access, users may have the component deployed but still not see the tool in app navigation.

## Installation

### Option 1: Clone with Git and deploy with Salesforce CLI

```bash
git clone https://github.com/usaama-sf/account-reassignment-tool.git
cd account-reassignment-tool
sf org login web --alias my-org
sf project deploy start --source-dir force-app --target-org my-org
```

### Option 2: Deploy using the manifest

```bash
git clone https://github.com/usaama-sf/account-reassignment-tool.git
cd account-reassignment-tool
sf org login web --alias my-org
sf project deploy start --manifest manifest/package.xml --target-org my-org
```

### Run tests

```bash
sf apex run test --tests AccountReassignmentControllerTest,AccountReassignmentStoreTest --result-format human --target-org my-org
```

### Post-deployment checklist

1. Enable `Account Teams` and `Opportunity Teams` in the target org.
2. Create the `Account Reassignment Tool` Lightning Component tab in `Setup -> Tabs`.
3. Grant tab access through a Profile or Permission Set.
4. Add the tab to the required Lightning App navigation.
5. Open the tool and validate both reassignment modes.
6. Confirm an `Organization-Wide Email Address` exists for email sending and that `IsAllowAllProfiles` is enabled as `true`.
7. Confirm outbound email settings if workbook attachments should be emailed to submitters.

## Assumptions

- The org allows ownership changes for the target records.
- The running user has access to the affected Accounts and related records.
- Any org-specific validation rules or required fields on related objects are already understood and tested in the destination org.
- An `Organization-Wide Email Address` or valid outbound email configuration is available for workbook delivery, based on the current implementation in `AccountReassignmentStore.cls`.
- The selected `Organization-Wide Email Address` should have `IsAllowAllProfiles = true` so email sending is not blocked for the running user profile.

## Suggestions For Broader Reuse

- Move email configuration into Custom Metadata or Custom Settings. ⚙️
- Externalize any org-specific record filters into a helper or strategy class.
- Add an optional extension point for parent-child Account expansion if some orgs need hierarchy behavior.
- Add more negative tests for org-specific validation rules if the target org has required custom fields on related objects.
- If desired, remove the internal one-owner CSV methods from the controller and keep only the two public modes documented here.

## Documentation

Detailed functional and technical notes are included in:

- `docs/Functional and Technical Doc.docx` 📘
