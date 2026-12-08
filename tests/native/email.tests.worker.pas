{ Real SQLite queue with independent enqueue connection and synthetic transport. }
unit email.tests.worker;
{$mode delphi}{$H+}
interface
uses mormot.core.test;
type
  TMailWorkerTests = class(TSynTestCase)
  published
    procedure WakeDrainAndStop;
    procedure FinishFaultRecovery;
  end;
implementation
uses SysUtils, mormot.core.os, mormot.core.base, mormot.db.raw.sqlite3,
  mormot.ext.email.core, mormot.ext.email.identity, mormot.ext.email.delivery,
  mormot.ext.email.outbox, mormot.ext.email.outbox.sqlite, mormot.ext.email.worker;
type
  TPorts = class(TInterfacedObject, IMailQueueProfileReader, IMailQueuePayloadCodec,
    IEmailTransport, IMailCredentialReader)
  public
    Profile: TMailProfile;
    Calls: Integer;
    function LoadEnabled(const Revision: string; out P: TMailProfile; out Envelope: RawByteString): Boolean;
    function Protect(const Item: TMailQueueItem; const Message: TMailMessage): RawByteString;
    function TryRead(const Item: TMailQueueItem; out Message: TMailMessage): Boolean; overload;
    function TryRead(const P: TMailProfile; const Envelope: RawByteString; out Password: RawByteString): Boolean; overload;
    function Deliver(const P: TMailProfile; const Message: TMailMessage;
      const Password, MessageId: RawByteString; DateUtc: TDateTime): TMailAttemptOutcome;
  end;
function TPorts.LoadEnabled(const Revision: string; out P: TMailProfile; out Envelope: RawByteString): Boolean;
begin P := Profile; Envelope := ''; Result := Revision=P.RevisionId; end;
function TPorts.Protect(const Item: TMailQueueItem; const Message: TMailMessage): RawByteString;
begin Result := StringOfChar('x',47); end;
function TPorts.TryRead(const Item: TMailQueueItem; out Message: TMailMessage): Boolean;
begin
  Message := Default(TMailMessage);
  Message.Recipient := Item.Recipient; Message.Subject := 'Snapshot';
  Message.Html := '<p>Immutable content</p>'; Result := True;
end;
function TPorts.TryRead(const P: TMailProfile; const Envelope: RawByteString; out Password: RawByteString): Boolean;
begin Password := ''; Result := False; end;
function TPorts.Deliver(const P: TMailProfile; const Message: TMailMessage;
  const Password, MessageId: RawByteString; DateUtc: TDateTime): TMailAttemptOutcome;
begin
  InterlockedIncrement(Calls);
  if (Message.Html='<p>Immutable content</p>') and (Password='') then Result := moAccepted
  else Result := moRejected;
end;
procedure InitProfile(F: TPorts);
begin
  F.Profile.RevisionId := NewMailId; F.Profile.Host := 'smtp.example.invalid';
  F.Profile.Port := 587; F.Profile.Tls := mtStartTls; F.Profile.Auth := maNone;
  F.Profile.FromAddress := 'sender@example.invalid';
end;
procedure InitDb(Db: TSqlDataBase);
begin
  Db.UseCache := False;
  Db.BusyTimeout := 1000;
  Db.Execute('PRAGMA foreign_keys=ON');
  Db.Execute(MAIL_OUTBOX_DDL); Db.Execute(MAIL_ATTEMPT_DDL);
  Db.Execute(MAIL_OUTBOX_DUE_DDL); Db.Execute(MAIL_ATTEMPT_ACTIVE_DDL);
end;
procedure Enqueue(Db: TSqlDataBase; F: TPorts; Count: Integer);
var I: Integer; Item: TMailQueueItem;
begin
  Db.TransactionBegin(tbImmediate);
  try
    for I := 1 to Count do
    begin
      Item := Default(TMailQueueItem);
      Item.JobId := NewMailId; Item.DedupKey := Item.JobId;
      Item.ProfileRevision := F.Profile.RevisionId;
      Item.MessageId := Item.JobId+'@example.invalid';
      Item.Recipient := 'receiver@example.invalid';
      Item.CreatedUtc := UnixTimeUtc;
      Item.Payload := StringOfChar('x',47);
      AppendMailOutboxInTransaction(Db,Item);
    end;
    Db.Commit;
  except
    if Db.TransactionActive then Db.RollBack;
    raise;
  end;
