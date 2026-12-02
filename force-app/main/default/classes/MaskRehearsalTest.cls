@IsTest
private class MaskRehearsalTest {
    private static void useRules(List<MaskRule> rules) {
        MaskRuleRepository.ruleOverride = rules;
        MaskRuleRepository.scopeOverride = new List<MaskRuleRepository.ObjectScope>();
        OrgGuard.isSandboxOverride = true;
    }

    private static List<Contact> insertContacts(Integer count) {
        List<Contact> contacts = new List<Contact>();
        for (Integer i = 0; i < count; i++) {
            contacts.add(new Contact(LastName = 'Person' + i, Email = 'real' + i + '@customer.test', Phone = '602-555-' + (1000 + i)));
        }
        insert contacts;
        return contacts;
    }

    private static Database.SaveResult saved() {
        return (Database.SaveResult) JSON.deserialize('{"success":true}', Database.SaveResult.class);
    }

    private static Database.SaveResult rejected(String statusCode, String message, List<String> fields) {
        Map<String, Object> error = new Map<String, Object>{ 'statusCode' => statusCode, 'message' => message, 'fields' => fields };
        return (Database.SaveResult) JSON.deserialize(
            JSON.serialize(new Map<String, Object>{ 'success' => false, 'errors' => new List<Object>{ error } }),
            Database.SaveResult.class
        );
    }

    @IsTest
    static void reportsWhatTheOrgRejectsAndKeepsNothing() {
        useRules(new List<MaskRule>{
            new MaskRule('Contact', 'Email', 'Fixed').withFixedValue('not-an-email'),
            new MaskRule('Contact', 'Phone', 'Phone')
        });
        List<Contact> contacts = insertContacts(3);
        insert new Contact(LastName = 'NoEmail', Phone = '602-555-2000');

        MaskRehearsal.Result result = MaskRehearsal.rehearse('contact', 10);

        Assert.areEqual('Contact', result.objectApiName, 'object named as the schema names it');
        Assert.areEqual(4, result.sampled, 'every record in scope was tried');
        Assert.areEqual(1, result.wouldSave, 'the contact without an email is not given a bad one');
        Assert.areEqual(3, result.blockedByMask, 'the platform rejects the fake email');
        Assert.areEqual(0, result.alreadyFailing, 'all four save unchanged');
        Assert.isFalse(result.conforms, 'so the rules do not conform');
        Assert.areEqual(1, result.failures.size(), 'one reason, grouped');
        MaskRehearsal.Failure failure = result.failures[0];
        Assert.areEqual('INVALID_EMAIL_ADDRESS', failure.statusCode, 'the platform\'s own verdict');
        Assert.areEqual(new List<String>{ 'Email' }, failure.fields, 'on the masked field');
        Assert.areEqual(3, failure.records, 'counted');
        Assert.isFalse(failure.preExisting, 'caused by the mask');
        Assert.isNotNull(failure.exampleRecordId, 'with a record to open');
        Assert.isTrue(failure.advice.startsWith('Scramble on Email passes'), 'and a strategy that was tried and does conform: ' + failure.advice);

        for (Contact after : [SELECT Email, Phone FROM Contact WHERE Id IN :contacts]) {
            Assert.isTrue(after.Email.endsWith('@customer.test'), 'email as it was: ' + after.Email);
            Assert.isTrue(after.Phone.startsWith('602-555-'), 'phone as it was: ' + after.Phone);
        }

        String report = MaskRehearsal.report(new List<MaskRehearsal.Result>{ result });
        Assert.isTrue(report.contains('4 record(s) masked, saved, and rolled back'), 'headline: ' + report);
        Assert.isTrue(report.contains('1 would save, 3 would be rejected because of their masked values'), 'counts: ' + report);
        Assert.isTrue(report.contains('3 x INVALID_EMAIL_ADDRESS on Email'), 'reason: ' + report);
        Assert.isTrue(report.contains('Scramble on Email passes'), 'advice: ' + report);
    }

