@IsTest
private class MaskFieldCatalogTest {
    private static MaskRuleRepository.StoredRule stored(String developerName, String objectApiName, String fieldApiName, String strategy, Boolean active) {
        return new MaskRuleRepository.StoredRule(developerName, developerName.replace('_', ' '), new MaskRule(objectApiName, fieldApiName, strategy), null, active);
    }

    private static Map<String, MaskFieldCatalog.FieldOption> byName(List<MaskFieldCatalog.FieldOption> options) {
        Map<String, MaskFieldCatalog.FieldOption> index = new Map<String, MaskFieldCatalog.FieldOption>();
        for (MaskFieldCatalog.FieldOption option : options) {
            index.put(option.apiName.toLowerCase(), option);
        }
        return index;
    }

    @IsTest
    static void listsEveryMaskableFieldWithItsRuleSignalsAndSuggestion() {
        MaskRuleRepository.storedOverride = new List<MaskRuleRepository.StoredRule>{
            stored('Contact_Email', 'Contact', 'Email', 'Email', true),
            stored('Contact_Phone', 'Contact', 'Phone', 'Phone', false),
            stored('Lead_Email', 'Lead', 'Email', 'Email', true)
        };

        List<MaskFieldCatalog.FieldOption> options = MaskFieldCatalog.fieldsFor('contact');
        Map<String, MaskFieldCatalog.FieldOption> fields = byName(options);

        MaskFieldCatalog.FieldOption email = fields.get('email');
        Assert.isTrue(email.ruleActive, 'active rule found');
        Assert.areEqual('Contact_Email', email.ruleName, 'rule record named');
        Assert.areEqual('Email', email.strategy, 'rule strategy shown');
        Assert.isFalse(email.suggested, 'already masked, so not suggested');
        Assert.areEqual('Email', options[0].apiName, 'fields with an active rule come first');

        MaskFieldCatalog.FieldOption phone = fields.get('phone');
        Assert.isFalse(phone.ruleActive, 'inactive rule is not active');
        Assert.areEqual('Contact_Phone', phone.ruleName, 'inactive rule still found, so saving reuses it');
        Assert.isTrue(phone.suggested, 'personal data without an active rule is suggested');
        Assert.areEqual('Phone', phone.suggestedStrategy, 'strategy suggested from the type');

        MaskFieldCatalog.FieldOption fax = fields.get('fax');
        Assert.isNull(fax.ruleName, 'no rule record');
        Assert.isTrue(fax.signals.contains('Phone field'), 'signal explains the suggestion: ' + fax.signals);
        Assert.isTrue(fax.strategies.contains('Scramble') && fax.strategies.contains('Null'), 'a nillable text field takes any strategy');

        MaskFieldCatalog.FieldOption birthdate = fields.get('birthdate');
        Assert.areEqual(new List<String>{ 'Null' }, birthdate.strategies, 'a date can only be cleared');
        Assert.areEqual('Null', birthdate.suggestedStrategy, 'and that is what is suggested');
        Assert.areEqual('Date', birthdate.typeLabel, 'type shown as admins know it');

        MaskFieldCatalog.FieldOption lastName = fields.get('lastname');
        Assert.isFalse(lastName.strategies.contains('Null'), 'a required field cannot be cleared');
        Assert.areEqual('LastName', lastName.suggestedStrategy, 'strategy suggested from the name');

        MaskFieldCatalog.FieldOption title = fields.get('title');
        Assert.isNull(title.signals, 'nothing suggests personal data');
        Assert.isFalse(title.suggested, 'so it is not suggested');
        Assert.areEqual('Scramble', title.suggestedStrategy, 'but ticking it still gets a sensible default');
        Assert.isFalse(title.custom, 'standard field');

        Assert.isFalse(fields.containsKey('accountid'), 'lookups are not offered');
        Assert.isFalse(fields.containsKey('name'), 'read-only compound fields are not offered');
    }

