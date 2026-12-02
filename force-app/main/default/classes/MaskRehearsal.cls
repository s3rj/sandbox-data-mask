/**
 * A rehearsal for the mask. It masks a sample of an object's records and saves them inside a savepoint, so the
 * org's validation rules, record-triggered flows, triggers, and duplicate rules all judge the fake values for
 * real, collects what they reject, and rolls everything back. Nothing is kept.
 *
 * Three things make the answer useful rather than merely true:
 *   - The same sample is first saved unchanged. A record that already fails to save as it is (old data that
 *     breaks a newer rule) is reported separately, because no choice of strategy will fix it.
 *   - When a rejection names a masked text field, the sample is tried again with Scramble on that field, which
 *     keeps a value's length, letters, digits, and punctuation, and the result says whether that conforms.
 *   - The flows and triggers that run on every masked record are listed, because the ones that accept the
 *     record and then act on it never show up as errors.
 *
 * Sandbox only, like the run: it writes before it rolls back. Without sharing, like the batch, so it sees the
 * records the batch will see. One call costs up to five saves of the sample (masked, unchanged, and up to three
 * Scramble trials), all of which count against the transaction's limits even though they are rolled back.
 *
 * What a rollback does not undo: platform events published immediately, and Apex static variables. A trigger
 * that guards against recursion with a static flag may therefore run only in the first save, which is why the
 * masked save is the first one.
 */