    @IsTest
    static void rulesThatConformSaySo() {
        useRules(new List<MaskRule>{ new MaskRule('Contact', 'Email', 'Email'), new MaskRule('Contact', 'Phone', 'Phone') });
        insertContacts(5);

        MaskRehearsal.Result result = MaskRehearsal.rehearse('Contact', 2);

        Assert.areEqual(2, result.sampled, 'sample size honoured');
        Assert.areEqual(2, result.wouldSave, 'all of it saves');
        Assert.isTrue(result.conforms, 'conforms');
        Assert.isTrue(result.failures.isEmpty(), 'nothing rejected');
        Assert.areEqual(5, [SELECT COUNT() FROM Contact WHERE Email LIKE '%@customer.test'], 'nothing was written');
        Assert.isTrue(MaskRehearsal.report(new List<MaskRehearsal.Result>{ result }).contains('2 would save.'), 'clean report');
    }

    @IsTest
    static void tellsExistingBadDataFromWhatTheMaskCauses() {
        List<Contact> contacts = insertContacts(6);
        // What a failing record-triggered flow looks like in a real org: the status code of whatever the flow tripped
        // over, the flow's own code in the message, the record's Id, and a link to the API guide.
        String flowFailed = 'We can\'t save this record because the “Contact Sync” process failed. Give your Salesforce admin these details. ' +
            'CANNOT_EXECUTE_FLOW_TRIGGER: This error occurred when the flow tried to create records: FIELD_INTEGRITY_EXCEPTION: Related To ID: id value of incorrect type: ';
        String apiGuide = '. You can look up ExceptionCode values in the <a href=\'https://developer.salesforce.com/docs/\'>SOAP API Developer Guide</a>.';
        List<Database.SaveResult> masked = new List<Database.SaveResult>{
            saved(),
            rejected('FIELD_CUSTOM_VALIDATION_EXCEPTION', 'Phone must be ten digits', new List<String>{ 'Phone' }),
            rejected('FIELD_CUSTOM_VALIDATION_EXCEPTION', 'A contact needs a mailing country', new List<String>()),
            rejected('FIELD_INTEGRITY_EXCEPTION', flowFailed + contacts[3].Id + apiGuide, new List<String>()),
            rejected('FIELD_INTEGRITY_EXCEPTION', flowFailed + String.valueOf(contacts[4].Id).left(15) + apiGuide + ' Error ID: 444-555 (-666)', new List<String>()),
            rejected('DUPLICATE_VALUE', 'duplicate value found: Badge__c', new List<String>{ 'Badge__c' })
        };
        List<Database.SaveResult> unchanged = new List<Database.SaveResult>{
            saved(),
            saved(),
            rejected('FIELD_CUSTOM_VALIDATION_EXCEPTION', 'A contact needs a mailing country', new List<String>()),
            saved(),
            saved(),
            rejected('FIELD_CUSTOM_VALIDATION_EXCEPTION', 'Something else entirely', new List<String>())
        };
        MaskRehearsal.Result result = new MaskRehearsal.Result('Contact');

        MaskRehearsal.tally(result, contacts, unchanged, masked);
        result.failures.sort();

        Assert.areEqual(6, result.sampled, 'sample counted');
        Assert.areEqual(1, result.wouldSave, 'one saves');
        Assert.areEqual(4, result.blockedByMask, 'rejected only once masked, or for a different reason than before');
        Assert.areEqual(1, result.alreadyFailing, 'rejected the same way unchanged');
        Assert.isFalse(result.conforms, 'does not conform');
        Assert.areEqual(4, result.failures.size(), 'the two flow failures differ only by record id and error id, and group together');

        MaskRehearsal.Failure flow = result.failures[0];
        Assert.areEqual('FIELD_INTEGRITY_EXCEPTION', flow.statusCode, 'the biggest mask-caused group comes first');
        Assert.areEqual(2, flow.records, 'both flow failures');
        Assert.isTrue(flow.message.endsWith('id value of incorrect type: this record.'), 'record id, error id, and the API guide link are dropped: ' + flow.message);
        Assert.isTrue(flow.message.contains('“Contact Sync”'), 'the flow is still named');
        Assert.isTrue(flow.advice.contains('record-triggered flow'), 'recognized as a flow failure whatever its status code');

        MaskRehearsal.Failure last = result.failures[3];
        Assert.isTrue(last.preExisting, 'existing bad data is listed last');
        Assert.areEqual('A contact needs a mailing country', last.message, 'with its message');
        Assert.isTrue(last.advice.contains('even when saved unchanged'), 'and the reason no strategy helps');

        Map<String, MaskRehearsal.Failure> byCode = new Map<String, MaskRehearsal.Failure>();
        for (MaskRehearsal.Failure failure : result.failures) {
            if (!failure.preExisting) {
                byCode.put(failure.statusCode, failure);
            }
        }
        Assert.isTrue(byCode.get('DUPLICATE_VALUE').advice.contains('Hash'), 'unique-field collisions point at Hash');
        Assert.isNull(byCode.get('FIELD_CUSTOM_VALIDATION_EXCEPTION').advice, 'a rule that names its field waits for the Scramble trial');

        String report = MaskRehearsal.report(new List<MaskRehearsal.Result>{ result });
        Assert.isTrue(report.contains('4 would be rejected because of their masked values, 1 cannot be saved even unchanged'), 'both kinds counted: ' + report);
        Assert.isTrue(report.contains('(existing data, not the mask)'), 'and told apart: ' + report);
    }

