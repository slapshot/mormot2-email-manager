{ Valori e regole del primo canale esterno. Nessun HTTP, SQL o socket. }
unit mormot.ext.email.core;

{$mode delphi}{$H+}
{$codepage utf8}

interface

uses mormot.ext.email.validation;

const
  MAIL_MAX_ATTEMPTS = 5;
  // Categorie dell'adapter, distinte dagli status I/O nativi (0–4).
  MAIL_IO_ENDPOINT_DENIED = 128;
  MAIL_IO_DNS_UNAVAILABLE = 129;
  MAIL_MAX_BODY_BYTES = 65536;
  // Un encoded-word RFC 2047 deve occupare al massimo 75 caratteri.
  // Il primo template usa un solo encoded-word, senza folding.
  MAIL_MAX_SUBJECT_BYTES = 45;
  MAIL_MAX_PASSWORD_BYTES = 1024;

type
  TMailTlsMode = (mtUnset, mtImplicit, mtStartTls);
  TMailAuthMode = (maNone, maPassword);

  /// DTO di configurazione senza credenziali recuperabili.
  /// RevisionId cambia con ogni configurazione salvata.
  TMailProfile = record
    RevisionId, Host, Login, FromAddress, FromName: string;
    Port: Integer;
    Tls: TMailTlsMode;
    Auth: TMailAuthMode;
    function Validate: TValidationResult;
  end;

  /// Un solo destinatario per consegna; Html deriva da template applicativi.
  TMailMessage = record
    Recipient: string;
    Subject, Html: RawByteString;
    function Validate: TValidationResult;
  end;

  /// Unknown/Uncertain non sono prove di mancata accettazione SMTP.
  TMailAttemptOutcome = (moUnknown, moAccepted, moRetryableNotAccepted,
    moRejected, moUncertain);
  TMailNextAction = (mnIntervention, mnSent, mnRetry, mnFailed);

  /// Dati diagnostici bounded; nessun testo del relay o segreto.
  TMailTransportReport = record
    Outcome: TMailAttemptOutcome;
    HasDiagnostics: Boolean;
    Phase, ReplyCode, Io: Integer;
  end;

  /// Application port: stable logical message ID and UTC date come from
  /// the intent, not from the transport. Password is borrowed for this call.
  IEmailTransport = interface
    ['{26A4EA4A-ED9B-4E31-91AF-B9D7E075833E}']
    function Deliver(const Profile: TMailProfile; const Message: TMailMessage;
      const Password, MessageId: RawByteString; DateUtc: TDateTime): TMailAttemptOutcome;
  end;

  /// Porta opzionale, non modifica il contratto dei consumer IEmailTransport.
  IEmailTransportReport = interface
    ['{B01A5F88-A4A1-4D05-B26C-813268F882B6}']
    function DeliverReport(const Profile: TMailProfile; const Message: TMailMessage;
      const Password, MessageId: RawByteString; DateUtc: TDateTime): TMailTransportReport;
  end;

function ValidMailAddress(const Value: string): Boolean;
function ValidMailPassword(const Value: RawByteString): Boolean;
function MailNextAction(Outcome: TMailAttemptOutcome; Attempts: Integer;
  out DelaySeconds: Integer): TMailNextAction;

implementation

uses SysUtils, mormot.core.unicode, mormot.ext.email.identity;

function AsciiAlphaNumeric(C: AnsiChar): Boolean;
begin
  Result := C in ['a'..'z','A'..'Z','0'..'9'];
end;

/// Profilo iniziale: hostname ASCII (anche relay interno), niente URL,
/// IPv6 letterale, trailing dot, whitespace o IDN non convertito in A-label.
function ValidHost(const Value: string): Boolean;
var I, LabelStart, N: Integer;
begin
  Result := False;
  N := Length(Value);
  if (N=0) or (N>253) then Exit;
  LabelStart := 1;
  for I := 1 to N do
    if Value[I]='.' then
    begin
      if (I=LabelStart) or (I-LabelStart>63) then Exit;
      if not AsciiAlphaNumeric(Value[LabelStart]) or
        not AsciiAlphaNumeric(Value[I-1]) then Exit;
      LabelStart := I+1;
    end
    else if not (AsciiAlphaNumeric(Value[I]) or (Value[I]='-')) then Exit;
  if (LabelStart>N) or (N-LabelStart+1>63) then Exit;
  Result := AsciiAlphaNumeric(Value[LabelStart]) and AsciiAlphaNumeric(Value[N]);
