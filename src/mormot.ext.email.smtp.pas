{ Native SMTP adapter. No GUI, database, secret storage, retry or worker.
  Egress policy is injected by the composition root, never by the browser. }
unit mormot.ext.email.smtp;
{$mode delphi}{$H+}
interface
uses mormot.ext.email.core, mormot.ext.email.smtp.diagnostics, mormot.ext.email.smtp.endpoint, mormot.ext.smtp.client;
type
  TNativeEmailTransport = class(TInterfacedObject,IEmailTransport,IEmailTransportReport,IMailDiagnosticTransport)
  private
    FPolicy: ISmtpEndpointPolicy;
    FCaFile: RawByteString;
    FBudgetMs: Integer;
    procedure Initialize(const Policy: ISmtpEndpointPolicy; const CaFile: RawByteString;
      BudgetMs: Integer);
    function Authorize(const Profile: TMailProfile; var O: TSmtpOptions;
      out Endpoint: TMailEndpoint): TSmtpEndpointDecision;
    function Options(const Profile: TMailProfile; const Password: RawByteString;
      out O: TSmtpOptions): Boolean;
  public
    constructor Create(const ApprovedHost, ApprovedIp, EhloName, CaFile: RawByteString;
      ApprovedPort: Word; BudgetMs: Integer); overload;
    constructor Create(const Policy: ISmtpEndpointPolicy; const CaFile: RawByteString;
      BudgetMs: Integer); overload;
    function Deliver(const Profile: TMailProfile; const Message: TMailMessage;
      const Password, MessageId: RawByteString; DateUtc: TDateTime): TMailAttemptOutcome;
    function DeliverReport(const Profile: TMailProfile; const Message: TMailMessage;
      const Password, MessageId: RawByteString; DateUtc: TDateTime): TMailTransportReport;
    function Check(const Profile: TMailProfile; const Password: RawByteString): TMailDiagnosticResult;
    function SendTest(const Profile: TMailProfile; const Message: TMailMessage;
      const Password, MessageId: RawByteString; DateUtc: TDateTime): TMailDiagnosticResult;
  end;
implementation
uses SysUtils, mormot.ext.email.validation, mormot.ext.smtp.endpoint, mormot.ext.smtp.channel,
  mormot.ext.smtp.channel.mormot, mormot.ext.smtp.dns, mormot.ext.smtp.mime, mormot.ext.smtp.session;
constructor TNativeEmailTransport.Create(const ApprovedHost, ApprovedIp, EhloName,
  CaFile: RawByteString; ApprovedPort: Word; BudgetMs: Integer);
begin
  inherited Create;
  Initialize(TFixedSmtpEndpointPolicy.Create(ApprovedHost,ApprovedIp,EhloName,ApprovedPort),
    CaFile,BudgetMs);
end;

constructor TNativeEmailTransport.Create(const Policy: ISmtpEndpointPolicy;
  const CaFile: RawByteString; BudgetMs: Integer);
begin
  inherited Create;
  Initialize(Policy,CaFile,BudgetMs);
end;

procedure TNativeEmailTransport.Initialize(const Policy: ISmtpEndpointPolicy;
  const CaFile: RawByteString; BudgetMs: Integer);
begin
  if (Policy=nil) or (BudgetMs<1) or (BudgetMs>600000) or
     ((CaFile<>'') and not FileExists(string(CaFile))) then
    raise Exception.Create('Invalid SMTP transport configuration');
  FPolicy := Policy; FCaFile := CaFile; FBudgetMs := BudgetMs;
end;

function TNativeEmailTransport.Authorize(const Profile: TMailProfile;
  var O: TSmtpOptions; out Endpoint: TMailEndpoint): TSmtpEndpointDecision;
var Resolved: RawByteString;
begin
  Result := FPolicy.Authorize(Profile,O.Deadline,Endpoint);
  if Result<>sedAllowed then Exit;
  if Endpoint.Pinned then
  begin
    {$ifdef EMAIL_SMTP_RUNTIME_FIXTURE}
    // Normalmente la fixture usa il pin loopback. Il resolver fittizio,
    // se richiesto, esercita la stessa implementazione su socket locali.
    if GetEnvironmentVariable('EMAIL_SMTP_FIXTURE_DNS_PORT')<>'' then
    {$endif}
    begin
      Resolved := ResolveSmtpIPv4(O.Host,O.Deadline);
      if Resolved='' then Exit(sedUnresolved);
      if Resolved<>Endpoint.Ip then Exit(sedDenied);
    end;
  end;
  O.EhloName := Endpoint.Ehlo;
end;
function TNativeEmailTransport.Options(const Profile: TMailProfile;
  const Password: RawByteString; out O: TSmtpOptions): Boolean;
var V: TValidationResult;
begin
  Result := False; O := Default(TSmtpOptions);
  V := Profile.Validate;
  if not V.IsValid then Exit;
  O.Host := RawByteString(Profile.Host); O.Port := Profile.Port; O.CaFile := FCaFile;
  O.BudgetMs := FBudgetMs;
  O.Deadline := GetTickCount64+QWord(FBudgetMs);
  case Profile.Tls of
    mtImplicit: O.TlsMode := tlsImplicit;
    mtStartTls: O.TlsMode := tlsStartRequired;
  else Exit;
  end;
  case Profile.Auth of
    maNone: begin if Password<>'' then Exit; O.Auth := authNone; end;
    maPassword:
      begin
        if not ValidMailPassword(Password) then Exit;
        O.Auth := authAuto;
        O.UserName := RawByteString(Profile.Login);
        O.Password := Password;
      end;
  else Exit;
  end;
  Result := True;