    @IsTest
    static void aRuleShownAtTheTopOfThePageGetsItsOwnAdvice() {
        List<Contact> contacts = insertContacts(1);
        MaskRehearsal.Result result = new MaskRehearsal.Result('Contact');

        MaskRehearsal.tally(
            result,
            contacts,
            new List<Database.SaveResult>{ saved() },
            new List<Database.SaveResult>{ rejected('FIELD_CUSTOM_VALIDATION_EXCEPTION', 'Email and phone cannot both be fake', null) }
        );

        Assert.areEqual(1, result.blockedByMask, 'blocked');
        Assert.isTrue(result.failures[0].fields.isEmpty(), 'no field named');
        Assert.isTrue(result.failures[0].advice.contains('top of the page'), 'says why no field is named');
    }

    @IsTest
    static void theReportNamesWhatRunsOnEveryMaskedRecord() {
        MaskRehearsal.Result result = new MaskRehearsal.Result('Contact');
        result.sampled = 3;
        result.wouldSave = 3;
        result.automation = new List<MaskAutomationInventory.Item>{
            new MaskAutomationInventory.Item('Flow', 'Contact_Welcome', 'after save'),
            new MaskAutomationInventory.Item('Apex trigger', 'ContactTrigger', 'before update')
        };
        MaskRehearsal.Result unlisted = new MaskRehearsal.Result('Lead');
        unlisted.automationNote = 'The flows and triggers on Lead could not be listed: no access.';

        String report = MaskRehearsal.report(new List<MaskRehearsal.Result>{ result, unlisted });

        Assert.isTrue(
            report.contains('Runs on every masked Contact record: flow Contact_Welcome (after save); apex trigger ContactTrigger (before update).'),
            'automation that accepts a record never shows up as an error, so it is listed: ' + report
        );
        Assert.isTrue(report.contains('could not be listed: no access'), 'and a list that could not be read is not passed off as empty: ' + report);
    }

    @IsTest
    static void rehearsesEveryObjectInRunOrder() {
        useRules(new List<MaskRule>{
            new MaskRule('Contact', 'Email', 'Email'),
            new MaskRule('Account', 'Phone', 'Phone'),
            new MaskRule('Lead', 'Email', 'Email')
        });
        MaskRuleRepository.scopeOverride = new List<MaskRuleRepository.ObjectScope>{
            new MaskRuleRepository.ObjectScope('Contact', null, 1, true),
            new MaskRuleRepository.ObjectScope('Account', null, 2, true),
            new MaskRuleRepository.ObjectScope('Lead', null, 3, true)
        };
        insertContacts(2);
        insert new Account(Name = 'Customer', Phone = '602-555-3000');

        List<MaskRehearsal.Result> results = MaskRehearsal.rehearseAll(null);

        Assert.areEqual(3, results.size(), 'one result per object');
        Assert.areEqual('Contact', results[0].objectApiName, 'in run order');
        Assert.areEqual(2, results[0].wouldSave, 'contacts conform');
        Assert.areEqual(1, results[1].wouldSave, 'the account conforms');
        Assert.areEqual(0, results[2].sampled, 'no leads to try');
        Assert.isTrue(results[2].conforms, 'which is not a failure');
        String report = MaskRehearsal.report(results);
        Assert.isTrue(report.contains('Rehearsal of the active rules on Account'), 'every object reported: ' + report);
        Assert.isTrue(report.contains('No records in scope'), 'empty scope explained: ' + report);
        Assert.areEqual('602-555-3000', [SELECT Phone FROM Account LIMIT 1].Phone, 'nothing was written');
    }

