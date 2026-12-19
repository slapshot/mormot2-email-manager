unit email.tests.oracle;

{$mode delphi}{$H+}

interface

uses
  SysUtils, Classes, mormot.core.base, mormot.core.os, mormot.core.test,
  mormot.db.raw.sqlite3;

type
  TEmailOracleTests = class(TSynTestCase)
  private
    procedure Stress(const Workers, Repetition: integer);
  published
    procedure ConsoleRenderer;
    procedure WorkerStress;
  end;

implementation

const
  WORKLOAD = 512;

function RequiredEnv(const Name: string): string;
begin
  result := GetEnvironmentVariable(Name);
  if result = '' then
    raise Exception.Create('Missing oracle configuration: ' + Name);
end;

function ReadFile(const Name: string): RawByteString;
var
  f: TFileStream;
begin
  f := TFileStream.Create(Name, fmOpenRead or fmShareDenyWrite);
  try
    if f.Size > 4 * 1024 * 1024 then
      raise Exception.Create('Oracle file size limit');
    SetLength(result, f.Size);
    if result <> '' then
      f.ReadBuffer(result[1], Length(result));
  finally
    f.Free;
  end;
end;

procedure WriteFile(const Name: string; const Content: RawByteString);
var
  f: TFileStream;
begin
  f := TFileStream.Create(Name, fmCreate);
  try
    if Content <> '' then
      f.WriteBuffer(Content[1], Length(Content));
  finally
    f.Free;
  end;
end;

function Execute(const Args: array of TRunArg; const Directory, Env: string;
  DeadlineMs: cardinal; out Output: RawByteString;
  const Input: RawByteString = ''; PipeInput: boolean = false): integer;
var
  p: TExternalProcess;
  options: TRunOptions;
begin
  p := TExternalProcess.Create;
  try
    options := RUN_PROCESS + [roEnvAddExisting, roCloseChildren];
    if PipeInput then
    begin
      options := options - [roStdinNull] + [roStdinPipe];
      p.StdinContent := Input;
    end;
    if not p.Start(Args, RawUtf8(Env), Directory, options) then
      raise Exception.Create('Oracle could not start child');
    result := p.WaitFor(DeadlineMs);
    if result = -1 then
    begin
      p.Kill;
      p.WaitFor(5000);
      raise Exception.Create('Oracle child deadline');
    end;
    Output := p.ReadAvailable;
  finally
    p.Free;
  end;
end;

procedure TEmailOracleTests.ConsoleRenderer;
const
  SAMPLES: array[0..8] of string = (
    '===== BUILD PASS =====',
    'Total assertions failed for all test suits: 0 / 42',
    '0 unfreed memory blocks',
    'Total assertions failed for all test suits: 1 / 42',
    '1 unfreed memory blocks',
    'unit.pas(1,2) Error: invalid',
    'unit.pas(1,2) Warning: example',
    '===== BUILD =====',
    'Compiling example.pas');
  COLORS: array[0..8] of string = (
    '32', '94', '94', '31', '31', '31', '33', '36', '90');
var
  i, code: integer;
  source, expected, actual: RawByteString;
  root, log, renderer, stage: string;
  lines: TStringList;
