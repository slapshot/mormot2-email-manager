program EmailRuntimeFixture;
{$mode delphi}{$H+}
uses cthreads, SysUtils, BaseUnix, mormot.core.base, mormot.core.os,
  mormot.db.raw.sqlite3, mormot.db.raw.sqlite3.static,
  mormot.ext.email.core, mormot.ext.email.identity, mormot.ext.email.delivery,
  mormot.ext.email.outbox, mormot.ext.email.outbox.sqlite, mormot.ext.email.worker,
  mormot.ext.email.smtp;
const REVISION = '12345678-1234-1234-1234-123456789abc';
type
  TFixturePorts = class(TInterfacedObject, IMailQueueProfileReader,
    IMailQueuePayloadCodec, IMailCredentialReader, IEmailTransport, IEmailTransportReport)
  public
    Profile: TMailProfile;
    Native: IEmailTransportReport;
    Calls: Integer;
    CrashAfterAccepted: Boolean;
    function LoadEnabled(const Revision: string; out P: TMailProfile; out Envelope: RawByteString): Boolean;
    function Protect(const Item: TMailQueueItem; const Message: TMailMessage): RawByteString;
    function TryRead(const Item: TMailQueueItem; out Message: TMailMessage): Boolean; overload;
    function TryRead(const P: TMailProfile; const Envelope: RawByteString; out Password: RawByteString): Boolean; overload;
    function Deliver(const P: TMailProfile; const Message: TMailMessage;
      const Password, MessageId: RawByteString; DateUtc: TDateTime): TMailAttemptOutcome;
    function DeliverReport(const P: TMailProfile; const Message: TMailMessage;
      const Password, MessageId: RawByteString; DateUtc: TDateTime): TMailTransportReport;
  end;
procedure Require(OK: Boolean; const Msg: string);
begin if not OK then raise Exception.Create(Msg); end;
function TFixturePorts.LoadEnabled(const Revision: string; out P: TMailProfile; out Envelope: RawByteString): Boolean;
begin
  P := Profile; Envelope := '';
  if P.Auth=maPassword then Envelope := 'synthetic-envelope';
  Result := Revision=P.RevisionId;
end;
function TFixturePorts.Protect(const Item: TMailQueueItem; const Message: TMailMessage): RawByteString;
begin Result := StringOfChar('x',47); end;
function TFixturePorts.TryRead(const Item: TMailQueueItem; out Message: TMailMessage): Boolean;
begin
  Message := Default(TMailMessage);
  Message.Recipient := Item.Recipient;
  Message.Subject := 'Snapshot fixture';
  Message.Html := '<p>Immutable content</p>';
  Result := Item.Payload=StringOfChar('x',47);
end;
function TFixturePorts.TryRead(const P: TMailProfile; const Envelope: RawByteString; out Password: RawByteString): Boolean;
begin
  Result := Envelope='synthetic-envelope';
  if Result then Password := 'fixture-password' else Password := '';
end;
function TFixturePorts.Deliver(const P: TMailProfile; const Message: TMailMessage;
  const Password, MessageId: RawByteString; DateUtc: TDateTime): TMailAttemptOutcome;
var R: TMailTransportReport;
begin R := DeliverReport(P,Message,Password,MessageId,DateUtc); Result := R.Outcome; end;
function TFixturePorts.DeliverReport(const P: TMailProfile; const Message: TMailMessage;
  const Password, MessageId: RawByteString; DateUtc: TDateTime): TMailTransportReport;
begin
  InterlockedIncrement(Calls);
  if Native<>nil then
  begin
    Result := Native.DeliverReport(P,Message,Password,MessageId,DateUtc);
    if CrashAfterAccepted and (Result.Outcome=moAccepted) and (Result.ReplyCode=250) then
    begin
      WriteLn('CRASH_BOUNDARY accepted=250'); Flush(Output);
      while True do Sleep(1000);
    end;
  end
  else
  begin
    Sleep(1);
    Result := Default(TMailTransportReport);
    if (Password='') and (Message.Html='<p>Immutable content</p>') then Result.Outcome := moAccepted
    else Result.Outcome := moRejected;
  end;
end;
procedure Enqueue(Db: TSqlDataBase; Count: Integer);
var I: Integer; Item: TMailQueueItem;
begin
  Db.TransactionBegin(tbImmediate);
  try
    for I := 1 to Count do
    begin
      Item := Default(TMailQueueItem);
      Item.JobId := NewMailId; Item.DedupKey := Item.JobId;
      Item.ProfileRevision := REVISION;
      Item.MessageId := Item.JobId+'@fixture.invalid';
      Item.Recipient := 'receiver@fixture.invalid';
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
procedure Run;
var Db, Writer: TSqlDataBase; Store: IMailOutboxStore; F: TFixturePorts;
    Profiles: IMailQueueProfileReader; Payload: IMailQueuePayloadCodec;
    Transport: IEmailTransport; Credentials: IMailCredentialReader;
    Pool: TMailWorkerPool; Mode, Path, TlsMode: string;
    Count, Workers, Port, I, Batch: Integer; N: Int64; V: RawUtf8;
    Deadline, Started, Elapsed: QWord;
