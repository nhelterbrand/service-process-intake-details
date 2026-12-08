import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { createElement } from "lwc";
import Toast from "lightning/toast";
import { getRecord, notifyRecordUpdateAvailable } from "lightning/uiRecordApi";
import { RefreshEventName } from "lightning/refresh";
import ServiceProcessIntakeDetails from "c/serviceProcessIntakeDetails";
import loadIntake from "@salesforce/apex/ServiceProcessIntakeController.loadIntake";
import saveIntake from "@salesforce/apex/ServiceProcessIntakeController.saveIntake";

jest.mock("lightning/uiRecordApi", () => ({
  ...jest.requireActual("lightning/uiRecordApi"),
  getFieldValue: (record) => record?.fields.Status.value
}));

jest.mock(
  "@salesforce/apex/ServiceProcessIntakeController.loadIntake",
  () => ({
    default: jest.fn()
  }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/ServiceProcessIntakeController.saveIntake",
  () => ({
    default: jest.fn()
  }),
  { virtual: true }
);

// Jest creates the component directly, so apply the same defaults as App Builder.
const appBuilderMetadata = new DOMParser().parseFromString(
  readFileSync(
    resolve(__dirname, "../serviceProcessIntakeDetails.js-meta.xml"),
    "utf8"
  ),
  "application/xml"
);
const appBuilderDefaults = Object.fromEntries(
  [...appBuilderMetadata.getElementsByTagName("property")]
    .filter((property) => property.hasAttribute("default"))
    .map((property) => [
      property.getAttribute("name"),
      property.getAttribute("default")
    ])
);

const caseId = "500000000000001";
const requestId = "946000000000001";
const equipment = {
  key: "equipment",
  label: "Equipment Details",
  fields: [
    {
      key: "tag",
      label: "Equipment Tag",
      kind: "text",
      value: "EQ-Test",
      editable: true
    },
    {
      key: "symptom",
      label: "Symptom",
      kind: "textarea",
      value: "Printer jams",
      editable: true
    },
    {
      key: "reproducible",
      label: "Reproducible",
      kind: "checkbox",
      value: "true",
      editable: true
    }
  ]
};
const loaded = {
  state: "ready",
  caseStatus: "New",
  canEdit: true,
  version: "current",
  requestId,
  validStatuses: ["New", "In Progress", "Closed"],
  groups: [equipment, { key: "other", label: "Additional Details", fields: [] }]
};

const flush = async () => {
  await Promise.resolve();
  await Promise.resolve();
  await Promise.resolve();
};

async function render(editMode, editableStatuses, properties = {}) {
  const component = createElement("c-service-process-intake-details", {
    is: ServiceProcessIntakeDetails
  });
  Object.assign(component, appBuilderDefaults, properties);
  if (editMode) component.editMode = editMode;
  if (editableStatuses) component.editableStatuses = editableStatuses;
  component.recordId = caseId;
  document.body.appendChild(component);
  await flush();
  return component.shadowRoot;
}

function button(root, label) {
  return [...root.querySelectorAll("lightning-button")].find(
    (control) => control.label === label
  );
}

async function editSymptom(root) {
  button(root, "Edit").click();
  await flush();
  const control = root.querySelector("lightning-textarea");
  control.reportValidity = jest.fn().mockReturnValue(true);
  root.querySelectorAll("[data-input]").forEach((input) => {
    input.reportValidity = jest.fn().mockReturnValue(true);
  });
  control.value = "Paper jams";
  control.dispatchEvent(
    new CustomEvent("change", { detail: { value: "Paper jams" } })
  );
  await flush();
}

beforeEach(() => {
  loadIntake.mockResolvedValue(loaded);
  jest.spyOn(Toast, "show");
});
afterEach(() => {
  while (document.body.firstChild) document.body.firstChild.remove();
  jest.resetAllMocks();
  jest.restoreAllMocks();
});

it("starts read only and shows the original groups and checkbox", async () => {
  const root = await render();
  expect(button(root, "Edit")).toBeUndefined();
  expect(
    [...root.querySelectorAll("lightning-accordion-section")].map(
      ({ label }) => label
    )
  ).toEqual(["Equipment Details", "Additional Details"]);
  expect(root.querySelector("lightning-accordion").activeSectionName).toEqual([
    "equipment",
    "other"
  ]);
  expect(root.querySelector("lightning-input").checked).toBe(true);
  expect(root.textContent).toContain("Equipment Tag");
  expect(root.textContent).toContain("Symptom");
});

it("fails closed for an invalid status configuration", async () => {
  const root = await render("Allow updates in selected statuses", "New, Typo");
  expect(button(root, "Edit")).toBeUndefined();
  expect(root.textContent).toContain("Check the editable Case statuses");
});

it("locks and reopens editing as the status changes", async () => {
  const root = await render(
    "Allow updates in selected statuses",
    "New, In Progress"
  );
  expect(button(root, "Edit")).toBeDefined();
  getRecord.emit({ fields: { Status: { value: "Closed" } } });
  await flush();
  expect(button(root, "Edit")).toBeUndefined();
  getRecord.emit({ fields: { Status: { value: "In Progress" } } });
  await flush();
  expect(button(root, "Edit")).toBeDefined();
});

it("saves only changed values and refreshes the panel", async () => {
  saveIntake.mockResolvedValue("saved");
  const root = await render("Allow updates");
  const refresh = jest.fn();
  root.host.addEventListener(RefreshEventName, refresh);
  await editSymptom(root);
  button(root, "Save").click();
  await flush();
  await flush();
  expect(saveIntake).toHaveBeenCalledWith({
    caseId,
    version: "current",
    changes: { symptom: "Paper jams" }
  });
  expect(loadIntake).toHaveBeenCalledTimes(3);
  expect(notifyRecordUpdateAvailable).toHaveBeenCalledWith([
    { recordId: caseId },
    { recordId: requestId }
  ]);
  expect(refresh).toHaveBeenCalledTimes(1);
  expect(Toast.show).toHaveBeenCalledWith(
    { label: "Case Details successfully saved", variant: "success" },
    expect.anything()
  );
  expect(root.textContent).not.toContain("Intake details saved.");
  expect(root.textContent).not.toContain("Case Details successfully saved");
});

it("keeps the draft if Salesforce rejects a save", async () => {
  saveIntake.mockRejectedValue({
    body: { message: "This value is required by the process." }
  });
  const root = await render("Allow updates");
  await editSymptom(root);
  button(root, "Save").click();
  await flush();
  expect(Toast.show).toHaveBeenCalledWith(
    {
      label: "Case Details could not be saved",
      message: "This value is required by the process.",
      variant: "error"
    },
    expect.anything()
  );
  expect(root.querySelector("lightning-textarea").value).toBe("Paper jams");
  expect(notifyRecordUpdateAvailable).not.toHaveBeenCalled();
});

it("refreshes instead of resubmitting a conflicting edit", async () => {
  saveIntake.mockResolvedValue("conflict");
  const root = await render("Allow updates");
  const refresh = jest.fn();
  root.host.addEventListener(RefreshEventName, refresh);
  await editSymptom(root);
  button(root, "Save").click();
  await flush();
  await flush();
  expect(Toast.show).toHaveBeenCalledWith(
    expect.objectContaining({
      variant: "error",
      message: expect.stringContaining("The Case or intake answers changed.")
    }),
    expect.anything()
  );
  expect(root.querySelector("lightning-textarea")).toBeNull();
  expect(notifyRecordUpdateAvailable).not.toHaveBeenCalled();
  expect(refresh).not.toHaveBeenCalled();
});

it("shows an error toast when the form prevents a save", async () => {
  const root = await render("Allow updates");
  await editSymptom(root);
  root
    .querySelector("lightning-textarea")
    .reportValidity.mockReturnValue(false);
  button(root, "Save").click();
  await flush();
  expect(saveIntake).not.toHaveBeenCalled();
  expect(Toast.show).toHaveBeenCalledWith(
    {
      label: "Case Details could not be saved",
      message: "Correct the highlighted fields and try again.",
      variant: "error"
    },
    expect.anything()
  );
});

it("requests a view refresh even if LDS cannot refresh the cache", async () => {
  saveIntake.mockResolvedValue("saved");
  notifyRecordUpdateAvailable.mockRejectedValueOnce(
    new Error("Cache unavailable")
  );
  const root = await render("Allow updates");
  const refresh = jest.fn();
  root.host.addEventListener(RefreshEventName, refresh);
  await editSymptom(root);
  button(root, "Save").click();
  await flush();
  await flush();
  expect(refresh).toHaveBeenCalledTimes(1);
  expect(Toast.show).toHaveBeenCalledTimes(1);
  expect(Toast.show).toHaveBeenCalledWith(
    { label: "Case Details successfully saved", variant: "success" },
    expect.anything()
  );
});

it("uses the configured header and success toast", async () => {
  saveIntake.mockResolvedValue("saved");
  const root = await render("Allow updates", undefined, {
    headerText: "Equipment Intake",
    successToastMessage: "Equipment answers updated"
  });
  expect(root.querySelector("lightning-card").title).toBe("Equipment Intake");
  await editSymptom(root);
  button(root, "Save").click();
  await flush();
  expect(Toast.show).toHaveBeenCalledWith(
    { label: "Equipment answers updated", variant: "success" },
    expect.anything()
  );
});

it("uses the configured error toast and keeps the specific error detail", async () => {
  saveIntake.mockRejectedValue({ body: { message: "Enter a symptom." } });
  const root = await render("Allow updates", undefined, {
    errorToastMessage: "Equipment answers could not be saved"
  });
  await editSymptom(root);
  button(root, "Save").click();
  await flush();
  expect(Toast.show).toHaveBeenCalledWith(
    {
      label: "Equipment answers could not be saved",
      message: "Enter a symptom.",
      variant: "error"
    },
    expect.anything()
  );
});

it("takes the standard wording from the App Builder property defaults", async () => {
  expect(appBuilderDefaults).toMatchObject({
    headerText: "Service Process Intake Details",
    successToastMessage: "Case Details successfully saved",
    errorToastMessage: "Case Details could not be saved"
  });
  const root = await render();
  expect(root.querySelector("lightning-card").title).toBe(
    appBuilderDefaults.headerText
  );
});

it("does not invent a success toast title when the property is empty", async () => {
  saveIntake.mockResolvedValue("saved");
  const root = await render("Allow updates", undefined, {
    successToastMessage: ""
  });
  await editSymptom(root);
  button(root, "Save").click();
  await flush();
  expect(Toast.show).not.toHaveBeenCalled();
  expect(notifyRecordUpdateAvailable).toHaveBeenCalled();
});
