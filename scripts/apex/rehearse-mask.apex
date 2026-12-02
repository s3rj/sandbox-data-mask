// Rehearse the active rules: mask a sample of each object, save it so validation rules, flows, and triggers judge the
// fake values, report what they reject, and roll everything back. Nothing is kept. Sandbox only.
// From the CLI:  sf apex run -o <sandbox alias> -f scripts/apex/rehearse-mask.apex
// One object, with a bigger sample:  MaskRehearsal.rehearse('Contact', 200)
System.debug(LoggingLevel.INFO, '\n' + MaskRehearsal.report(MaskRehearsal.rehearseAll(50)));
