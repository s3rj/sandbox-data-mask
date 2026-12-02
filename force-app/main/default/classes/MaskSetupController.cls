/**
 * The Mask Setup screen's server side: which objects and fields there are, saving the ticked fields as Mask Rules,
 * and rehearsing the result. Every method is a thin door onto a class that can be called without the screen
 * (MaskFieldCatalog, MaskRuleWriter, MaskRehearsal); errors come back as messages the screen can show.
 */
public with sharing class MaskSetupController {
    public class Context {
        /** Rules can be set up anywhere; rehearsing and running need a sandbox. */
        @AuraEnabled
        public Boolean isSandbox { get; private set; }
        @AuraEnabled
        public List<MaskFieldCatalog.ObjectOption> objects { get; private set; }
        @AuraEnabled
        public Integer defaultSample { get; private set; }
        @AuraEnabled
        public Integer maxSample { get; private set; }

        public Context() {
            isSandbox = OrgGuard.isSandbox();
            objects = MaskFieldCatalog.objects();
            defaultSample = MaskRehearsal.DEFAULT_SAMPLE;
            maxSample = MaskRehearsal.MAX_SAMPLE;
        }
    }

    @AuraEnabled
    public static Context getContext() {
        try {
            return new Context();
        } catch (Exception e) {
            throw handled(e);
        }
    }

    @AuraEnabled
    public static List<MaskFieldCatalog.FieldOption> getFields(String objectApiName) {
        try {
            return MaskFieldCatalog.fieldsFor(objectApiName);
        } catch (Exception e) {
            throw handled(e);
        }
    }

    @AuraEnabled
    public static MaskRuleWriter.Outcome saveSelections(String objectApiName, List<MaskRuleWriter.Selection> selections) {
        try {
            return MaskRuleWriter.save(objectApiName, selections);
        } catch (Exception e) {
            throw handled(e);
        }
    }

    @AuraEnabled
    public static MaskRehearsal.Result rehearse(String objectApiName, Integer sampleSize) {
        try {
            return MaskRehearsal.rehearse(objectApiName, sampleSize);
        } catch (Exception e) {
            throw handled(e);
        }
    }

    private static AuraHandledException handled(Exception e) {
        AuraHandledException wrapped = new AuraHandledException(e.getMessage());
        wrapped.setMessage(e.getMessage()); // without this a test, and some clients, see only "Script-thrown exception"
        return wrapped;
    }
}
