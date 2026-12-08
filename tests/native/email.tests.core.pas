{ Native validation and retry policy regressions. }
unit email.tests.core;
{$mode delphi}{$H+}{$codepage utf8}
interface
uses mormot.core.test;
type
  TMailTests = class(TSynTestCase)
  published
    procedure ProfileValidation;
    procedure RetryPolicy;
  end;
implementation
uses SysUtils, mormot.ext.email.core, mormot.ext.email.validation, mormot.ext.email.identity;
function FixtureProfile: TMailProfile;
begin
  Result := Default(TMailProfile);
  Result.RevisionId := NewMailId;
  Result.Host := 'smtp.example.invalid';
  Result.Port := 587;
  Result.FromAddress := 'sender@example.invalid';
  Result.Tls := mtStartTls;
  Result.Auth := maPassword;
  Result.Login := 'fixture';
end;


procedure TMailTests.ProfileValidation;
var P: TMailProfile; V: TValidationResult;
begin
  P := FixtureProfile;
  V := P.Validate;
  Check(V.IsValid);
  P.Tls := mtUnset;
  P.Port := 0;
  P.Host := 'smtp.example.invalid'#13#10'bad';
  P.FromAddress := 'one@example.invalid,two@example.invalid';
  P.Login := 'fixture'#0'bad';
  V := P.Validate;
  CheckEqual(V.Count,5);
  Check(V.FirstCode('tls')='tls-required');
  Check(V.FirstCode('port')='invalid-port');
  Check(V.FirstCode('host')='invalid-host');
  Check(V.FirstCode('from')='invalid-address');
  Check(V.FirstCode('login')='invalid-login');
  P := FixtureProfile;
  P.Auth := maNone;
  V := P.Validate;
  Check(V.FirstCode('login')='unexpected-login');
  P.Login := '';
  P.Tls := mtImplicit;
  P.Port := 465;
  V := P.Validate;
  Check(V.IsValid);
  Check(ValidMailAddress('first.last+tag@example.invalid'));
  Check(not ValidMailAddress('Name <one@example.invalid>'));
  Check(not ValidMailAddress('a..b@example.invalid'));
  Check(not ValidMailAddress('a.@example.invalid'));
  Check(not ValidMailAddress('a@-example.invalid'));
  Check(not ValidMailAddress('a@example..invalid'));
  Check(not ValidMailAddress('a@example.invalid.'));
  Check(not ValidMailAddress('a@example.invalid'#13#10'Bcc: other@example.invalid'));
  Check(not ValidMailAddress('a@b@c.invalid'));
  Check(not ValidMailAddress('a@'+StringOfChar('x',64)+'.invalid'));
  Check(not ValidMailAddress(StringOfChar('a',65)+'@example.invalid'));
  Check(ValidMailPassword('  fixture  '));
  Check(not ValidMailPassword(''));
  Check(not ValidMailPassword('a'#0'b'));
end;

procedure TMailTests.RetryPolicy;
const Expected: array[1..4] of Integer = (60,300,900,3600);
var I, Seconds: Integer;
begin
  for I := 1 to 4 do
  begin
    Check(MailNextAction(moRetryableNotAccepted,I,Seconds)=mnRetry);
    CheckEqual(Seconds,Expected[I]);
  end;
  Check(MailNextAction(moRetryableNotAccepted,5,Seconds)=mnFailed);
  CheckEqual(Seconds,0);
  Check(MailNextAction(moAccepted,1,Seconds)=mnSent);
  Check(MailNextAction(moRejected,1,Seconds)=mnFailed);
  Check(MailNextAction(moUnknown,1,Seconds)=mnIntervention);
  Check(MailNextAction(moUncertain,1,Seconds)=mnIntervention);
  CheckEqual(Seconds,0);
  Check(MailNextAction(moAccepted,0,Seconds)=mnIntervention);
  Check(MailNextAction(moRetryableNotAccepted,6,Seconds)=mnIntervention);
end;
end.
