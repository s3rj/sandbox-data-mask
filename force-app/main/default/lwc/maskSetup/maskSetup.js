import { LightningElement } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getContext from '@salesforce/apex/MaskSetupController.getContext';
import getFields from '@salesforce/apex/MaskSetupController.getFields';
import saveSelections from '@salesforce/apex/MaskSetupController.saveSelections';
import rehearse from '@salesforce/apex/MaskSetupController.rehearse';

const STRATEGY_LABELS = {
    FirstName: 'First name',
    LastName: 'Last name',
    Email: 'Email',
    Phone: 'Phone',
    Street: 'Street address',
    Scramble: 'Scramble (keep shape)',
    Hash: 'Hash',
    Fixed: 'Fixed value',
    Null: 'Null (clear the field)'
};
const VIEWS = [
    { label: 'All', value: 'all' },
    { label: 'Suggested', value: 'suggested' },
    { label: 'Masked', value: 'selected' }
];
// Rules are deployed asynchronously; the screen re-reads them until they show up or it gives up.
const POLL_INTERVAL_MS = 2000;
const POLL_ATTEMPTS = 45;

export default class MaskSetup extends LightningElement {
    context;
    objectApiName;
    otherObject = '';
    fields = [];
    draft = {};
    search = '';
    view = 'all';
    customOnly = false;
    sampleSize;
    rehearsal;
    error;
    loading = true;
    saving = false;
    rehearsing = false;
    pollTimer;

    connectedCallback() {
        getContext()
            .then((context) => {
                this.context = context;
                this.sampleSize = context.defaultSample;
                const withRules = context.objects.find((option) => option.activeRules > 0);
                const first = withRules || context.objects[0];
                if (first) {
                    return this.open(first.apiName);
                }
                this.loading = false;
                return undefined;
            })
            .catch((error) => this.fail(error));
    }

    disconnectedCallback() {
        window.clearTimeout(this.pollTimer);
    }

    // ---- what the template shows

    get objectOptions() {
        const options = (this.context ? this.context.objects : []).map((option) => ({
            value: option.apiName,
            label: option.activeRules > 0 ? `${option.label} (${option.activeRules} masked)` : option.label
        }));
        if (this.objectApiName && !options.some((option) => option.value === this.objectApiName)) {
            options.unshift({ value: this.objectApiName, label: this.objectApiName });
        }
        return options;
    }

    get viewOptions() {
        return VIEWS;
    }

    get isSandbox() {
        return this.context ? this.context.isSandbox : false;
    }

    get maxSample() {
        return this.context ? this.context.maxSample : 200;
    }

    get rows() {
        const term = this.search.trim().toLowerCase();
        return this.fields
            .map((field) => this.rowFor(field))
            .filter((row) => {
                if (this.customOnly && !row.custom) {
                    return false;
                }
                if (this.view === 'suggested' && !row.suggested && !row.dirty) {
                    return false;
                }
                if (this.view === 'selected' && !row.selected && !row.dirty) {
                    return false;
                }
                return term === '' || row.label.toLowerCase().includes(term) || row.apiName.toLowerCase().includes(term);
            });
    }

    get noRows() {
        return !this.loading && this.rows.length === 0;
    }

    get summary() {
        const all = this.fields.map((field) => this.rowFor(field));
        const masked = all.filter((row) => row.selected).length;
        const suggested = all.filter((row) => row.suggested && !row.selected).length;
        const parts = [`${masked} of ${all.length} fields masked`];
        if (suggested > 0) {
            parts.push(`${suggested} more look like personal data`);
        }
        if (this.dirtyCount > 0) {
            parts.push(`${this.dirtyCount} unsaved change${this.dirtyCount === 1 ? '' : 's'}`);
        }
        return parts.join(' · ');
    }

    get dirtyCount() {
        return this.fields.filter((field) => this.rowFor(field).dirty).length;
    }

    get suggestionCount() {
        return this.fields.filter((field) => {
            const row = this.rowFor(field);
            return row.suggested && !row.selected;
        }).length;
    }

    get selectSuggestedLabel() {
        return this.suggestionCount > 0 ? `Select the ${this.suggestionCount} suggested` : 'Select suggested';
    }

    get selectSuggestedDisabled() {
        return this.busy || this.suggestionCount === 0;
    }

    get saveLabel() {
        if (this.saving) {
            return 'Saving…';
        }
        return this.dirtyCount > 0 ? `Save ${this.dirtyCount} change${this.dirtyCount === 1 ? '' : 's'}` : 'Save';
    }

    get saveDisabled() {
        return this.busy || this.dirtyCount === 0;
    }

    get discardDisabled() {
        return this.busy || this.dirtyCount === 0;
    }

    get busy() {
        return this.loading || this.saving || this.rehearsing;
    }

    get rehearseDisabled() {
        return this.busy || !this.isSandbox || this.dirtyCount > 0 || !this.fields.some((field) => field.ruleActive);
    }

