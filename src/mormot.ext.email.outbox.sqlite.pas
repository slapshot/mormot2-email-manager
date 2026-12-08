{ Mapper SQLite headless. Connessione borrowed e dedicata dal proprietario.
  Enqueue nella transazione del fatto; claim/finish su connessione worker.
  Schema standalone: caller owns migration and connection lifecycle. }
unit mormot.ext.email.outbox.sqlite;
{$mode delphi}{$H+}
interface
uses SysUtils, mormot.db.raw.sqlite3, mormot.ext.email.outbox;

const
  MAIL_OUTBOX_DDL = 'CREATE TABLE MailOutbox ('+
    'JobId TEXT PRIMARY KEY NOT NULL CHECK(length(JobId)=36),'+
    'DedupKey TEXT NOT NULL UNIQUE CHECK(length(DedupKey) BETWEEN 1 AND 128),'+
    'ProfileRevision TEXT NOT NULL CHECK(length(ProfileRevision)=36),'+
    'MessageId TEXT NOT NULL UNIQUE CHECK(length(MessageId) BETWEEN 3 AND 254),'+
    'Recipient TEXT NOT NULL CHECK(length(Recipient) BETWEEN 3 AND 254),'+
    'CreatedUtc INTEGER NOT NULL CHECK(CreatedUtc>0),'+
    'Payload BLOB NOT NULL CHECK(typeof(Payload)=''blob'' AND length(Payload) BETWEEN 47 AND 16430),'+
    'State INTEGER NOT NULL CHECK(State BETWEEN 0 AND 5),'+
    'AttemptNo INTEGER NOT NULL CHECK(AttemptNo BETWEEN 0 AND 5),'+
    'DueUtc INTEGER NOT NULL CHECK(DueUtc>=0),'+
    'CHECK((State=0 AND AttemptNo=0 AND DueUtc>0) OR '+
    '(State=2 AND AttemptNo BETWEEN 1 AND 4 AND DueUtc>0) OR '+
    '(State IN (1,3,4) AND AttemptNo>=1 AND DueUtc=0) OR (State=5 AND DueUtc=0)))';
  MAIL_ATTEMPT_DDL = 'CREATE TABLE MailDeliveryAttempt ('+
    'AttemptId TEXT PRIMARY KEY NOT NULL CHECK(length(AttemptId)=36),'+
    'JobId TEXT NOT NULL REFERENCES MailOutbox(JobId),AttemptNo INTEGER NOT NULL CHECK(AttemptNo BETWEEN 1 AND 5),'+
    'StartedUtc INTEGER NOT NULL CHECK(StartedUtc>0),FinishedUtc INTEGER,Outcome INTEGER,'+
    'Reason INTEGER,HasDiagnostics INTEGER,Phase INTEGER,ReplyCode INTEGER,Io INTEGER,DurationMs INTEGER,'+
    'UNIQUE(JobId,AttemptNo),CHECK((FinishedUtc IS NULL AND Outcome IS NULL AND '+
    'Reason IS NULL AND HasDiagnostics IS NULL AND Phase IS NULL AND ReplyCode IS NULL AND Io IS NULL AND DurationMs IS NULL) OR '+
    '(FinishedUtc IS NOT NULL AND Outcome IS NOT NULL AND Reason IS NOT NULL AND HasDiagnostics IS NOT NULL AND '+
    'Phase IS NOT NULL AND ReplyCode IS NOT NULL AND Io IS NOT NULL AND DurationMs IS NOT NULL AND '+
    'FinishedUtc>=StartedUtc AND Outcome BETWEEN 0 AND 4 AND Reason BETWEEN 0 AND 6 AND '+
    'HasDiagnostics IN (0,1) AND Phase BETWEEN 0 AND 255 AND ReplyCode BETWEEN 0 AND 599 AND Io BETWEEN 0 AND 255 AND DurationMs>=0)))';
  MAIL_OUTBOX_DUE_DDL = 'CREATE INDEX IX_MailOutbox_Due ON MailOutbox(DueUtc,JobId) WHERE State IN (0,2)';
  MAIL_ATTEMPT_ACTIVE_DDL = 'CREATE UNIQUE INDEX IX_MailAttempt_Active ON MailDeliveryAttempt(JobId) WHERE FinishedUtc IS NULL';

