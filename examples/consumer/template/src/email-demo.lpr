program EmailDemo;
{$mode delphi}{$H+}
uses cthreads, SysUtils, BaseUnix, mormot.core.base, mormot.core.os,
  mormot.core.variants, mormot.core.mustache,
  mormot.db.raw.sqlite3, mormot.db.raw.sqlite3.static,
  mormot.ext.email.core, mormot.ext.email.identity, mormot.ext.email.delivery,
  mormot.ext.email.outbox, mormot.ext.email.outbox.sqlite, mormot.ext.email.worker,
  mormot.ext.email.smtp;
type
  TConsumerPorts = class(TInterfacedObject, IMailQueueProfileReader,
    IMailQueuePayloadCodec, IMailCredentialReader)
  public
    Profile: TMailProfile;
    function LoadEnabled(const Revision: string; out P: TMailProfile; out Envelope: RawByteString): Boolean;
    function Protect(const Item: TMailQueueItem; const Message: TMailMessage): RawByteString;
    function TryRead(const Item: TMailQueueItem; out Message: TMailMessage): Boolean; overload;
    function TryRead(const P: TMailProfile; const Envelope: RawByteString; out Password: RawByteString): Boolean; overload;
  end;
procedure Require(OK: Boolean; const Msg: string);
begin if not OK then raise Exception.Create(Msg); end;
function TConsumerPorts.LoadEnabled(const Revision: string; out P: TMailProfile; out Envelope: RawByteString): Boolean;
begin P := Profile; Envelope := 'fixture-envelope'; Result := Revision=P.RevisionId; end;
function TConsumerPorts.Protect(const Item: TMailQueueItem; const Message: TMailMessage): RawByteString;
begin
  // Synthetic only: deliberately plaintext. Real consumer injects authenticated codec.
  Result := Message.Subject+#0+Message.Html;
