@IsTest
private class ServiceProcessIntakeControllerTest {
  private static final Id CASE_ID = '500000000000001';
  private static final Id EQUIPMENT_GROUP = '001000000000001';
  private static final Id OTHER_GROUP = '001000000000002';
  private static final Id EQUIPMENT_RECORD_TYPE = '012000000000001';

  private class FakeGateway extends ServiceProcessIntakeController.SalesforceIntakeGateway {
    Boolean viewExtended = true;
    Boolean editAllowed = true;
    Boolean makeConflict = false;
    Integer requestCount = 1;
    Boolean failWrite = false;
    Boolean failLayout = false;
    Id picklistRecordType;
    Set<Id> savedAttributes = new Set<Id>();
    List<SObject> previousDefinitions = new List<SObject>();
    Map<String, SObject> additionalDefinitions = new Map<String, SObject>();
    ConnectApi.ServiceProcessRequestInputRepresentation lastWrite;
    Id writtenRequestId;
    SObject request = placeholder('SvcCatalogRequest');
    ServiceProcessIntakeController.ProcessAnswers answers = new ServiceProcessIntakeController.ProcessAnswers();

    FakeGateway() {
      answers.definitionName = 'Equipment';
      answers.values.put('equipment_tag', 'EQ-Test');
      answers.values.put('reproducible', true);
      answers.values.put('symptom', 'Printer jams');
      answers.values.put('choice', 'Phone');
    }

    public override Case loadCase(Id caseId, Boolean lockRow) {
      return new Case(
        Id = caseId,
        RecordTypeId = EQUIPMENT_RECORD_TYPE,
        Status = lockRow && makeConflict ? 'Closed' : 'New'
      );
    }

    public override List<SObject> loadRequests(Case caseRecord) {
      if (requestCount == 0) {
        return new List<SObject>();
      }
      return requestCount == 1
        ? new List<SObject>{ request }
        : new List<SObject>{ request, request };
    }

    public override ServiceProcessIntakeController.ProcessAnswers loadAnswers(
      Id requestId
    ) {
      return answers;
    }

    public override List<SObject> loadDefinitions(SObject request) {
      SObject choice = definition(
        'choice',
        'Case Origin',
        'Picklist',
        OTHER_GROUP,
        1
      );
      choice.put('AttributeType', 'Base');
      choice.put('BaseObjectApiName', 'Case');
      choice.put('StandardFieldApiName', 'Origin');
      List<SObject> configured = new List<SObject>{
        definition(
          'equipment_tag',
          'Equipment Tag',
          'Text',
          EQUIPMENT_GROUP,
          1
        ),
        definition('symptom', 'Symptom', 'MultilineText', EQUIPMENT_GROUP, 2),
        definition(
          'reproducible',
          'Reproducible',
          'Checkbox',
          EQUIPMENT_GROUP,
          3
        ),
        choice
      };
      configured.addAll(additionalDefinitions.values());
      configured.addAll(previousDefinitions);
      return configured;
    }

    public override List<ServiceProcessIntakeController.LayoutSection> loadGroups(
      Set<Id> groupIds
    ) {
      if (failLayout) {
        throw new QueryException('Cannot read the group');
      }
      return new List<ServiceProcessIntakeController.LayoutSection>{
        new ServiceProcessIntakeController.LayoutSection(
          OTHER_GROUP,
          'Other',
          2
        ),
        new ServiceProcessIntakeController.LayoutSection(
          EQUIPMENT_GROUP,
          'Equipment Details',
          1
        )
      };
    }

    public override Set<Id> loadSavedAttributeIds(Id requestId) {
      return savedAttributes;
    }

    public override Map<String, List<ServiceProcessIntakeController.PicklistChoice>> loadPicklists(
      String objectName,
      Id recordTypeId
    ) {
      Assert.areEqual(
        'Case',
        objectName,
        'Load choices from the mapped object.'
      );
      picklistRecordType = recordTypeId;
      return new Map<String, List<ServiceProcessIntakeController.PicklistChoice>>{
        'Origin' => new List<ServiceProcessIntakeController.PicklistChoice>{
          new ServiceProcessIntakeController.PicklistChoice('Phone', 'Phone'),
          new ServiceProcessIntakeController.PicklistChoice('Web', 'Web')
        }
      };
    }

    public override Boolean hasPermission(String permission) {
      return permission == 'Edit_Service_Process_Intake'
        ? editAllowed
        : viewExtended;
    }

    public override Boolean canEdit(Case caseRecord, SObject request) {
      return true;
    }