begin
  root := RequiredEnv('EMAIL_ORACLE_ROOT');
  stage := RequiredEnv('EMAIL_ORACLE_EVIDENCE');
  renderer := root + '/scripts/color-console.awk';
  source := '';
  expected := '';
  for i := Low(SAMPLES) to High(SAMPLES) do
  begin
    source := source + SAMPLES[i] + #10;
    expected := expected + #27'[' + COLORS[i] + 'm' + SAMPLES[i] + #27'[0m'#10;
  end;
  code := Execute(['awk', '-f', renderer], root, '', 10000, actual, source, true);
  Check(code = 0, 'renderer status');
  lines := TStringList.Create;
  try
    lines.Text := actual;
    Check(lines.Count = Length(SAMPLES), 'exact output line count');
    for i := Low(SAMPLES) to High(SAMPLES) do
      if i < lines.Count then
        Check(lines[i] = #27'[' + COLORS[i] + 'm' + SAMPLES[i] + #27'[0m',
          'renderer sample ' + IntToStr(i))
      else
        Check(false, 'missing renderer sample');
  finally
    lines.Free;
  end;
  Check(actual = expected, 'exact renderer bytes');
  log := stage + '/renderer-pipeline.log';
  code := Execute(['bash', '-o', 'pipefail', '-c',
    '(printf "%s\\n" "===== FIXTURE FAIL ====="; exit 7) | tee "$1" | awk -f "$2"',
    'renderer-test', log, renderer], root, '', 10000, actual);
  Check(code = 7, 'upstream exit propagated');
  Check(ReadFile(log) = '===== FIXTURE FAIL ====='#10, 'plain tee evidence');
  Check(actual = #27'[31m===== FIXTURE FAIL ====='#27'[0m'#10, 'red failure output');
  WriteFile(log, 'Renderer preserves upstream exit 7 and plain tee output.'#10);
end;

procedure TEmailOracleTests.Stress(const Workers, Repetition: integer);
var
  name, root, stage, heap, path, binary: string;
  output: RawByteString;
  value: RawUtf8;
  db: TSqlDataBase;
  n: Int64;
  code: integer;
begin
  root := RequiredEnv('EMAIL_ORACLE_FIXTURE');
  stage := RequiredEnv('EMAIL_ORACLE_EVIDENCE');
  binary := RequiredEnv('EMAIL_ORACLE_BINARY');
  name := Format('stress-w%d-r%d', [Workers, Repetition]);
  heap := stage + '/' + name + '-heap.log';
  path := root + '/' + name + '.sqlite3';
  if FileExists(heap) or FileExists(path) then
    raise Exception.Create('Stale oracle fixture');
  code := Execute([binary, 'stress', path, IntToStr(WORKLOAD),
    IntToStr(Workers), 'none', '0', ''], root, 'HEAPTRC=log=' + heap + #0#0,
    90000, output);
  Check(code = 0, name + ' child exit');
  Check(Pos('fixture-password', output) = 0, name + ' no password');
  Check(Pos('fixture-user', output) = 0, name + ' no login');
  if (Pos('fixture-password', output) <> 0) or (Pos('fixture-user', output) <> 0) then
    raise Exception.Create('Invalid oracle output');
  WriteFile(stage + '/' + name + '.log', output);
  Check(Pos('RUNTIME_RESULT mode=stress calls=512 workers=' +
    IntToStr(Workers) + ' elapsed_ms=', output) > 0, name + ' exact workload result');
  Check(FileExists(heap), name + ' heap exists');
  Check(Pos(#10'0 unfreed memory blocks', ReadFile(heap)) > 0, name + ' heap clean');
  // Do not open via the product store: read-only independent SQL observations.
  db := TSqlDataBase.Create(path, '', SQLITE_OPEN_READONLY);
  try
    db.Execute('PRAGMA integrity_check', value);
    Check(value = 'ok', name + ' integrity');
    db.Execute('SELECT count(*) FROM pragma_foreign_key_check', n);
    Check(n = 0, name + ' foreign keys');
    db.Execute('SELECT count(*) FROM MailOutbox', n);
    Check(n = WORKLOAD, name + ' exact outbox count');
    db.Execute('SELECT count(DISTINCT MessageId) FROM MailOutbox', n);
    Check(n = WORKLOAD, name + ' unique identities');
    db.Execute('SELECT count(*) FROM MailDeliveryAttempt', n);
    Check(n = WORKLOAD, name + ' exact journal count');
    db.Execute('SELECT count(*) FROM MailOutbox o JOIN MailDeliveryAttempt a ' +
      'ON o.JobId=a.JobId WHERE o.State=3 AND o.AttemptNo=1 AND o.DueUtc=0 ' +
      'AND a.AttemptNo=1 AND a.Outcome=1 AND a.Reason=0 AND a.ReplyCode=0 ' +
      'AND a.FinishedUtc>=a.StartedUtc', n);
    Check(n = WORKLOAD, name + ' accepted journal');
  finally
    db.Free;
  end;
end;

procedure TEmailOracleTests.WorkerStress;
const
  WORKERS: array[0..2] of integer = (1, 4, 8);
var
  i, repetition: integer;
begin
  for i := Low(WORKERS) to High(WORKERS) do
    for repetition := 1 to 2 do
      Stress(WORKERS[i], repetition);
end;

end.
