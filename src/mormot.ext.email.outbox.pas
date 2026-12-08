{ Application Core dell'outbox. Nessuna dipendenza da DB, GUI, SMTP o thread.
  Il claim durevole precede ogni effetto remoto; il finish è sempre fenced. }
unit mormot.ext.email.outbox;
{$mode delphi}{$H+}{$codepage utf8}
interface
uses SysUtils, mormot.ext.email.core, mormot.ext.email.delivery;

const
  MAIL_OUTBOX_ENVELOPE_MAX = 16430; // Secret Manager: 16384 + header/tag

type
  // Ordinali persistiti nello schema candidato: non riordinare.
  TMailQueueState = (mqsQueued,mqsInFlight,mqsRetry,mqsAccepted,mqsFailed,mqsIntervention);
  TMailQueueItem = record
    JobId, DedupKey, ProfileRevision, MessageId, Recipient: string;
    CreatedUtc: Int64; // Unix seconds UTC, persistito
    Payload: RawByteString; // envelope cifrato, mai password SMTP
    function Valid: Boolean;
  end;
  TMailClaim = record
    Item: TMailQueueItem;
    AttemptId: string;
    AttemptNo: Integer;
    StartedUtc: Int64;
  end;
  TMailFinish = record
    Outcome: TMailAttemptOutcome;
    Reason: TMailAttemptReason;
    Report: TMailTransportReport;
    FinishedUtc, DurationMs: Int64;
  end;
  TMailFinishStatus = (mfsStale,mfsCommitted);

  IMailOutboxStore = interface
    ['{C24B8407-C68E-4793-9970-7F80E0C8406B}']
    /// Claim e record tentativo nella stessa transazione; nessun lock al ritorno.
    function Claim(NowUtc: Int64; out Value: TMailClaim): Boolean;
    /// CAS job/attempt, journal e stato finale nello stesso commit.
    function Finish(const Value: TMailClaim; const Completion: TMailFinish): TMailFinishStatus;
    /// Solo prima di avviare i worker, sotto ownership esclusiva dello store.
    procedure RecoverInterrupted(NowUtc: Int64);
  end;

  /// Storage failures cross the runtime boundary without a database dependency.
  EMailOutboxStore = class(Exception);
  /// Retryable storage contention only when no remote I/O has occurred.
  EMailOutboxBusy = class(EMailOutboxStore);
  /// Optional scheduling capability; separate to preserve the store ABI.
  IMailOutboxSchedule = interface
    ['{F170E6E7-4899-41F0-96DD-7A29A452EAD5}']
    function NextDueUtc: Int64;
  end;

  IMailQueueProfileReader = interface
    ['{10C2BE45-6943-4E65-8D5D-AE2BA418672B}']
    /// Snapshot coerente, abilitata e della revisione richiesta. Nessun plaintext.
    function LoadEnabled(const Revision: string; out Profile: TMailProfile;
      out CredentialEnvelope: RawByteString): Boolean;
  end;

  IMailQueuePayloadCodec = interface
    ['{A3146D4D-3191-4F86-9BF3-C43868E49BC3}']
    function Protect(const Item: TMailQueueItem; const Message: TMailMessage): RawByteString;
    function TryRead(const Item: TMailQueueItem; out Message: TMailMessage): Boolean;
  end;

  IMailQueueClock = interface
    ['{2AD24F68-CFEA-4CC2-8A62-35535D018FF9}']
    function UtcSeconds: Int64;
    function MonotonicMs: QWord;
  end;

  TMailEnqueueStatus = (mesDenied,mesInvalid,mesConflict,mesCapacity,mesDuplicate,mesQueued,
    mesBusy,mesUnavailable);
  TMailQueueServiceState = (mwsStopped,mwsRunning,mwsFaulted);
  TMailQueueChanged = procedure of object;
  TMailQueueStateReader = function: TMailQueueServiceState of object;

  /// Solo metadati e diagnostica tipizzata, nessun accesso al payload dalla GUI.
  TMailHistoryAttempt = record
    Number: Integer;
    StartedUtc: Int64;
    Completion: TMailFinish;
  end;
  TMailHistoryRow = record
    JobId, MessageId, Recipient: string;
    CreatedUtc: Int64;
    State: TMailQueueState;
    Attempts: array of TMailHistoryAttempt;
  end;
  TMailHistory = array of TMailHistoryRow;

  /// Un processor per worker, non thread-safe; le porte condivise devono esserlo.
  TMailDeliveryProcessor = class
  private
    FStore: IMailOutboxStore;
    FProfiles: IMailQueueProfileReader;
    FPayload: IMailQueuePayloadCodec;
    FClock: IMailQueueClock;
    FDelivery: TEmailDeliveryService;
  public
    constructor Create(const Store: IMailOutboxStore; const Profiles: IMailQueueProfileReader;
      const Payload: IMailQueuePayloadCodec; const Clock: IMailQueueClock;
      const Transport: IEmailTransport; const Credentials: IMailCredentialReader);
    destructor Destroy; override;
    /// Elabora un claim durevole già ammesso. I guasti delle porte di storage
    /// risalgono al pool. Solo il servizio di consegna classifica gli esiti SMTP.
    function ProcessClaim(const C: TMailClaim): TMailFinishStatus;
  end;