type
  /// Proiezione in transazione per eventi SMTP terminali. JobId vuoto indica
  /// il batch di recovery degli in-flight (ancora nello stato precedente).
  TMailTerminalWriter = procedure(Db: TSqlDataBase; const JobId: string;
    State: TMailQueueState; NowUtc: Int64);
  EMailOutboxStore = class(Exception);
  /// SQLite non ha completato la transazione e il rollback è confermato.
  EMailOutboxBusy = class(EMailOutboxStore);
  TSqliteMailOutbox = class(TInterfacedObject,IMailOutboxStore)
  private
    FDb: TSqlDataBase;
    FGate: TRTLCriticalSection;
    FGateReady, FPoisoned: Boolean;
    FTerminal: TMailTerminalWriter;
    procedure BeginWrite;
    /// Distingue la contesa da un guasto solo dopo rollback confermato.
    procedure AbortWrite(E: Exception);
    /// Una scrittura fenced, con la connessione già serializzata.
    function WriteFinish(const Value: TMailClaim;
      const Completion: TMailFinish): TMailFinishStatus;
  public
    constructor Create(Db: TSqlDataBase; Terminal: TMailTerminalWriter = nil);
    /// Lookup bounded a indice. Zero indica nessuna scadenza.
    function NextDueUtc: Int64;
    destructor Destroy; override;
    function Claim(NowUtc: Int64; out Value: TMailClaim): Boolean;
    function Finish(const Value: TMailClaim; const Completion: TMailFinish): TMailFinishStatus;
    procedure RecoverInterrupted(NowUtc: Int64);
  end;

/// Non apre/chiude transazioni: il chiamante possiede connessione e commit.
/// Duplicato o altro errore deve far abortire la transazione del caso d'uso.
procedure AppendMailOutboxInTransaction(Db: TSqlDataBase; const Item: TMailQueueItem);

/// Riconosce anche le varianti estese SQLite di BUSY e LOCKED.
function IsMailSqliteContention(E: Exception): Boolean;

implementation
uses mormot.core.base, mormot.ext.email.core, mormot.ext.email.delivery, mormot.ext.email.identity;

function IsMailSqliteContention(E: Exception): Boolean;
begin
  Result := (E is ESqlite3Exception) and
    ((ESqlite3Exception(E).ErrorCode and $ff) in [SQLITE_BUSY,SQLITE_LOCKED]);
end;

procedure Require(Value: Boolean; const Msg: string);
begin
  if not Value then raise EMailOutboxStore.Create(Msg);
end;

procedure AppendMailOutboxInTransaction(Db: TSqlDataBase; const Item: TMailQueueItem);
var R: TSqlRequest;
begin
  Require(Db<>nil,'Missing mail enqueue connection');
  Require(Db.TransactionActive,'Mail enqueue requires transaction');
  Require(Item.Valid,'Invalid mail queue item');
  FillChar(R,SizeOf(R),0);
  try
    try
      R.Prepare(Db.DB,'INSERT INTO MailOutbox(JobId,DedupKey,ProfileRevision,MessageId,Recipient,CreatedUtc,Payload,State,AttemptNo,DueUtc) VALUES (?,?,?,?,?,?,?,0,0,?)');
    R.Bind(1,RawUtf8(Item.JobId)); R.Bind(2,RawUtf8(Item.DedupKey));
    R.Bind(3,RawUtf8(Item.ProfileRevision)); R.Bind(4,RawUtf8(Item.MessageId));
    R.Bind(5,RawUtf8(Item.Recipient)); R.Bind(6,Item.CreatedUtc); R.BindBlob(7,Item.Payload);
    R.Bind(8,Item.CreatedUtc);
    Require(R.Step=SQLITE_DONE,'Mail enqueue failed');
    Require(sqlite3.changes(Db.DB)=1,'Mail enqueue write count');
    except
      on E: Exception do
        if IsMailSqliteContention(E) then raise
        else raise EMailOutboxStore.Create('Mail enqueue failed; rollback required');
    end;
  finally R.Close; end;