end;
function TConsumerPorts.TryRead(const Item: TMailQueueItem; out Message: TMailMessage): Boolean;
var N: Integer;
begin
  Message := Default(TMailMessage);
  N := Pos(#0,Item.Payload);
  if N=0 then Exit(False);
  Message.Recipient := Item.Recipient;
  Message.Subject := Copy(Item.Payload,1,N-1);
  Message.Html := Copy(Item.Payload,N+1,MaxInt);
  Result := True;
end;
function TConsumerPorts.TryRead(const P: TMailProfile; const Envelope: RawByteString; out Password: RawByteString): Boolean;
begin
  Result := Envelope='fixture-envelope';
  if Result then Password := 'fixture-password' else Password := '';
end;
function Render(const Folder, Mode: string): RawByteString;
var Context: Variant; Template: RawUtf8;
begin
  if Mode='implicit' then
    Result := RawByteString(StringFromFile(IncludeTrailingPathDelimiter(Folder)+'brand-a.html'))
  else
  begin
    Template := RawUtf8(StringFromFile(IncludeTrailingPathDelimiter(Folder)+'brand-b.mustache'));
    Require(Template<>'','Missing template');
    TDocVariant.New(Context);
    Context.Brand := 'Brand B';
    Context.Detail := '<sample> & check';
    Result := RawByteString(TSynMustache.Parse(Template).Render(Context));
  end;
  Require(Result<>'','Empty content');
end;
procedure Run;
var Db: TSqlDataBase; Store: IMailOutboxStore; F: TConsumerPorts;
    Profiles: IMailQueueProfileReader; Codec: IMailQueuePayloadCodec;
    Credentials: IMailCredentialReader; Transport: IEmailTransport; Pool: TMailWorkerPool;
    Item: TMailQueueItem; M: TMailMessage; Path, Mode: string;
    Port: Integer; Deadline: QWord; N: Int64; V: RawUtf8;
begin
  Require(ParamCount=5,'Expected database TLS port CA templates');
  Path := ParamStr(1); Mode := ParamStr(2); Port := StrToInt(ParamStr(3));
  Require(not FileExists(Path),'Database exists');
  Require(((Mode='implicit') or (Mode='starttls')) and (Port>0) and (Port<=65535),'Invalid mode');
  F := TConsumerPorts.Create; Profiles := F; Codec := F; Credentials := F;
  F.Profile.RevisionId := NewMailId; F.Profile.Host := 'localhost'; F.Profile.Port := Port;
  F.Profile.Tls := mtStartTls; if Mode='implicit' then F.Profile.Tls := mtImplicit;
  F.Profile.Auth := maPassword; F.Profile.Login := 'fixture-user';
  F.Profile.FromAddress := 'sender@fixture.invalid';
  Transport := TNativeEmailTransport.Create('localhost','127.0.0.1','fixture.invalid',
    RawByteString(ParamStr(4)),Word(Port),3000);
  Item := Default(TMailQueueItem); Item.JobId := NewMailId; Item.DedupKey := Item.JobId;
  Item.ProfileRevision := F.Profile.RevisionId;
  Item.MessageId := Item.JobId+'@fixture.invalid';
  Item.Recipient := 'receiver@fixture.invalid'; Item.CreatedUtc := UnixTimeUtc;
  M := Default(TMailMessage); M.Recipient := Item.Recipient;
  M.Subject := 'Consumer snapshot'; M.Html := Render(ParamStr(5),Mode);
  Require(M.Validate.IsValid,'Invalid message');
  Item.Payload := Codec.Protect(Item,M);
  Require(Item.Valid,'Invalid payload');
  // No renderer is referenced by the worker or codec. Release source body.
  M := Default(TMailMessage);
  Db := nil; Pool := nil;
  try
    Db := TSqlDataBase.Create(Path); Db.UseCache := False; Db.BusyTimeout := 3000;
    Db.Execute('PRAGMA foreign_keys=ON');
    Db.Execute('PRAGMA journal_mode=WAL',V); Require(SameText(string(V),'wal'),'Expected WAL');
    Db.Execute('PRAGMA synchronous=FULL');
    Db.Execute(MAIL_OUTBOX_DDL); Db.Execute(MAIL_ATTEMPT_DDL);
    Db.Execute(MAIL_OUTBOX_DUE_DDL); Db.Execute(MAIL_ATTEMPT_ACTIVE_DDL);
    Db.TransactionBegin(tbImmediate);
    try
      AppendMailOutboxInTransaction(Db,Item); Db.Commit;
    except if Db.TransactionActive then Db.RollBack; raise; end;
    Store := TSqliteMailOutbox.Create(Db);
    Pool := TMailWorkerPool.Create(Store,Profiles,Codec,Transport,Credentials,1);
    Pool.Start(nil);
    // Inspect only after joining; use independent Python journal check.
    Deadline := GetTickCount64+10000;
    repeat
      Sleep(10);
      // A separate connection is unnecessary here: observer-free owner uses
      // independent readonly lookup via a dedicated connection below.
      Require(Pool.State=mwsRunning,'Worker fault');
      with TSqlDataBase.Create(Path) do
      try
        UseCache := False; BusyTimeout := 1000;
        Execute('SELECT count(*) FROM MailOutbox WHERE State IN (3,4,5)',N);
      finally Free; end;
    until (N=1) or (GetTickCount64>=Deadline);
    Pool.RequestStop; Pool.Join;
    Require(N=1,'Delivery deadline');
    Db.Execute('SELECT count(*) FROM MailOutbox WHERE State=3',N);
    Require(N=1,'Message not accepted');
    WriteLn('CONSUMER_RESULT accepted=1');
  finally Pool.Free; Store := nil; Db.Free; end;
end;
begin
  fpUmask(&077);
  {$ifndef EMAIL_SMTP_RUNTIME_FIXTURE}
  raise Exception.Create('Fixture build required');
  {$endif}
  Run;
end.
