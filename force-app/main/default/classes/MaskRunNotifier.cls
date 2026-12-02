/**
 * Tells the user who started a run that it is finished, with the totals across every object in the run, through
 * a Lightning (bell) notification on desktop and mobile. Email would not arrive from most sandboxes, where
 * deliverability is "System email only" after a refresh; a custom notification does.
 */
public with sharing class MaskRunNotifier {
    public static final String NOTIFICATION_TYPE = 'Mask_Run_Finished';
    public static final String ADMIN_PERMISSION_SET = 'Sandbox_Data_Mask_Admin';
    private static final Integer MAX_RECIPIENTS = 500; // the most one custom notification can be sent to

    @TestVisible
    private static String lastTitle;
    @TestVisible
    private static String lastBody;
    @TestVisible
    private static String lastError;

    /** Called by the last object's batch. Sums the Mask Run records of the group and notifies the running user. */
    public static void runFinished(String runGroup) {
        if (String.isBlank(runGroup)) {
            return;
        }
        Integer objects = 0;
        Long processed = 0;
        Long failed = 0;
        Integer batchFailures = 0;
        Id latestRun;
        for (Mask_Run__c run : [
            SELECT Id, Records_Processed__c, Records_Failed__c, Batch_Failures__c
            FROM Mask_Run__c
            WHERE Run_Group__c = :runGroup
            WITH SYSTEM_MODE
            ORDER BY CreatedDate DESC
            LIMIT 500
        ]) {
            objects++;
            processed += run.Records_Processed__c == null ? 0 : run.Records_Processed__c.longValue();
            failed += run.Records_Failed__c == null ? 0 : run.Records_Failed__c.longValue();
            batchFailures += run.Batch_Failures__c == null ? 0 : run.Batch_Failures__c.intValue();
            if (latestRun == null) {
                latestRun = run.Id;
            }
        }
        if (objects == 0) {
            return;
        }
        Boolean clean = failed == 0 && batchFailures == 0;
        String title = clean ? 'Sandbox data mask finished' : 'Sandbox data mask finished with errors';
        String body = objects + (objects == 1 ? ' object, ' : ' objects, ') + Decimal.valueOf(processed).format() + ' records masked';
        if (failed > 0) {
            body += ', ' + Decimal.valueOf(failed).format() + ' failed';
        }
        if (batchFailures > 0) {
            body += ', ' + batchFailures + ' batch execution(s) failed';
        }
        body += '. Open Mask Runs for the details.';
        lastTitle = title;
        lastBody = body;
        send(title, body, latestRun, null, recipientsFor(UserInfo.getUserId(), UserInfo.getUserType()));
    }

    /**
     * Who to tell. Normally the user who started the run. A run started by the sandbox post-copy hook belongs to
     * the platform's Automated Process user, who has no bell to ring, so everyone who holds the admin permission
     * set is told instead.
     */
    @TestVisible
    private static Set<String> recipientsFor(Id userId, String userType) {
        if (userType != 'AutomatedProcess') {
            return new Set<String>{ userId };
        }
        Set<String> admins = new Set<String>();
        for (PermissionSetAssignment assignment : [
            SELECT AssigneeId
            FROM PermissionSetAssignment
            WHERE PermissionSet.Name = :ADMIN_PERMISSION_SET AND Assignee.IsActive = true
            WITH SYSTEM_MODE
            LIMIT :MAX_RECIPIENTS
        ]) {
            admins.add(assignment.AssigneeId);
        }
        return admins;
    }

    /** A bell notification to one user that opens a page (the Mask Setup tab, say) instead of a record. */
    public static void notifyUser(Id userId, String title, String body, String targetPageRef) {
        lastTitle = title;
        lastBody = body;
        send(title, body, null, targetPageRef, new Set<String>{ userId });
    }

    private static void send(String title, String body, Id targetId, String targetPageRef, Set<String> recipients) {
        List<CustomNotificationType> types = [SELECT Id FROM CustomNotificationType WHERE DeveloperName = :NOTIFICATION_TYPE WITH SYSTEM_MODE LIMIT 1];
        if (types.isEmpty()) {
            lastError = 'Custom notification type ' + NOTIFICATION_TYPE + ' is not deployed.';
            return;
        }
        if (recipients.isEmpty()) {
            lastError = 'Nobody to notify: no active user holds the ' + ADMIN_PERMISSION_SET + ' permission set.';
            return;
        }
        try {
            Messaging.CustomNotification notification = new Messaging.CustomNotification();
            notification.setTitle(title);
            notification.setBody(body);
            notification.setNotificationTypeId(types[0].Id);
            if (targetId != null) {
                notification.setTargetId(targetId);
            } else {
                notification.setTargetPageRef(targetPageRef);
            }
            notification.send(recipients);
            lastError = null;
        } catch (Exception e) {
            lastError = e.getMessage(); // the run is complete and logged; a lost notification is not worth a failed batch
        }
    }
}