end;

constructor TSqliteMailOutbox.Create(Db: TSqlDataBase; Terminal: TMailTerminalWriter);
begin
  inherited Create;
  Require(Db<>nil,'Missing mail outbox connection');
  Require(not Db.TransactionActive,'Outbox requires dedicated connection');
  FDb := Db;
  FTerminal := Terminal;
  InitCriticalSection(FGate); FGateReady := True;
end;

destructor TSqliteMailOutbox.Destroy;
begin
  if FGateReady then DoneCriticalSection(FGate);
  inherited Destroy;
end;

function TSqliteMailOutbox.NextDueUtc: Int64;
var R: TSqlRequest; Code: Integer;
begin
  Result := 0;
  EnterCriticalSection(FGate);
  try
    try
      Require(not FPoisoned,'Mail outbox unavailable');
      FillChar(R,SizeOf(R),0);
      try
        R.Prepare(FDb.DB,'SELECT DueUtc FROM MailOutbox WHERE State IN (0,2) ORDER BY DueUtc,JobId LIMIT 1');
        Code := R.Step;
        if Code=SQLITE_ROW then Result := R.FieldInt(0)
        else Require(Code=SQLITE_DONE,'Mail due lookup failed');
      finally R.Close; end;
    except
      on E: Exception do
        if IsMailSqliteContention(E) then raise EMailOutboxBusy.Create('Mail due lookup busy')
        else raise;
    end;
  finally LeaveCriticalSection(FGate); end;
end;

procedure TSqliteMailOutbox.BeginWrite;
begin
  Require(not FPoisoned and not FDb.TransactionActive,'Mail outbox unavailable');
  try FDb.TransactionBegin(tbImmediate);
  except on E: Exception do AbortWrite(E); end;
end;

procedure TSqliteMailOutbox.AbortWrite(E: Exception);
begin
  try
    if FDb.TransactionActive then FDb.RollBack;
    Require(not FDb.TransactionActive,'Mail outbox rollback incomplete');
  except
    FPoisoned := True;
    raise EMailOutboxStore.Create('Mail outbox rollback failed; stop runtime');
  end;
  if IsMailSqliteContention(E) then raise EMailOutboxBusy.Create('Mail outbox busy');
  FPoisoned := True; // un errore permanente o un commit incerto vieta altri claim
  raise EMailOutboxStore.Create('Mail outbox persistence failed; stop runtime');
end;

