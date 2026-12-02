/**
 * Every maskable field of one object and what is known about it: the signals that it holds personal data, the
 * strategies that fit its type, the one to suggest, and the Mask Rule it already has. This is what the Mask Setup
 * screen lists, so choosing fields is ticking boxes instead of hand-making custom metadata records.
 *
 * It reads the schema and the rules, never the data, so it is safe in production, which is where rules are best
 * set up: custom metadata travels to every sandbox with the refresh.
 */
public with sharing class MaskFieldCatalog {
    /** Every strategy, in the order the setup screen offers them. All of them fit a nillable text field. */
    public static final List<String> STRATEGIES = new List<String>{ 'FirstName', 'LastName', 'Email', 'Phone', 'Street', 'Scramble', 'Hash', 'Fixed', 'Null' };

    public class ObjectOption implements Comparable {
        @AuraEnabled
        public String apiName { get; private set; }
        @AuraEnabled
        public String label { get; private set; }
        @AuraEnabled
        public Integer activeRules { get; private set; }

        public ObjectOption(String apiName, String label, Integer activeRules) {
            this.apiName = apiName;
            this.label = label;
            this.activeRules = activeRules;
        }

        public Integer compareTo(Object other) {
            ObjectOption that = (ObjectOption) other;
            Integer byLabel = this.label.toLowerCase().compareTo(that.label.toLowerCase());
            return byLabel != 0 ? byLabel : this.apiName.toLowerCase().compareTo(that.apiName.toLowerCase());
        }
    }

    public class FieldOption implements Comparable {
        @AuraEnabled
        public String apiName { get; private set; }
        @AuraEnabled
        public String label { get; private set; }
        @AuraEnabled
        public String typeLabel { get; private set; }
        @AuraEnabled
        public Boolean custom { get; private set; }
        /** Why the field looks like personal data, or null when nothing suggests it. */
        @AuraEnabled
        public String signals { get; private set; }
        /** The strategies that fit the field's type. Empty for a required non-text field, which cannot be masked. */
        @AuraEnabled
        public List<String> strategies { get; private set; }
        @AuraEnabled
        public String suggestedStrategy { get; private set; }
        /** Developer name of the field's Mask Rule record, or null when it has none. */
        @AuraEnabled
        public String ruleName { get; private set; }
        @AuraEnabled
        public Boolean ruleActive { get; private set; }
        @AuraEnabled
        public String strategy { get; private set; }
        @AuraEnabled
        public String fixedValue { get; private set; }

        public FieldOption(String objectName, Schema.DescribeFieldResult fieldDescribe, Map<String, String> classifications, MaskRuleRepository.StoredRule stored) {
            String fieldType = String.valueOf(fieldDescribe.getType());
            apiName = fieldDescribe.getName();
            label = fieldDescribe.getLabel();
            typeLabel = MaskCoverageAudit.typeLabel(fieldType);
            custom = fieldDescribe.isCustom();
            List<String> reasons = MaskCoverageAudit.signalsFor(objectName, apiName, fieldType, classifications);
            signals = reasons.isEmpty() ? null : String.join(reasons, '; ');
            strategies = MaskFieldCatalog.strategiesFor(fieldType, fieldDescribe.isNillable());
            suggestedStrategy = MaskFieldCatalog.suggestStrategy(apiName, fieldType, fieldDescribe.isNillable());
            ruleActive = stored != null && stored.active;
            if (stored != null) {
                ruleName = stored.developerName;
                strategy = stored.rule.strategy;
                fixedValue = stored.rule.fixedValue;
            }
        }

        /** Looks like personal data, can be masked, and has no active rule: the fields worth a second look. */
        @AuraEnabled
        public Boolean suggested {
            get {
                return signals != null && !ruleActive && !strategies.isEmpty();
            }
        }

        private Integer rank() {
            return ruleActive ? 0 : (suggested ? 1 : 2);
        }

        public Integer compareTo(Object other) {
            FieldOption that = (FieldOption) other;
            if (this.rank() != that.rank()) {
                return this.rank() < that.rank() ? -1 : 1;
            }
            Integer byLabel = this.label.toLowerCase().compareTo(that.label.toLowerCase());
            return byLabel != 0 ? byLabel : this.apiName.toLowerCase().compareTo(that.apiName.toLowerCase());
        }
    }

    /**
     * The objects the setup screen offers: every object with a Mask Rule, Account, Contact, Lead, Case, and every
     * custom object. Any other object can still be opened by API name.
     */
    public static List<ObjectOption> objects() {
        Map<String, Integer> activeRules = new Map<String, Integer>();
        Set<String> names = MaskCoverageAudit.defaultScope();
        for (MaskRuleRepository.StoredRule stored : MaskRuleRepository.allRules()) {
            names.add(stored.rule.objectApiName);
            if (stored.active) {
                String key = stored.rule.objectApiName.toLowerCase();
                activeRules.put(key, (activeRules.containsKey(key) ? activeRules.get(key) : 0) + 1);
            }
        }
        Map<String, Schema.SObjectType> globalDescribe = Schema.getGlobalDescribe();
        Map<String, ObjectOption> options = new Map<String, ObjectOption>();
        for (String name : names) {
            Schema.SObjectType type = globalDescribe.get(name.toLowerCase());
            if (type == null) {
                continue; // a rule that points at an object this org does not have; MaskPlan.validate() reports it
            }
            Schema.DescribeSObjectResult describe = type.getDescribe(SObjectDescribeOptions.DEFERRED);
            String key = describe.getName().toLowerCase();
            options.put(key, new ObjectOption(describe.getName(), describe.getLabel(), activeRules.containsKey(key) ? activeRules.get(key) : 0));
        }
        List<ObjectOption> sorted = options.values();
        sorted.sort();
        return sorted;
    }

    /**
     * The fields of one object that a rule could target, fields with a rule first, then the ones that look like
     * personal data, then the rest. Throws ConfigException for an object the org does not have.
     */
    public static List<FieldOption> fieldsFor(String objectApiName) {
        Schema.DescribeSObjectResult objectDescribe = describe(objectApiName);
        String objectName = objectDescribe.getName();
        Map<String, MaskRuleRepository.StoredRule> rules = rulesByField(objectName);
        Map<String, String> classifications = MaskCoverageAudit.classificationsFor(new Set<String>{ objectName });
        List<FieldOption> options = new List<FieldOption>();
        for (Schema.SObjectField field : objectDescribe.fields.getMap().values()) {
            Schema.DescribeFieldResult fieldDescribe = field.getDescribe();
            String fieldType = String.valueOf(fieldDescribe.getType());
            if (!fieldDescribe.isUpdateable() || !MaskCoverageAudit.AUDITED_TYPES.contains(fieldType)) {
                continue;
            }
            MaskRuleRepository.StoredRule stored = rules.get(fieldDescribe.getName().toLowerCase());
            FieldOption option = new FieldOption(objectName, fieldDescribe, classifications, stored);
            options.add(option);
        }
        options.sort();
        return options;
    }

    /** Text fields take any strategy; anything else can only be cleared, and only when it is not required. */
    public static List<String> strategiesFor(String fieldType, Boolean nillable) {
        if (!MaskPlan.TEXT_TYPES.contains(fieldType)) {
            return nillable ? new List<String>{ 'Null' } : new List<String>();
        }
        List<String> fits = new List<String>();
        for (String strategy : STRATEGIES) {
            if (strategy != 'Null' || nillable) {
                fits.add(strategy);
            }
        }
        return fits;
    }

    /**
     * The strategy to offer first: the one named for the field's type or name where there is one, otherwise
     * Scramble, which keeps a value's shape and so is the least likely to trip a format check. Null for a field
     * no strategy fits.
     */
    public static String suggestStrategy(String fieldApiName, String fieldType, Boolean nillable) {
        if (!MaskPlan.TEXT_TYPES.contains(fieldType)) {
            return nillable ? 'Null' : null;
        }
        if (fieldType == 'EMAIL') {
            return 'Email';
        }
        if (fieldType == 'PHONE') {
            return 'Phone';
        }
        String words = ' ' + MaskCoverageAudit.nameWords(fieldApiName) + ' ';
        if (words.contains(' email ')) {
            return 'Email';
        }
        if (words.contains(' phone ') || words.contains(' mobile ') || words.contains(' fax ')) {
            return 'Phone';
        }
        if (words.contains(' first name ') || words.contains(' middle name ') || words.contains(' nickname ')) {
            return 'FirstName';
        }
        if (words.contains(' last name ') || words.contains(' maiden ')) {
            return 'LastName';
        }
        if (words.contains(' street ') || (words.contains(' address ') && !words.contains(' ip '))) {
            return 'Street';
        }
        return 'Scramble';
    }

    /** The describe for an object API name in any case. Throws ConfigException when the org does not have it. */
    public static Schema.DescribeSObjectResult describe(String objectApiName) {
        Schema.SObjectType type = String.isBlank(objectApiName) ? null : Schema.getGlobalDescribe().get(objectApiName.trim().toLowerCase());
        if (type == null) {
            throw new MaskPlan.ConfigException('Unknown object: ' + objectApiName);
        }
        return type.getDescribe(SObjectDescribeOptions.DEFERRED);
    }

    /** Lower-cased field API name -> the object's rule for it. When a field has several records, an active one wins. */
    public static Map<String, MaskRuleRepository.StoredRule> rulesByField(String objectApiName) {
        Map<String, MaskRuleRepository.StoredRule> byField = new Map<String, MaskRuleRepository.StoredRule>();
        for (MaskRuleRepository.StoredRule stored : MaskRuleRepository.allRules()) {
            if (!stored.rule.objectApiName.equalsIgnoreCase(objectApiName)) {
                continue;
            }
            String key = stored.rule.fieldApiName.toLowerCase();
            if (!byField.containsKey(key) || (stored.active && !byField.get(key).active)) {
                byField.put(key, stored);
            }
        }
        return byField;
    }
}
