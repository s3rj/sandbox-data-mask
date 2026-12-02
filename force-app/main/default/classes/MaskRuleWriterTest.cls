@IsTest
private class MaskRuleWriterTest {
    private static MaskRuleWriter.Selection pick(String fieldApiName, String strategy) {
        MaskRuleWriter.Selection selection = new MaskRuleWriter.Selection();
        selection.fieldApiName = fieldApiName;
        selection.selected = true;
        selection.strategy = strategy;
        return selection;
    }

    private static MaskRuleWriter.Selection drop(String fieldApiName) {
        MaskRuleWriter.Selection selection = new MaskRuleWriter.Selection();
        selection.fieldApiName = fieldApiName;
        selection.selected = false;
        return selection;
    }

    private static void useStoredContactRules() {
        MaskRuleRepository.storedOverride = new List<MaskRuleRepository.StoredRule>{
            new MaskRuleRepository.StoredRule('Contact_Email', 'Contact Email', new MaskRule('Contact', 'Email', 'Email').withOrder(3), 3, true),
            new MaskRuleRepository.StoredRule('Contact_Phone', 'Contact Phone', new MaskRule('Contact', 'Phone', 'Phone'), null, true),
            new MaskRuleRepository.StoredRule('Old_Fax_Rule', 'Old Fax Rule', new MaskRule('Contact', 'Fax', 'Hash').withPreserveBlank(false), null, false),
            new MaskRuleRepository.StoredRule('Contact_Description', 'Contact Description', new MaskRule('Contact', 'Description', 'Null'), null, true)
        };
    }

    private static Map<String, MaskRuleWriter.Change> byField(List<MaskRuleWriter.Change> changes) {
        Map<String, MaskRuleWriter.Change> index = new Map<String, MaskRuleWriter.Change>();
        for (MaskRuleWriter.Change change : changes) {
            index.put(change.rule.fieldApiName, change);
        }
        return index;
    }

    private static Map<String, Object> valuesOf(Metadata.CustomMetadata record) {
        Map<String, Object> values = new Map<String, Object>();
        for (Metadata.CustomMetadataValue entry : record.values) {
            values.put(entry.field, entry.value);
        }
        return values;
    }

    @IsTest
    static void plansOnlyWhatHasToChange() {
        useStoredContactRules();
        MaskRuleWriter.Selection title = pick('title', 'Fixed');
        title.fixedValue = ' Redacted ';

        Map<String, MaskRuleWriter.Change> changes = byField(MaskRuleWriter.plan('contact', new List<MaskRuleWriter.Selection>{
            pick('Email', 'Hash'),
            drop('Phone'),
            pick('Fax', 'Phone'),
            pick('HomePhone', 'Phone'),
            title,
            pick('Description', 'Null'),
            drop('MobilePhone')
        }));

        Assert.areEqual(5, changes.size(), 'the selection that matches its rule and the unmasked field that stays unmasked change nothing');

        MaskRuleWriter.Change email = changes.get('Email');
        Assert.areEqual('Update', email.action, 'a new strategy updates the rule');
        Assert.areEqual('Contact_Email', email.developerName, 'the existing record is reused');
        Assert.areEqual('Hash', email.rule.strategy, 'new strategy');
        Assert.areEqual(3, email.storedOrder.intValue(), 'its order is kept');

        MaskRuleWriter.Change phone = changes.get('Phone');
        Assert.areEqual('Deactivate', phone.action, 'a deselected field is deactivated');
        Assert.isFalse(phone.active, 'not deleted, switched off');
        Assert.areEqual('Phone', phone.rule.strategy, 'the rest of the record is untouched');

        MaskRuleWriter.Change fax = changes.get('Fax');
        Assert.areEqual('Update', fax.action, 'selecting a field with an inactive rule reactivates it');
        Assert.areEqual('Old_Fax_Rule', fax.developerName, 'whatever the record is called');
        Assert.isTrue(fax.active, 'active again');
        Assert.isFalse(fax.rule.preserveBlank, 'its Preserve Blank setting is kept');

        MaskRuleWriter.Change homePhone = changes.get('HomePhone');
        Assert.areEqual('Create', homePhone.action, 'a field without a rule gets one');
        Assert.areEqual('Contact_HomePhone', homePhone.developerName, 'named after object and field');
        Assert.areEqual('Contact HomePhone', homePhone.label, 'labelled the same way');
        Assert.isNull(homePhone.storedOrder, 'no order, so it runs after the ordered rules');

        MaskRuleWriter.Change redacted = changes.get('Title');
        Assert.areEqual('Title', redacted.rule.fieldApiName, 'field name corrected to the schema\'s case');
        Assert.areEqual('Redacted', redacted.rule.fixedValue, 'fixed value trimmed');
    }

