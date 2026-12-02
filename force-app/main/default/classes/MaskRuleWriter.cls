/**
 * Turns field selections into Mask Rule records and deploys them with the Apex Metadata API, so adding a field to
 * the mask is a tick on the Mask Setup screen, or one line of Apex, instead of a hand-made custom metadata record.
 *
 * A selected field gets a rule (created, or updated and reactivated when one exists); a deselected field's rule is
 * deactivated, not deleted, so the history of what was once masked stays in the org. Selections are validated
 * against the schema with the same checks the run uses, before anything is deployed.
 *
 * Deployments are asynchronous. A failed one rings the bell of the user who saved; a successful one simply shows
 * up as rules. It needs Customize Application, like any other change to custom metadata.
 */
public with sharing class MaskRuleWriter {
    public class RuleWriteException extends Exception {
    }

    /** One field's desired state, as the setup screen sends it. */
    public class Selection {
        @AuraEnabled
        public String fieldApiName { get; set; }
        @AuraEnabled
        public Boolean selected { get; set; }
        @AuraEnabled
        public String strategy { get; set; }
        @AuraEnabled
        public String fixedValue { get; set; }
    }

    /** One Mask Rule record to deploy. */
    public class Change {
        public String action { get; private set; } // Create, Update, or Deactivate
        public String developerName { get; private set; }
        public String label { get; private set; }
        public MaskRule rule { get; private set; }
        public Decimal storedOrder { get; private set; }
        public Boolean active { get; private set; }

        public Change(String action, String developerName, String label, MaskRule rule, Decimal storedOrder, Boolean active) {
            this.action = action;
            this.developerName = developerName;
            this.label = label;
            this.rule = rule;
            this.storedOrder = storedOrder;
            this.active = active;
        }
    }

    public class Outcome {
        /** The deployment to look for under Setup > Deployment Status. Null when nothing had to change. */
        @AuraEnabled
        public Id deploymentId { get; private set; }
        @AuraEnabled
        public Integer created { get; private set; }
        @AuraEnabled
        public Integer updated { get; private set; }
        @AuraEnabled
        public Integer deactivated { get; private set; }

        public Outcome(List<Change> changes, Id deploymentId) {
            this.deploymentId = deploymentId;
            created = 0;
            updated = 0;
            deactivated = 0;
            for (Change change : changes) {
                if (change.action == 'Create') {
                    created++;
                } else if (change.action == 'Update') {
                    updated++;
                } else {
                    deactivated++;
                }
            }
        }

        public Integer total() {
            return created + updated + deactivated;
        }
    }

    /** Tells the user who saved when the deployment fails. A deployment that succeeds shows up as rules. */
    public class DeployCallback implements Metadata.DeployCallback {
        private final Id userId;
        private final String objectApiName;

        public DeployCallback(Id userId, String objectApiName) {
            this.userId = userId;
            this.objectApiName = objectApiName;
        }

        public void handleResult(Metadata.DeployResult result, Metadata.DeployCallbackContext context) {
            if (result.status == Metadata.DeployStatus.Succeeded) {
                return;
            }
            String problem = result.errorMessage;
            if (result.details != null && result.details.componentFailures != null && !result.details.componentFailures.isEmpty()) {
                problem = result.details.componentFailures[0].problem;
            }
            String body = 'The Mask Rules for ' + objectApiName + ' could not be deployed: ' + (String.isBlank(problem) ? String.valueOf(result.status) : problem);
            MaskRunNotifier.notifyUser(userId, 'Mask rules were not saved', body.abbreviate(750), SETUP_TAB_PAGE_REF);
        }
    }

    public static final String SETUP_TAB_PAGE_REF = '{"type":"standard__navItemPage","attributes":{"apiName":"Mask_Setup"}}';
    private static final String CUSTOMIZE_APPLICATION_NEEDED = 'Saving Mask Rules deploys custom metadata, which needs the Customize Application permission.';

    @TestVisible
    private static Metadata.DeployContainer lastContainer;

    /** Validates the selections, works out which records change, and queues their deployment. */
    public static Outcome save(String objectApiName, List<Selection> selections) {
        List<Change> changes = plan(objectApiName, selections);
        if (changes.isEmpty()) {
            return new Outcome(changes, null);
        }
        requireCustomizeApplication();
        lastContainer = containerFor(changes);
        Id deploymentId;
        if (!Test.isRunningTest()) { // the platform refuses to queue a deployment from a test
            deploymentId = Metadata.Operations.enqueueDeployment(lastContainer, new DeployCallback(UserInfo.getUserId(), objectApiName));
        }
        return new Outcome(changes, deploymentId);
    }

    /**
     * Adds a rule, with the suggested strategy, for every field of the object that looks like personal data and
     * has no active rule: the coverage audit's findings turned into rules in one call.
     */
    public static Outcome addSuggested(String objectApiName) {
        List<Selection> selections = new List<Selection>();
        for (MaskFieldCatalog.FieldOption option : MaskFieldCatalog.fieldsFor(objectApiName)) {
            if (option.suggested) {
                Selection selection = new Selection();
                selection.fieldApiName = option.apiName;
                selection.selected = true;
                selection.strategy = option.suggestedStrategy;
                selections.add(selection);
            }
        }
        return save(objectApiName, selections);
    }

    /**
     * The records that have to change for the selections to hold, checked against the schema. A selection that
     * already matches its rule produces nothing. Throws ConfigException for an unknown object or field, a strategy
     * that does not fit the field, or a selected field without a strategy.
     */
    public static List<Change> plan(String objectApiName, List<Selection> selections) {
        Schema.DescribeSObjectResult objectDescribe = MaskFieldCatalog.describe(objectApiName);
        String objectName = objectDescribe.getName();
        Map<String, Schema.SObjectField> fields = objectDescribe.fields.getMap();
        Map<String, MaskRuleRepository.StoredRule> existing = MaskFieldCatalog.rulesByField(objectName);
        Set<String> takenNames = new Set<String>();
        for (MaskRuleRepository.StoredRule stored : MaskRuleRepository.allRules()) {
            takenNames.add(stored.developerName.toLowerCase());
        }
        MaskPlan.Step toValidate = new MaskPlan.Step(objectName, null);
        List<Change> changes = new List<Change>();
        for (Selection selection : selections == null ? new List<Selection>() : selections) {
            Schema.SObjectField field = String.isBlank(selection.fieldApiName) ? null : fields.get(selection.fieldApiName.trim().toLowerCase());
            if (field == null) {
                throw new MaskPlan.ConfigException('Unknown field: ' + objectName + '.' + selection.fieldApiName);
            }
            String fieldName = field.getDescribe().getName();
            MaskRuleRepository.StoredRule stored = existing.get(fieldName.toLowerCase());
            if (selection.selected != true) {
                if (stored != null && stored.active) {
                    changes.add(new Change('Deactivate', stored.developerName, stored.label, stored.rule, stored.storedOrder, false));
                }
                continue;
            }
            if (String.isBlank(selection.strategy)) {
                throw new MaskPlan.ConfigException('Choose a strategy for ' + objectName + '.' + fieldName + '.');
            }
            String fixedValue = selection.strategy == 'Fixed' && String.isNotBlank(selection.fixedValue) ? selection.fixedValue.trim() : null;
            MaskRule wanted = new MaskRule(objectName, fieldName, selection.strategy).withFixedValue(fixedValue);
            if (stored == null) {
                String name = uniqueName(objectName, fieldName, takenNames);
                changes.add(new Change('Create', name, MaskRuleRepository.labelFor(objectName, fieldName), wanted, null, true));
            } else if (!stored.active || stored.rule.strategy != wanted.strategy || stored.rule.fixedValue != wanted.fixedValue) {
                wanted.withPreserveBlank(stored.rule.preserveBlank).withOrder(stored.rule.order);
                changes.add(new Change('Update', stored.developerName, stored.label, wanted, stored.storedOrder, true));
            } else {
                continue;
            }
            toValidate.rules.add(wanted);
        }
        MaskPlan.validateStep(toValidate);
        return changes;
    }

    /** The deployment for a set of changes: one custom metadata record each, every field written. */
    @TestVisible
    private static Metadata.DeployContainer containerFor(List<Change> changes) {
        Metadata.DeployContainer container = new Metadata.DeployContainer();
        for (Change change : changes) {
            Metadata.CustomMetadata record = new Metadata.CustomMetadata();
            record.fullName = 'Mask_Rule.' + change.developerName;
            record.label = change.label;
            record.values.add(value('Object_API_Name__c', change.rule.objectApiName));
            record.values.add(value('Field_API_Name__c', change.rule.fieldApiName));
            record.values.add(value('Strategy__c', change.rule.strategy));
            record.values.add(value('Fixed_Value__c', change.rule.fixedValue));
            record.values.add(value('Preserve_Blank__c', change.rule.preserveBlank));
            record.values.add(value('Order__c', change.storedOrder));
            record.values.add(value('Active__c', change.active));
            container.addMetadata(record);
        }
        return container;
    }

    private static Metadata.CustomMetadataValue value(String field, Object fieldValue) {
        Metadata.CustomMetadataValue entry = new Metadata.CustomMetadataValue();
        entry.field = field;
        entry.value = fieldValue;
        return entry;
    }

    /** A developer name no other rule uses. Hand-made records can already hold the obvious one. */
    private static String uniqueName(String objectApiName, String fieldApiName, Set<String> takenNames) {
        String name = MaskRuleRepository.developerNameFor(objectApiName, fieldApiName);
        Integer suffix = 2;
        while (takenNames.contains(name.toLowerCase())) {
            String tail = '_' + suffix++;
            name = MaskRuleRepository.developerNameFor(objectApiName, fieldApiName).left(40 - tail.length()).removeEnd('_') + tail;
        }
        takenNames.add(name.toLowerCase());
        return name;
    }

    private static void requireCustomizeApplication() {
        List<PermissionSetAssignment> grants = [
            SELECT Id
            FROM PermissionSetAssignment
            WHERE AssigneeId = :UserInfo.getUserId() AND PermissionSet.PermissionsCustomizeApplication = true
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        if (grants.isEmpty()) {
            throw new RuleWriteException(CUSTOMIZE_APPLICATION_NEEDED);
        }
    }
}
