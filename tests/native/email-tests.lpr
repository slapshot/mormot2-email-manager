program EmailNativeTests;
{$mode delphi}{$H+}
uses cthreads, SysUtils, BaseUnix, mormot.core.base, mormot.core.test,
  mormot.db.raw.sqlite3, mormot.db.raw.sqlite3.static,
  email.tests.core, email.tests.outbox, email.tests.delivery, email.tests.worker, email.tests.smtp;
type
  TEmailSuite = class(TSynTestsLogged)
  published
    procedure Email;
  end;
procedure TEmailSuite.Email;
begin
  AddCase(TMailTests);
  AddCase(TMailOutboxTests);
  AddCase(TMailDeliveryTests);
  AddCase(TMailWorkerTests);
  AddCase(TMailSmtpTests);
end;
procedure PrintRuntime(const Sql: RawUtf8);
var Db: TSqlDataBase; V: RawUtf8;
begin
  Db := TSqlDataBase.Create(':memory:');
  try Db.Execute(Sql,V); WriteLn(V);
  finally Db.Free; end;
end;
begin
  fpUmask(&077);
  if (ParamCount=1) and (ParamStr(1)='--sqlite-version') then
    PrintRuntime('SELECT sqlite_version()')
  else if (ParamCount=1) and (ParamStr(1)='--sqlite-source-id') then
    PrintRuntime('SELECT sqlite_source_id()')
  else TEmailSuite.RunAsConsole('Email Manager native tests');
end.
