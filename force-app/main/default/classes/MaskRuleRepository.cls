/**
 * Reads Mask_Rule__mdt and Mask_Object__mdt, in system mode: the rules are configuration the run needs whoever
 * started it, including the platform's Automated Process user after a refresh. Tests inject rules through the
 * @TestVisible overrides because custom metadata records cannot be inserted in a test context.
 */
public with sharing class MaskRuleRepository {
    private static final Decimal DEFAULT_ORDER = 1000000;

    /** Per-object settings: processing order and an optional WHERE clause. */
    public class ObjectScope implements Comparable {
        public String objectApiName { get; private set; }
        public String whereClause { get; private set; }
        public Decimal order { get; private set; }
        public Boolean active { get; private set; }

        public ObjectScope(String objectApiName, String whereClause, Decimal order, Boolean active) {
            this.objectApiName = objectApiName;
            this.whereClause = whereClause;
            this.order = order == null ? DEFAULT_ORDER : order;
            this.active = active == null ? true : active;
        }

        public Integer compareTo(Object other) {
            ObjectScope that = (ObjectScope) other;
            if (this.order != that.order) {
                return this.order < that.order ? -1 : 1;
            }
            return this.objectApiName.toLowerCase().compareTo(that.objectApiName.toLowerCase());
        }
    }

    /** A Mask Rule record as stored, active or not: what the setup screen and the rule writer work from. */
    public class StoredRule {
        public String developerName { get; private set; }
        public String label { get; private set; }
        public MaskRule rule { get; private set; }
        /** Order as stored, which may be null; MaskRule.order turns null into 0. */
        public Decimal storedOrder { get; private set; }
        public Boolean active { get; private set; }

        public StoredRule(String developerName, String label, MaskRule rule, Decimal storedOrder, Boolean active) {
            this.developerName = developerName;
            this.label = label;
            this.rule = rule;
            this.storedOrder = storedOrder;
            this.active = active == null ? false : active;
        }
    }

    @TestVisible
    private static List<MaskRule> ruleOverride;
    @TestVisible
    private static List<StoredRule> storedOverride;
    @TestVisible
    private static List<ObjectScope> scopeOverride;

    /** Active rules grouped by lower-cased object API name, each list in rule order. */
    public static Map<String, List<MaskRule>> activeRulesByObject() {
        Map<String, List<MaskRule>> byObject = new Map<String, List<MaskRule>>();
        for (MaskRule rule : loadRules()) {
            String key = rule.objectApiName.toLowerCase();
            if (!byObject.containsKey(key)) {
                byObject.put(key, new List<MaskRule>());
            }
            byObject.get(key).add(rule);
        }
        return byObject;
    }

    /**
     * The objects to process, in order: every object with at least one active rule, unless a Mask Object row
     * switches it off. Objects without a row run after the configured ones, alphabetically.
     */
    public static List<ObjectScope> orderedScopes(Map<String, List<MaskRule>> rulesByObject) {
        Map<String, ObjectScope> configured = new Map<String, ObjectScope>();
        for (ObjectScope scope : loadScopes()) {
            configured.put(scope.objectApiName.toLowerCase(), scope);
        }
        List<ObjectScope> scopes = new List<ObjectScope>();
        for (String key : rulesByObject.keySet()) {
            ObjectScope scope = configured.get(key);
            if (scope == null) {
                scope = new ObjectScope(rulesByObject.get(key)[0].objectApiName, null, DEFAULT_ORDER, true);
            }
            if (scope.active) {
                scopes.add(scope);
            }
        }
        scopes.sort();
        return scopes;
    }

    /** Every Mask Rule record, active or not, by developer name. */
    public static List<StoredRule> allRules() {
        if (storedOverride != null) {
            return storedOverride;
        }
        List<StoredRule> stored = new List<StoredRule>();
        if (ruleOverride != null) {
            for (MaskRule rule : ruleOverride) {
                String name = developerNameFor(rule.objectApiName, rule.fieldApiName);
                stored.add(new StoredRule(name, labelFor(rule.objectApiName, rule.fieldApiName), rule, rule.order, true));
            }
            return stored;
        }
        for (Mask_Rule__mdt record : [
            SELECT DeveloperName, MasterLabel, Object_API_Name__c, Field_API_Name__c, Strategy__c, Fixed_Value__c, Preserve_Blank__c, Order__c, Active__c
            FROM Mask_Rule__mdt
            WITH SYSTEM_MODE
            ORDER BY DeveloperName
            LIMIT 5000
        ]) {
            stored.add(new StoredRule(record.DeveloperName, record.MasterLabel, MaskRule.fromMetadata(record), record.Order__c, record.Active__c));
        }
        return stored;
    }

    /**
     * The developer name a rule for this field gets: "Contact_Email", "Patient_c_Home_Address_c". Letters, digits,
     * and single underscores, at most 40 characters; a longer name is cut and given a short hash so it stays unique.
     */
    public static String developerNameFor(String objectApiName, String fieldApiName) {
        String name = (objectApiName + '_' + fieldApiName).replaceAll('[^A-Za-z0-9]+', '_').removeStart('_').removeEnd('_');
        if (name.length() <= 40) {
            return name;
        }
        String tag = EncodingUtil.convertToHex(Crypto.generateDigest('SHA-256', Blob.valueOf(name.toLowerCase()))).substring(0, 6);
        return name.substring(0, 33).removeEnd('_') + '_' + tag;
    }

    /** The label a rule for this field gets: "Contact Email", "Patient Home Address". */
    public static String labelFor(String objectApiName, String fieldApiName) {
        String label = (objectApiName + ' ' + fieldApiName).replaceAll('__(c|pc)\\b', '').replaceAll('_+', ' ').normalizeSpace();
        return label.abbreviate(40);
    }

    private static List<MaskRule> loadRules() {
        if (ruleOverride != null) {
            return ruleOverride;
        }
        List<MaskRule> rules = new List<MaskRule>();
        if (storedOverride != null) {
            for (StoredRule stored : storedOverride) {
                if (stored.active) {
                    rules.add(stored.rule);
                }
            }
            return rules;
        }
        for (Mask_Rule__mdt record : [
            SELECT Object_API_Name__c, Field_API_Name__c, Strategy__c, Fixed_Value__c, Preserve_Blank__c, Order__c
            FROM Mask_Rule__mdt
            WHERE Active__c = true
            WITH SYSTEM_MODE
            ORDER BY Order__c NULLS LAST, DeveloperName
        ]) {
            rules.add(MaskRule.fromMetadata(record));
        }
        return rules;
    }

    private static List<ObjectScope> loadScopes() {
        if (scopeOverride != null) {
            return scopeOverride;
        }
        List<ObjectScope> scopes = new List<ObjectScope>();
        for (Mask_Object__mdt record : [
            SELECT Object_API_Name__c, Where_Clause__c, Order__c, Active__c
            FROM Mask_Object__mdt
            WITH SYSTEM_MODE
            LIMIT 500
        ]) {
            scopes.add(new ObjectScope(record.Object_API_Name__c, record.Where_Clause__c, record.Order__c, record.Active__c));
        }
        return scopes;
    }
}