    get rehearseHint() {
        if (!this.isSandbox) {
            return 'This org is not a sandbox. Rules can be set up here, and reach every sandbox with its next refresh, but rehearsing and running need a sandbox.';
        }
        if (this.dirtyCount > 0) {
            return 'Save your changes first: the rehearsal uses the saved rules.';
        }
        if (!this.fields.some((field) => field.ruleActive)) {
            return 'This object has no masked fields yet.';
        }
        return 'Masks a sample of records, saves them so validation rules, flows, and triggers run against the fake values, then rolls everything back.';
    }

    get rehearsalView() {
        const result = this.rehearsal;
        if (!result) {
            return undefined;
        }
        let headline;
        if (result.skipped) {
            headline = result.skipped;
        } else if (result.sampled === 0) {
            headline = `No ${result.objectApiName} records are in scope, so there was nothing to try.`;
        } else if (result.conforms && result.alreadyFailing === 0) {
            headline = `All ${result.sampled} sampled records save with their masked values.`;
        } else if (result.conforms) {
            headline = `The masked values are accepted: ${result.wouldSave} of ${result.sampled} sampled records save, and the rest cannot be saved even unchanged.`;
        } else {
            headline = `${result.blockedByMask} of ${result.sampled} sampled records would be rejected because of their masked values.`;
        }
        return {
            headline,
            conforms: result.conforms,
            icon: result.conforms ? 'utility:success' : 'utility:warning',
            variant: result.conforms ? 'success' : 'warning',
            boxClass: result.conforms ? 'result result_ok' : 'result result_warn',
            failures: result.failures.map((failure, index) => ({
                key: `failure-${index}`,
                title: `${failure.records} × ${failure.statusCode}${failure.fields.length ? ` on ${failure.fields.join(', ')}` : ''}`,
                origin: failure.preExisting ? 'Existing data, not the mask' : 'Caused by the masked values',
                message: failure.message,
                advice: failure.advice,
                exampleUrl: `/${failure.exampleRecordId}`
            })),
            hasFailures: result.failures.length > 0,
            automation: result.automation.map((item, index) => ({
                key: `automation-${index}`,
                text: `${item.kind} ${item.name}${item.timing ? ` (${item.timing})` : ''}`
            })),
            hasAutomation: result.automation.length > 0,
            automationNote: result.automationNote,
            automationHeading: `Runs on every masked ${result.objectApiName} record`
        };
    }

    // ---- one row: the saved state of a field with the user's unsaved changes on top

    savedState(field) {
        const keepsStrategy = field.strategy && field.strategies.includes(field.strategy);
        return {
            selected: field.ruleActive,
            strategy: keepsStrategy ? field.strategy : field.suggestedStrategy,
            fixedValue: field.fixedValue || ''
        };
    }

    rowFor(field) {
        const saved = this.savedState(field);
        const state = { ...saved, ...(this.draft[field.apiName] || {}) };
        const maskable = field.strategies.length > 0;
        const dirty =
            state.selected !== saved.selected ||
            (state.selected && (state.strategy !== saved.strategy || (state.strategy === 'Fixed' && state.fixedValue !== saved.fixedValue)));
        let status = '';
        if (dirty) {
            status = state.selected ? (saved.selected ? 'Will change' : 'Will be masked') : 'Will stop being masked';
        } else if (saved.selected) {
            status = 'Masked';
        } else if (!maskable) {
            status = 'Required, and not text: no strategy fits';
        } else if (field.suggested) {
            status = 'Suggested';
        }
        return {
            apiName: field.apiName,
            label: field.label,
            typeLabel: field.typeLabel,
            custom: field.custom,
            signals: field.signals,
            suggested: field.suggested,
            selected: state.selected,
            strategy: state.strategy,
            fixedValue: state.fixedValue,
            dirty,
            status,
            checkboxLabel: `Mask ${field.label}`,
            strategyLabel: `Strategy for ${field.label}`,
            fixedLabel: `Fixed value for ${field.label}`,
            notMaskable: !maskable,
            strategyDisabled: !state.selected,
            showFixed: state.selected && state.strategy === 'Fixed',
            rowClass: dirty ? 'row_dirty' : '',
            statusClass: dirty ? 'slds-badge slds-theme_warning' : saved.selected ? 'slds-badge slds-theme_success' : 'slds-badge',
            hasStatus: status !== '',
            strategyOptions: field.strategies.map((strategy) => ({
                value: strategy,
                label: STRATEGY_LABELS[strategy] || strategy,
                selected: strategy === state.strategy
            }))
        };
    }

    change(apiName, values) {
        this.draft = { ...this.draft, [apiName]: { ...(this.draft[apiName] || {}), ...values } };
    }

    // ---- handlers

    handleObjectChange(event) {
        this.open(event.detail.value);
    }