    @IsTest
    static void saveBuildsOneCustomMetadataRecordPerChange() {
        useStoredContactRules();

        MaskRuleWriter.Outcome outcome = MaskRuleWriter.save('Contact', new List<MaskRuleWriter.Selection>{ pick('HomePhone', 'Phone'), drop('Phone'), pick('Email', 'Hash') });

        Assert.areEqual(1, outcome.created, 'one created');
        Assert.areEqual(1, outcome.updated, 'one updated');
        Assert.areEqual(1, outcome.deactivated, 'one deactivated');
        Assert.areEqual(3, outcome.total(), 'three records deployed');
        Assert.isNull(outcome.deploymentId, 'a test cannot queue a deployment');

        Map<String, Metadata.CustomMetadata> records = new Map<String, Metadata.CustomMetadata>();
        for (Metadata.Metadata component : MaskRuleWriter.lastContainer.getMetadata()) {
            records.put(component.fullName, (Metadata.CustomMetadata) component);
        }
        Assert.areEqual(3, records.size(), 'one record per change');

        Metadata.CustomMetadata created = records.get('Mask_Rule.Contact_HomePhone');
        Assert.areEqual('Contact HomePhone', created.label, 'label set');
        Map<String, Object> values = valuesOf(created);
        Assert.areEqual('Contact', values.get('Object_API_Name__c'), 'object');
        Assert.areEqual('HomePhone', values.get('Field_API_Name__c'), 'field');
        Assert.areEqual('Phone', values.get('Strategy__c'), 'strategy');
        Assert.areEqual(true, values.get('Preserve_Blank__c'), 'blank values stay blank by default');
        Assert.areEqual(true, values.get('Active__c'), 'active');
        Assert.isTrue(values.containsKey('Fixed_Value__c') && values.containsKey('Order__c'), 'every field is written, so nothing stale survives an update');

        Assert.areEqual(false, valuesOf(records.get('Mask_Rule.Contact_Phone')).get('Active__c'), 'deactivated in place');
        Assert.areEqual('Hash', valuesOf(records.get('Mask_Rule.Contact_Email')).get('Strategy__c'), 'updated in place');
        Assert.areEqual(3, ((Decimal) valuesOf(records.get('Mask_Rule.Contact_Email')).get('Order__c')).intValue(), 'order carried over');
    }

    @IsTest
    static void nothingIsDeployedWhenTheSelectionsAlreadyHold() {
        useStoredContactRules();

        MaskRuleWriter.Outcome outcome = MaskRuleWriter.save('Contact', new List<MaskRuleWriter.Selection>{ pick('Email', 'Email'), drop('Fax') });

        Assert.areEqual(0, outcome.total(), 'no changes');
        Assert.isNull(MaskRuleWriter.lastContainer, 'no deployment built');
        Assert.areEqual(0, MaskRuleWriter.save('Contact', null).total(), 'no selections, no changes');
    }

