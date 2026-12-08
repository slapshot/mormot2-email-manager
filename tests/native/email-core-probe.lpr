program EmailCoreProbe;
{$mode delphi}{$H+}
uses cthreads, mormot.ext.email.core, mormot.ext.email.validation,
  mormot.ext.email.identity, mormot.ext.email.delivery, mormot.ext.email.outbox;
var P: TMailProfile; V: TValidationResult; Delay: Integer;
begin
  P := Default(TMailProfile);
  P.RevisionId := NewMailId;
  P.Host := 'smtp.example.invalid';
  P.Port := 587;
  P.Tls := mtStartTls;
  P.Auth := maNone;
  P.FromAddress := 'sender@example.invalid';
  V := P.Validate;
  if not V.IsValid then ExitCode := 1
  else if MailNextAction(moUncertain,1,Delay)<>mnIntervention then ExitCode := 2
  else WriteLn('CORE_SMOKE_OK');
end.