    public override void writeAnswers(
      ConnectApi.ServiceProcessRequestInputRepresentation input,
      Id requestId
    ) {
      if (failWrite) {
        throw new CalloutException('Upstream write failed');
      }
      lastWrite = input;
      writtenRequestId = requestId;
    }
  }

  private static SObject placeholder(String objectName) {
    Schema.SObjectType objectType = Schema.getGlobalDescribe().get(objectName);
    Assert.isNotNull(
      objectType,
      'The test runs in an Industry Service Excellence org.'
    );
    return objectType.newSObject(
      Id.valueOf(objectType.getDescribe().getKeyPrefix() + '000000000001')
    );
  }

  private static SObject definition(
    String name,
    String label,
    String dataType,
    Id groupId,
    Integer position
  ) {
    Schema.SObjectType type = Schema.getGlobalDescribe()
      .get('SvcCatalogItemAttribute');
    String suffix =
      (groupId == EQUIPMENT_GROUP ? '0000000000' : '0000000001') +
      String.valueOf(position).leftPad(2, '0');
    SObject attribute = type.newSObject(
      Id.valueOf(type.getDescribe().getKeyPrefix() + suffix)
    );
    attribute.put('DeveloperName', name);
    attribute.put('Label', label);
    attribute.put('DataType', dataType);
    attribute.put('AttributeType', 'Extended');
    attribute.put('SvcCatalogItemGroupId', groupId);
    attribute.put('SortOrder', position);
    return attribute;
  }

  private static FakeGateway configure() {
    FakeGateway fake = new FakeGateway();
    ServiceProcessIntakeController.gateway = fake;
    return fake;
  }

  @IsTest
  static void readsGroupsWithConfiguredOrder() {
    FakeGateway fake = configure();
    Test.startTest();
    Map<String, Object> intake = ServiceProcessIntakeController.loadIntake(
      CASE_ID
    );
    Test.stopTest();
    Assert.areEqual(
      fake.request.Id,
      intake.get('requestId'),
      'Expose the linked request ID for record refresh.'
    );
    List<Object> groups = (List<Object>) intake.get('groups');
    Map<String, Object> equipment = (Map<String, Object>) groups[0];
    List<Object> fields = (List<Object>) equipment.get('fields');
    Assert.areEqual(
      'Equipment Details',
      equipment.get('label'),
      'Group order comes from the layout.'
    );
    Assert.areEqual(
      'Equipment Tag',
      ((Map<String, Object>) fields[0]).get('label'),
      'Use field sort order.'
    );
    Assert.areEqual(
      'true',
      ((Map<String, Object>) fields[2]).get('value'),
      'Read the saved boolean.'
    );
  }

  @IsTest
  static void savesOnlyChangedAnswersAndClearsOptionalText() {
    FakeGateway fake = configure();
    String version = (String) ServiceProcessIntakeController.loadIntake(CASE_ID)
      .get('version');
    Test.startTest();
    String result = ServiceProcessIntakeController.saveIntake(
      CASE_ID,
      version,
      new Map<String, String>{ 'symptom' => '' }
    );
    Test.stopTest();
    Assert.areEqual('saved', result, 'Save should succeed.');
    Assert.areEqual(
      fake.request.Id,
      fake.writtenRequestId,
      'Update the linked request only.'
    );
    Assert.areEqual(
      new Set<String>{ 'symptom' },
      fake.lastWrite.attributes.keySet(),
      'Send changed keys only.'
    );
    Assert.isNull(
      fake.lastWrite.attributes.get('symptom').value,
      'Clearing the answer sends a null value.'
    );
  }

  @IsTest
  static void rejectsStatusChangeBeforeWriting() {
    FakeGateway fake = configure();
    String version = (String) ServiceProcessIntakeController.loadIntake(CASE_ID)
      .get('version');
    fake.makeConflict = true;
    Test.startTest();
    String result = ServiceProcessIntakeController.saveIntake(
      CASE_ID,
      version,
      new Map<String, String>{ 'symptom' => 'A revised answer' }
    );
    Test.stopTest();
    Assert.areEqual(
      'conflict',
      result,
      'A concurrent Case change requires a refresh.'
    );
    Assert.isNull(fake.lastWrite, 'An outdated request must never write.');
  }

  @IsTest
  static void hidesExtendedAnswersWithoutPermission() {
    FakeGateway fake = configure();
    fake.viewExtended = false;
    Test.startTest();
    Map<String, Object> intake = ServiceProcessIntakeController.loadIntake(
      CASE_ID
    );
    Test.stopTest();
    Assert.isTrue(
      ((List<Object>) intake.get('groups')).size() == 1,
      'Extended answers require explicit access.'
    );
  }