function MailQueueFinalState(Outcome: TMailAttemptOutcome; Attempts: Integer;
  out DelaySeconds: Integer): TMailQueueState;

implementation
uses DateUtils, mormot.ext.email.identity;

function TMailQueueItem.Valid: Boolean;
var I: Integer;
begin
  Result := False;
  if not ValidMailId(JobId) or not ValidMailId(ProfileRevision) or
     not ValidMailAddress(MessageId) or not ValidMailAddress(Recipient) or
     (CreatedUtc<=0) or (CreatedUtc>253402300799) or
     (Length(DedupKey)=0) or (Length(DedupKey)>128) or
     (Length(Payload)<47) or (Length(Payload)>MAIL_OUTBOX_ENVELOPE_MAX) then Exit;
  for I := 1 to Length(DedupKey) do
    if not (DedupKey[I] in ['a'..'z','A'..'Z','0'..'9','-','_',':','.']) then Exit;
  Result := True;
end;

function MailQueueFinalState(Outcome: TMailAttemptOutcome; Attempts: Integer;
  out DelaySeconds: Integer): TMailQueueState;
begin
  case MailNextAction(Outcome,Attempts,DelaySeconds) of
    mnSent: Result := mqsAccepted;
    mnRetry: Result := mqsRetry;
    mnFailed: Result := mqsFailed;
  else Result := mqsIntervention;
  end;
end;

constructor TMailDeliveryProcessor.Create(const Store: IMailOutboxStore;
  const Profiles: IMailQueueProfileReader; const Payload: IMailQueuePayloadCodec;
  const Clock: IMailQueueClock; const Transport: IEmailTransport;
  const Credentials: IMailCredentialReader);
begin
  inherited Create;
  if (Store=nil) or (Profiles=nil) or (Payload=nil) or (Clock=nil) then
    raise Exception.Create('Missing mail processor dependency');
  FStore := Store; FProfiles := Profiles; FPayload := Payload; FClock := Clock;
  FDelivery := TEmailDeliveryService.Create(Transport,Credentials);
end;

destructor TMailDeliveryProcessor.Destroy;
begin
  FDelivery.Free;
  inherited Destroy;
end;

function TMailDeliveryProcessor.ProcessClaim(const C: TMailClaim): TMailFinishStatus;
var F: TMailFinish; P: TMailProfile; Envelope: RawByteString;
    Intent: TMailDeliveryIntent; Decision: TMailDeliveryDecision; Started, Stopped: QWord;
begin
  Started := FClock.MonotonicMs;
  F := Default(TMailFinish);
  F.Outcome := moUnknown; F.Reason := marInvalidIntent;
  try
    if C.Item.Valid and (C.AttemptNo>=1) and (C.AttemptNo<=MAIL_MAX_ATTEMPTS) then
    begin
      F.Reason := marProfileUnavailable;
      if FProfiles.LoadEnabled(C.Item.ProfileRevision,P,Envelope) and
         (P.RevisionId=C.Item.ProfileRevision) then
      begin
        F.Reason := marPayloadUnavailable;
        if FPayload.TryRead(C.Item,Intent.Message) and
           (Intent.Message.Recipient=C.Item.Recipient) then
        begin
          Intent.ProfileRevision := C.Item.ProfileRevision;
          Intent.MessageId := RawByteString(C.Item.MessageId);
          Intent.DateUtc := UnixToDateTime(C.Item.CreatedUtc,True);
          Decision := FDelivery.Attempt(P,Intent,Envelope,C.AttemptNo);
          F.Outcome := Decision.Outcome;
          F.Reason := Decision.Reason;
          F.Report := Decision.Report;
        end;
      end;
    end;
  finally
    Envelope := '';
    Intent.Message := Default(TMailMessage);
  end;
  Stopped := FClock.MonotonicMs;
  if Stopped>=Started then F.DurationMs := Int64(Stopped-Started);
  F.FinishedUtc := FClock.UtcSeconds;
  if F.FinishedUtc<C.StartedUtc then F.FinishedUtc := C.StartedUtc;
  F.Report.Outcome := F.Outcome;
  Result := FStore.Finish(C,F);
end;
end.