    @IsTest
    static void suggestsAStrategyFromTheTypeThenTheName() {
        Assert.areEqual('Email', MaskFieldCatalog.suggestStrategy('Anything__c', 'EMAIL', true), 'email type');
        Assert.areEqual('Phone', MaskFieldCatalog.suggestStrategy('Anything__c', 'PHONE', true), 'phone type');
        Assert.areEqual('Email', MaskFieldCatalog.suggestStrategy('Work_Email__c', 'STRING', true), 'email by name');
        Assert.areEqual('Phone', MaskFieldCatalog.suggestStrategy('CellPhone__c', 'STRING', true), 'phone by name');
        Assert.areEqual('FirstName', MaskFieldCatalog.suggestStrategy('Legal_First_Name__c', 'STRING', true), 'first name');
        Assert.areEqual('LastName', MaskFieldCatalog.suggestStrategy('Maiden_Name__c', 'STRING', true), 'last name');
        Assert.areEqual('Street', MaskFieldCatalog.suggestStrategy('Home_Address__c', 'TEXTAREA', true), 'street address');
        Assert.areEqual('Scramble', MaskFieldCatalog.suggestStrategy('IP_Address__c', 'STRING', true), 'an IP address is not a street');
        Assert.areEqual('Scramble', MaskFieldCatalog.suggestStrategy('SSN__c', 'STRING', true), 'identifiers keep their shape');
        Assert.areEqual('Null', MaskFieldCatalog.suggestStrategy('Birthdate', 'DATE', true), 'non-text fields are cleared');
        Assert.isNull(MaskFieldCatalog.suggestStrategy('Score__c', 'DOUBLE', false), 'a required non-text field has no strategy');
        Assert.isTrue(MaskFieldCatalog.strategiesFor('DOUBLE', false).isEmpty(), 'and offers none');
        Assert.areEqual(9, MaskFieldCatalog.strategiesFor('STRING', true).size(), 'every strategy fits nillable text');
    }

    @IsTest
    static void offersObjectsWithRulesAndThePersonObjects() {
        MaskRuleRepository.storedOverride = new List<MaskRuleRepository.StoredRule>{
            stored('Contact_Email', 'Contact', 'Email', 'Email', true),
            stored('Contact_Phone', 'Contact', 'Phone', 'Phone', true),
            stored('Opportunity_NextStep', 'Opportunity', 'NextStep', 'Scramble', false),
            stored('Ghost_Field', 'Ghost_Object__c', 'Field__c', 'Scramble', true)
        };
        MaskRuleRepository.scopeOverride = new List<MaskRuleRepository.ObjectScope>();

        Map<String, MaskFieldCatalog.ObjectOption> objects = new Map<String, MaskFieldCatalog.ObjectOption>();
        List<MaskFieldCatalog.ObjectOption> listed = MaskFieldCatalog.objects();
        for (MaskFieldCatalog.ObjectOption option : listed) {
            objects.put(option.apiName, option);
        }

        Assert.areEqual(2, objects.get('Contact').activeRules, 'active rules counted');
        Assert.areEqual(0, objects.get('Account').activeRules, 'person objects offered without rules');
        Assert.isTrue(objects.containsKey('Lead') && objects.containsKey('Case'), 'person objects offered');
        Assert.areEqual(0, objects.get('Opportunity').activeRules, 'an object with only an inactive rule is offered, with none active');
        Assert.isTrue(objects.containsKey('Mask_Run__c'), 'custom objects offered');
        Assert.isFalse(objects.containsKey('Ghost_Object__c'), 'a rule on an object the org does not have is left out');
        for (Integer i = 1; i < listed.size(); i++) {
            Assert.isTrue(listed[i - 1].label.toLowerCase() <= listed[i].label.toLowerCase(), 'sorted by label');
        }
    }

    @IsTest
    static void unknownObjectIsAConfigError() {
        try {
            MaskFieldCatalog.fieldsFor('No_Such_Object__c');
            Assert.fail('expected ConfigException');
        } catch (MaskPlan.ConfigException e) {
            Assert.isTrue(e.getMessage().contains('No_Such_Object__c'), 'names the object');
        }
    }
}