end;

function ValidMailAddress(const Value: string): Boolean;
var AtPos, I: Integer; Domain: string;
begin
  Result := False;
  if (Length(Value)>254) or (Length(Value)<3) then Exit;
  AtPos := Pos('@',Value);
  if (AtPos<2) or (AtPos>65) or (AtPos=Length(Value)) then Exit;
  if (Value[1]='.') or (Value[AtPos-1]='.') then Exit;
  for I := 1 to AtPos-1 do
  begin
    if not (AsciiAlphaNumeric(Value[I]) or
      (Value[I] in ['!','#','$','%','&',#39,'*','+','-','/','=','?','^','_','`','{','|','}','~','.'])) then Exit;
    if (I>1) and (Value[I]='.') then
      if Value[I-1]='.' then Exit;
  end;
  Domain := Copy(Value,AtPos+1,MaxInt);
  Result := ValidHost(Domain) and (Pos('.',Domain)>0);
end;

function CleanUtf8(const Value: RawByteString; MaxBytes: Integer): Boolean;
var I: Integer;
begin
  Result := False;
  if (Length(Value)=0) or (Length(Value)>MaxBytes) then Exit;
  for I := 1 to Length(Value) do
    if (Ord(Value[I])<32) or (Ord(Value[I])=127) then Exit;
  Result := IsValidUtf8(Value);
end;

function ValidMailPassword(const Value: RawByteString): Boolean;
begin
  // AUTH PLAIN usa NUL come separatore; nessuna normalizzazione del segreto.
  Result := (Length(Value)>0) and (Length(Value)<=MAIL_MAX_PASSWORD_BYTES) and
    (Pos(#0,Value)=0);
end;

function TMailProfile.Validate: TValidationResult;
begin
  Result := Default(TValidationResult);
  if not ValidMailId(RevisionId) then Result.Add('revision','invalid-id');
  if not ValidHost(Host) then Result.Add('host','invalid-host');
  if (Port<1) or (Port>65535) then Result.Add('port','invalid-port');
  if not (Tls in [mtImplicit,mtStartTls]) then Result.Add('tls','tls-required');
  if not ValidMailAddress(FromAddress) then Result.Add('from','invalid-address');
  if (FromName<>'') and not CleanUtf8(RawByteString(FromName),45) then
    Result.Add('fromName','invalid-from-name');
  case Auth of
    maNone: if Login<>'' then Result.Add('login','unexpected-login');
    maPassword: if not CleanUtf8(RawByteString(Login),256) then
      Result.Add('login','invalid-login');
  else Result.Add('auth','invalid-auth');
  end;
end;

function TMailMessage.Validate: TValidationResult;
begin
  Result := Default(TValidationResult);
  if not ValidMailAddress(Recipient) then Result.Add('recipient','invalid-address');
  if not CleanUtf8(Subject,MAIL_MAX_SUBJECT_BYTES) then Result.Add('subject','invalid-subject');
  if (Length(Html)=0) or (Length(Html)>MAIL_MAX_BODY_BYTES) or
    (Pos(#0,Html)<>0) or not IsValidUtf8(Html) then Result.Add('html','invalid-body');
end;

function MailNextAction(Outcome: TMailAttemptOutcome; Attempts: Integer;
  out DelaySeconds: Integer): TMailNextAction;
const Delay: array[1..MAIL_MAX_ATTEMPTS-1] of Integer = (60,300,900,3600);
begin
  DelaySeconds := 0;
  if (Attempts<1) or (Attempts>MAIL_MAX_ATTEMPTS) then Exit(mnIntervention);
  case Outcome of
    moAccepted: Result := mnSent;
    moRejected: Result := mnFailed;
    moRetryableNotAccepted:
      if Attempts=MAIL_MAX_ATTEMPTS then Result := mnFailed
      else
      begin
        DelaySeconds := Delay[Attempts];
        Result := mnRetry;
      end;
  else Result := mnIntervention;
  end;
end;

end.