  @IsTest
  static void rejectsUnapprovedPicklistChoice() {
    FakeGateway fake = configure();
    String version = (String) ServiceProcessIntakeController.loadIntake(CASE_ID)
      .get('version');
    Test.startTest();
    try {
      ServiceProcessIntakeController.saveIntake(
        CASE_ID,
        version,
        new Map<String, String>{ 'choice' => 'invalid' }
      );
      Assert.fail('An unconfigured choice must be rejected.');
    } catch (AuraHandledException expected) {
      Assert.isNull(fake.lastWrite, 'Invalid choices must never be submitted.');
    }
    Test.stopTest();
  }

  @IsTest
  static void returnsEmptyWhenThereIsNoIntake() {
    FakeGateway fake = configure();
    fake.requestCount = 0;
    Test.startTest();
    Map<String, Object> intake = ServiceProcessIntakeController.loadIntake(
      CASE_ID
    );
    Test.stopTest();
    Assert.areEqual(
      'empty',
      intake.get('state'),
      'A regular Case has no service request.'
    );
  }

  @IsTest
  static void returnsAmbiguousWhenThereAreMultipleRequests() {
    FakeGateway fake = configure();
    fake.requestCount = 2;
    Test.startTest();
    Map<String, Object> intake = ServiceProcessIntakeController.loadIntake(
      CASE_ID
    );
    Test.stopTest();
    Assert.areEqual(
      'ambiguous',
      intake.get('state'),
      'Never guess which request to edit.'
    );
  }
  @IsTest
  static void readsTestOwnedCaseWithNoIntake() {
    Case plainCase = new Case(
      Subject = 'Intake controller test only',
      Origin = 'Phone',
      Status = 'New'
    );
    insert plainCase;
    Test.startTest();
    Map<String, Object> intake = ServiceProcessIntakeController.loadIntake(
      plainCase.Id
    );
    Test.stopTest();
    Assert.areEqual(
      'empty',
      intake.get('state'),
      'A newly inserted Case has no linked intake.'
    );
  }

  @IsTest
  static void rejectsMissingCaseId() {
    Test.startTest();
    try {
      ServiceProcessIntakeController.loadIntake(null);
      Assert.fail('The panel needs a Case ID.');
    } catch (AuraHandledException expected) {
      Assert.isNotNull(expected, 'Return an error the LWC can display.');
    }
    Test.stopTest();
  }

  @IsTest
  static void rejectsUnrelatedRequestCase() {
    FakeGateway fake = configure();
    fake.answers.caseId = '500000000000002';
    Test.startTest();
    try {
      ServiceProcessIntakeController.loadIntake(CASE_ID);
      Assert.fail('A request on another Case must not be displayed.');
    } catch (AuraHandledException expected) {
      Assert.isNull(fake.lastWrite, 'Do not write to an unrelated request.');
    }
    Test.stopTest();
  }

  @IsTest
  static void stopsWhenGroupQueryFails() {
    FakeGateway fake = configure();
    fake.failLayout = true;
    Test.startTest();
    try {
      ServiceProcessIntakeController.loadIntake(CASE_ID);
      Assert.fail('Layout access is required.');
    } catch (AuraHandledException expected) {
      Assert.isNull(fake.lastWrite, 'A layout error must never write.');
    }
    Test.stopTest();
  }

  @IsTest
  static void rejectsSaveWithoutEditPermission() {
    FakeGateway fake = configure();
    fake.editAllowed = false;
    Test.startTest();
    try {
      ServiceProcessIntakeController.saveIntake(
        CASE_ID,
        'test',
        new Map<String, String>{ 'symptom' => 'Revised' }
      );
      Assert.fail('A viewer cannot save answers.');
    } catch (AuraHandledException expected) {
      Assert.isNull(
        fake.lastWrite,
        'Do not write without explicit edit permission.'
      );
    }
    Test.stopTest();
  }

  @IsTest
  static void rejectsAChangedAnswerVersionBeforeWriting() {
    FakeGateway fake = configure();
    String version = (String) ServiceProcessIntakeController.loadIntake(CASE_ID)
      .get('version');
    fake.answers.values.put('symptom', 'Updated elsewhere');
    Test.startTest();
    String result = ServiceProcessIntakeController.saveIntake(
      CASE_ID,
      version,
      new Map<String, String>{ 'symptom' => 'Stale answer' }
    );
    Test.stopTest();
    Assert.areEqual(
      'conflict',
      result,
      'A changed request requires rereading its answers.'
    );
    Assert.isNull(fake.lastWrite, 'The stale edit never writes.');
  }

