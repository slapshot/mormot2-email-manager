program EmailOracleTests;

{$mode delphi}{$H+}

uses
  cthreads, SysUtils, BaseUnix, mormot.core.test,
  mormot.db.raw.sqlite3.static, email.tests.oracle;

type
  TOracleSuite = class(TSynTestsLogged)
  published
    procedure Oracles;
  end;

procedure TOracleSuite.Oracles;
begin
  AddCase(TEmailOracleTests);
end;

var
  suite: TOracleSuite;
  ok: boolean;
begin
  fpUmask(&077);
  suite := TOracleSuite.Create('Email independent native oracles');
  try
    ok := suite.Run and (suite.AssertionsFailed = 0) and
      (suite.Assertions = 87) and (suite.FailedCount = 0);
    WriteLn('ORACLE_RESULT assertions=', suite.Assertions,
      ' failed=', suite.AssertionsFailed, ' cases_failed=', suite.FailedCount);
  finally
    suite.Free;
  end;
  if not ok then
    ExitCode := 1;
end.