    handleOtherObject(event) {
        this.otherObject = event.target.value;
    }

    handleOtherObjectCommit() {
        const name = (this.otherObject || '').trim();
        if (name) {
            this.open(name).then((opened) => {
                if (opened) {
                    this.otherObject = '';
                }
            });
        }
    }

    handleSearch(event) {
        this.search = event.target.value || '';
    }

    handleView(event) {
        this.view = event.detail.value;
    }

    handleCustomOnly(event) {
        this.customOnly = event.target.checked;
    }

    handleSampleSize(event) {
        this.sampleSize = event.target.value;
    }

    handleToggle(event) {
        this.change(event.target.dataset.field, { selected: event.target.checked });
    }

    handleStrategy(event) {
        this.change(event.target.dataset.field, { strategy: event.target.value });
    }

    handleFixedValue(event) {
        this.change(event.target.dataset.field, { fixedValue: event.target.value });
    }

    handleSelectSuggested() {
        const draft = { ...this.draft };
        this.fields.forEach((field) => {
            const row = this.rowFor(field);
            if (row.suggested && !row.selected) {
                draft[field.apiName] = { ...(draft[field.apiName] || {}), selected: true };
            }
        });
        this.draft = draft;
        this.view = 'suggested';
    }

    handleDiscard() {
        this.draft = {};
    }

    handleSave() {
        const selections = this.fields
            .map((field) => this.rowFor(field))
            .filter((row) => row.dirty)
            .map((row) => ({ fieldApiName: row.apiName, selected: row.selected, strategy: row.strategy, fixedValue: row.fixedValue }));
        this.saving = true;
        this.error = undefined;
        saveSelections({ objectApiName: this.objectApiName, selections })
            .then((outcome) => {
                const total = outcome.created + outcome.updated + outcome.deactivated;
                if (total === 0) {
                    this.saving = false;
                    this.draft = {};
                    this.toast('Nothing to change', 'The rules already match your selections.', 'info');
                    return;
                }
                this.waitForRules(selections, total, POLL_ATTEMPTS);
            })
            .catch((error) => {
                this.saving = false;
                this.fail(error);
            });
    }

    handleRehearse() {
        this.rehearsing = true;
        this.error = undefined;
        this.rehearsal = undefined;
        rehearse({ objectApiName: this.objectApiName, sampleSize: parseInt(this.sampleSize, 10) || null })
            .then((result) => {
                this.rehearsal = result;
            })
            .catch((error) => this.fail(error))
            .finally(() => {
                this.rehearsing = false;
            });
    }

    // ---- loading and saving

    open(objectApiName) {
        this.loading = true;
        this.error = undefined;
        return getFields({ objectApiName })
            .then((fields) => {
                this.fields = fields;
                this.objectApiName = objectApiName;
                this.draft = {};
                this.rehearsal = undefined;
                this.search = '';
                return true;
            })
            .catch((error) => {
                this.fail(error);
                return false;
            })
            .finally(() => {
                this.loading = false;
            });
    }

    /** Re-reads the object's fields until every saved selection shows up as a rule, or the attempts run out. */
    waitForRules(selections, total, attemptsLeft) {
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        this.pollTimer = window.setTimeout(() => {
            getFields({ objectApiName: this.objectApiName })
                .then((fields) => {
                    const byName = new Map(fields.map((field) => [field.apiName, field]));
                    const deployed = selections.every((selection) => {
                        const field = byName.get(selection.fieldApiName);
                        if (!field || field.ruleActive !== selection.selected) {
                            return false;
                        }
                        return !selection.selected || field.strategy === selection.strategy;
                    });
                    if (deployed) {
                        this.fields = fields;
                        this.draft = {};
                        this.rehearsal = undefined;
                        this.saving = false;
                        if (this.view === 'suggested') {
                            this.view = 'selected'; // what was suggested is now masked; show it rather than an empty list
                        }
                        this.refreshCounts();
                        this.toast('Mask rules saved', `${total} rule${total === 1 ? '' : 's'} for ${this.objectApiName} deployed.`, 'success');
                    } else if (attemptsLeft > 1) {
                        this.waitForRules(selections, total, attemptsLeft - 1);
                    } else {
                        this.saving = false;
                        this.toast(
                            'Still deploying',
                            'The rules have not shown up yet. If the deployment failed you will get a notification; Setup > Deployment Status has the details.',
                            'warning'
                        );
                    }
                })
                .catch((error) => {
                    this.saving = false;
                    this.fail(error);
                });
        }, POLL_INTERVAL_MS);
    }

    refreshCounts() {
        getContext()
            .then((context) => {
                this.context = context;
            })
            .catch(() => {
                // the counts in the object picker are a convenience; the rules themselves are already on screen
            });
    }

    fail(error) {
        this.loading = false;
        this.error = (error && error.body && error.body.message) || (error && error.message) || 'Something went wrong.';
    }

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
}