  @IsTest
  static void rejectsKeysOutsideTheLiveLayout() {
    FakeGateway fake = configure();
    String version = (String) ServiceProcessIntakeController.loadIntake(CASE_ID)
      .get('version');
    Test.startTest();
    try {
      ServiceProcessIntakeController.saveIntake(
        CASE_ID,
        version,
        new Map<String, String>{ 'unknown' => 'New value' }
      );
      Assert.fail('An unknown field is never a valid update.');
    } catch (AuraHandledException expected) {
      Assert.isNull(fake.lastWrite, 'No unsupported field is sent.');
    }
    Test.stopTest();
  }

  @IsTest
  static void convertsSupportedAnswerTypesForOneSave() {
    FakeGateway fake = configure();
    fake.additionalDefinitions.put(
      'quantity',
      definition('quantity', 'Quantity', 'Integer', OTHER_GROUP, 2)
    );
    fake.additionalDefinitions.put(
      'cost',
      definition('cost', 'Cost', 'Currency', OTHER_GROUP, 3)
    );
    fake.additionalDefinitions.put(
      'arrival',
      definition('arrival', 'Arrival', 'Date', OTHER_GROUP, 4)
    );
    fake.additionalDefinitions.put(
      'structured',
      definition('structured', 'Structured', 'Map', OTHER_GROUP, 5)
    );
    fake.answers.values.put(
      'structured',
      new Map<String, Object>{ 'nested' => 'hidden' }
    );
    String version = (String) ServiceProcessIntakeController.loadIntake(CASE_ID)
      .get('version');
    Test.startTest();
    String result = ServiceProcessIntakeController.saveIntake(
      CASE_ID,
      version,
      new Map<String, String>{
        'symptom' => 'Updated symptom',
        'reproducible' => 'false',
        'choice' => 'Web',
        'quantity' => '3',
        'cost' => '12.50',
        'arrival' => '2026-12-07'
      }
    );
    Test.stopTest();
    Assert.areEqual('saved', result, 'Supported types can be saved together.');
    Assert.areEqual(
      false,
      fake.lastWrite.attributes.get('reproducible').value,
      'Send a boolean.'
    );
    Assert.areEqual(
      3,
      fake.lastWrite.attributes.get('quantity').value,
      'Send an integer.'
    );
    Assert.areEqual(
      12.50,
      fake.lastWrite.attributes.get('cost').value,
      'Send a decimal.'
    );
    Assert.areEqual(
      '2026-12-07',
      fake.lastWrite.attributes.get('arrival').value,
      'Send a date string.'
    );
  }

  @IsTest
  static void sanitizesUnexpectedWriteErrors() {
    FakeGateway fake = configure();
    fake.failWrite = true;
    String version = (String) ServiceProcessIntakeController.loadIntake(CASE_ID)
      .get('version');
    Test.startTest();
    try {
      ServiceProcessIntakeController.saveIntake(
        CASE_ID,
        version,
        new Map<String, String>{ 'symptom' => 'Changed' }
      );
      Assert.fail('Salesforce write exceptions must be sent to the component.');
    } catch (AuraHandledException expected) {
      Assert.isNull(
        fake.lastWrite,
        'The failed write is not treated as saved.'
      );
    }
    Test.stopTest();
  }
  @IsTest
  static void appliesMappedFieldAccessAndExcludesCaseStatusFromEdits() {
    FakeGateway fake = configure();
    SObject notes = definition(
      'notes',
      'Notes',
      'MultilineText',
      OTHER_GROUP,
      2
    );
    notes.put('AttributeType', 'Base');
    notes.put('BaseObjectApiName', 'Case');
    notes.put('StandardFieldApiName', 'Description');
    fake.additionalDefinitions.put('notes', notes);
    fake.answers.values.put('notes', 'Previous notes');
    SObject status = definition(
      'status_from_intake',
      'Case Status',
      'Picklist',
      OTHER_GROUP,
      3
    );
    status.put('AttributeType', 'Base');
    status.put('BaseObjectApiName', 'Case');
    status.put('StandardFieldApiName', 'Status');
    fake.additionalDefinitions.put('status_from_intake', status);
    fake.answers.values.put('status_from_intake', 'New');
    Test.startTest();
    Map<String, Object> intake = ServiceProcessIntakeController.loadIntake(
      CASE_ID
    );
    Test.stopTest();
    List<Object> groups = (List<Object>) intake.get('groups');
    List<Object> fields = (List<Object>) ((Map<String, Object>) groups[1])
      .get('fields');
    Assert.areEqual(
      true,
      ((Map<String, Object>) fields[1]).get('editable'),
      'A writable mapped text field can be corrected.'
    );
    Assert.areEqual(
      false,
      ((Map<String, Object>) fields[2]).get('editable'),
      'A Case status can be displayed but must not be changed by the intake editor.'
    );
  }
  @IsTest
  static void usesSavedAttributeIdForHistoricalGrouping() {
    FakeGateway fake = configure();
    SObject oldTag = definition(
      'equipment_tag',
      'Historical Equipment Tag',
      'Text',
      OTHER_GROUP,
      6
    );
    fake.previousDefinitions.add(oldTag);
    fake.savedAttributes.add(oldTag.Id);
    Test.startTest();
    Map<String, Object> intake = ServiceProcessIntakeController.loadIntake(
      CASE_ID
    );
    Test.stopTest();
    List<Object> groups = (List<Object>) intake.get('groups');
    List<Object> equipmentFields = (List<Object>) ((Map<String, Object>) groups[0])
      .get('fields');
    List<Object> historicalFields = (List<Object>) ((Map<String, Object>) groups[1])
      .get('fields');
    Assert.areEqual(
      2,
      equipmentFields.size(),
      'The alternate attribute is excluded.'
    );
    Assert.areEqual(
      'Historical Equipment Tag',
      ((Map<String, Object>) historicalFields[1]).get('label'),
      'Use the attribute row linked to this submission.'
    );
  }