begin
  Require(ParamCount=7,'Expected mode db count workers tls port ca');
  Mode := ParamStr(1); Path := ParamStr(2); Count := StrToInt(ParamStr(3));
  Workers := StrToInt(ParamStr(4)); TlsMode := ParamStr(5); Port := StrToInt(ParamStr(6));
  Require((Count>=1) and (Count<=10000) and (Workers>=1) and (Workers<=8),'Invalid workload');
  Require((Mode='stress') or (Mode='wire') or (Mode='crash') or (Mode='recover'),'Invalid mode');
  if (Mode='wire') or (Mode='crash') then
    Require((Count=1) and (Workers=1) and (Port>0) and (Port<=65535) and
      ((TlsMode='implicit') or (TlsMode='starttls')) and FileExists(ParamStr(7)),'Invalid wire fixture');
  if Mode='recover' then Require(FileExists(Path),'Missing recovery database')
  else Require(not FileExists(Path),'Fixture database already exists');
  F := TFixturePorts.Create;
  Profiles := F; Payload := F; Transport := F; Credentials := F;
  F.Profile.RevisionId := REVISION; F.Profile.Host := 'smtp.fixture.invalid';
  F.Profile.Port := 587; F.Profile.Tls := mtStartTls; F.Profile.Auth := maNone;
  F.Profile.FromAddress := 'sender@fixture.invalid';
  if (Mode='wire') or (Mode='crash') then
  begin
    F.Profile.Host := 'localhost'; F.Profile.Port := Port;
    if TlsMode='implicit' then F.Profile.Tls := mtImplicit;
    F.Profile.Auth := maPassword; F.Profile.Login := 'fixture-user';
    F.Native := TNativeEmailTransport.Create('localhost','127.0.0.1','fixture.invalid',
      RawByteString(ParamStr(7)),Word(Port),3000);
    F.CrashAfterAccepted := Mode='crash';
  end;
  Db := nil; Writer := nil; Pool := nil;
  try
    Db := TSqlDataBase.Create(Path); Db.UseCache := False; Db.BusyTimeout := 3000;
    Db.Execute('PRAGMA foreign_keys=ON');
    Db.Execute('PRAGMA journal_mode=WAL',V); Require(SameText(string(V),'wal'),'Expected WAL');
    Db.Execute('PRAGMA synchronous=FULL');
    if Mode<>'recover' then
    begin
      Db.Execute(MAIL_OUTBOX_DDL); Db.Execute(MAIL_ATTEMPT_DDL);
      Db.Execute(MAIL_OUTBOX_DUE_DDL); Db.Execute(MAIL_ATTEMPT_ACTIVE_DDL);
    end;
    Writer := TSqlDataBase.Create(Path); Writer.UseCache := False; Writer.BusyTimeout := 3000;
    Writer.Execute('PRAGMA foreign_keys=ON'); Writer.Execute('PRAGMA synchronous=FULL');
    Store := TSqliteMailOutbox.Create(Db);
    Pool := TMailWorkerPool.Create(Store,Profiles,Payload,Transport,Credentials,Workers);
    Pool.Start(nil);
    Started := GetTickCount64;
    if Mode='recover' then
    begin
      Sleep(100); Pool.RequestStop; Pool.Join;
      Require(F.Calls=0,'Recovery attempted redelivery');
      Writer.Execute('SELECT count(*) FROM MailOutbox WHERE State=5',N);
      Require(N=Count,'Recovery state mismatch');
    end
    else
    begin
      I := 0;
      while I<Count do
      begin
        Batch := Count-I; if Batch>32 then Batch := 32;
        Enqueue(Writer,Batch); Inc(I,Batch); Pool.Enqueued;
      end;
      Deadline := GetTickCount64+60000;
      repeat
        Sleep(5);
        Require(Pool.State=mwsRunning,'Pool fault');
        Writer.Execute('SELECT count(*) FROM MailDeliveryAttempt WHERE FinishedUtc IS NOT NULL',N);
      until (N>=Count) or (GetTickCount64>=Deadline);
      Require(N=Count,'Drain deadline');
      Pool.RequestStop; Pool.Join;
      Require(F.Calls=Count,'Unexpected transport call count');
      Require(Pool.State=mwsStopped,'Unexpected stop state');
    end;
    Elapsed := GetTickCount64-Started;
    WriteLn('RUNTIME_RESULT mode=',Mode,' calls=',F.Calls,' workers=',Workers,' elapsed_ms=',Elapsed);
  finally Pool.Free; Store := nil; Writer.Free; Db.Free; end;
end;
begin
  fpUmask(&077);
  {$ifndef EMAIL_SMTP_RUNTIME_FIXTURE}
  raise Exception.Create('Fixture build define required');
  {$endif}
  Run;
end.
