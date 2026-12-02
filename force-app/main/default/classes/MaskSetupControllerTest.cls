@IsTest
private class MaskSetupControllerTest {
    private static void useStoredRules() {
        MaskRuleRepository.storedOverride = new List<MaskRuleRepository.StoredRule>{
            new MaskRuleRepository.StoredRule('Contact_Email', 'Contact Email', new MaskRule('Contact', 'Email', 'Email'), null, true),
            new MaskRuleRepository.StoredRule('Contact_Phone', 'Contact Phone', new MaskRule('Contact', 'Phone', 'Phone'), null, false)
        };
        MaskRuleRepository.scopeOverride = new List<MaskRuleRepository.ObjectScope>();
        OrgGuard.isSandboxOverride = true;
    }

    @IsTest
    static void servesTheScreenFromObjectListToRehearsal() {
        useStoredRules();
        insert new Contact(LastName = 'Person', Email = 'real@customer.test', Phone = '602-555-1000');

        MaskSetupController.Context context = MaskSetupController.getContext();
        Assert.isTrue(context.isSandbox, 'the screen knows whether it may rehearse');
        Assert.areEqual(MaskRehearsal.DEFAULT_SAMPLE, context.defaultSample, 'default sample offered');
        Assert.areEqual(MaskRehearsal.MAX_SAMPLE, context.maxSample, 'and its ceiling');
        Boolean contactOffered = false;
        for (MaskFieldCatalog.ObjectOption option : context.objects) {
            contactOffered = contactOffered || (option.apiName == 'Contact' && option.activeRules == 1);
        }
        Assert.isTrue(contactOffered, 'Contact offered with its one active rule');

        List<MaskFieldCatalog.FieldOption> fields = MaskSetupController.getFields('Contact');
        Assert.areEqual('Email', fields[0].apiName, 'the masked field leads the list');

        MaskRuleWriter.Selection homePhone = new MaskRuleWriter.Selection();
        homePhone.fieldApiName = 'HomePhone';
        homePhone.selected = true;
        homePhone.strategy = 'Phone';
        MaskRuleWriter.Outcome outcome = MaskSetupController.saveSelections('Contact', new List<MaskRuleWriter.Selection>{ homePhone });
        Assert.areEqual(1, outcome.created, 'the ticked field becomes a rule');

        MaskRehearsal.Result result = MaskSetupController.rehearse('Contact', 5);
        Assert.areEqual(1, result.sampled, 'the active rule is rehearsed');
        Assert.isTrue(result.conforms, 'and conforms');
    }

    @IsTest
    static void errorsReachTheScreenAsMessages() {
        useStoredRules();
        try {
            MaskSetupController.getFields('No_Such_Object__c');
            Assert.fail('expected AuraHandledException');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains('Unknown object'), 'schema errors are readable: ' + e.getMessage());
        }
        MaskRuleWriter.Selection bad = new MaskRuleWriter.Selection();
        bad.fieldApiName = 'Birthdate';
        bad.selected = true;
        bad.strategy = 'Email';
        try {
            MaskSetupController.saveSelections('Contact', new List<MaskRuleWriter.Selection>{ bad });
            Assert.fail('expected AuraHandledException');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains('writes text'), 'validation errors are readable: ' + e.getMessage());
        }
        OrgGuard.isSandboxOverride = false;
        Assert.isFalse(MaskSetupController.getContext().isSandbox, 'the screen is told when it is not in a sandbox');
        try {
            MaskSetupController.rehearse('Contact', 5);
            Assert.fail('expected AuraHandledException');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains('not a sandbox'), 'the sandbox guard is readable: ' + e.getMessage());
        }
    }
}
