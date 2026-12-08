# Service Process Intake Details

A Lightning web component for Case record pages. It shows submitted Service Process Studio answers in their original groups and order. Admins can keep answers read-only or allow agents to edit eligible answers.

[![Deploy to Salesforce](https://raw.githubusercontent.com/afawcett/githubsfdeploy/master/deploy.png)](https://githubsfdeploy.herokuapp.com/?owner=nhelterbrand&repo=service-process-intake-details&ref=v1.0.1)

![Service Process Intake Details showing the Equipment Details group with its saved answers and an Edit button](docs/images/service-process-intake-details.jpg)

## Prerequisites

- A Salesforce org that supports API 68.0 with Service Process Studio enabled and a process that creates Cases linked to Service Catalog Requests.
- An authenticated target org and permission to deploy metadata. The source ZIP instructions use Salesforce CLI.
- The applicable Salesforce licenses, Studio permissions, and record and field access for each user. Users need read access to the Case, linked request, and relevant catalog definitions and attributes. Editors also need edit access to the Case and request. The included permission sets grant component-specific access.

## Deploy from GitHub

The **Deploy to Salesforce** button opens Andy Fawcett's hosted tool with release `v1.0.1` selected. Use a sandbox with Service Process Studio configured, sign in to Salesforce, and review the selected org and metadata before deploying. The hosted deployment has yet to be verified for this release. Use the source ZIP instructions below to validate the metadata and run the Apex tests before deploying.

## Install from source ZIP

Download the source ZIP from GitHub Releases, extract it, and run the following commands from the directory containing `sfdx-project.json`. Replace `my-studio-org` with your target alias. Start with a sandbox that has Service Process Studio configured.

```sh
sf project deploy start --dry-run --manifest manifest/package.xml \
  --target-org my-studio-org --test-level RunSpecifiedTests \
  --tests ServiceProcessIntakeControllerTest

sf project deploy start --manifest manifest/package.xml \
  --target-org my-studio-org --test-level RunSpecifiedTests \
  --tests ServiceProcessIntakeControllerTest
```

The manifest deploys the LWC, Apex controller and tests, two permission sets, and two custom permissions.

## Configure a Case page

1. In Setup, assign **Service Process Intake Viewer** to users who should see the component. For agents who should edit answers, assign **Service Process Intake Editor** in addition to Viewer.
2. In Lightning App Builder, open a Case record page and add **Service Process Intake Details**. Set the properties below, then save and activate the page for the appropriate users.
3. Open a Case created by a configured Studio process. Compare groups and values with standard Case Details. For an editable placement, verify that an authorized user can save an eligible answer and see it after reloading.

**Editing requires both the user permissions and the page configuration.** The agent needs both permission sets and the relevant Salesforce record and field access. On that Case FlexiPage, set **Edit mode** to **Allow updates** or **Allow updates in selected statuses**. In selected-status mode, the current Case status must be on the configured list. A page configured as **Read only** stays read-only for agents with both sets.

| Property | Behavior |
| --- | --- |
| Edit mode | **Read only** by default. Choose **Allow updates** or **Allow updates in selected statuses** to enable eligible edits. |
| Editable Case statuses | Enter comma-separated status API values, for example `New, In Progress`. Used in selected-status mode. A blank or invalid list leaves the panel read-only. |
| Header text | Defaults to **Service Process Intake Details**. |
| Success toast text | Defaults to **Case Details successfully saved**. |
| Error toast text | Defaults to **Case Details could not be saved**. Salesforce error details appear when available. |

For an existing placement, check the saved text properties in App Builder when upgrading. Defaults are set on the component's App Builder properties.

The editor supports eligible text, long text, number, currency, checkbox, date, and single-select picklist attributes. Field mappings to Case and Service Catalog Request are supported. Extended and dependent picklists are displayed read-only when their saved values are available.

The App Builder properties control editing on each page. Apex checks edit entitlement, record access, field access, and stale changes before saving to the existing request. After a successful save, the component notifies Lightning Data Service about the updated records and requests a page refresh.

## Run unit tests

```sh
npm ci
npm test -- -- --runInBand
```

The Salesforce validation command above runs the Apex tests in the target org.
