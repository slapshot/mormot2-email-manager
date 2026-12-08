{ Typed one-shot transport diagnostic contract; application admission is external. }
unit mormot.ext.email.smtp.diagnostics;
{$mode delphi}{$H+}
interface
uses mormot.ext.email.core;
type
  TMailDiagnosticStatus = (mdUnavailable,mdDenied,mdConflict,mdInvalid,mdBusy,
    mdVerified,mdAuthenticated,mdAccepted,mdNotAccepted,mdRejected,mdUncertain,mdUnknown,
    mdEndpointDenied,mdEndpointUnresolved,mdCredentialUnavailable,mdQueueConflict,mdQueueCapacity,mdQueueBusy,mdQueueUnavailable);
  TMailDiagnosticResult = record
    Status: TMailDiagnosticStatus;
    Phase, ReplyCode, Io: Integer;
  end;
  PMailDiagnosticResult = ^TMailDiagnosticResult;
  IMailDiagnosticTransport = interface
    ['{138F7F9C-D116-49E7-A27C-E69A9A16C8B3}']
    function Check(const Profile: TMailProfile; const Password: RawByteString): TMailDiagnosticResult;
    function SendTest(const Profile: TMailProfile; const Message: TMailMessage;
      const Password, MessageId: RawByteString; DateUtc: TDateTime): TMailDiagnosticResult;
  end;
implementation
end.
