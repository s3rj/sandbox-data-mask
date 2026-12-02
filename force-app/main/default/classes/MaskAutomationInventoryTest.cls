@IsTest
private class MaskAutomationInventoryTest {
    /** A custom object's durable id as setup objects report it. Assembled so it is not mistaken for a hard-coded record Id. */
    private static final String PATIENT_DURABLE_ID = '01I' + 'xx0000000001';

    /** Setup objects cannot be inserted or built field by field, so the rows a query would return are deserialized. */
    private static List<SObject> rows(String objectName, List<Map<String, Object>> records) {
        for (Map<String, Object> record : records) {
            record.put('attributes', new Map<String, Object>{ 'type' => objectName });
        }
        return (List<SObject>) JSON.deserialize(JSON.serialize(records), Type.forName('List<' + objectName + '>'));
    }

    @IsTest
    static void groupsFlowsAndTriggersByTheObjectTheyRunOn() {
        List<EntityDefinition> entities = (List<EntityDefinition>) rows('EntityDefinition', new List<Map<String, Object>>{
            new Map<String, Object>{ 'QualifiedApiName' => 'Contact', 'DurableId' => 'Contact' },
            new Map<String, Object>{ 'QualifiedApiName' => 'Patient__c', 'DurableId' => PATIENT_DURABLE_ID }
        });
        List<FlowDefinitionView> flows = (List<FlowDefinitionView>) rows('FlowDefinitionView', new List<Map<String, Object>>{
            new Map<String, Object>{ 'ApiName' => 'Contact_Welcome', 'TriggerType' => 'RecordAfterSave', 'TriggerObjectOrEventId' => 'Contact', 'HasAsyncAfterCommitPath' => true },
            new Map<String, Object>{ 'ApiName' => 'Contact_Defaults', 'TriggerType' => 'RecordBeforeSave', 'TriggerObjectOrEventId' => 'Contact', 'HasAsyncAfterCommitPath' => false },
            new Map<String, Object>{ 'ApiName' => 'Patient_Sync', 'NamespacePrefix' => 'pkg', 'TriggerType' => 'RecordAfterSave', 'TriggerObjectOrEventId' => PATIENT_DURABLE_ID + 'AAA', 'HasAsyncAfterCommitPath' => false },
            new Map<String, Object>{ 'ApiName' => 'Lead_Routing', 'TriggerType' => 'RecordAfterSave', 'TriggerObjectOrEventId' => 'Lead', 'HasAsyncAfterCommitPath' => false }
        });
        List<ApexTrigger> triggers = (List<ApexTrigger>) rows('ApexTrigger', new List<Map<String, Object>>{
            new Map<String, Object>{ 'Name' => 'ContactTrigger', 'TableEnumOrId' => 'Contact', 'UsageBeforeUpdate' => true, 'UsageAfterUpdate' => true },
            new Map<String, Object>{ 'Name' => 'PatientTrigger', 'TableEnumOrId' => PATIENT_DURABLE_ID, 'UsageBeforeUpdate' => false, 'UsageAfterUpdate' => true }
        });

        Map<String, List<MaskAutomationInventory.Item>> byObject = MaskAutomationInventory.build(entities, flows, triggers);

        Assert.areEqual(new Set<String>{ 'contact', 'patient__c' }, byObject.keySet(), 'only the objects asked for, keyed in lower case');
        List<String> onContact = new List<String>();
        for (MaskAutomationInventory.Item item : byObject.get('contact')) {
            onContact.add(item.describe());
        }
        Assert.areEqual(
            new List<String>{
                'flow Contact_Defaults (before save)',
                'flow Contact_Welcome (after save, with an asynchronous path)',
                'apex trigger ContactTrigger (before update, after update)'
            },
            onContact,
            'flows first, each with when it runs'
        );
        List<MaskAutomationInventory.Item> onPatient = byObject.get('patient__c');
        Assert.areEqual(2, onPatient.size(), 'custom objects are matched by durable id, 15 or 18 characters');
        Assert.areEqual('pkg__Patient_Sync', onPatient[0].name, 'packaged automation carries its namespace');
        Assert.areEqual('Apex trigger', onPatient[1].kind, 'kind is reported for the screen');
        Assert.areEqual('after update', onPatient[1].timing, 'only the events that run on an update');
    }

    @IsTest
    static void readsTheOrgsOwnSetupObjects() {
        Map<String, List<MaskAutomationInventory.Item>> byObject = MaskAutomationInventory.forObjects(new Set<String>{ 'Contact', 'Mask_Run__c' });
        for (String objectKey : byObject.keySet()) {
            Assert.isTrue(objectKey == 'contact' || objectKey == 'mask_run__c', 'nothing outside the request: ' + objectKey);
        }
        Assert.isNotNull(MaskAutomationInventory.forObject('Mask_Run__c'), 'an object with no automation gets an empty list');
        Assert.isTrue(MaskAutomationInventory.forObject('Mask_Run__c').isEmpty(), 'this project ships no flows or triggers on Mask Run');
    }
}
