@IsTest
private class MaskRunNotifierTest {
    @IsTest
    static void summarizesEveryObjectInTheRun() {
        List<Mask_Run__c> runs = new List<Mask_Run__c>{
            new Mask_Run__c(Run_Group__c = 'g1', Object_API_Name__c = 'Contact', Status__c = 'Completed', Records_Processed__c = 1200, Records_Failed__c = 0, Batch_Failures__c = 0),
            new Mask_Run__c(Run_Group__c = 'g1', Object_API_Name__c = 'Lead', Status__c = 'Completed with errors', Records_Processed__c = 300, Records_Failed__c = 4, Batch_Failures__c = 0),
            new Mask_Run__c(Run_Group__c = 'other', Object_API_Name__c = 'Case', Status__c = 'Completed', Records_Processed__c = 999, Records_Failed__c = 0, Batch_Failures__c = 0)
        };
        insert as system runs;

        MaskRunNotifier.runFinished('g1');

        Assert.areEqual('Sandbox data mask finished with errors', MaskRunNotifier.lastTitle, 'errors in the title');
        Assert.isTrue(MaskRunNotifier.lastBody.contains('2 objects'), 'objects counted: ' + MaskRunNotifier.lastBody);
        Assert.isTrue(MaskRunNotifier.lastBody.contains('1,500 records masked'), 'records summed: ' + MaskRunNotifier.lastBody);
        Assert.isTrue(MaskRunNotifier.lastBody.contains('4 failed'), 'failures summed: ' + MaskRunNotifier.lastBody);
        Assert.isFalse(MaskRunNotifier.lastBody.contains('999'), 'other runs excluded');
        Assert.isNull(MaskRunNotifier.lastError, 'notification sent: ' + MaskRunNotifier.lastError);
    }

    @IsTest
    static void cleanRunGetsACleanTitle() {
        Mask_Run__c run = new Mask_Run__c(Run_Group__c = 'g2', Object_API_Name__c = 'Contact', Status__c = 'Completed', Records_Processed__c = 1, Records_Failed__c = 0, Batch_Failures__c = 0);
        insert as system run;

        MaskRunNotifier.runFinished('g2');

        Assert.areEqual('Sandbox data mask finished', MaskRunNotifier.lastTitle, 'no errors');
        Assert.isTrue(MaskRunNotifier.lastBody.startsWith('1 object, 1 records masked'), 'singular object: ' + MaskRunNotifier.lastBody);
    }

    @IsTest
    static void aRunThePlatformStartedTellsThePeopleWithThePermissionSet() {
        Assert.areEqual(
            new Set<String>{ UserInfo.getUserId() },
            MaskRunNotifier.recipientsFor(UserInfo.getUserId(), 'Standard'),
            'a person who starts a run is the one told'
        );
        User maskAdmin = new User(
            Alias = 'madmin',
            Email = 'mask.admin@example.com',
            EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'en_US',
            LastName = 'MaskAdmin',
            LocaleSidKey = 'en_US',
            ProfileId = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1].Id,
            TimeZoneSidKey = 'America/Phoenix',
            Username = 'mask.admin.' + UUID.randomUUID() + '@example.com'
        );
        insert maskAdmin;
        PermissionSet adminSet = [SELECT Id FROM PermissionSet WHERE Name = :MaskRunNotifier.ADMIN_PERMISSION_SET LIMIT 1];
        insert new PermissionSetAssignment(AssigneeId = maskAdmin.Id, PermissionSetId = adminSet.Id);

        Set<String> told = MaskRunNotifier.recipientsFor(UserInfo.getUserId(), 'AutomatedProcess');

        Assert.isTrue(told.contains(maskAdmin.Id), 'the post-copy hook has no bell of its own, so the mask admins are told');
    }

    @IsTest
    static void unknownGroupSendsNothing() {
        MaskRunNotifier.runFinished('nope');
        MaskRunNotifier.runFinished(null);

        Assert.isNull(MaskRunNotifier.lastTitle, 'nothing to say');
    }
}
