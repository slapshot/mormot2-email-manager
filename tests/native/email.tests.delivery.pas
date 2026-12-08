{ Synthetic ports exercise immutable claim processing without SMTP or SQLite. }
unit email.tests.delivery;
{$mode delphi}{$H+}
interface
uses mormot.core.test;
type
  TMailDeliveryTests = class(TSynTestCase)
  published
    procedure ProcessImmutableClaim;
  end;
implementation
uses SysUtils, DateUtils, mormot.ext.email.core, mormot.ext.email.delivery,
  mormot.ext.email.outbox, mormot.ext.email.identity;
type
  TFixture = class(TInterfacedObject, IMailOutboxStore, IMailQueueProfileReader,
    IMailQueuePayloadCodec, IMailQueueClock, IEmailTransport, IMailCredentialReader)
  public
    Profile: TMailProfile;
    Message: TMailMessage;
    Expected: TMailClaim;
    Completion: TMailFinish;
    Calls, Finishes: Integer;
    Outcome: TMailAttemptOutcome;
    RaiseFailure, MissingProfile, InvalidPayload, ExactIntent: Boolean;
    function Claim(NowUtc: Int64; out Value: TMailClaim): Boolean;
    function Finish(const Value: TMailClaim; const CompletionValue: TMailFinish): TMailFinishStatus;
    procedure RecoverInterrupted(NowUtc: Int64);
    function LoadEnabled(const Revision: string; out Value: TMailProfile; out CredentialEnvelope: RawByteString): Boolean;
    function Protect(const Item: TMailQueueItem; const Value: TMailMessage): RawByteString;
    function TryRead(const Item: TMailQueueItem; out Value: TMailMessage): Boolean; overload;
    function TryRead(const Profile: TMailProfile; const Envelope: RawByteString; out Password: RawByteString): Boolean; overload;
    function UtcSeconds: Int64;
    function MonotonicMs: QWord;
    function Deliver(const Profile: TMailProfile; const Message: TMailMessage;
      const Password, MessageId: RawByteString; DateUtc: TDateTime): TMailAttemptOutcome;
  end;
function TFixture.Claim(NowUtc: Int64; out Value: TMailClaim): Boolean;
begin Value := Default(TMailClaim); Result := False; end;
function TFixture.Finish(const Value: TMailClaim; const CompletionValue: TMailFinish): TMailFinishStatus;
begin
  if Value.AttemptId<>Expected.AttemptId then Exit(mfsStale);
  Inc(Finishes); Completion := CompletionValue; Result := mfsCommitted;
end;
procedure TFixture.RecoverInterrupted(NowUtc: Int64);
begin end;
function TFixture.LoadEnabled(const Revision: string; out Value: TMailProfile; out CredentialEnvelope: RawByteString): Boolean;
begin Value := Profile; CredentialEnvelope := ''; Result := not MissingProfile and (Revision=Profile.RevisionId); end;
function TFixture.Protect(const Item: TMailQueueItem; const Value: TMailMessage): RawByteString;
begin Result := ''; end;
function TFixture.TryRead(const Item: TMailQueueItem; out Value: TMailMessage): Boolean;
begin Value := Message; Result := not InvalidPayload; end;
function TFixture.TryRead(const Profile: TMailProfile; const Envelope: RawByteString; out Password: RawByteString): Boolean;
begin Password := ''; Result := False; end;
function TFixture.UtcSeconds: Int64;
begin Result := Expected.StartedUtc+1; end;
function TFixture.MonotonicMs: QWord;
begin Result := 100; end;
function TFixture.Deliver(const Profile: TMailProfile; const Message: TMailMessage;
  const Password, MessageId: RawByteString; DateUtc: TDateTime): TMailAttemptOutcome;
begin
  Inc(Calls);
  ExactIntent := (MessageId=RawByteString(Expected.Item.MessageId)) and
    (DateUtc=UnixToDateTime(Expected.Item.CreatedUtc,True)) and
    (Message.Html=Self.Message.Html) and (Message.Subject=Self.Message.Subject) and
    (Message.Recipient=Self.Message.Recipient) and (Password='');
  if RaiseFailure then raise Exception.Create('synthetic transport exception');
  Result := Outcome;
end;
procedure TMailDeliveryTests.ProcessImmutableClaim;
var F: TFixture; Store: IMailOutboxStore; Profiles: IMailQueueProfileReader;
    Payload: IMailQueuePayloadCodec; Clock: IMailQueueClock; Transport: IEmailTransport;
    Credentials: IMailCredentialReader; P: TMailDeliveryProcessor;
begin
  F := TFixture.Create;
  Store := F; Profiles := F; Payload := F; Clock := F; Transport := F; Credentials := F;
  F.Profile.RevisionId := NewMailId; F.Profile.Host := 'smtp.example.invalid';
  F.Profile.Port := 587; F.Profile.Tls := mtStartTls; F.Profile.Auth := maNone;
  F.Profile.FromAddress := 'sender@example.invalid';
  F.Expected.Item.JobId := NewMailId; F.Expected.Item.DedupKey := F.Expected.Item.JobId;
  F.Expected.Item.ProfileRevision := F.Profile.RevisionId;
  F.Expected.Item.MessageId := F.Expected.Item.JobId+'@example.invalid';
  F.Expected.Item.Recipient := 'receiver@example.invalid';
  F.Expected.Item.CreatedUtc := 1796640000; F.Expected.Item.Payload := StringOfChar('x',47);
  F.Expected.AttemptId := NewMailId; F.Expected.AttemptNo := 1; F.Expected.StartedUtc := F.Expected.Item.CreatedUtc;
  F.Message.Recipient := F.Expected.Item.Recipient; F.Message.Subject := 'Snapshot';
  F.Message.Html := '<p>Immutable content</p>'; F.Outcome := moAccepted;
  P := TMailDeliveryProcessor.Create(Store,Profiles,Payload,Clock,Transport,Credentials);
  try
    Check(P.ProcessClaim(F.Expected)=mfsCommitted);
    Check(F.ExactIntent); CheckEqual(F.Calls,1); CheckEqual(F.Finishes,1);
    Check(F.Completion.Outcome=moAccepted); Check(F.Completion.Reason=marNone);
    F.Expected.AttemptId := NewMailId; F.Expected.AttemptNo := 2;
    F.Outcome := moUncertain;
    Check(P.ProcessClaim(F.Expected)=mfsCommitted);
    Check(F.ExactIntent); Check(F.Completion.Outcome=moUncertain);
    F.RaiseFailure := True;
    Check(P.ProcessClaim(F.Expected)=mfsCommitted);
    Check(F.Completion.Outcome=moUnknown); Check(F.Completion.Reason=marTransportException);
    F.MissingProfile := True;
    Check(P.ProcessClaim(F.Expected)=mfsCommitted);
    Check(F.Completion.Reason=marProfileUnavailable); CheckEqual(F.Calls,3);
    F.MissingProfile := False; F.InvalidPayload := True;
    Check(P.ProcessClaim(F.Expected)=mfsCommitted);
    Check(F.Completion.Reason=marPayloadUnavailable); CheckEqual(F.Calls,3);
  finally P.Free; end;
end;
end.
