{ Single-attempt application service. The durable outbox will claim/finish
  around this operation, never inside it. No network, UI or storage import. }
unit mormot.ext.email.delivery;
{$mode delphi}{$H+}
interface
uses mormot.ext.email.core;
type
  IMailCredentialReader = interface
    ['{B2A6792A-6BD9-4B8B-858D-ED71416E367F}']
    function TryRead(const Profile: TMailProfile; const Envelope: RawByteString;
      out Password: RawByteString): Boolean;
  end;
  TMailDeliveryIntent = record
    ProfileRevision: string;
    MessageId: RawByteString;
    DateUtc: TDateTime;
    Message: TMailMessage;
  end;
  TMailAttemptReason = (marNone, marInvalidIntent, marCredentialUnavailable,
    marTransportException, marProfileUnavailable, marPayloadUnavailable, marInterrupted);
  TMailDeliveryDecision = record
    Outcome: TMailAttemptOutcome;
    Action: TMailNextAction;
    DelaySeconds: Integer;
    Reason: TMailAttemptReason;
    Report: TMailTransportReport;
  end;
  TEmailDeliveryService = class
  private
    FTransport: IEmailTransport;
    FCredentials: IMailCredentialReader;
  public
    constructor Create(const Transport: IEmailTransport;
      const Credentials: IMailCredentialReader);
    /// Attempts includes this claimed attempt. Caller persists result.
    function Attempt(const Profile: TMailProfile; const Intent: TMailDeliveryIntent;
      const Envelope: RawByteString; Attempts: Integer): TMailDeliveryDecision;
  end;
implementation
uses SysUtils, mormot.ext.email.validation;
constructor TEmailDeliveryService.Create(const Transport: IEmailTransport;
  const Credentials: IMailCredentialReader);
begin
  inherited Create;
  if (Transport=nil) or (Credentials=nil) then
    raise Exception.Create('Missing email service dependency');
  FTransport := Transport;
  FCredentials := Credentials;
end;
function TEmailDeliveryService.Attempt(const Profile: TMailProfile;
  const Intent: TMailDeliveryIntent; const Envelope: RawByteString;
  Attempts: Integer): TMailDeliveryDecision;
var V: TValidationResult; Password: RawByteString; Detailed: IEmailTransportReport;
begin
  Result := Default(TMailDeliveryDecision);
  Result.Outcome := moUnknown;
  Result.Action := mnIntervention;
  Result.Reason := marInvalidIntent;
  if (Attempts<1) or (Attempts>MAIL_MAX_ATTEMPTS) or
     (Profile.RevisionId<>Intent.ProfileRevision) then Exit;
  V := Profile.Validate;
  if not V.IsValid then Exit;
  V := Intent.Message.Validate;
  if not V.IsValid then Exit;
  if not ValidMailAddress(string(Intent.MessageId)) or
     (Intent.DateUtc<EncodeDate(1900,1,1)) or
     (Intent.DateUtc>=EncodeDate(9999,12,31)+1) then Exit;
  Password := '';
  Result.Reason := marCredentialUnavailable;
  try
    try
      case Profile.Auth of
        maNone: if Envelope<>'' then Exit;
        maPassword:
          begin
            if not FCredentials.TryRead(Profile,Envelope,Password) then Exit;
            if not ValidMailPassword(Password) then Exit;
          end;
      else Exit;
      end;
      Result.Reason := marNone;
      if Supports(FTransport,IEmailTransportReport,Detailed) then
      begin
        Result.Report := Detailed.DeliverReport(Profile,Intent.Message,Password,
          Intent.MessageId,Intent.DateUtc);
        Result.Outcome := Result.Report.Outcome;
      end
      else
        Result.Outcome := FTransport.Deliver(Profile,Intent.Message,Password,
          Intent.MessageId,Intent.DateUtc);
    except
      // An implementation failure is never proof that no remote acceptance
      // occurred. Do not retry automatically or expose exception text.
      on E: Exception do
      begin
        Result.Outcome := moUnknown;
        Result.Reason := marTransportException;
        Result.Report := Default(TMailTransportReport);
      end;
    end;
    Result.Report.Outcome := Result.Outcome;
    Result.Action := MailNextAction(Result.Outcome,Attempts,Result.DelaySeconds);
  finally
    Password := ''; // release reference; not a promise of physical zeroization
  end;
end;
end.
