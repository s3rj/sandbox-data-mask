/**
 * What will run when an object's records are masked: the active record-triggered flows and Apex triggers that
 * fire on update. A rehearsal shows what rejects a masked record; this shows what quietly accepts one and then
 * acts on it (sends the email, syncs the system next door), which no error will ever report.
 *
 * It reads setup objects only, in system mode, so the answer does not depend on whether the person rehearsing
 * may open Setup. Validation rules are not listed: Apex cannot read them without the Tooling API, and the
 * rehearsal exercises every one of them for real.
 */
public with sharing class MaskAutomationInventory {
    public class Item implements Comparable {
        @AuraEnabled
        public String kind { get; private set; } // Flow or Apex trigger
        @AuraEnabled
        public String name { get; private set; }
        @AuraEnabled
        public String timing { get; private set; }

        public Item(String kind, String name, String timing) {
            this.kind = kind;
            this.name = name;
            this.timing = timing;
        }

        /** "flow Contact_Welcome (after save, with an asynchronous path)" */
        public String describe() {
            return kind.toLowerCase() + ' ' + name + (String.isBlank(timing) ? '' : ' (' + timing + ')');
        }

        public Integer compareTo(Object other) {
            Item that = (Item) other;
            Integer byKind = that.kind.compareTo(this.kind); // flows before triggers
            return byKind != 0 ? byKind : this.name.toLowerCase().compareTo(that.name.toLowerCase());
        }
    }

    /** The automation that runs on an update of one object. */
    public static List<Item> forObject(String objectApiName) {
        List<Item> items = forObjects(new Set<String>{ objectApiName }).get(objectApiName.toLowerCase());
        return items == null ? new List<Item>() : items;
    }

    /** Lower-cased object API name -> the automation that runs on an update of that object. Objects with none are left out. */
    public static Map<String, List<Item>> forObjects(Set<String> objectApiNames) {
        List<EntityDefinition> entities = [SELECT QualifiedApiName, DurableId FROM EntityDefinition WHERE QualifiedApiName IN :objectApiNames WITH SYSTEM_MODE];
        Set<String> keys = new Set<String>();
        for (EntityDefinition entity : entities) {
            keys.add(entity.QualifiedApiName);
            keys.add(entity.DurableId);
        }
        List<FlowDefinitionView> flows = [
            SELECT ApiName, NamespacePrefix, TriggerType, TriggerObjectOrEventId, HasAsyncAfterCommitPath
            FROM FlowDefinitionView
            WHERE IsActive = true
                AND TriggerType IN ('RecordBeforeSave', 'RecordAfterSave')
                AND RecordTriggerType IN ('Update', 'CreateAndUpdate')
                AND TriggerObjectOrEventId IN :keys
            WITH SYSTEM_MODE
            LIMIT 2000
        ];
        List<ApexTrigger> triggers = [
            SELECT Name, NamespacePrefix, TableEnumOrId, UsageBeforeUpdate, UsageAfterUpdate
            FROM ApexTrigger
            WHERE Status = 'Active' AND (UsageBeforeUpdate = true OR UsageAfterUpdate = true) AND TableEnumOrId IN :keys
            WITH SYSTEM_MODE
            LIMIT 2000
        ];
        return build(entities, flows, triggers);
    }

    /**
     * Groups flows and triggers by the object they belong to. Both name their object by API name when it is a
     * standard object and by its durable id when it is a custom one, so the lookup accepts either.
     */
    @TestVisible
    private static Map<String, List<Item>> build(List<EntityDefinition> entities, List<FlowDefinitionView> flows, List<ApexTrigger> triggers) {
        Map<String, String> objectByKey = new Map<String, String>();
        for (EntityDefinition entity : entities) {
            String objectKey = entity.QualifiedApiName.toLowerCase();
            objectByKey.put(objectKey, objectKey);
            if (entity.DurableId != null) {
                objectByKey.put(entity.DurableId.toLowerCase(), objectKey);
                objectByKey.put(entity.DurableId.left(15).toLowerCase(), objectKey);
            }
        }
        Map<String, List<Item>> byObject = new Map<String, List<Item>>();
        for (FlowDefinitionView flow : flows) {
            String timing = flow.TriggerType == 'RecordBeforeSave' ? 'before save' : 'after save';
            if (flow.HasAsyncAfterCommitPath == true) {
                timing += ', with an asynchronous path';
            }
            add(byObject, objectByKey, flow.TriggerObjectOrEventId, new Item('Flow', qualified(flow.NamespacePrefix, flow.ApiName), timing));
        }
        for (ApexTrigger apexTrigger : triggers) {
            List<String> events = new List<String>();
            if (apexTrigger.UsageBeforeUpdate == true) {
                events.add('before update');
            }
            if (apexTrigger.UsageAfterUpdate == true) {
                events.add('after update');
            }
            add(byObject, objectByKey, apexTrigger.TableEnumOrId, new Item('Apex trigger', qualified(apexTrigger.NamespacePrefix, apexTrigger.Name), String.join(events, ', ')));
        }
        for (List<Item> items : byObject.values()) {
            items.sort();
        }
        return byObject;
    }

    private static void add(Map<String, List<Item>> byObject, Map<String, String> objectByKey, String key, Item item) {
        String objectKey = key == null ? null : objectByKey.get(key.toLowerCase());
        if (objectKey == null && key != null && key.length() >= 15) {
            objectKey = objectByKey.get(key.left(15).toLowerCase());
        }
        if (objectKey == null) {
            return;
        }
        if (!byObject.containsKey(objectKey)) {
            byObject.put(objectKey, new List<Item>());
        }
        byObject.get(objectKey).add(item);
    }

    private static String qualified(String namespacePrefix, String name) {
        return String.isBlank(namespacePrefix) ? name : namespacePrefix + '__' + name;
    }
}