public without sharing class MaskRehearsal {
    public static final Integer DEFAULT_SAMPLE = 50;
    public static final Integer MAX_SAMPLE = 200;
    private static final Integer MAX_SCRAMBLE_TRIALS = 3;
    private static final Integer MAX_MESSAGE_LENGTH = 500;
    private static final String FLOW_FAILED = 'CANNOT_EXECUTE_FLOW_TRIGGER';

    @TestVisible
    private static Boolean roomOverride;

    public class Request {
        @InvocableVariable(label='Object API names' description='Comma-separated. Blank rehearses every object with active Mask Rules.')
        public String objectApiNames;
        @InvocableVariable(label='Sample size' description='Records per object, 1 to 200. Defaults to 50.')
        public Integer sampleSize;
    }

    public class Response {
        @InvocableVariable(label='Conforms' description='True when no masked record was rejected because of its masked values.')
        public Boolean conforms;
        @InvocableVariable(label='Records blocked by the mask' description='Sampled records that save as they are but not once masked.')
        public Integer blockedByMask;
        @InvocableVariable(label='Report' description='The rehearsal as text.')
        public String report;
    }

    /** One reason records were rejected, with how many of the sample it hit. */
    public class Failure implements Comparable {
        @AuraEnabled
        public String statusCode { get; private set; }
        @AuraEnabled
        public String message { get; private set; }
        /** The fields the platform attached the error to. Empty for a rule shown at the top of the page, or a flow. */
        @AuraEnabled
        public List<String> fields { get; private set; }
        /** True when these records fail the same way saved unchanged: existing data, not the mask. */
        @AuraEnabled
        public Boolean preExisting { get; private set; }
        @AuraEnabled
        public Integer records { get; set; }
        @AuraEnabled
        public String exampleRecordId { get; private set; }
        @AuraEnabled
        public String advice { get; set; }

        public Failure(String statusCode, String message, List<String> fields, Boolean preExisting, Id exampleRecordId) {
            this.statusCode = statusCode;
            this.message = message;
            this.fields = fields;
            this.preExisting = preExisting;
            this.exampleRecordId = exampleRecordId;
            this.records = 0;
        }

        public Integer compareTo(Object other) {
            Failure that = (Failure) other;
            if (this.preExisting != that.preExisting) {
                return this.preExisting ? 1 : -1; // what the mask causes comes first
            }
            return that.records - this.records;
        }
    }

    public class Result {
        @AuraEnabled
        public String objectApiName { get; private set; }
        @AuraEnabled
        public Integer sampled { get; set; }
        @AuraEnabled
        public Integer wouldSave { get; set; }
        /** Records that save unchanged but are rejected once masked. */
        @AuraEnabled
        public Integer blockedByMask { get; set; }
        /** Records that are rejected the same way when saved unchanged. */
        @AuraEnabled
        public Integer alreadyFailing { get; set; }
        @AuraEnabled
        public List<Failure> failures { get; private set; }
        @AuraEnabled
        public List<MaskAutomationInventory.Item> automation { get; set; }
        /** Why the automation list is missing, when the running user cannot read setup objects. */
        @AuraEnabled
        public String automationNote { get; set; }
        /** Set when the object was not rehearsed because the transaction was out of room. */
        @AuraEnabled
        public String skipped { get; set; }

        @AuraEnabled
        public Boolean conforms {
            get {
                return skipped == null && blockedByMask == 0;
            }
        }

        public Result(String objectApiName) {
            this.objectApiName = objectApiName;
            sampled = 0;
            wouldSave = 0;
            blockedByMask = 0;
            alreadyFailing = 0;
            failures = new List<Failure>();
            automation = new List<MaskAutomationInventory.Item>();
        }
    }

    /** Rehearses the active rules of one object on up to `sampleSize` of the records the run would mask. */
    public static Result rehearse(String objectApiName, Integer sampleSize) {
        OrgGuard.requireSandbox();
        MaskPlan.Step step = stepFor(MaskPlan.fromMetadata(), objectApiName);
        return rehearseStep(step, SandboxDataMaskRunner.resolveSalt(), sampleOf(sampleSize));
    }

    /**
     * Rehearses every object with active rules, in run order, in this one transaction. An object the transaction
     * no longer has room for is returned as skipped rather than risking the limit; rehearse it on its own.
     */
    public static List<Result> rehearseAll(Integer sampleSize) {
        OrgGuard.requireSandbox();
        MaskPlan plan = MaskPlan.fromMetadata();
        if (plan.steps.isEmpty()) {
            throw new SandboxDataMaskRunner.MaskRunException('Nothing to rehearse: there are no active Mask Rule records.');
        }
        plan.validate();
        String salt = SandboxDataMaskRunner.resolveSalt();
        Integer sample = sampleOf(sampleSize);
        List<Result> results = new List<Result>();
        for (MaskPlan.Step step : plan.steps) {
            if (hasRoomFor(sample)) {
                results.add(rehearseStep(step, salt, sample));
            } else {
                Result skipped = new Result(step.objectApiName);
                skipped.skipped = 'Not rehearsed: the earlier objects used most of this transaction\'s limits. Rehearse ' + step.objectApiName + ' on its own.';
                results.add(skipped);
            }
        }
        return results;
    }

    @InvocableMethod(
        label='Rehearse sandbox data mask'
        description='Masks a sample of records, saves them so validation rules and flows run against the fake values, reports what they reject, and rolls everything back. Sandbox only.'
        category='Sandbox Data Mask'
    )
    public static List<Response> rehearseFromFlow(List<Request> requests) {
        List<Response> responses = new List<Response>();
        for (Request request : requests) {
            List<Result> results = new List<Result>();
            if (String.isBlank(request.objectApiNames)) {
                results = rehearseAll(request.sampleSize);
            } else {
                for (String name : request.objectApiNames.split(',')) {
                    if (String.isNotBlank(name)) {
                        results.add(rehearse(name.trim(), request.sampleSize));
                    }
                }
            }
            Response response = new Response();
            response.conforms = true;
            response.blockedByMask = 0;
            for (Result result : results) {
                response.conforms = response.conforms && result.conforms;
                response.blockedByMask += result.blockedByMask;
            }
            response.report = report(results);
            responses.add(response);
        }
        return responses;
    }

    /** The rehearsal as text, for the CLI, the Developer Console, or a Flow screen. */
    public static String report(List<Result> results) {
        List<String> lines = new List<String>();
        for (Result result : results) {
            if (!lines.isEmpty()) {
                lines.add('');
            }
            lines.addAll(reportLines(result));
        }
        return String.join(lines, '\n');
    }

    private static List<String> reportLines(Result result) {
        List<String> lines = new List<String>();
        if (result.skipped != null) {
            lines.add(result.objectApiName + ': ' + result.skipped);
            return lines;
        }
        lines.add('Rehearsal of the active rules on ' + result.objectApiName + ': ' + result.sampled + ' record(s) masked, saved, and rolled back. Nothing was kept.');
        if (result.sampled == 0) {
            lines.add('  No records in scope, so there was nothing to try.');
        } else {
            String counts = '  ' + result.wouldSave + ' would save';
            if (result.blockedByMask > 0) {
                counts += ', ' + result.blockedByMask + ' would be rejected because of their masked values';
            }
            if (result.alreadyFailing > 0) {
                counts += ', ' + result.alreadyFailing + ' cannot be saved even unchanged';
            }
            lines.add(counts + '.');
        }
        for (Failure failure : result.failures) {
            String target = failure.fields.isEmpty() ? '' : ' on ' + String.join(failure.fields, ', ');
            String origin = failure.preExisting ? ' (existing data, not the mask)' : '';
            lines.add('  ' + failure.records + ' x ' + failure.statusCode + target + origin + ': ' + failure.message + ' (for example ' + failure.exampleRecordId + ')');
            if (failure.advice != null) {
                lines.add('      ' + failure.advice);
            }
        }
        if (!result.automation.isEmpty()) {
            List<String> names = new List<String>();
            for (MaskAutomationInventory.Item item : result.automation) {
                names.add(item.describe());
            }
            lines.add('  Runs on every masked ' + result.objectApiName + ' record: ' + String.join(names, '; ') + '.');
        } else if (result.automationNote != null) {
            lines.add('  ' + result.automationNote);
        } else {
            lines.add('  No active record-triggered flows or Apex triggers run on an update of ' + result.objectApiName + '.');
        }
        return lines;
    }

    // Same admin-managed, describe-validated query as the batch; the only addition is the LIMIT.
    @SuppressWarnings('PMD.ApexSOQLInjection')
    private static Result rehearseStep(MaskPlan.Step step, String salt, Integer sample) {
        Map<String, Integer> fieldLengths = MaskPlan.validateStep(step);
        Result result = new Result(step.objectApiName);
        try {
            result.automation = MaskAutomationInventory.forObject(step.objectApiName);
        } catch (Exception e) {
            result.automationNote = 'The flows and triggers on ' + step.objectApiName + ' could not be listed: ' + e.getMessage();
        }
        List<SObject> originals = Database.query(step.soql() + ' LIMIT ' + sample, AccessLevel.SYSTEM_MODE);
        if (originals.isEmpty()) {
            return result;
        }
        // The masked save goes first: Apex statics survive a rollback, so a trigger that guards against recursion
        // with a static flag may do its work only in the first save of this transaction.
        List<Database.SaveResult> masked = save(maskedCopies(step, salt, fieldLengths, originals));
        List<Database.SaveResult> unchanged = save(untouched(originals));
        tally(result, originals, unchanged, masked);
        adviseOnShape(result, step, salt, fieldLengths, originals);
        result.failures.sort();
        return result;
    }

    /** Saves the records the way the batch does (system mode, partial success), keeps the verdicts, and rolls the save back. */
    private static List<Database.SaveResult> save(List<SObject> records) {
        Savepoint before = Database.setSavepoint();
        try {
            return Database.update(records, Masker.saveOptions(), AccessLevel.SYSTEM_MODE);
        } finally {
            Database.rollback(before);
        }
    }

    /** The same records with nothing but their Ids: an update that changes no field still runs every rule. */
    private static List<SObject> untouched(List<SObject> originals) {
        List<SObject> records = new List<SObject>();
        for (SObject original : originals) {
            records.add(original.getSObjectType().newSObject(original.Id));
        }
        return records;
    }

    private static List<SObject> maskedCopies(MaskPlan.Step step, String salt, Map<String, Integer> fieldLengths, List<SObject> originals) {
        List<SObject> copies = originals.deepClone(true, false, false);
        Masker masker = new Masker(step, salt, fieldLengths);
        for (SObject copy : copies) {
            masker.apply(copy);
        }
        return copies;
    }

    /**
     * Sorts each masked save into saved, already failing (rejected the same way unchanged), or blocked by the
     * mask, and groups the rejections by reason.
     */
    @TestVisible
    private static void tally(Result result, List<SObject> originals, List<Database.SaveResult> unchanged, List<Database.SaveResult> masked) {
        Map<String, Failure> byReason = new Map<String, Failure>();
        result.sampled = originals.size();
        for (Integer i = 0; i < masked.size(); i++) {
            if (masked[i].isSuccess()) {
                result.wouldSave++;
                continue;
            }
            Database.Error error = masked[i].getErrors()[0];
            Id recordId = originals[i].Id;
            String reason = reasonKey(error, recordId);
            Boolean preExisting = !unchanged[i].isSuccess() && reasonKey(unchanged[i].getErrors()[0], recordId) == reason;
            if (preExisting) {
                result.alreadyFailing++;
            } else {
                result.blockedByMask++;
            }
            String key = preExisting + '|' + reason;
            if (!byReason.containsKey(key)) {
                List<String> fields = error.getFields() == null ? new List<String>() : new List<String>(error.getFields());
                byReason.put(key, new Failure(String.valueOf(error.getStatusCode()), readable(error.getMessage(), recordId), fields, preExisting, recordId));
            }
            byReason.get(key).records++;
        }
        result.failures.addAll(byReason.values());
        for (Failure failure : result.failures) {
            failure.advice = adviceFor(failure);
        }
    }

    /**
     * For a rejection that names a masked text field, tries the sample again with Scramble on that field and says
     * whether the rejection goes away. Scramble keeps a value's shape, which is what most format rules check.
     */
    private static void adviseOnShape(Result result, MaskPlan.Step step, String salt, Map<String, Integer> fieldLengths, List<SObject> originals) {
        Map<String, Schema.SObjectField> schemaFields = MaskFieldCatalog.describe(step.objectApiName).fields.getMap();
        Map<String, MaskRule> rulesByField = new Map<String, MaskRule>();
        for (MaskRule rule : step.rules) {
            String fieldType = String.valueOf(schemaFields.get(rule.fieldApiName.toLowerCase()).getDescribe().getType());
            if (rule.strategy != 'Scramble' && MaskPlan.TEXT_TYPES.contains(fieldType)) {
                rulesByField.put(rule.fieldApiName.toLowerCase(), rule); // only text fields can take Scramble
            }
        }
        Map<String, String> verdictByField = new Map<String, String>();
        for (Failure failure : result.failures) {
            if (failure.preExisting) {
                continue;
            }
            for (String field : failure.fields) {
                String key = field.toLowerCase();
                MaskRule rule = rulesByField.get(key);
                if (rule == null) {
                    continue;
                }
                if (!verdictByField.containsKey(key) && verdictByField.size() < MAX_SCRAMBLE_TRIALS) {
                    Integer stillRejected = rejectionsNaming(key, save(maskedCopies(withScramble(step, key), salt, fieldLengths, originals)));
                    verdictByField.put(key, stillRejected == 0
                        ? 'Scramble on ' + rule.fieldApiName + ' passes on this sample: it keeps each value\'s length, letters, digits, and punctuation. Switch the rule\'s strategy to Scramble.'
                        : 'Scramble on ' + rule.fieldApiName + ' is rejected too (' + stillRejected + ' of ' + originals.size() + '). Use Fixed with a value the rule accepts, or bypass the rule for the masking user.');
                }
                if (verdictByField.containsKey(key)) {
                    failure.advice = verdictByField.get(key);
                    break;
                }
            }
        }
    }

    private static MaskPlan.Step withScramble(MaskPlan.Step step, String fieldKey) {
        MaskPlan.Step alternative = new MaskPlan.Step(step.objectApiName, step.whereClause);
        for (MaskRule rule : step.rules) {
            Boolean swap = rule.fieldApiName.toLowerCase() == fieldKey;
            alternative.rules.add(swap ? new MaskRule(rule.objectApiName, rule.fieldApiName, 'Scramble').withPreserveBlank(rule.preserveBlank).withOrder(rule.order) : rule);
        }
        return alternative;
    }

    private static Integer rejectionsNaming(String fieldKey, List<Database.SaveResult> saved) {
        Integer count = 0;
        for (Database.SaveResult outcome : saved) {
            if (outcome.isSuccess()) {
                continue;
            }
            List<String> fields = outcome.getErrors()[0].getFields();
            for (String field : fields == null ? new List<String>() : fields) {
                if (field.toLowerCase() == fieldKey) {
                    count++;
                    break;
                }
            }
        }
        return count;
    }

    /** What to do about a rejection when no Scramble trial applies. */
    private static String adviceFor(Failure failure) {
        if (failure.preExisting) {
            return 'These records are rejected even when saved unchanged, so no strategy will get them masked. Fix the data, or bypass the rule for the masking user.';
        }
        // A flow that fails surfaces under the status code of whatever it tripped over; its own code is in the message.
        if (failure.statusCode == FLOW_FAILED || failure.message.contains(FLOW_FAILED)) {
            return 'A record-triggered flow fails on the masked record; the message names it. Fix the flow or give it a fault path, or deactivate it for the run.';
        }
        switch on failure.statusCode {
            when 'DUPLICATE_VALUE' {
                return 'Two masked values collide on a unique field. Hash keeps distinct values distinct.';
            }
            when 'FIELD_CUSTOM_VALIDATION_EXCEPTION' {
                return failure.fields.isEmpty()
                    ? 'A validation rule rejects the masked record. Its message is shown at the top of the page, so the platform does not name the field.'
                    : null;
            }
            when else {
                return null;
            }
        }
    }

    /** Status code, fields, and message without the parts that differ per record, so equal reasons group together. */
    private static String reasonKey(Database.Error error, Id recordId) {
        List<String> fields = error.getFields() == null ? new List<String>() : new List<String>(error.getFields());
        fields.sort();
        return error.getStatusCode() + '|' + String.join(fields, ',').toLowerCase() + '|' + readable(error.getMessage(), recordId);
    }

    /**
     * The platform's message without what differs from record to record (the record's own Id, a flow's error id)
     * and without the link to the API guide that flow failures carry.
     */
    private static String readable(String message, Id recordId) {
        if (message == null) {
            return '';
        }
        String text = message
            .replaceAll('You can look up ExceptionCode values in the <a[^>]*>[^<]*</a>\\.?', '')
            .replaceAll('Error ID: [0-9-]+ \\(-?[0-9]+\\)', '');
        if (recordId != null) {
            String fullId = String.valueOf(recordId);
            text = text.replace(fullId, 'this record').replace(fullId.left(15), 'this record');
        }
        return text.normalizeSpace().abbreviate(MAX_MESSAGE_LENGTH);
    }

    /** Room for the worst case of one more object: five saves of the sample, with their savepoints and rollbacks. */
    private static Boolean hasRoomFor(Integer sample) {
        if (roomOverride != null) {
            return roomOverride;
        }
        Integer saves = 2 + MAX_SCRAMBLE_TRIALS;
        return Limits.getDmlRows() + sample * saves + saves * 2 <= Limits.getLimitDmlRows() &&
            Limits.getDmlStatements() + saves * 3 <= Limits.getLimitDmlStatements() &&
            Limits.getCpuTime() < Limits.getLimitCpuTime() / 2;
    }

    private static Integer sampleOf(Integer requested) {
        return requested == null || requested < 1 ? DEFAULT_SAMPLE : Math.min(requested, MAX_SAMPLE);
    }

    private static MaskPlan.Step stepFor(MaskPlan plan, String objectApiName) {
        for (MaskPlan.Step step : plan.steps) {
            if (step.objectApiName.equalsIgnoreCase(objectApiName)) {
                return step;
            }
        }
        throw new SandboxDataMaskRunner.MaskRunException('No active Mask Rule targets ' + objectApiName + '.');
    }
}