    @IsTest
    static void rejectsWhatTheRunWouldReject() {
        useStoredContactRules();
        Map<String, List<MaskRuleWriter.Selection>> bad = new Map<String, List<MaskRuleWriter.Selection>>{
            'Unknown field' => new List<MaskRuleWriter.Selection>{ pick('No_Such_Field__c', 'Hash') },
            'writes text' => new List<MaskRuleWriter.Selection>{ pick('Birthdate', 'Email') },
            'is required' => new List<MaskRuleWriter.Selection>{ pick('LastName', 'Null') },
            'Choose a strategy' => new List<MaskRuleWriter.Selection>{ pick('HomePhone', null) },
            'Two active rules' => new List<MaskRuleWriter.Selection>{ pick('HomePhone', 'Phone'), pick('homephone', 'Hash') }
        };
        for (String expected : bad.keySet()) {
            try {
                MaskRuleWriter.save('Contact', bad.get(expected));
                Assert.fail('expected ConfigException: ' + expected);
            } catch (MaskPlan.ConfigException e) {
                Assert.isTrue(e.getMessage().contains(expected), expected + ' explained: ' + e.getMessage());
            }
        }
        Assert.isNull(MaskRuleWriter.lastContainer, 'nothing was deployed');
        try {
            MaskRuleWriter.save('No_Such_Object__c', new List<MaskRuleWriter.Selection>{ pick('Name', 'Hash') });
            Assert.fail('expected ConfigException');
        } catch (MaskPlan.ConfigException e) {
            Assert.isTrue(e.getMessage().contains('Unknown object'), 'unknown object explained');
        }
    }

    @IsTest
    static void addSuggestedTurnsTheAuditIntoRules() {
        MaskRuleRepository.storedOverride = new List<MaskRuleRepository.StoredRule>{
            new MaskRuleRepository.StoredRule('Contact_Email', 'Contact Email', new MaskRule('Contact', 'Email', 'Email'), null, true)
        };

        MaskRuleWriter.Outcome outcome = MaskRuleWriter.addSuggested('Contact');

        Map<String, Map<String, Object>> rules = new Map<String, Map<String, Object>>();
        for (Metadata.Metadata component : MaskRuleWriter.lastContainer.getMetadata()) {
            rules.put(component.fullName, valuesOf((Metadata.CustomMetadata) component));
        }
        Assert.areEqual(rules.size(), outcome.created, 'every suggestion is a new rule');
        Assert.isFalse(rules.containsKey('Mask_Rule.Contact_Email'), 'the field that already has a rule is left alone');
        Assert.areEqual('Phone', rules.get('Mask_Rule.Contact_HomePhone').get('Strategy__c'), 'phone by type');
        Assert.areEqual('LastName', rules.get('Mask_Rule.Contact_LastName').get('Strategy__c'), 'last name by name');
        Assert.areEqual('Street', rules.get('Mask_Rule.Contact_MailingStreet').get('Strategy__c'), 'street by name');
        Assert.areEqual('Null', rules.get('Mask_Rule.Contact_Birthdate').get('Strategy__c'), 'a date is cleared');
        Assert.isFalse(rules.containsKey('Mask_Rule.Contact_Title'), 'fields nothing points at are not added');
    }

