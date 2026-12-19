program EmailOracleTests;

{$mode delphi}{$H+}

uses
  cthreads, SysUtils, BaseUnix, mormot.core.os, mormot.core.test,
  mormot.db.raw.sqlite3.static, email.tests.oracle;

type
  TOracleSuite = class(TSynTestsLogged)
  published
    procedure Oracles;
  end;

procedure TOracleSuite.Oracles;
begin
  if GetEnvironmentVariable('EMAIL_ORACLE_MODE') <> 'consumer' then
    AddCase(TEmailOracleTests);
  AddCase(TEmailWireTests);
end;

var
  suite: TOracleSuite;
  ok: boolean;
  expected: integer;
begin
  fpUmask(&077);
  SigPipeIntercept;
  if GetEnvironmentVariable('EMAIL_ORACLE_MODE') = 'consumer' then
    expected := 37
  else
    expected := 237;
  suite := TOracleSuite.Create('Email independent native oracles');
  try
    ok := suite.Run and (suite.AssertionsFailed = 0) and
      (suite.Assertions = expected) and (suite.FailedCount = 0);
    WriteLn('ORACLE_RESULT assertions=', suite.Assertions,
      ' failed=', suite.AssertionsFailed, ' cases_failed=', suite.FailedCount);
  finally
    suite.Free;
  end;
  if not ok then
    ExitCode := 1;
end.
