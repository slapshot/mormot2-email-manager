{ No real relay access. Exercise adapter boundary with a denying policy. }
unit email.tests.smtp;
{$mode delphi}{$H+}
interface
uses mormot.core.test;
type
  TMailSmtpTests = class(TSynTestCase)
  published
    procedure EndpointClassification;
  end;
implementation
uses SysUtils, mormot.ext.email.core, mormot.ext.email.identity,
  mormot.ext.email.smtp, mormot.ext.email.smtp.endpoint, mormot.ext.email.smtp.diagnostics;
type
  TPolicy = class(TInterfacedObject,ISmtpEndpointPolicy)
  public
    Decision: TSmtpEndpointDecision;
    Calls: Integer;
    function Authorize(const Profile: TMailProfile; Deadline: QWord;
      out Endpoint: TMailEndpoint): TSmtpEndpointDecision;
  end;
function TPolicy.Authorize(const Profile: TMailProfile; Deadline: QWord;
  out Endpoint: TMailEndpoint): TSmtpEndpointDecision;
begin
  Inc(Calls); Endpoint := Default(TMailEndpoint); Result := Decision;
end;
procedure TMailSmtpTests.EndpointClassification;
var F: TPolicy; Policy: ISmtpEndpointPolicy; T: IEmailTransportReport;
    D: IMailDiagnosticTransport; P: TMailProfile; M: TMailMessage;
    R: TMailTransportReport;
begin
  F := TPolicy.Create; Policy := F;
  T := TNativeEmailTransport.Create(Policy,'',1000);
  Check(Supports(T,IMailDiagnosticTransport,D));
  P := Default(TMailProfile); P.RevisionId := NewMailId; P.Host := 'smtp.example.invalid';
  P.Port := 587; P.Tls := mtStartTls; P.Auth := maNone; P.FromAddress := 'sender@example.invalid';
  M := Default(TMailMessage); M.Recipient := 'receiver@example.invalid';
  M.Subject := 'Test'; M.Html := '<p>Test</p>';
  F.Decision := sedDenied;
  R := T.DeliverReport(P,M,'','test@example.invalid',EncodeDate(2026,12,8));
  Check(R.Outcome=moRejected); CheckEqual(R.Io,MAIL_IO_ENDPOINT_DENIED);
  F.Decision := sedUnresolved;
  R := T.DeliverReport(P,M,'','test@example.invalid',EncodeDate(2026,12,8));
  Check(R.Outcome=moRetryableNotAccepted); CheckEqual(R.Io,MAIL_IO_DNS_UNAVAILABLE);
  CheckEqual(F.Calls,2);
  M.Subject := 'bad'#13#10'header';
  R := T.DeliverReport(P,M,'','test@example.invalid',EncodeDate(2026,12,8));
  Check(R.Outcome=moRejected); CheckEqual(F.Calls,2);
  Check(not PublicSmtpIPv4('127.0.0.1'));
  Check(not PublicSmtpIPv4('192.168.1.1'));
  Check(not PublicSmtpIPv4('203.0.113.1'));
end;
end.