    @IsTest
    static void namesStayValidUniqueAndWithinFortyCharacters() {
        Assert.areEqual('Patient_c_Home_Address_c', MaskRuleRepository.developerNameFor('Patient__c', 'Home_Address__c'), 'double underscores collapse');
        Assert.areEqual('Patient Home Address', MaskRuleRepository.labelFor('Patient__c', 'Home_Address__c'), 'label reads like the field');

        String longName = MaskRuleRepository.developerNameFor('Patient_Intake_Form__c', 'Emergency_Contact_Home_Phone__c');
        Assert.areEqual(40, longName.length(), 'cut to the 40 characters a developer name allows');
        Assert.isFalse(longName.contains('__') || longName.endsWith('_'), 'still a valid developer name: ' + longName);
        Assert.areEqual(longName, MaskRuleRepository.developerNameFor('Patient_Intake_Form__c', 'Emergency_Contact_Home_Phone__c'), 'the same every time');
        Assert.areNotEqual(longName, MaskRuleRepository.developerNameFor('Patient_Intake_Form__c', 'Emergency_Contact_Home_Phone_2__c'), 'the hash keeps long names apart');
        Assert.isTrue(MaskRuleRepository.labelFor('Patient_Intake_Form__c', 'Emergency_Contact_Home_Phone__c').length() <= 40, 'label fits too');

        MaskRuleRepository.storedOverride = new List<MaskRuleRepository.StoredRule>{
            new MaskRuleRepository.StoredRule('Contact_HomePhone', 'Hand made', new MaskRule('Contact', 'Fax', 'Phone'), null, true)
        };
        List<MaskRuleWriter.Change> changes = MaskRuleWriter.plan('Contact', new List<MaskRuleWriter.Selection>{ pick('HomePhone', 'Phone') });
        Assert.areEqual('Contact_HomePhone_2', changes[0].developerName, 'a name another record holds is not reused');
    }

    @IsTest
    static void aFailedDeploymentRingsTheBell() {
        MaskRuleWriter.DeployCallback callback = new MaskRuleWriter.DeployCallback(UserInfo.getUserId(), 'Contact');
        Metadata.DeployCallbackContext context = new Metadata.DeployCallbackContext();

        Metadata.DeployResult succeeded = new Metadata.DeployResult();
        succeeded.status = Metadata.DeployStatus.Succeeded;
        callback.handleResult(succeeded, context);
        Assert.isNull(MaskRunNotifier.lastTitle, 'a deployment that worked needs no notification');

        Metadata.DeployMessage failure = new Metadata.DeployMessage();
        failure.problem = 'Strategy: bad value for restricted picklist field: Rot13';
        Metadata.DeployResult failed = new Metadata.DeployResult();
        failed.status = Metadata.DeployStatus.Failed;
        failed.details = new Metadata.DeployDetails();
        failed.details.componentFailures = new List<Metadata.DeployMessage>{ failure };
        callback.handleResult(failed, context);
        Assert.areEqual('Mask rules were not saved', MaskRunNotifier.lastTitle, 'the user is told');
        Assert.isTrue(MaskRunNotifier.lastBody.contains('Contact') && MaskRunNotifier.lastBody.contains('Rot13'), 'with the object and the problem: ' + MaskRunNotifier.lastBody);
        Assert.isNull(MaskRunNotifier.lastError, 'notification sent: ' + MaskRunNotifier.lastError);

        Metadata.DeployResult canceled = new Metadata.DeployResult();
        canceled.status = Metadata.DeployStatus.Canceled;
        callback.handleResult(canceled, context);
        Assert.isTrue(MaskRunNotifier.lastBody.contains('Canceled'), 'the status stands in when there is no message: ' + MaskRunNotifier.lastBody);
    }

    @IsTest
    static void savingNeedsCustomizeApplication() {
        useStoredContactRules();
        Profile standard = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1];
        User plainUser = new User(
            Alias = 'plain',
            Email = 'plain.user@example.com',
            EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'en_US',
            LastName = 'Plain',
            LocaleSidKey = 'en_US',
            ProfileId = standard.Id,
            TimeZoneSidKey = 'America/Phoenix',
            Username = 'plain.user.' + UUID.randomUUID() + '@example.com'
        );
        System.runAs(plainUser) {
            try {
                MaskRuleWriter.save('Contact', new List<MaskRuleWriter.Selection>{ pick('HomePhone', 'Phone') });
                Assert.fail('expected RuleWriteException');
            } catch (MaskRuleWriter.RuleWriteException e) {
                Assert.isTrue(e.getMessage().contains('Customize Application'), 'names the permission');
            }
        }
        Assert.isNull(MaskRuleWriter.lastContainer, 'nothing was built for deployment');
    }
}