    @IsTest
    static void anObjectTheTransactionHasNoRoomForIsSkippedNotRisked() {
        useRules(new List<MaskRule>{ new MaskRule('Contact', 'Email', 'Email') });
        insertContacts(1);
        MaskRehearsal.roomOverride = false;

        List<MaskRehearsal.Result> results = MaskRehearsal.rehearseAll(5);

        Assert.isNotNull(results[0].skipped, 'skipped');
        Assert.isFalse(results[0].conforms, 'an object that was not tried is not reported as conforming');
        Assert.isTrue(MaskRehearsal.report(results).contains('Rehearse Contact on its own'), 'with what to do next');
    }

    @IsTest
    static void theFlowActionAnswersWithAVerdictAndTheReport() {
        useRules(new List<MaskRule>{
            new MaskRule('Contact', 'Email', 'Fixed').withFixedValue('not-an-email'),
            new MaskRule('Account', 'Phone', 'Phone')
        });
        insertContacts(2);
        insert new Account(Name = 'Customer', Phone = '602-555-3000');
        MaskRehearsal.Request everything = new MaskRehearsal.Request();
        MaskRehearsal.Request accountsOnly = new MaskRehearsal.Request();
        accountsOnly.objectApiNames = ' Account , ';
        accountsOnly.sampleSize = 1;

        List<MaskRehearsal.Response> responses = MaskRehearsal.rehearseFromFlow(new List<MaskRehearsal.Request>{ everything, accountsOnly });

        Assert.isFalse(responses[0].conforms, 'the bad email rule is caught');
        Assert.areEqual(2, responses[0].blockedByMask, 'both contacts');
        Assert.isTrue(responses[0].report.contains('Contact') && responses[0].report.contains('Account'), 'every object in the report');
        Assert.isTrue(responses[1].conforms, 'accounts alone conform');
        Assert.areEqual(0, responses[1].blockedByMask, 'none blocked');
    }

    @IsTest
    static void refusesOutsideASandboxAndWithoutRules() {
        useRules(new List<MaskRule>{ new MaskRule('Contact', 'Email', 'Email') });
        try {
            MaskRehearsal.rehearse('Account', 5);
            Assert.fail('expected MaskRunException');
        } catch (SandboxDataMaskRunner.MaskRunException e) {
            Assert.isTrue(e.getMessage().contains('Account'), 'names the object without rules');
        }
        OrgGuard.isSandboxOverride = false;
        try {
            MaskRehearsal.rehearse('Contact', 5);
            Assert.fail('expected NotASandboxException');
        } catch (OrgGuard.NotASandboxException e) {
            Assert.isTrue(e.getMessage().contains('not a sandbox'), 'refusal explained');
        }
        try {
            MaskRehearsal.rehearseAll(5);
            Assert.fail('expected NotASandboxException');
        } catch (OrgGuard.NotASandboxException e) {
            Assert.isTrue(e.getMessage().contains('not a sandbox'), 'refusal explained');
        }
        useRules(new List<MaskRule>());
        try {
            MaskRehearsal.rehearseAll(5);
            Assert.fail('expected MaskRunException');
        } catch (SandboxDataMaskRunner.MaskRunException e) {
            Assert.isTrue(e.getMessage().contains('Nothing to rehearse'), 'empty plan explained');
        }
    }
}
