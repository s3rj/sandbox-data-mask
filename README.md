# sandbox-data-mask

[![CI](https://github.com/s3rj/sandbox-data-mask/actions/workflows/ci.yml/badge.svg)](https://github.com/s3rj/sandbox-data-mask/actions/workflows/ci.yml)
![Apex on API 68.0](https://img.shields.io/badge/Apex-API%2068.0-00A1E0)
![71 tests, 96% coverage](https://img.shields.io/badge/tests-71%20passing%2C%2096%25%20coverage-brightgreen)
[![MIT License](https://img.shields.io/badge/license-MIT-lightgrey)](LICENSE)

Deterministic PII masking for Salesforce sandboxes, driven by custom metadata: a setup screen where choosing the fields is ticking boxes, a rehearsal that tries the fake values against your own validation rules and flows before anything is kept, a post-refresh hook so a sandbox is clean before the first tester logs in, a coverage audit so the rules keep up with the schema, and an audit trail so compliance can see what was done and when.

**At a glance**

- **The problem:** a refreshed sandbox is a copy of production, customer data included, and the one-off script that was supposed to scrub it stopped matching the schema two releases ago.
- **What this is:** an Apex batch driven by `Mask_Rule__mdt` that replaces personal data with deterministic fakes, refuses to run anywhere but a sandbox, audits its own coverage against the schema, and writes a run record per object; a Lightning screen that turns ticked fields into rules; and a rehearsal that masks a sample, lets the org's own automation judge it, and rolls it back.
- **Proof:** 71 tests, 96% coverage, validated in a Developer Edition org on API 68.0; the coverage audit ran live against that org's schema (its report is below); and in scratch orgs the Mask Setup tab deployed real rules, a rehearsal caught a validation rule and a failing flow before anything was kept, and full runs executed over seeded records (the screenshots below).
- **Try it:** deploy, assign `Sandbox_Data_Mask_Admin`, open the **Mask Setup** tab anywhere, then in a sandbox press **Rehearse** and run `scripts/apex/run-mask.apex`.
- **Where to look first:** `MaskStrategies` (the nine strategies, deterministic through `Deterministic`), `MaskPlan` (validation against the describe before anything is queued), `SandboxDataMaskBatch` (bulk-safe partial-success update and the chain), `MaskRehearsal` (savepoint, save, verdicts, rollback), `MaskRuleWriter` (selections to custom metadata through the Apex Metadata API), `MaskCoverageAudit` (type, name, and compliance-categorization signals), and `SandboxDataMaskBatchTest` for the end-to-end run.

## What admins see

Taken in scratch orgs, which count as sandboxes. The first three are a demo `Patient__c` object with six custom fields of personal data, a validation rule on its phone format, a record-triggered flow, and a trigger; the rest are one `SandboxDataMaskRunner.run()` over 370 seeded records.

**Choosing the fields.** The Mask Setup tab lists an object's fields with the ones that look like personal data flagged, why, and a strategy already chosen. One click selects them all; Save turns the ticks into Mask Rule records.

![The Mask Setup tab on the Patient object: six custom fields ticked, each with the reason it was flagged (its name, its type, or its compliance categorization) and a suggested strategy, and a Save 6 changes button](docs/images/mask-setup.png)

**Rehearsing.** Fifty patients were masked, saved, and rolled back. The org's validation rule rejected the fake phone numbers, the rehearsal tried Scramble on that field and found it passes, and a flow turned out to fail on the records that got that far. Nothing was kept.

![A rehearsal result: 50 of 50 sampled records would be rejected; 46 by a validation rule on Emergency_Phone__c, with the advice that Scramble passes on this sample; 4 by a failing record-triggered flow, named in the message; and the flow and trigger that run on every masked record](docs/images/rehearsal.png)

**After the fix.** The phone rule switched to Scramble on the same screen and the flow repaired, the same rehearsal passes, and still lists what will run on every masked record.

![The same rehearsal after the fix: all 50 sampled records save with their masked values; the flow and the trigger are still listed](docs/images/rehearsal-conforms.png)

**The run list.** One Mask Run per object, in rule order, with record counts and the run group that ties them together.

![The Mask Runs list view: Contact 180, Lead 90, Account 41, Case 62, all Completed with 0 failed, sharing one run group](docs/images/mask-runs.png)

**The bell.** When the last object finishes, the user who started the run, or who requested the refresh, gets a notification with the totals.

![A Salesforce notification reading "Sandbox data mask finished: 4 objects, 373 records masked. Open Mask Runs for the details."](docs/images/notification.png)

**One run.** Which fields were masked, how many records, how many failed, and the batch job id for Setup > Apex Jobs.

![A Mask Run record: Contact, Completed, 180 records processed, 0 failed, fields masked FirstName, LastName, Email, Phone, MobilePhone, MailingStreet](docs/images/mask-run-record.png)

**A masked contact.** Name, phones, email, and street are fakes; city, state, and account are untouched because no rule targets them. The same input always produces the same fake, so two contacts who shared a street before the run still share one after it.

![A Contact record after masking: a fake name, fake phone numbers, a fake example.org email, and a fake street with the real city and state](docs/images/masked-contact.png)

## Why an org needs it

A refreshed Full or Partial sandbox is a copy of production: customer names, emails, phone numbers, addresses, and whatever else lives in custom fields, readable by every developer, tester, contractor, and offshore partner with a login. Salesforce only neuters User emails. Privacy frameworks (GDPR, CCPA, HIPAA) treat that copy as personal data, and auditors ask how it is protected. Most teams cover the gap with an anonymous Apex script someone wrote once, that nobody re-runs after a refresh, and that silently stops covering the field that was added last quarter.

## What your org gets

- **A sandbox that is clean before anyone logs in.** Pick `MaskPostCopy` as the Apex class when creating or refreshing a sandbox and the mask runs the moment the copy finishes. No ticket, no reminder, no window where the data is exposed.
- **Fields chosen by ticking them.** The **Mask Setup** tab lists every maskable field of an object, flags the ones that look like personal data (custom fields included: by type, by name, by the compliance categorization on the field), and suggests a strategy for each. Tick, save, done: no custom metadata record to fill in by hand, and a new custom field is one tick away from being masked.
- **A rehearsal against your own automation.** Before a run, **Rehearse** masks a sample, saves it inside a savepoint so every validation rule, record-triggered flow, trigger, and duplicate rule judges the fake values for real, reports what they reject and how many records, tries a shape-preserving strategy where a format rule objects, lists the flows and triggers that will fire on every masked record, and rolls everything back.
- **Rules admins own, in Setup.** Each `Mask_Rule__mdt` record names an object, a field, and a strategy. The rules are custom metadata, so they deploy and version with the rest of the org and reach every sandbox with its refresh; set them up in production.
- **Test data that still works.** Every fake is derived from the original value and a per-org salt, so the same customer gets the same fake name, email, and phone on the Contact, the Lead, and the Case, in every run and after every refresh. Duplicate rules, reports, and testers' scripts keep behaving; nothing about the original can be recovered without the salt.
- **A coverage audit after every schema change.** `MaskCoverageAudit` lists fields that look like personal data but have no rule: by type (Email, Phone, Encrypted Text), by name (`Birthdate`, `SSN__c`, `Home_Address__c`), and by the Compliance Categorization and Data Sensitivity Level your admins already record on fields in Setup. Run it in production before the refresh; it reads the schema, not the data.
- **A preview before the batch.** `MaskPreview` shows before-and-after values for a handful of records, so a wrong strategy is caught on five records instead of five hundred thousand.
- **A heads-up when it is done.** The user who started the run gets a Lightning bell notification (desktop and mobile) with the totals: objects, records masked, failures. A run started by the post-copy hook has no person behind it, so everyone who holds the `Sandbox_Data_Mask_Admin` permission set is told instead. Email would not arrive from most sandboxes; this does.
- **Evidence for the auditors.** One `Mask_Run__c` record per object per run, grouped by run: fields masked, records processed and failed, batch job id, timings, and the first 25 record-level errors. The **Recent Runs** and **Runs With Errors** list views on the Mask Runs tab are the review screen.
- **It cannot touch production.** `Organization.IsSandbox` is checked before anything is queued and again inside the batch; the preview refuses too.
- **It fails fast on bad configuration.** Object and field names, updateability, nullability, and strategy/field-type compatibility are validated against the describe before the first batch is queued, so a typo in a rule is an error in the caller's face, not a half-masked sandbox.

## Strategies

| Strategy | Produces | Example |
|---|---|---|
| `FirstName` | A first name from a word list, chosen by the original value | `Alice` → `Priya` |
| `LastName` | A last name from a word list | `Smith` → `Okafor` |
| `Email` | `first.last.tag@example.{com,net,org}` (RFC 2606 reserved domains, so nothing can be delivered) | `alice@customer.test` → `ada.okafor.3f9a2c@example.org` |
| `Phone` | `(NXX) 555-01XX`, the block reserved for fiction | `602-555-1234` → `(480) 555-0147` |
| `Street` | House number plus a street from a word list | `1 Real Rd` → `4821 Juniper Boulevard` |
| `Scramble` | Same length, letters stay letters (case kept), digits stay digits, punctuation stays put | `ACME-00123 Co.` → `QZTR-84910 Lw.` |
| `Hash` | `h_` plus 16 hex characters: an opaque token that still joins | `secret` → `h_9c2f...` |
| `Fixed` | The rule's `Fixed Value`, or null when blank | `CEO` → `Redacted` |
| `Null` | Clears the field. The only strategy that works on non-text fields | `1985-04-12` → null |

Text strategies work on Text, Text Area, Long Text Area, Email, Phone, and URL fields and are truncated to the field's length. Records where the field is already blank are left blank unless the rule unchecks **Preserve Blank**.

## Install

```bash
sf project deploy start --target-org <sandbox>
sf org assign permset --name Sandbox_Data_Mask_Admin --target-org <sandbox>
```

The shipped rules cover the usual suspects: Contact and Lead names, emails, phones, and streets; Account phones and addresses; Case supplied name, email, and phone; Lead company (scrambled).

## Choose the fields

Open the **Mask Setup** tab (in the App Launcher once the permission set is assigned). It works in any org, production included, because it changes rules, not data:

1. Pick an object. The list offers every object that has rules, Account, Contact, Lead, Case, and every custom object; any other object opens by API name.
2. Fields with a rule come first, then the ones that look like personal data, each with the reason and a suggested strategy: the strategy named for the field's type or name where there is one, otherwise Scramble, which keeps a value's shape. A non-text field can only be cleared. **Select suggested** ticks them all; the filters narrow the list to suggestions, to masked fields, or to custom fields.
3. Change a strategy where you know better, and **Save**. The screen deploys the Mask Rule records through the Apex Metadata API and waits for them; a failed deployment rings your bell with the reason. Unticking a field switches its rule off without deleting it, and ticking it again brings the rule back as it was.

Saving needs **Customize Application**, like any other change to custom metadata. Without the screen, the same thing is one call: `MaskRuleWriter.addSuggested('Patient__c')` adds a rule for every flagged field of an object (`scripts/apex/add-suggested-rules.apex`). Rules are still ordinary records under **Setup > Custom Metadata Types > Mask Rule**, where Preserve Blank and Order live; the shipped layout shows every field:

![The Contact Email Mask Rule record in Setup: object, field, strategy Email, preserve blank, order, active](docs/images/mask-rule.png)

## Rehearse before you run

Fake data has to live with the org's own rules. A validation rule that wants a phone as `602-555-0100` rejects `(480) 555-0147`; a record-triggered flow that fires when an email changes fires for every masked record. The run saves with partial success, so a rejected record is simply left unmasked and listed in the run's errors, which is the wrong time to find out. In a sandbox, on the Mask Setup tab or from the CLI:

```bash
sf apex run --target-org <sandbox> --file scripts/apex/rehearse-mask.apex
```

```
Rehearsal of the active rules on Patient__c: 50 record(s) masked, saved, and rolled back. Nothing was kept.
  0 would save, 50 would be rejected because of their masked values.
  46 x FIELD_CUSTOM_VALIDATION_EXCEPTION on Emergency_Phone__c: Enter the emergency phone as 602-555-0100. (for example a02dh00000Skd1RAAR)
      Scramble on Emergency_Phone__c passes on this sample: it keeps each value's length, letters, digits, and punctuation. Switch the rule's strategy to Scramble.
  4 x FIELD_INTEGRITY_EXCEPTION: We can't save this record because the “Patient Contact Changed” process failed. Give your Salesforce admin these details. CANNOT_EXECUTE_FLOW_TRIGGER: This error occurred when the flow tried to create records: FIELD_INTEGRITY_EXCEPTION: Related To ID: id value of incorrect type: this record. (for example a02dh00000Skd1cAAB)
      A record-triggered flow fails on the masked record; the message names it. Fix the flow or give it a fault path, or deactivate it for the run.
  Runs on every masked Patient__c record: flow Patient_Contact_Changed (after save); apex trigger PatientTrigger (before update).
```

That is real output from the demo org in the screenshots. What it does, per object:

- **Saves the sample masked, inside a savepoint, the way the batch saves it** (system mode, partial success, duplicate rules allowed), collects the platform's verdict per record, and rolls back. The platform evaluates the rules, so there is no formula parser here to disagree with it.
- **Saves the same sample unchanged**, so a record that already cannot be saved as it is (old data that breaks a newer rule) is reported as existing data, not blamed on the mask.
- **Tries Scramble** on a text field that a rejection names, and says whether the rejection goes away. Scramble keeps length, letters, digits, and punctuation, which is what most format rules check.
- **Lists the active record-triggered flows and Apex triggers that run on an update of the object.** The ones that reject a record show up as errors; the ones that accept it and then act on it never do. In the demo org the repaired flow went on to create a task for each of the 60 patients during the real run, exactly as listed. Check that none of yours emails, texts, or syncs fake values somewhere they should not go.

The **Rehearse sandbox data mask** Flow action returns a conforms flag, the number of records blocked, and the report, so a flow can refuse to start a run that would not conform.

Its limits are the limits of a savepoint: a rehearsal samples (50 records by default, 200 at most), a rollback does not recall a platform event published immediately or reset an Apex static variable (which is why the masked save goes first), and validation rules themselves are exercised but not listed, because Apex cannot read them without the Tooling API.

## Run

Any of these:

```bash
sf apex run --target-org <sandbox> --file scripts/apex/run-mask.apex
```

```apex
Id firstRun = SandboxDataMaskRunner.run();
```

- **Flow:** add the Apex action **Run sandbox data mask** (optional input: batch size).
- **Automatically after every refresh:** in **Setup > Sandboxes**, when creating or refreshing a sandbox, set **Apex Class** to `MaskPostCopy`. The mask runs as soon as the copy finishes. Salesforce runs that class as its Automated Process user, not as the person who asked for the refresh, which is one reason every database operation here declares system mode; the bell goes to everyone who holds the admin permission set.

Progress is on the **Mask Runs** tab or with `scripts/soql/mask-runs.soql`. When the last object finishes, the bell rings: "Sandbox data mask finished: 4 objects, 12,340 records masked."

## Keep the rules honest

After a release that added fields, before the next refresh, in any org:

```bash
sf apex run --target-org <org> --file scripts/apex/audit-coverage.apex
```

```
23 field(s) look like personal data and have no active mask rule:
  Account.Fax                                 Phone           Phone field; name suggests personal data ("fax")
  Contact.Birthdate                           Date            name suggests personal data ("birthdate"); only the Null strategy fits a Date field
  Contact.HomePhone                           Phone           Phone field; name suggests personal data ("phone")
  Contact.OtherStreet                         Text Area       name suggests personal data ("street")
  ...
Add a Mask Rule for each one that should be masked (Setup > Custom Metadata Types > Mask Rule).
```

That is the shipped rule set against a fresh Developer Edition org: the audit finds what the rules miss, and the Mask Setup tab shows the same findings as ticks to make. By default it covers every object that has a rule, Account, Contact, Lead, Case, and every custom object; pass your own set with `MaskCoverageAudit.audit(new Set<String>{ 'Contact', 'Patient__c' })` on a big org. The Flow action **Audit mask coverage** returns the same report as text, so a scheduled flow can email it to the data owner.

Then, in the sandbox, check a rule change on a few records before the batch:

```bash
sf apex run --target-org <sandbox> --file scripts/apex/preview-mask.apex
```

```
Preview of the active rules on Contact: 5 record(s), nothing written.
003xx000004TmiQAAS
  FirstName               Alice  ->  Priya
  Email                   alice@customer.test  ->  ada.okafor.3f9a2c@example.org
  ...
```

## Keeping fakes stable across refreshes

The salt lives in the **Mask Settings** hierarchy custom setting. The first run (or preview) in a sandbox generates one if it is blank, which keeps fakes stable across runs in that sandbox. To keep them stable across refreshes too, set `Salt` once in production: custom-setting data is copied with every refresh, and the tool never writes to production (it cannot run there). Changing the salt changes every fake on the next run.

## Scoping and exclusions

`Mask_Object__mdt` takes a `WHERE` clause without the keyword, for example:

| Object | Where Clause | Effect |
|---|---|---|
| Lead | `IsConverted = false` | Converted leads keep their data (their Contact gets masked instead) |
| Contact | `Account.Is_Internal__c = false` | Leave the team's own test accounts readable |
| Case | `CreatedDate = LAST_N_DAYS:365` | Only recent cases |

An inactive `Mask_Object__mdt` row switches an object off entirely, even if it has active rules (the coverage audit then reports those fields as unmasked, which they are). Where clauses are admin-managed metadata, not user input; validation checks object and field names against the describe before any query is built.

## What it does not do

- **It does not switch your automation off.** Record-triggered flows, triggers, and validation rules run on the masking updates. Rehearse first: it shows which of them reject the fakes and which will fire on every record. Then change the strategy, fix or deactivate the automation, or grant your org's bypass (a custom permission or a hierarchy custom setting) to the running user. A record that is still rejected is left unmasked and listed in the run's error summary.
- **The post-copy hook is tested, not field-proven.** `MaskPostCopyTest` drives it through `Test.testSandboxPostCopyScript`; it has not been exercised by a real sandbox refresh, which a Developer Edition org cannot do. Salesforce's own advice for post-copy scripts applies: if it fails for the Automated Process user in your org, run the mask after activation as an admin.
- **It does not mask Users, Usernames, or Person Accounts' person fields** out of the box. Users can be added as rules if the running user can edit them; Salesforce already invalidates User emails on refresh.
- **It does not touch field history, Chatter, email message bodies, attachments, or files.** Those need their own cleanup.
- **It is not encryption.** Deterministic fakes let a reader with the salt and a candidate value check whether that value was present. Keep the salt in production where only admins see it.
- **The audit is a checklist, not a verdict.** It flags fields by type, name, and classification; a human decides which ones matter (a bounced-email reason is on the list; a company name is not).
- **Big objects and external objects** are out of scope.

## Development

```bash
scripts/validate.sh <org alias>     # deploy and run all local tests with coverage
pmd check -d force-app -R pmd/ruleset.xml -f text   # static analysis, same ruleset as CI
```

Validated in a Developer Edition org on API 68.0: 71 tests, 88–100% coverage per class (96% across the project), and the coverage audit run live against the org's schema (the 23-field report above). The setup screen, the rule deployment, the rehearsal, and a full run were then exercised in a scratch org against a custom object with its own validation rule, flow, and trigger.

CI runs PMD on every push and, when the `SF_AUTH_URL` secret is present (output of `sf org display --verbose`), deploys to that org and runs the tests.

Tests inject rules through `MaskRuleRepository.ruleOverride` because custom metadata records cannot be inserted in a test context, and set `OrgGuard.isSandboxOverride` because the test org may not be a sandbox. Batch chaining to the next object is skipped in tests, where only one batch execution is allowed, and so is queuing a metadata deployment, which the platform refuses from a test: `MaskRuleWriterTest` checks the deployment it builds, and the deployment itself was exercised live. The tests pass for an admin who does not hold the permission set, because the run's own records are written in system mode.

## Design notes

- **Every database operation declares its access mode.** Since API 67.0 Apex queries and DML run in user mode unless they say otherwise. A mask that honored the running user's field-level security would leave behind exactly the fields that user cannot see, and the post-copy hook runs as a platform user nobody assigned anything to, so the batch, the rehearsal, the run log, and the rule reads say `SYSTEM_MODE` out loud. The sandbox guard and Apex class access are the access control.
- **A rehearsal, not a formula scanner.** A static scan of validation rules and flows can say which ones mention a masked field; it cannot say whether `(480) 555-0147` satisfies a `REGEX`, what a flow's decision will do with it, or what a trigger thinks. Saving a sample inside a savepoint asks the platform itself, covers triggers and duplicate rules for free, and stays right when a rule changes. What a rollback cannot show (automation that succeeds and then acts) is covered by listing it.
- **Rules are written through the Apex Metadata API**, so the setup screen needs no connected app, no session id trick, and no callout: `Metadata.Operations.enqueueDeployment` with a callback that reports a failure to the user who saved. A deselected field's rule is deactivated rather than deleted, which Apex cannot do anyway and an auditor would rather it did not.

- **One batch per object, chained from `finish()`**, rather than one batch over a union of objects: each object gets its own query locator, its own batch size, and its own audit record, and a failure in one object does not stop the others. The records of one run share a `Run Group`, so the last batch can total them for the notification and an auditor can filter one refresh's run.
- **Custom metadata, not custom settings, for rules**: rules are configuration that should travel with deployments and show up in version control. The salt is the one value that must differ between orgs, so it is a custom setting.
- **Deterministic over random**: random fakes are simpler, but they break the relationships testers rely on (the same customer on two objects, the same email in a test script) and make duplicate rules fire unpredictably.
- **Validation before queuing**: Apex batch failures are quiet; a `ConfigException` thrown synchronously from `run()` is not.
- **The audit reads three signals** because each misses something: types catch `Fax` whatever it is called, names catch `SSN__c` whatever its type, and the compliance categorization catches the field only the data owner knows is sensitive.
- **A bell notification, not an email**: sandboxes default to "System email only" after a refresh, so an Apex email would be dropped. Custom notifications are delivered everywhere and link straight to the run record.

## Part of a set

Three Salesforce patterns generalized from production work and rebuilt from scratch with tests and CI, plus a CLI for the schema side:

- [sandbox-data-mask](https://github.com/s3rj/sandbox-data-mask): this project, the data in your sandboxes
- [integration-log-retry](https://github.com/s3rj/integration-log-retry): outbound callouts that log, retry, and recover
- [hmac-webhook-receiver](https://github.com/s3rj/hmac-webhook-receiver): inbound webhooks that are verified, deduplicated, and reprocessable
- [flow-hardcoded-id-scanner](https://github.com/s3rj/flow-hardcoded-id-scanner): a CI gate that finds hard-coded record Ids in Flow and other metadata

More at [github.com/s3rj](https://github.com/s3rj).

## License

MIT
