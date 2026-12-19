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

  TEmailWireTests = class(TSynTestCase)
  private
    procedure Wire(const Mode, Scenario, TlsDir: string; Consumer: boolean);
    procedure Campaign(Consumer: boolean);
  published
    procedure MimeNegative;
    procedure RuntimeWire;
  end;

implementation

uses
  BaseUnix, email.oracle.peer;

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

function FixtureEnvironment(const HeapPath: string): RawUtf8;
var
  i: integer;
  entry: string;
begin
  // At the pinned POSIX RunBuildEnv, roEnvAddExisting prepends the
  // runner environment without replacing duplicate keys. Supply exactly
  // one HEAPTRC while preserving PATH and the dynamic library search path.
  result := RawUtf8('HEAPTRC=log=' + HeapPath) + #0;
  for i := 1 to GetEnvironmentVariableCount do
  begin
    entry := GetEnvironmentString(i);
    if (entry <> '') and (Copy(entry, 1, 8) <> 'HEAPTRC=') and
       (Pos(#10, entry) = 0) then
      result := result + RawUtf8(entry) + #0;
  end;
  result := result + #0;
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
    options := RUN_PROCESS + [roCloseChildren];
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

function CleanHeap(const Path: string): boolean; forward;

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
    IntToStr(Workers), 'none', '0', ''], root, FixtureEnvironment(heap),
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
  if FileExists(heap) then
    Check(CleanHeap(heap), name + ' heap clean');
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


procedure MakeTls(const Directory: string);
var
  output: RawByteString;
begin
  RequireOracle(CreateDir(Directory), 'fresh TLS directory required');
  RequireOracle(Execute(['openssl','req','-x509','-newkey','rsa:2048',
    '-nodes','-days','2','-subj','/CN=fixture CA','-keyout','ca.key',
    '-out','ca.pem','-addext','basicConstraints=critical,CA:TRUE'],
    Directory,'',20000,output)=0, 'create fixture CA');
  RequireOracle(Execute(['openssl','req','-newkey','rsa:2048','-nodes',
    '-subj','/CN=localhost','-keyout','server.key','-out','server.csr'],
    Directory,'',20000,output)=0, 'create fixture request');
  WriteFile(Directory+'/server.ext','basicConstraints=critical,CA:FALSE'#10+
    'extendedKeyUsage=serverAuth'#10'subjectAltName=DNS:localhost'#10);
  RequireOracle(Execute(['openssl','x509','-req','-in','server.csr',
    '-CA','ca.pem','-CAkey','ca.key','-CAcreateserial','-days','2',
    '-extfile','server.ext','-out','server.pem'], Directory,'',20000,output)=0,
    'sign fixture certificate');
end;

function CleanHeap(const Path: string): boolean;
var
  lines: TStringList;
  i, matches: integer;
  row: string;
begin
  lines := TStringList.Create;
  try
    lines.Text := ReadFile(Path);
    matches := 0;
    for i := 0 to lines.Count-1 do
    begin
      row := Trim(lines[i]);
      if Pos(' unfreed memory blocks', row) > 0 then
      begin
        if Pos('0 unfreed memory blocks', row) <> 1 then
          exit(false);
        Inc(matches);
      end;
    end;
    result := matches = 1;
  finally
    lines.Free;
  end;
end;

procedure SafeLog(const Path: string; const Content: RawByteString);
begin
  RequireOracle((Pos('fixture-password', Content)=0) and
    (Pos('fixture-user', Content)=0), 'credential-shaped child output');
  WriteFile(Path, Content);
end;

function NormalizeHtml(const Value: RawByteString): string;
begin
  result := Trim(StringReplace(Value, #13#10, #10, [rfReplaceAll]));
end;

procedure TEmailWireTests.Wire(const Mode, Scenario, TlsDir: string;
  Consumer: boolean);
var
  name, root, stage, heap, path, binary, runMode, env: string;
  wireData, output, mid, subject, body, payloadHex, recoveryOutput: RawByteString;
  actualId, value: RawUtf8;
  peer: TOraclePeer;
  child: TExternalProcess;
  db: TSqlDataBase;
  code, state, outcome, reply: integer;
  n: Int64;
  deadline: QWord;
  predicate: RawUtf8;
  i: integer;
  payload: RawByteString;
begin
  root := RequiredEnv('EMAIL_ORACLE_FIXTURE');
  stage := RequiredEnv('EMAIL_ORACLE_EVIDENCE');
  binary := RequiredEnv('EMAIL_ORACLE_BINARY');
  name := Mode+'-'+Scenario;
  path := root+'/'+name+'.sqlite3';
  heap := stage+'/'+name+'-heap.log';
  RequireOracle(not FileExists(path) and not FileExists(heap), 'stale wire fixture');
  peer := TOraclePeer.Create(TlsDir+'/server.pem', TlsDir+'/server.key');
  try
    child := TExternalProcess.Create;
    try
      env := FixtureEnvironment(heap);
      runMode := 'wire';
      if Scenario = 'crash' then
      begin
        runMode := 'crash';
        env := FixtureEnvironment('/dev/null');
      end;
      if Consumer then
        RequireOracle(child.Start([binary,path,Mode,IntToStr(peer.Port),
          TlsDir+'/ca.pem',RequiredEnv('EMAIL_ORACLE_TEMPLATES')],env,root,
          RUN_PROCESS+[roCloseChildren]), 'start consumer')
      else
        RequireOracle(child.Start([binary,runMode,path,'1','1',Mode,
          IntToStr(peer.Port),TlsDir+'/ca.pem'],env,root,
          RUN_PROCESS+[roCloseChildren]), 'start runtime');
      wireData := peer.Exchange(Mode,Scenario);
      output := '';
      if Scenario = 'crash' then
      begin
        deadline := GetTickCount64+15000;
        repeat
          output := output+child.ReadAvailable;
          if Pos('CRASH_BOUNDARY accepted=250'#10, output)>0 then
            break;
          RequireOracle(child.Running and (GetTickCount64<deadline),
            'crash boundary not observed');
          Sleep(5);
        until false;
        Check(child.Running, name+' alive at acceptance boundary');
        child.Kill;
        code := child.WaitFor(5000);
        output := output+child.ReadAvailable;
        Check(code=-SIGKILL, name+' actual SIGKILL');
      end
      else
      begin
        code := child.WaitFor(90000);
        RequireOracle(code<>-1, 'wire child timeout');
        output := child.ReadAvailable;
        Check(code=0, name+' child exit');
        if Consumer then
          Check(Pos('CONSUMER_RESULT accepted=1',output)>0, name+' result')
        else
          Check(Pos('RUNTIME_RESULT mode=wire calls=1 workers=1 elapsed_ms=',
            output)>0, name+' result');
      end;
      SafeLog(stage+'/'+name+'.log',output);
    finally
      child.Free;
    end;
  finally
    peer.Free;
  end;
  ParseHtmlMessage(wireData,mid,subject,body);
  db := TSqlDataBase.Create(path,'',SQLITE_OPEN_READONLY);
  try
    db.Execute('PRAGMA integrity_check',value);
    Check(value='ok',name+' integrity');
    db.Execute('SELECT count(*) FROM pragma_foreign_key_check',n);
    Check(n=0,name+' foreign keys');
    db.Execute('SELECT count(*) FROM MailOutbox',n);
    Check(n=1,name+' exact outbox count');
    db.Execute('SELECT count(*) FROM MailDeliveryAttempt',n);
    Check(n=1,name+' exact journal count');
    db.Execute('SELECT MessageId FROM MailOutbox',actualId);
    Check((mid=actualId) and (mid<>''),name+' wire/persisted identity');
    if Consumer then
    begin
      Check(subject='Consumer snapshot',name+' subject');
      if Mode='implicit' then
        Check(Pos('Brand A',body)>0,name+' branding')
      else
      begin
        Check(Pos('Brand B',body)>0,name+' branding');
        Check((Pos('&lt;sample&gt;',body)>0) and (Pos('&amp;',body)>0) and
          (Pos('<sample>',body)=0),name+' HTML escaping');
      end;
      db.Execute('SELECT hex(Payload) FROM MailOutbox',value);
      payloadHex := value;
      RequireOracle((Length(payloadHex) mod 2=0) and (payloadHex<>''),'payload hex');
      payload := '';
      for i := 1 to Length(payloadHex) div 2 do
        payload := payload+AnsiChar(StrToInt('$'+Copy(payloadHex,i*2-1,2)));
      i := Pos(#0,payload);
      RequireOracle(i>0,'payload separator');
      Check(Copy(payload,1,i-1)='Consumer snapshot',name+' persisted subject');
      Check(NormalizeHtml(Copy(payload,i+1,MaxInt))=NormalizeHtml(body),
        name+' persisted rendered body');
    end
    else
    begin
      Check(subject='Snapshot fixture',name+' subject');
      Check(Trim(body)='<p>Immutable content</p>',name+' HTML snapshot');
    end;
    predicate := ' FROM MailOutbox o JOIN MailDeliveryAttempt a ON o.JobId=a.JobId '+
      'WHERE o.AttemptNo=1 AND a.AttemptNo=1 AND ';
    if Scenario='crash' then
    begin
      db.Execute('SELECT count(*)'+predicate+
        'o.State=1 AND a.Outcome IS NULL AND a.FinishedUtc IS NULL',n);
      Check(n=1,name+' durable in-flight');
    end
    else
    begin
      state:=3; outcome:=1; reply:=250;
      if Scenario='rejected' then
      begin state:=4; outcome:=3; reply:=550; end
      else if Scenario='retry' then
      begin state:=2; outcome:=2; reply:=451; end
      else if Scenario='uncertain' then
      begin state:=5; outcome:=4; reply:=0; end;
      db.Execute('SELECT count(*)'+predicate+RawUtf8(Format(
        'o.State=%d AND a.Outcome=%d AND a.ReplyCode=%d AND a.Reason=0 '+
        'AND a.FinishedUtc>=a.StartedUtc',[state,outcome,reply])),n);
      Check(n=1,name+' durable outcome');
      if Scenario='retry' then
        db.Execute('SELECT count(*)'+predicate+'o.DueUtc=a.FinishedUtc+60',n)
      else
        db.Execute('SELECT count(*)'+predicate+'o.DueUtc=0',n);
      Check(n=1,name+' exact retry deadline');
      Check(FileExists(heap),name+' heap exists');
      if FileExists(heap) then
        Check(CleanHeap(heap),name+' heap clean');
    end;
  finally
    db.Free;
  end;
  if Scenario='crash' then
  begin
    heap := stage+'/'+name+'-recover-heap.log';
    RequireOracle(not FileExists(heap),'stale recovery heap');
    code := Execute([binary,'recover',path,'1','1','none','0',''],root,
      FixtureEnvironment(heap),90000,recoveryOutput);
    SafeLog(stage+'/'+name+'-recover.log',recoveryOutput);
    Check(code=0,name+' recover exit');
    Check(Pos('RUNTIME_RESULT mode=recover calls=0 workers=1 elapsed_ms=',
      recoveryOutput)>0,name+' recover no redelivery');
    Check(FileExists(heap),name+' recovery heap exists');
    if FileExists(heap) then
      Check(CleanHeap(heap),name+' recovery heap clean');
    db := TSqlDataBase.Create(path,'',SQLITE_OPEN_READONLY);
    try
      db.Execute('PRAGMA integrity_check',value);
      Check(value='ok',name+' recovery integrity');
      db.Execute('SELECT count(*) FROM pragma_foreign_key_check',n);
      Check(n=0,name+' recovery foreign keys');
      db.Execute('SELECT MessageId FROM MailOutbox',actualId);
      Check(actualId=mid,name+' recovery stable identity');
      db.Execute('SELECT count(*) FROM MailOutbox',n);
      Check(n=1,name+' recovery outbox count');
      db.Execute('SELECT count(*) FROM MailDeliveryAttempt',n);
      Check(n=1,name+' recovery journal count');
      db.Execute('SELECT count(*)'+predicate+
        'o.State=5 AND o.DueUtc=0 AND a.Outcome=4 AND a.Reason=6 '+
        'AND a.ReplyCode=0 AND a.FinishedUtc>=a.StartedUtc',n);
      Check(n=1,name+' uncertain requires intervention');
    finally
      db.Free;
    end;
  end;
end;

procedure TEmailWireTests.Campaign(Consumer: boolean);
const
  MODES: array[0..1] of string = ('implicit','starttls');
  SCENARIOS: array[0..4] of string = ('accepted','rejected','retry','uncertain','crash');
var
  tlsDir: string;
  i,j: integer;
begin
  tlsDir := RequiredEnv('EMAIL_ORACLE_FIXTURE')+'/tls';
  MakeTls(tlsDir);
  for i := Low(MODES) to High(MODES) do
    if Consumer then
      Wire(MODES[i],'accepted',tlsDir,true)
    else
      for j := Low(SCENARIOS) to High(SCENARIOS) do
        Wire(MODES[i],SCENARIOS[j],tlsDir,false);
end;


procedure TEmailWireTests.MimeNegative;
const
  GOOD_WIRE = 'Message-ID: <native@fixture.invalid>'#13#10+
    'Subject:'#13#10' =?UTF-8?B?U25hcHNob3QgZml4dHVyZQ==?='#13#10+
    'MIME-Version: 1.0'#13#10+
    'Content-Type: text/html; charset=UTF-8'#13#10+
    'Content-Transfer-Encoding: base64'#13#10#13#10+
    'PHA+SW1tdXRhYmxlIGNvbnRlbnQ8L3A+'#13#10;
var
  mid, subject, body: RawByteString;
  function Rejects(const Wire: RawByteString): boolean;
  begin
    result := false;
    try
      ParseHtmlMessage(Wire,mid,subject,body);
    except
      on E: EOracleError do
        result := true;
    end;
  end;
begin
  ParseHtmlMessage(GOOD_WIRE,mid,subject,body);
  Check(mid='native@fixture.invalid','independent MIME fixture identity');
  Check(subject='Snapshot fixture','independent MIME fixture subject');
  Check(body='<p>Immutable content</p>','independent MIME fixture body');
  Check(Rejects(StringReplace(GOOD_WIRE,'Message-ID:','Invalid-ID:',[])),
    'missing identity rejected');
  Check(Rejects('Message-ID: <other@fixture.invalid>'#13#10+GOOD_WIRE),
    'duplicate identity rejected');
  Check(Rejects(StringReplace(GOOD_WIRE,'PHA+','!HA+',[])),
    'invalid base64 rejected');
end;

procedure TEmailWireTests.RuntimeWire;
begin
  Campaign(GetEnvironmentVariable('EMAIL_ORACLE_MODE')='consumer');
end;

end.
