/**
 * Reads and updates the existing Service Process Studio request for a Case.
 */
public with sharing class ServiceProcessIntakeController {
  private static final String REQUEST_OBJECT = 'SvcCatalogRequest';
  private static final String EXTENDED_VIEW_PERMISSION = 'View_Extended_Service_Process_Intake';
  private static final String EDIT_PERMISSION = 'Edit_Service_Process_Intake';
  private static final Set<String> PROTECTED_FIELDS = new Set<String>{
    'caseid',
    'referenceobjectid',
    'servicecatalogrequestid',
    'svccatalogitemdefinitionid',
    'catalogitemversion',
    'catalogitemname',
    'status',
    'context',
    'additionalattributesinfo',
    'ownerid',
    'submitterid',
    'targetcustomerid',
    'closeddate'
  };

  @TestVisible
  private static SalesforceIntakeGateway gateway = new SalesforceIntakeGateway();

  @TestVisible
  private class ProcessAnswers {
    public String definitionName;
    public String caseId;
    public Map<String, Object> values = new Map<String, Object>();
  }

  @TestVisible
  private virtual class SalesforceIntakeGateway {
    public virtual Case loadCase(Id caseId, Boolean lockRow) {
      return readCase(caseId, lockRow);
    }

    public virtual List<SObject> loadRequests(Case caseRecord) {
      return readRequests(caseRecord);
    }

    public virtual ProcessAnswers loadAnswers(Id requestId) {
      ConnectApi.ServiceProcessRecordRepresentation process = ConnectApi.IServiceProcessConnectFamily.getCaseServiceProcess(
        requestId
      );
      ProcessAnswers answers = new ProcessAnswers();
      answers.definitionName = process.svcCatalogItemDefApiName;
      answers.caseId = process.caseId;
      if (process.attributes?.data != null) {
        for (String name : process.attributes.data.keySet()) {
          answers.values.put(name, process.attributes.data.get(name)?.value);
        }
      }
      return answers;
    }

    public virtual List<SObject> loadDefinitions(SObject request) {
      return readDefinitions(request);
    }

    public virtual List<LayoutSection> loadGroups(Set<Id> groupIds) {
      return readGroups(groupIds);
    }

    public virtual Set<Id> loadSavedAttributeIds(Id requestId) {
      return readSavedAttributeIds(requestId);
    }

    public virtual Map<String, List<PicklistChoice>> loadPicklists(
      String objectName,
      Id recordTypeId
    ) {
      return readPicklists(objectName, recordTypeId);
    }

    public virtual Boolean hasPermission(String permission) {
      return FeatureManagement.checkPermission(permission);
    }

    public virtual Boolean canEdit(Case caseRecord, SObject request) {
      return canEditRecords(caseRecord, request);
    }

    public virtual void writeAnswers(
      ConnectApi.ServiceProcessRequestInputRepresentation input,
      Id requestId
    ) {
      ConnectApi.IServiceProcessConnectFamily.updateCaseServiceProcesses(
        input,
        requestId
      );
    }
  }

  @TestVisible
  private class PicklistChoice {
    public String value;
    public String label;

    public PicklistChoice(String value, String label) {
      this.value = value;
      this.label = label;
    }
  }

  private class IntakeException extends Exception {
  }

  private class Intake {
    Case caseRecord;
    SObject request;
    Boolean canEdit = false;
    String state;
    String message;
    String version;
    String definitionName;
    Map<String, Map<String, List<PicklistChoice>>> picklists = new Map<String, Map<String, List<PicklistChoice>>>();
    List<Object> groups = new List<Object>();
    Map<String, IntakeField> fields = new Map<String, IntakeField>();

    Map<String, Object> toResponse() {
      return new Map<String, Object>{
        'state' => state,
        'message' => message,
        'caseStatus' => caseRecord.Status,
        'canEdit' => canEdit,
        'version' => version,
        'requestId' => request?.Id,
        'groups' => groups,
        'validStatuses' => getValidStatuses()
      };
    }
  }

  private class IntakeField {
    String name;
    String dataType;
    String kind;
    String label;
    String value;
    String displayValue;
    String step;
    Boolean editable;
    Boolean required;
    Schema.DescribeFieldResult mappedField;
    List<Object> options = new List<Object>();
    Set<String> optionValues = new Set<String>();

    Map<String, Object> toResponse() {
      return new Map<String, Object>{
        'key' => name,
        'kind' => kind,
        'label' => label,
        'value' => value,
        'displayValue' => displayValue,
        'step' => step,
        'editable' => editable,
        'required' => required,
        'options' => options
      };
    }
  }

  /**
   * @param caseId Case displayed on the Lightning record page.
   * @return The visible groups, editability, and the version observed during the read.
   */
  @AuraEnabled
  public static Map<String, Object> loadIntake(Id caseId) {
    try {
      return getIntake(caseId).toResponse();
    } catch (IntakeException error) {
      throw new AuraHandledException(error.getMessage());
    } catch (Exception error) {
      throw new AuraHandledException(
        'Intake details couldn’t be loaded. Verify access to the service request and its attributes.'
      );
    }
  }

  /**
   * @param caseId Case displayed on the Lightning record page.
   * @param version Version observed when the editor loaded the answers.
   * @param changes Revised values keyed by the service process attribute API name.
   * @return Saved or conflict. Validation and authorization failures raise a user-facing error.
   */
  @AuraEnabled
  public static String saveIntake(
    Id caseId,
    String version,
    Map<String, String> changes
  ) {
    if (!gateway.hasPermission(EDIT_PERMISSION)) {
      throw new AuraHandledException(
        'You don’t have access to edit these intake details.'
      );
    }
    if (String.isBlank(version) || changes == null || changes.isEmpty()) {
      throw new AuraHandledException(
        'Open the intake editor and change at least one answer before saving.'
      );
    }
    try {
      Intake intake = getIntake(caseId);
      if (intake.state != 'ready' || !intake.canEdit) {
        throw new IntakeException(
          'You don’t have access to edit these intake details.'
        );
      }
      if (intake.version != version) {
        return 'conflict';
      }
      ConnectApi.ServiceProcessRequestInputRepresentation input = makeUpdateInput(
        intake,
        changes
      );

      // Lock the Case before checking for a concurrent edit and updating the linked request.
      Case lockedCase = gateway.loadCase(caseId, true);
      List<SObject> requests = gateway.loadRequests(lockedCase);
      if (
        requests.size() != 1 ||
        requests[0].Id != intake.request.Id ||
        getVersion(
          lockedCase,
          requests[0],
          gateway.loadAnswers(requests[0].Id),
          intake.fields
        ) != version
      ) {
        return 'conflict';
      }
      gateway.writeAnswers(input, intake.request.Id);
      return 'saved';
    } catch (IntakeException error) {
      throw new AuraHandledException(error.getMessage());
    } catch (Exception error) {
      throw new AuraHandledException(
        'Salesforce couldn’t save the intake answers. Review the values and try again.'
      );
    }
  }

  private static Intake getIntake(Id caseId) {
    Intake intake = new Intake();
    intake.caseRecord = gateway.loadCase(caseId, false);
    List<SObject> requests = gateway.loadRequests(intake.caseRecord);
    if (requests.isEmpty()) {
      intake.state = 'empty';
      intake.message = 'No Service Process Studio intake was found for this Case.';
      return intake;
    }
    if (requests.size() > 1) {
      intake.state = 'ambiguous';
      intake.message = 'Multiple visible service requests are linked to this Case.';
      return intake;
    }

    intake.request = requests[0];
    ProcessAnswers process = gateway.loadAnswers(intake.request.Id);
    if (
      String.isNotBlank(process.caseId) &&
      Id.valueOf(process.caseId) != intake.caseRecord.Id
    ) {
      throw new IntakeException(
        'The service request is linked to a different Case.'
      );
    }
    intake.definitionName = process.definitionName;
    intake.canEdit =
      !String.isBlank(intake.definitionName) &&
      gateway.hasPermission(EDIT_PERMISSION) &&
      gateway.canEdit(intake.caseRecord, intake.request);
    List<SObject> definitions = chooseDefinitions(
      gateway.loadDefinitions(intake.request),
      gateway.loadSavedAttributeIds(intake.request.Id)
    );
    Set<Id> groupIds = new Set<Id>();
    for (SObject definition : definitions) {
      groupIds.add((Id) definition.get('SvcCatalogItemGroupId'));
    }
    addGroups(
      intake,
      gateway.loadGroups(groupIds),
      definitions,
      process.values
    );
    intake.version = getVersion(
      intake.caseRecord,
      intake.request,
      process,
      intake.fields
    );
    intake.state = 'ready';
    if (intake.groups.isEmpty()) {
      intake.message = 'There are no intake answers available to display.';
    }
    return intake;
  }

  private static Case readCase(Id caseId, Boolean lockRow) {
    if (caseId == null || caseId.getSObjectType() != Case.SObjectType) {
      throw new IntakeException('Open this component on a Case record.');
    }
    String sourceField = Case.SourceId.getDescribe().isAccessible()
      ? ', SourceId'
      : '';
    String query =
      'SELECT Id, Status, RecordTypeId, LastModifiedDate' +
      sourceField +
      ' FROM Case WHERE Id = :caseId';
    if (lockRow) {
      query += ' FOR UPDATE';
    }
    List<SObject> records = Database.queryWithBinds(
      query,
      new Map<String, Object>{ 'caseId' => caseId },
      AccessLevel.USER_MODE
    );
    if (records.isEmpty()) {
      throw new IntakeException('You don’t have access to this Case.');
    }
    return (Case) records[0];
  }

  private static List<SObject> readRequests(Case caseRecord) {
    Schema.SObjectType requestType = Schema.getGlobalDescribe()
      .get(REQUEST_OBJECT);
    if (requestType == null || !requestType.getDescribe().isAccessible()) {
      throw new IntakeException(
        'Service Catalog Request access is required to view intake details.'
      );
    }
    Map<String, Schema.SObjectField> fields = requestType.getDescribe()
      .fields.getMap();
    List<String> links = new List<String>();
    if (
      fields.containsKey('CaseId') &&
      fields.get('CaseId').getDescribe().isAccessible()
    ) {
      links.add('CaseId = :caseId');
    }
    Id sourceId = (Id) caseRecord.getPopulatedFieldsAsMap().get('SourceId');
    if (sourceId != null && sourceId.getSObjectType() == requestType) {
      links.add(
        links.isEmpty()
          ? 'Id = :sourceId'
          : '(Id = :sourceId AND CaseId = NULL)'
      );
    }
    if (links.isEmpty()) {
      return new List<SObject>();
    }
    return Database.queryWithBinds(
      'SELECT Id, SvcCatalogItemDefinitionId, CreatedDate, SystemModstamp FROM SvcCatalogRequest WHERE (' +
        String.join(links, ' OR ') +
        ') LIMIT 2',
      new Map<String, Object>{
        'caseId' => caseRecord.Id,
        'sourceId' => sourceId
      },
      AccessLevel.USER_MODE
    );
  }

  private static List<String> getValidStatuses() {
    List<String> statuses = new List<String>();
    for (
      Schema.PicklistEntry status : Case.Status.getDescribe()
        .getPicklistValues()
    ) {
      if (status.isActive()) {
        statuses.add(status.getValue());
      }
    }
    return statuses;
  }

  private static String getVersion(
    Case caseRecord,
    SObject request,
    ProcessAnswers process,
    Map<String, IntakeField> fields
  ) {
    Map<String, Object> answers = process.values;
    List<String> names = new List<String>(fields.keySet());
    names.sort();
    List<Object> snapshot = new List<Object>{
      caseRecord.Id,
      caseRecord.Status,
      caseRecord.LastModifiedDate,
      request.Id,
      process.caseId,
      request.get('SystemModstamp'),
      request.get('SvcCatalogItemDefinitionId'),
      process.definitionName
    };
    for (String name : names) {
      if (fields.get(name).editable) {
        snapshot.add(name);
        snapshot.add(answers.get(name));
      }
    }
    return EncodingUtil.convertToHex(
      Crypto.generateDigest('SHA-256', Blob.valueOf(JSON.serialize(snapshot)))
    );
  }

  private static Boolean canEditRecords(Case caseRecord, SObject request) {
    if (
      !Case.SObjectType.getDescribe(SObjectDescribeOptions.DEFERRED)
        .isUpdateable() ||
      !request.getSObjectType()
        .getDescribe(SObjectDescribeOptions.DEFERRED)
        .isUpdateable()
    ) {
      return false;
    }
    Set<Id> recordIds = new Set<Id>{ caseRecord.Id, request.Id };
    Id runningUserId = UserInfo.getUserId();
    List<UserRecordAccess> accessRecords = [
      SELECT RecordId, HasEditAccess
      FROM UserRecordAccess
      WHERE UserId = :runningUserId AND RecordId IN :recordIds
      WITH USER_MODE
    ];
    if (accessRecords.size() != recordIds.size()) {
      return false;
    }
    for (UserRecordAccess access : accessRecords) {
      if (!access.HasEditAccess) {
        return false;
      }
    }
    return true;
  }

  private static List<SObject> readDefinitions(SObject request) {
    Id definitionId = (Id) request.get('SvcCatalogItemDefinitionId');
    if (definitionId == null) {
      return new List<SObject>();
    }
    return Database.queryWithBinds(
      'SELECT Id, DeveloperName, AttributeType, BaseObjectApiName, StandardFieldApiName, DataType, Label, ' +
        'IsRequired, ParentAttributeId, SvcCatalogItemGroupId, SortOrder ' +
        'FROM SvcCatalogItemAttribute WHERE SvcCatalogItemDefId = :definitionId AND SvcCatalogItemGroupId != NULL ' +
        'AND CreatedDate <= :submittedAt ORDER BY SortOrder ASC NULLS LAST, Id',
      new Map<String, Object>{
        'definitionId' => definitionId,
        'submittedAt' => request.get('CreatedDate')
      },
      AccessLevel.USER_MODE
    );
  }

  private static Set<Id> readSavedAttributeIds(Id requestId) {
    Set<Id> savedIds = new Set<Id>();
    for (
      SObject value : Database.queryWithBinds(
        'SELECT SvcCatalogItemAttributeId FROM SvcCatalogReqExtdAttrVal WHERE SvcCatalogRequestId = :requestId',
        new Map<String, Object>{ 'requestId' => requestId },
        AccessLevel.USER_MODE
      )
    ) {
      savedIds.add((Id) value.get('SvcCatalogItemAttributeId'));
    }
    return savedIds;
  }

  // Prefer the exact definition row linked to a saved extended answer. Multiple
  // unanchored rows with the same key cannot safely be assigned to this request.
  private static List<SObject> chooseDefinitions(
    List<SObject> candidates,
    Set<Id> savedIds
  ) {
    Map<String, List<SObject>> byName = new Map<String, List<SObject>>();
    Map<String, List<SObject>> savedByName = new Map<String, List<SObject>>();
    for (SObject candidate : candidates) {
      String name = (String) candidate.get('DeveloperName');
      if (!byName.containsKey(name)) {
        byName.put(name, new List<SObject>());
      }
      byName.get(name).add(candidate);
      if (savedIds.contains(candidate.Id)) {
        if (!savedByName.containsKey(name)) {
          savedByName.put(name, new List<SObject>());
        }
        savedByName.get(name).add(candidate);
      }
    }
    List<SObject> selected = new List<SObject>();
    for (SObject candidate : candidates) {
      String name = (String) candidate.get('DeveloperName');
      List<SObject> matching = savedByName.get(name) ?? byName.get(name);
      if (matching.size() == 1 && matching[0].Id == candidate.Id) {
        selected.add(candidate);
      }
    }
    return selected;
  }

  @TestVisible
  private class LayoutSection implements Comparable {
    public Id groupId;
    public String label;
    public Integer position;

    public LayoutSection(Id groupId, String label, Integer position) {
      this.groupId = groupId;
      this.label = label;
      this.position = position ?? 2147483647;
    }

    public Integer compareTo(Object other) {
      LayoutSection section = (LayoutSection) other;
      return position == section.position
        ? String.valueOf(groupId).compareTo(String.valueOf(section.groupId))
        : (position < section.position ? -1 : 1);
    }
  }

  private static List<LayoutSection> readGroups(Set<Id> groupIds) {
    List<LayoutSection> groups = new List<LayoutSection>();
    if (groupIds.isEmpty()) {
      return groups;
    }
    for (
      SObject row : Database.queryWithBinds(
        'SELECT Id, GroupName, SortOrder FROM SvcCatalogItemGroup WHERE Id IN :groupIds',
        new Map<String, Object>{ 'groupIds' => groupIds },
        AccessLevel.USER_MODE
      )
    ) {
      groups.add(
        new LayoutSection(
          row.Id,
          (String) row.get('GroupName'),
          (Integer) row.get('SortOrder')
        )
      );
    }
    return groups;
  }

  private static void addGroups(
    Intake intake,
    List<LayoutSection> groups,
    List<SObject> definitions,
    Map<String, Object> answers
  ) {
    Map<Id, List<Object>> fieldsByGroup = new Map<Id, List<Object>>();
    for (SObject definition : definitions) {
      String name = (String) definition.get('DeveloperName');
      IntakeField field = makeField(intake, definition, answers.get(name));
      if (field == null) {
        continue;
      }
      Id groupId = (Id) definition.get('SvcCatalogItemGroupId');
      if (!fieldsByGroup.containsKey(groupId)) {
        fieldsByGroup.put(groupId, new List<Object>());
      }
      fieldsByGroup.get(groupId).add(field.toResponse());
      intake.fields.put(name, field);
    }
    groups.sort();
    for (LayoutSection section : groups) {
      List<Object> fields = fieldsByGroup.get(section.groupId);
      if (fields != null) {
        intake.groups.add(
          new Map<String, Object>{
            'key' => section.groupId,
            'label' => section.label,
            'fields' => fields
          }
        );
      }
    }
    // Only attributes in readable groups are eligible for writes.
    Set<Id> visibleGroupIds = new Set<Id>();
    for (LayoutSection section : groups) {
      visibleGroupIds.add(section.groupId);
    }
    for (SObject definition : definitions) {
      if (
        !visibleGroupIds.contains((Id) definition.get('SvcCatalogItemGroupId'))
      ) {
        intake.fields.remove((String) definition.get('DeveloperName'));
      }
    }
  }

  private static IntakeField makeField(
    Intake intake,
    SObject definition,
    Object raw
  ) {
    String attributeType = stringValue(definition.get('AttributeType'));
    String dataType = stringValue(definition.get('DataType'));
    if (dataType == null || dataType.equalsIgnoreCase('Password')) {
      return null;
    }
    String fieldName = stringValue(definition.get('StandardFieldApiName'));
    String objectName = stringValue(definition.get('BaseObjectApiName'));
    Schema.DescribeFieldResult mappedField;
    if ('Base'.equalsIgnoreCase(attributeType)) {
      String mappedObject = String.isBlank(objectName)
        ? REQUEST_OBJECT
        : objectName;
      if (
        !REQUEST_OBJECT.equalsIgnoreCase(mappedObject) &&
        !'Case'.equalsIgnoreCase(mappedObject)
      ) {
        return null;
      }
      mappedField = describeField(mappedObject, fieldName);
      if (mappedField == null || !mappedField.isAccessible()) {
        return null;
      }
    } else if (
      !'Extended'.equalsIgnoreCase(attributeType) ||
      !gateway.hasPermission(EXTENDED_VIEW_PERMISSION) ||
      !String.isBlank(fieldName) ||
      !String.isBlank(objectName)
    ) {
      return null;
    }

    IntakeField field = new IntakeField();
    field.name = (String) definition.get('DeveloperName');
    field.dataType = dataType;
    field.kind = inputKind(dataType);
    field.label = (String) definition.get('Label');
    field.mappedField = mappedField;
    field.required =
      (Boolean) definition.get('IsRequired') == true ||
      (mappedField != null && !mappedField.isNillable());
    field.value = stringValue(raw);
    if (raw != null && field.value == null) {
      field.displayValue = 'See standard Case Details for this answer.';
    }
    Boolean isSupportedValue = raw == null || field.value != null;
    field.editable =
      intake.canEdit &&
      isSupportedValue &&
      field.kind != 'display' &&
      definition.get('ParentAttributeId') == null &&
      (mappedField == null ||
      (String.isNotBlank(fieldName) &&
      !PROTECTED_FIELDS.contains(fieldName.toLowerCase()) &&
      mappedField.isUpdateable() &&
      supportsMappedType(field.kind, mappedField)));
    if (field.kind == 'number' || field.kind == 'currency') {
      field.step = dataType.equalsIgnoreCase('Integer') ? '1' : 'any';
    }
    if (field.kind == 'picklist') {
      addOptions(intake, field, objectName, fieldName);
      field.editable = field.editable && !field.options.isEmpty();
    }
    return field;
  }

  private static Boolean supportsMappedType(
    String kind,
    Schema.DescribeFieldResult field
  ) {
    Schema.DisplayType displayType = field.getType();
    if (kind == 'text' || kind == 'textarea') {
      return displayType == Schema.DisplayType.String ||
        displayType == Schema.DisplayType.TextArea;
    }
    if (kind == 'number' || kind == 'currency') {
      return displayType == Schema.DisplayType.Integer ||
        displayType == Schema.DisplayType.Double ||
        displayType == Schema.DisplayType.Currency ||
        displayType == Schema.DisplayType.Percent;
    }
    return (kind == 'picklist' &&
      displayType == Schema.DisplayType.Picklist) ||
      (kind == 'checkbox' &&
      displayType == Schema.DisplayType.Boolean) ||
      (kind == 'date' &&
      displayType == Schema.DisplayType.Date);
  }

  private static void addOptions(
    Intake intake,
    IntakeField field,
    String objectName,
    String fieldName
  ) {
    // An extended Studio picklist does not expose its choices in the native
    // runtime schema. Its saved answer remains visible.
    if (
      field.mappedField == null ||
      field.mappedField.getType() != Schema.DisplayType.Picklist ||
      field.mappedField.isDependentPicklist()
    ) {
      return;
    }
    String mappedObject = String.isBlank(objectName)
      ? REQUEST_OBJECT
      : objectName;
    SObject record = 'Case'.equalsIgnoreCase(mappedObject)
      ? intake.caseRecord
      : intake.request;
    Id recordTypeId = (Id) record.getPopulatedFieldsAsMap().get('RecordTypeId');
    if (recordTypeId == null) {
      for (
        Schema.RecordTypeInfo info : record.getSObjectType()
          .getDescribe()
          .getRecordTypeInfos()
      ) {
        if (info.isMaster()) {
          recordTypeId = info.getRecordTypeId();
          break;
        }
      }
    }
    if (recordTypeId == null) {
      return;
    }
    if (!intake.picklists.containsKey(mappedObject)) {
      intake.picklists.put(
        mappedObject,
        gateway.loadPicklists(mappedObject, recordTypeId)
      );
    }
    List<PicklistChoice> options = intake.picklists.get(mappedObject)
      .get(fieldName);
    if (options != null) {
      for (PicklistChoice option : options) {
        addOption(field, option.value, option.label);
      }
    }
  }

  private static Map<String, List<PicklistChoice>> readPicklists(
    String objectName,
    Id recordTypeId
  ) {
    Map<String, List<PicklistChoice>> choices = new Map<String, List<PicklistChoice>>();
    try {
      ConnectApi.PicklistValuesCollection collection = ConnectApi.RecordUi.getPicklistValuesByRecordType(
        objectName,
        recordTypeId
      );
      for (String fieldName : collection.picklistFieldValues.keySet()) {
        List<PicklistChoice> values = new List<PicklistChoice>();
        for (
          ConnectApi.PicklistValue choice : collection.picklistFieldValues.get(
              fieldName
            )
            .values
        ) {
          values.add(new PicklistChoice(choice.value, choice.label));
        }
        choices.put(fieldName, values);
      }
    } catch (ConnectApi.ConnectApiException unavailable) {
      // UI API does not support every catalog object. Keep those answers read-only.
      return new Map<String, List<PicklistChoice>>();
    }
    return choices;
  }

  private static void addOption(IntakeField field, String value, String label) {
    if (String.isNotBlank(value) && !field.optionValues.contains(value)) {
      field.optionValues.add(value);
      field.options.add(
        new Map<String, Object>{ 'value' => value, 'label' => label ?? value }
      );
      if (value == field.value) {
        field.displayValue = label;
      }
    }
  }

  private static Schema.DescribeFieldResult describeField(
    String objectName,
    String fieldName
  ) {
    if (String.isBlank(objectName) || String.isBlank(fieldName)) {
      return null;
    }
    Schema.SObjectType objectType = Schema.getGlobalDescribe().get(objectName);
    if (objectType == null) {
      return null;
    }
    Schema.DescribeSObjectResult describe = objectType.getDescribe(
      SObjectDescribeOptions.DEFERRED
    );
    return describe.isAccessible()
      ? describe.fields.getMap().get(fieldName)?.getDescribe()
      : null;
  }

  @TestVisible
  private static String inputKind(String dataType) {
    switch on dataType.toLowerCase() {
      when 'text', 'singlelinetext' {
        return 'text';
      }
      when 'multilinetext' {
        return 'textarea';
      }
      when 'number', 'integer', 'numericscale', 'percentage' {
        return 'number';
      }
      when 'currency' {
        return 'currency';
      }
      when 'checkbox', 'singlecheckbox', 'toggle' {
        return 'checkbox';
      }
      when 'date' {
        return 'date';
      }
      when 'picklist', 'radiobutton' {
        return 'picklist';
      }
      when else {
        return 'display';
      }
    }
  }

  private static ConnectApi.ServiceProcessRequestInputRepresentation makeUpdateInput(
    Intake intake,
    Map<String, String> changes
  ) {
    ConnectApi.ServiceProcessRequestInputRepresentation input = new ConnectApi.ServiceProcessRequestInputRepresentation();
    input.svcCatalogItemDefApiName = intake.definitionName;
    input.attributes = new Map<String, ConnectApi.GenericObject>();
    for (String name : changes.keySet()) {
      IntakeField field = intake.fields.get(name);
      if (field == null || !field.editable) {
        throw new IntakeException(
          'One or more submitted intake answers can’t be edited.'
        );
      }
      ConnectApi.GenericObject answer = new ConnectApi.GenericObject();
      answer.value = validateValue(field, changes.get(name));
      input.attributes.put(field.name, answer);
    }
    return input;
  }

  private static Object validateValue(IntakeField field, String value) {
    if (String.isBlank(value)) {
      if (field.required || field.kind == 'checkbox') {
        throw new IntakeException('Enter a value for ' + field.label + '.');
      }
      return null;
    }
    if (
      field.kind == 'checkbox' &&
      (value.equals('true') || value.equals('false'))
    ) {
      return value.equals('true');
    }
    if (field.kind == 'picklist' && field.optionValues.contains(value)) {
      return value;
    }
    try {
      if (
        field.kind == 'date' &&
        Pattern.compile('^[0-9]{4}-[0-9]{2}-[0-9]{2}$').matcher(value).matches()
      ) {
        Date.valueOf(value);
        return value;
      }
      if (field.kind == 'number' || field.kind == 'currency') {
        return field.dataType.equalsIgnoreCase('Integer')
          ? Integer.valueOf(value)
          : Decimal.valueOf(value);
      }
    } catch (Exception error) {
      throw new IntakeException('Enter a valid value for ' + field.label + '.');
    }
    if (field.kind == 'text' || field.kind == 'textarea') {
      Integer limitLength = field.mappedField == null
        ? 32000
        : field.mappedField.getLength();
      if (value.length() <= limitLength) {
        return value;
      }
    }
    throw new IntakeException('Enter a valid value for ' + field.label + '.');
  }

  private static String stringValue(Object value) {
    if (
      value == null ||
      value instanceof Map<String, Object> ||
      value instanceof List<Object>
    ) {
      return null;
    }
    return String.valueOf(value);
  }
}