  @IsTest
  static void usesRecordTypeChoicesAndKeepsUnmappedChoicesReadOnly() {
    FakeGateway fake = configure();
    fake.additionalDefinitions.put(
      'free_choice',
      definition('free_choice', 'Free choice', 'Picklist', OTHER_GROUP, 2)
    );
    fake.answers.values.put('free_choice', 'Saved choice');
    Test.startTest();
    Map<String, Object> intake = ServiceProcessIntakeController.loadIntake(
      CASE_ID
    );
    Test.stopTest();
    List<Object> groups = (List<Object>) intake.get('groups');
    List<Object> fields = (List<Object>) ((Map<String, Object>) groups[1])
      .get('fields');
    Map<String, Object> origin = (Map<String, Object>) fields[0];
    Map<String, Object> extended = (Map<String, Object>) fields[1];
    Assert.areEqual(
      EQUIPMENT_RECORD_TYPE,
      fake.picklistRecordType,
      'Use the Case record type for the choice list.'
    );
    Assert.areEqual(
      2,
      ((List<Object>) origin.get('options')).size(),
      'Return the scoped values.'
    );
    Assert.areEqual(
      true,
      origin.get('editable'),
      'Mapped independent picklist supports edits.'
    );
    Assert.areEqual(
      false,
      extended.get('editable'),
      'Read-only when Salesforce does not expose the options.'
    );
    Assert.areEqual(
      'Saved choice',
      extended.get('value'),
      'Display the existing extended answer.'
    );
  }
  @IsTest
  static void nativeLookupsIgnoreUnrelatedGroupsAndRequests() {
    ServiceProcessIntakeController.SalesforceIntakeGateway nativeGateway = new ServiceProcessIntakeController.SalesforceIntakeGateway();
    Id unusedRequest = placeholder('SvcCatalogRequest').Id;
    Id unusedGroup = placeholder('SvcCatalogItemGroup').Id;
    Test.startTest();
    Set<Id> saved = nativeGateway.loadSavedAttributeIds(unusedRequest);
    List<ServiceProcessIntakeController.LayoutSection> sections = nativeGateway.loadGroups(
      new Set<Id>{ unusedGroup }
    );
    Test.stopTest();
    Assert.isTrue(
      saved.isEmpty(),
      'A request with no saved answers contributes no attribute IDs.'
    );
    Assert.isTrue(
      sections.isEmpty(),
      'Only existing readable groups are returned.'
    );
  }

  @IsTest
  static void omitsAmbiguousAttributeWithoutSavedIdentity() {
    FakeGateway fake = configure();
    fake.previousDefinitions.add(
      definition(
        'equipment_tag',
        'Historical Equipment Tag',
        'Text',
        OTHER_GROUP,
        6
      )
    );
    Test.startTest();
    Map<String, Object> intake = ServiceProcessIntakeController.loadIntake(
      CASE_ID
    );
    Test.stopTest();
    Assert.isFalse(
      JSON.serialize(intake.get('groups')).contains('equipment_tag'),
      'An unanchored duplicate must not be presented as a field from this submission.'
    );
  }
}
