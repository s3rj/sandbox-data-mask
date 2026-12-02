// Turn the coverage audit's findings for one object into Mask Rules: every field that looks like personal data and
// has no active rule gets one, with the strategy the Mask Setup tab would suggest. Safe anywhere: it deploys custom
// metadata, not data. Needs Customize Application. The Mask Setup tab does the same with a review step in between.
// From the CLI:  sf apex run -o <org alias> -f scripts/apex/add-suggested-rules.apex
MaskRuleWriter.Outcome outcome = MaskRuleWriter.addSuggested('Contact');
System.debug(LoggingLevel.INFO, outcome.total() == 0
    ? 'Nothing to add: every field of Contact that looks like personal data already has an active rule.'
    : 'Deployment ' + outcome.deploymentId + ' queued: ' + outcome.created + ' rule(s) created, ' + outcome.updated + ' reactivated. They show up within a minute; a failure rings your bell.');
