/**
 * Writes the Mask_Run__c audit records: one per object per run.
 *
 * In system mode, on purpose. A run is started by someone with the Sandbox Data Mask Admin permission set, by a
 * flow, or by the sandbox post-copy hook, which the platform runs as its Automated Process user, and the audit
 * trail has to be written whichever of them it is. What controls the feature is Apex class access and the
 * sandbox guard; who can read the records afterwards is ordinary object and field security.
 */
public with sharing class MaskRunLog {
    public static Id create(MaskPlan.Step step, String runGroup) {
        Mask_Run__c run = new Mask_Run__c(
            Object_API_Name__c = step.objectApiName,
            Fields_Masked__c = step.fieldList().abbreviate(255),
            Status__c = 'Queued',
            Run_Group__c = runGroup
        );
        insert as system run;
        return run.Id;
    }

    public static void markRunning(Id runId, Id jobId) {
        Mask_Run__c run = new Mask_Run__c(Id = runId, Status__c = 'Running', Batch_Job_Id__c = jobId, Started__c = System.now());
        update as system run;
    }

    public static void finish(Id runId, Integer processed, Integer failed, List<String> errors, Integer batchFailures) {
        Boolean clean = failed == 0 && (batchFailures == null || batchFailures == 0);
        Mask_Run__c run = new Mask_Run__c(
            Id = runId,
            Status__c = clean ? 'Completed' : 'Completed with errors',
            Records_Processed__c = processed,
            Records_Failed__c = failed,
            Batch_Failures__c = batchFailures,
            Error_Summary__c = errors.isEmpty() ? null : String.join(errors, '\n').abbreviate(32768),
            Finished__c = System.now()
        );
        update as system run;
    }
}