function TSqliteMailOutbox.Claim(NowUtc: Int64; out Value: TMailClaim): Boolean;
var R: TSqlRequest; C: TMailClaim; Code: Integer;
begin
  Value := Default(TMailClaim);
  C := Default(TMailClaim);
  Result := False;
  Require((NowUtc>0) and (NowUtc<=253402300799),'Invalid claim clock');
  EnterCriticalSection(FGate);
  try
    BeginWrite;
    try
      FillChar(R,SizeOf(R),0);
      try
        R.Prepare(FDb.DB,'SELECT JobId,DedupKey,ProfileRevision,MessageId,Recipient,CreatedUtc,Payload,AttemptNo FROM MailOutbox WHERE State IN (0,2) AND DueUtc<=? AND AttemptNo<5 ORDER BY DueUtc,JobId LIMIT 1');
        R.Bind(1,NowUtc);
        Code := R.Step;
        if Code=SQLITE_ROW then
        begin
          C.Item.JobId := string(R.FieldBlob(0)); C.Item.DedupKey := string(R.FieldBlob(1));
          C.Item.ProfileRevision := string(R.FieldBlob(2)); C.Item.MessageId := string(R.FieldBlob(3));
          C.Item.Recipient := string(R.FieldBlob(4)); C.Item.CreatedUtc := R.FieldInt(5);
          C.Item.Payload := R.FieldBlob(6); C.AttemptNo := Integer(R.FieldInt(7))+1;
          Require(C.Item.Valid,'Invalid persisted mail item');
        end
        else Require(Code=SQLITE_DONE,'Mail claim read failed');
      finally R.Close; end;
      if Code=SQLITE_DONE then
      begin
        FDb.Commit;
        Require(not FDb.TransactionActive,'Mail idle commit incomplete');
        Exit;
      end;
      C.AttemptId := NewMailId; C.StartedUtc := NowUtc;
      FillChar(R,SizeOf(R),0);
      try
        R.Prepare(FDb.DB,'UPDATE MailOutbox SET State=1,AttemptNo=?,DueUtc=0 WHERE JobId=? AND State IN (0,2) AND AttemptNo=?');
        R.Bind(1,Int64(C.AttemptNo)); R.Bind(2,RawUtf8(C.Item.JobId));
        R.Bind(3,Int64(C.AttemptNo-1));
        Require(R.Step=SQLITE_DONE,'Mail claim update failed');
        Require(sqlite3.changes(FDb.DB)=1,'Mail claim CAS failed');
      finally R.Close; end;
      FillChar(R,SizeOf(R),0);
      try
        R.Prepare(FDb.DB,'INSERT INTO MailDeliveryAttempt(AttemptId,JobId,AttemptNo,StartedUtc) VALUES(?,?,?,?)');
        R.Bind(1,RawUtf8(C.AttemptId)); R.Bind(2,RawUtf8(C.Item.JobId));
        R.Bind(3,Int64(C.AttemptNo)); R.Bind(4,NowUtc);
        Require(R.Step=SQLITE_DONE,'Mail attempt insert failed');
        Require(sqlite3.changes(FDb.DB)=1,'Mail attempt write count');
      finally R.Close; end;
      FDb.Commit;
      Require(not FDb.TransactionActive,'Mail claim commit incomplete');
      Value := C; Result := True;
    except on E: Exception do AbortWrite(E); end;
  finally LeaveCriticalSection(FGate); end;
end;

function TSqliteMailOutbox.Finish(const Value: TMailClaim;
  const Completion: TMailFinish): TMailFinishStatus;
begin
  EnterCriticalSection(FGate);
  try
    try
      Result := WriteFinish(Value,Completion);
    except
      on E: EMailOutboxBusy do
        // Solo storage, stesso claim e stesso esito. Nessuna seconda chiamata SMTP.
        try
          Result := WriteFinish(Value,Completion);
        except
          on E: EMailOutboxBusy do
          begin
            FPoisoned := True;
            raise EMailOutboxStore.Create('Mail finish contention exhausted; stop runtime');
          end;
        end;
    end;
  finally LeaveCriticalSection(FGate); end;
end;

function TSqliteMailOutbox.WriteFinish(const Value: TMailClaim;
  const Completion: TMailFinish): TMailFinishStatus;