end;
function TNativeEmailTransport.Check(const Profile: TMailProfile;
  const Password: RawByteString): TMailDiagnosticResult;
var O: TSmtpOptions; Channel: ISmtpChannel; C: TSmtpClient; P: TSmtpProbeResult;
    Endpoint: TMailEndpoint; Admission: TSmtpEndpointDecision;
begin
  Result := Default(TMailDiagnosticResult);
  Result.Status := mdRejected;
  if not Options(Profile,Password,O) then Exit;
  Admission := Authorize(Profile,O,Endpoint);
  if Admission<>sedAllowed then
  begin
    if Admission=sedUnresolved then Result.Status := mdEndpointUnresolved
    else Result.Status := mdEndpointDenied;
    Exit;
  end;
  Channel := TMormotSmtpChannel.CreateAuthorized(True,Endpoint.Ip,SmtpLoopbackFixture(O.Host,Endpoint.Ip));
  C := TSmtpClient.Create(Channel);
  try
    if O.Auth=authNone then P := C.Probe(O)
    else P := C.CheckAuthentication(O);
    Result.Phase := Ord(P.Phase); Result.ReplyCode := P.ReplyCode; Result.Io := Ord(P.Io);
    if P.Authenticated then Result.Status := mdAuthenticated
    else if P.Verified and (O.Auth=authNone) then Result.Status := mdVerified
    else if (P.ReplyCode>=500) and (P.ReplyCode<=599) then Result.Status := mdRejected
    else Result.Status := mdNotAccepted;
  finally C.Free; Channel := nil; end;
end;
function TNativeEmailTransport.SendTest(const Profile: TMailProfile;
  const Message: TMailMessage; const Password, MessageId: RawByteString;
  DateUtc: TDateTime): TMailDiagnosticResult;
var O: TSmtpOptions; M: TSmtpMessage; C: TSmtpClient; A: TSmtpAttempt;
    Channel: ISmtpChannel; V: TValidationResult;
    Endpoint: TMailEndpoint; Admission: TSmtpEndpointDecision;
begin
  Result := Default(TMailDiagnosticResult);
  Result.Status := mdRejected;
  V := Message.Validate;
  if not V.IsValid or not Options(Profile,Password,O) then Exit;
  M := Default(TSmtpMessage);
  M.Sender := RawByteString(Profile.FromAddress);
  M.SenderName := RawByteString(Profile.FromName);
  M.Recipient := RawByteString(Message.Recipient);
  M.MessageId := MessageId; M.DateUtc := DateUtc;
  M.Subject := Message.Subject; M.Html := Message.Html;
  Admission := Authorize(Profile,O,Endpoint);
  if Admission<>sedAllowed then
  begin
    if Admission=sedUnresolved then Result.Status := mdEndpointUnresolved
    else Result.Status := mdEndpointDenied;
    Exit;
  end;
  Channel := TMormotSmtpChannel.CreateAuthorized(True,Endpoint.Ip,SmtpLoopbackFixture(O.Host,Endpoint.Ip));
  C := TSmtpClient.Create(Channel);
  try
    A := C.Send(O,M);
    Result.Phase := Ord(A.Phase); Result.ReplyCode := A.ReplyCode; Result.Io := Ord(A.Io);
    case A.Outcome of
      soAccepted: Result.Status := mdAccepted;
      soRetryableNotAccepted: Result.Status := mdNotAccepted;
      soRejected: Result.Status := mdRejected;
      soUncertain: Result.Status := mdUncertain;
    else Result.Status := mdUnknown;
    end;
  finally C.Free; Channel := nil; end;
end;
function TNativeEmailTransport.Deliver(const Profile: TMailProfile;
  const Message: TMailMessage; const Password, MessageId: RawByteString;
  DateUtc: TDateTime): TMailAttemptOutcome;
var R: TMailTransportReport;
begin
  R := DeliverReport(Profile,Message,Password,MessageId,DateUtc);
  Result := R.Outcome;
end;

function TNativeEmailTransport.DeliverReport(const Profile: TMailProfile;
  const Message: TMailMessage; const Password, MessageId: RawByteString;
  DateUtc: TDateTime): TMailTransportReport;
var D: TMailDiagnosticResult;
begin
  Result := Default(TMailTransportReport);
  D := SendTest(Profile,Message,Password,MessageId,DateUtc);
  Result.HasDiagnostics := True;
  Result.Phase := D.Phase;
  Result.ReplyCode := D.ReplyCode;
  Result.Io := D.Io;
  case D.Status of
    mdEndpointDenied: Result.Io := MAIL_IO_ENDPOINT_DENIED;
    mdEndpointUnresolved: Result.Io := MAIL_IO_DNS_UNAVAILABLE;
  end;
  case D.Status of
    mdAccepted: Result.Outcome := moAccepted;
    mdNotAccepted,mdEndpointUnresolved: Result.Outcome := moRetryableNotAccepted;
    mdRejected,mdEndpointDenied: Result.Outcome := moRejected;
    mdUncertain: Result.Outcome := moUncertain;
  else Result.Outcome := moUnknown;
  end;
end;
end.
