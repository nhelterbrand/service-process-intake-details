import { LightningElement, api, wire } from "lwc";
import Toast from "lightning/toast";
import { RefreshEvent } from "lightning/refresh";
import {
  getRecord,
  getFieldValue,
  notifyRecordUpdateAvailable
} from "lightning/uiRecordApi";
import STATUS from "@salesforce/schema/Case.Status";
import loadIntake from "@salesforce/apex/ServiceProcessIntakeController.loadIntake";
import saveIntake from "@salesforce/apex/ServiceProcessIntakeController.saveIntake";

export default class ServiceProcessIntakeDetails extends LightningElement {
  @api editMode = "Read only";
  @api editableStatuses;
  @api headerText;
  @api successToastMessage;
  @api errorToastMessage;
  caseId;
  intake;
  openSections = [];
  draft = {};
  editing = false;
  busy = false;
  error;
  loadSequence = 0;

  @api
  get recordId() {
    return this.caseId;
  }

  set recordId(value) {
    if (this.caseId === value) return;
    this.caseId = value;
    this.intake = undefined;
    this.editing = false;
    this.draft = {};
    this.load();
  }

  @wire(getRecord, { recordId: "$recordId", fields: [STATUS] })
  caseRecord;

  get allowedStatuses() {
    return (this.editableStatuses || "")
      .split(",")
      .map((status) => status.trim());
  }

  get invalidStatusConfiguration() {
    if (this.editMode !== "Allow updates in selected statuses") return false;
    const validStatuses = this.intake?.validStatuses;
    return (
      !validStatuses ||
      this.allowedStatuses.some((value) => !validStatuses.includes(value))
    );
  }

  get lockReason() {
    if (this.intake?.state !== "ready") return undefined;
    if (this.editMode === "Read only") return undefined;
    if (this.invalidStatusConfiguration) {
      return "Editing is unavailable. Check the editable Case statuses configured for this page.";
    }
    if (!this.intake.canEdit)
      return "You don’t have access to edit these intake details.";
    if (
      !this.intake.groups.some(({ fields }) =>
        fields.some(({ editable }) => editable)
      )
    ) {
      return "This intake has no editable answers.";
    }
    if (
      this.editMode === "Allow updates in selected statuses" &&
      !this.allowedStatuses.includes(
        getFieldValue(this.caseRecord.data, STATUS) ?? this.intake.caseStatus
      )
    ) {
      return "Intake answers are read only at this Case status.";
    }
    return undefined;
  }

  get canEdit() {
    return (
      this.intake?.state === "ready" &&
      ["Allow updates", "Allow updates in selected statuses"].includes(
        this.editMode
      ) &&
      !this.lockReason
    );
  }

  get showEdit() {
    return this.canEdit && !this.editing;
  }
  get disableSave() {
    return this.busy || !Object.keys(this.draft).length;
  }
  get message() {
    return this.intake?.message;
  }

  get groups() {
    return (this.intake?.groups || []).map((group) => ({
      ...group,
      fields: group.fields.map((field) => {
        const current = this.draft[field.key] ?? field.value;
        const checkbox = field.kind === "checkbox";
        const options = field.required
          ? field.options
          : [{ label: "None", value: "" }, ...(field.options || [])];
        return {
          ...field,
          current,
          checkbox,
          checked: current === "true",
          showInput: this.editing && field.editable,
          textarea: field.kind === "textarea",
          picklist: field.kind === "picklist",
          options,
          inputType: field.kind === "currency" ? "number" : field.kind,
          isDate: field.kind === "date",
          isNumber: ["number", "currency"].includes(field.kind),
          formatter:
            field.kind === "currency" && field.currencyCode
              ? "currency"
              : "decimal",
          displayValue: field.displayValue ?? field.value ?? "—"
        };
      })
    }));
  }

  async load() {
    const sequence = ++this.loadSequence;
    if (!this.caseId) {
      this.busy = false;
      this.error = undefined;
      return;
    }
    this.busy = true;
    this.error = undefined;
    try {
      const result = await loadIntake({ caseId: this.caseId });
      if (sequence !== this.loadSequence) return;
      if (!this.intake) this.openSections = result.groups.map(({ key }) => key);
      this.intake = result;
    } catch (error) {
      if (sequence === this.loadSequence)
        this.error =
          error.body?.message || "Intake details couldn’t be loaded.";
    } finally {
      if (sequence === this.loadSequence) this.busy = false;
    }
  }

  handleToggle(event) {
    this.openSections = event.detail.openSections;
  }

  async handleEdit() {
    const caseId = this.caseId;
    await this.load();
    if (this.caseId === caseId && this.canEdit && !this.error) {
      this.editing = true;
    }
  }

  handleCancel() {
    this.draft = {};
    this.editing = false;
    this.error = undefined;
  }

  handleChange(event) {
    const { name, type, checked, value } = event.target;
    const next =
      type === "checkbox" ? String(checked) : (event.detail?.value ?? value);
    const field = this.intake.groups
      .flatMap(({ fields }) => fields)
      .find(({ key }) => key === name);
    if (!field) return;
    const draft = { ...this.draft };
    if (next === (field.value ?? "")) delete draft[name];
    else draft[name] = next;
    this.draft = draft;
  }

  showSaveError(message) {
    const label = this.errorToastMessage?.trim();
    Toast.show(
      {
        label: label || message,
        message: label ? message : undefined,
        variant: "error"
      },
      this
    );
  }

  async handleSave() {
    if (this.disableSave) return;
    if (!this.canEdit) {
      this.handleCancel();
      this.showSaveError(
        "The Case status changed. Review the refreshed details before editing again."
      );
      await this.load();
      return;
    }
    const valid = [...this.template.querySelectorAll("[data-input]")]
      .map((input) => input.reportValidity())
      .every(Boolean);
    if (!valid) {
      this.showSaveError("Correct the highlighted fields and try again.");
      return;
    }

    const caseId = this.caseId;
    const { requestId, version } = this.intake;
    const sequence = this.loadSequence;
    this.busy = true;
    this.error = undefined;
    try {
      const result = await saveIntake({ caseId, version, changes: this.draft });
      if (result === "saved") {
        await this.refreshAfterSave(caseId, requestId, sequence);
        return;
      }
      if (sequence !== this.loadSequence) return;
      if (result === "conflict") {
        this.handleCancel();
        this.showSaveError(
          "The Case or intake answers changed. Review the refreshed details before editing again."
        );
        await this.load();
      } else {
        this.showSaveError("Try saving again.");
      }
    } catch (error) {
      if (sequence === this.loadSequence) {
        this.showSaveError(error.body?.message || "Try saving again.");
      }
    } finally {
      if (sequence === this.loadSequence) this.busy = false;
    }
  }

  async refreshAfterSave(caseId, requestId, sequence) {
    const refreshIds = [caseId, requestId]
      .filter(Boolean)
      .map((recordId) => ({ recordId }));
    const refreshCache = this.refreshRecordCache(refreshIds);
    if (sequence !== this.loadSequence) {
      await refreshCache;
      return;
    }
    this.handleCancel();
    const label = this.successToastMessage?.trim();
    if (label) {
      Toast.show({ label, variant: "success" }, this);
    }
    await Promise.all([this.load(), refreshCache]);
    if (this.caseId === caseId) {
      this.dispatchEvent(new RefreshEvent());
    }
  }

  async refreshRecordCache(refreshIds) {
    try {
      await notifyRecordUpdateAvailable(refreshIds);
    } catch {
      // Cache refresh is best effort. The Apex save has already succeeded.
    }
  }
}