var R: TSqlRequest; State: TMailQueueState; Delay: Integer; Due: Int64;
begin
  Result := mfsStale;
  Require(ValidMailId(Value.Item.JobId) and ValidMailId(Value.AttemptId) and
    (Value.AttemptNo>=1) and (Value.AttemptNo<=MAIL_MAX_ATTEMPTS) and
    (Completion.FinishedUtc>=Value.StartedUtc) and (Completion.FinishedUtc<=253402297199) and
    (Completion.DurationMs>=0) and
    (Completion.Report.Phase>=0) and (Completion.Report.Phase<=255) and
    (Completion.Report.ReplyCode>=0) and (Completion.Report.ReplyCode<=599) and
    (Completion.Report.Io>=0) and (Completion.Report.Io<=255),'Invalid mail finish');
  State := MailQueueFinalState(Completion.Outcome,Value.AttemptNo,Delay);
  Due := 0;
  if State=mqsRetry then Due := Completion.FinishedUtc+Delay;
  BeginWrite;
  try
    FillChar(R,SizeOf(R),0);
    try
      R.Prepare(FDb.DB,'UPDATE MailDeliveryAttempt SET FinishedUtc=?,Outcome=?,Reason=?,HasDiagnostics=?,Phase=?,ReplyCode=?,Io=?,DurationMs=? WHERE AttemptId=? AND JobId=? AND AttemptNo=? AND StartedUtc=? AND FinishedUtc IS NULL AND EXISTS (SELECT 1 FROM MailOutbox WHERE JobId=MailDeliveryAttempt.JobId AND State=1 AND AttemptNo=MailDeliveryAttempt.AttemptNo)');
      R.Bind(1,Completion.FinishedUtc); R.Bind(2,Int64(Ord(Completion.Outcome)));
      R.Bind(3,Int64(Ord(Completion.Reason))); R.Bind(4,Int64(Ord(Completion.Report.HasDiagnostics)));
      R.Bind(5,Int64(Completion.Report.Phase)); R.Bind(6,Int64(Completion.Report.ReplyCode));
      R.Bind(7,Int64(Completion.Report.Io)); R.Bind(8,Completion.DurationMs);
      R.Bind(9,RawUtf8(Value.AttemptId)); R.Bind(10,RawUtf8(Value.Item.JobId));
      R.Bind(11,Int64(Value.AttemptNo)); R.Bind(12,Value.StartedUtc);
      Require(R.Step=SQLITE_DONE,'Mail finish journal failed');
      if sqlite3.changes(FDb.DB)=1 then Result := mfsCommitted;
    finally R.Close; end;
    if Result=mfsCommitted then
    begin
      FillChar(R,SizeOf(R),0);
      try
        R.Prepare(FDb.DB,'UPDATE MailOutbox SET State=?,DueUtc=? WHERE JobId=? AND State=1 AND AttemptNo=?');
        R.Bind(1,Int64(Ord(State))); R.Bind(2,Due); R.Bind(3,RawUtf8(Value.Item.JobId));
        R.Bind(4,Int64(Value.AttemptNo));
        Require(R.Step=SQLITE_DONE,'Mail finish state failed');
        Require(sqlite3.changes(FDb.DB)=1,'Mail finish CAS failed');
      finally R.Close; end;
      if Assigned(FTerminal) and (State in [mqsFailed,mqsIntervention]) then
        FTerminal(FDb,Value.Item.JobId,State,Completion.FinishedUtc);
    end;
    FDb.Commit;
    Require(not FDb.TransactionActive,'Mail finish commit incomplete');
  except on E: Exception do AbortWrite(E); end;
end;

procedure TSqliteMailOutbox.RecoverInterrupted(NowUtc: Int64);
var R: TSqlRequest; N: Int64;
begin
  Require((NowUtc>0) and (NowUtc<=253402300799),'Invalid recovery clock');
  EnterCriticalSection(FGate);
  try
    BeginWrite;
    try
      FillChar(R,SizeOf(R),0);
      try
        R.Prepare(FDb.DB,'UPDATE MailDeliveryAttempt SET FinishedUtc=max(StartedUtc,?),Outcome=?,Reason=?,HasDiagnostics=0,Phase=0,ReplyCode=0,Io=0,DurationMs=0 WHERE FinishedUtc IS NULL AND EXISTS (SELECT 1 FROM MailOutbox WHERE JobId=MailDeliveryAttempt.JobId AND State=1 AND AttemptNo=MailDeliveryAttempt.AttemptNo)');
        R.Bind(1,NowUtc); R.Bind(2,Int64(Ord(moUncertain))); R.Bind(3,Int64(Ord(marInterrupted)));
        Require(R.Step=SQLITE_DONE,'Mail recovery journal failed');
        N := sqlite3.changes(FDb.DB);
      finally R.Close; end;
      if (N>0) and Assigned(FTerminal) then FTerminal(FDb,'',mqsIntervention,NowUtc);
      FDb.Execute('UPDATE MailOutbox SET State=5,DueUtc=0 WHERE State=1');
      Require(sqlite3.changes(FDb.DB)=N,'Mail recovery inconsistent');
      FDb.Commit;
      Require(not FDb.TransactionActive,'Mail recovery commit incomplete');
    except on E: Exception do AbortWrite(E); end;
  finally LeaveCriticalSection(FGate); end;
end;
end.