end;
procedure TMailWorkerTests.WakeDrainAndStop;
var Db, Writer: TSqlDataBase; Store: IMailOutboxStore; F: TPorts;
    Profiles: IMailQueueProfileReader; Payload: IMailQueuePayloadCodec;
    Transport: IEmailTransport; Credentials: IMailCredentialReader;
    Pool: TMailWorkerPool; Deadline: QWord; N: Int64; Path: string;
begin
  F := TPorts.Create; Profiles := F; Payload := F; Transport := F; Credentials := F;
  InitProfile(F);
  Path := GetEnvironmentVariable('EMAIL_TEST_ROOT')+'/workers-'+NewMailId+'.sqlite3';
  Db := nil; Writer := nil; Pool := nil;
  try
    Db := TSqlDataBase.Create(Path); InitDb(Db);
    Writer := TSqlDataBase.Create(Path); Writer.UseCache := False;
    Writer.BusyTimeout := 1000; Writer.Execute('PRAGMA foreign_keys=ON');
    Store := TSqliteMailOutbox.Create(Db);
    Pool := TMailWorkerPool.Create(Store,Profiles,Payload,Transport,Credentials,4);
    Pool.Start(nil);
    Sleep(50);
    CheckEqual(InterlockedCompareExchange(F.Calls,0,0),0);
    Enqueue(Writer,F,32);
    Pool.Enqueued;
    Deadline := GetTickCount64+10000;
    repeat
      Sleep(10);
      Writer.Execute('SELECT count(*) FROM MailOutbox WHERE State=3',N);
    until (N=32) or (GetTickCount64>=Deadline) or (Pool.State<>mwsRunning);
    Pool.RequestStop; Pool.Join;
    Check(Pool.State=mwsStopped);
    CheckEqual(N,32); CheckEqual(F.Calls,32);
    Writer.Execute('SELECT count(*) FROM MailDeliveryAttempt WHERE Outcome=1',N);
    CheckEqual(N,32);
    Enqueue(Writer,F,1); Pool.Enqueued; Sleep(20);
    CheckEqual(F.Calls,32);
    Writer.Execute('SELECT count(*) FROM MailOutbox WHERE State=0',N);
    CheckEqual(N,1);
  finally Pool.Free; Store := nil; Writer.Free; Db.Free; end;
end;
procedure TMailWorkerTests.FinishFaultRecovery;
var Db: TSqlDataBase; Store: IMailOutboxStore; F: TPorts;
    Profiles: IMailQueueProfileReader; Payload: IMailQueuePayloadCodec;
    Transport: IEmailTransport; Credentials: IMailCredentialReader;
    Pool: TMailWorkerPool; Deadline: QWord; N: Int64;
begin
  F := TPorts.Create; Profiles := F; Payload := F; Transport := F; Credentials := F;
  InitProfile(F); Db := TSqlDataBase.Create(':memory:'); Pool := nil;
  try
    InitDb(Db); Enqueue(Db,F,1);
    Db.Execute('CREATE TRIGGER FailFinish BEFORE UPDATE OF State ON MailOutbox WHEN NEW.State=3 BEGIN SELECT RAISE(ABORT,''injected''); END');
    Store := TSqliteMailOutbox.Create(Db);
    Pool := TMailWorkerPool.Create(Store,Profiles,Payload,Transport,Credentials,1);
    Pool.Start(nil);
    Deadline := GetTickCount64+10000;
    while (Pool.State=mwsRunning) and (GetTickCount64<Deadline) do Sleep(10);
    Check(Pool.State=mwsFaulted);
    Pool.RequestStop; Pool.Join;
    Check(Pool.State=mwsFaulted); CheckEqual(F.Calls,1);
    FreeAndNil(Pool); Store := nil;
    Db.Execute('DROP TRIGGER FailFinish');
    Store := TSqliteMailOutbox.Create(Db);
    Pool := TMailWorkerPool.Create(Store,Profiles,Payload,Transport,Credentials,1);
    Db.Execute('SELECT count(*) FROM MailOutbox WHERE State=5',N); CheckEqual(N,1);
    Db.Execute('SELECT count(*) FROM MailDeliveryAttempt WHERE Outcome=4 AND Reason=6',N); CheckEqual(N,1);
    Pool.Start(nil); Sleep(50); Pool.RequestStop; Pool.Join;
    CheckEqual(F.Calls,1);
  finally Pool.Free; Store := nil; Db.Free; end;
end;
end.
