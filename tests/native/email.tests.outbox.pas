{ Test nativi dell'outbox headless; SQLite reale, nessuna rete. }
unit email.tests.outbox;
{$mode delphi}{$H+}
interface
uses mormot.core.test;
type
  TMailOutboxTests = class(TSynTestCase)
  published
    procedure DurableTransitions;
    procedure ReopenAndFinishRollback;
  end;
implementation
uses SysUtils, mormot.db.raw.sqlite3, mormot.ext.email.core, mormot.ext.email.delivery,
  mormot.ext.email.outbox, mormot.ext.email.outbox.sqlite, mormot.ext.email.identity;

function ItemFixture: TMailQueueItem;
begin
  Result := Default(TMailQueueItem);
  Result.JobId := NewMailId; Result.DedupKey := Result.JobId;
  Result.ProfileRevision := NewMailId;
  Result.MessageId := Result.JobId+'@example.invalid';
  Result.Recipient := 'test@example.invalid';
  Result.CreatedUtc := 1796640000;
  Result.Payload := StringOfChar('x',47); // opaque synthetic BLOB, never sent
end;

procedure TMailOutboxTests.DurableTransitions;
var Db: TSqlDataBase; Store: IMailOutboxStore; I: TMailQueueItem;
    C, Other: TMailClaim; F: TMailFinish; N: Int64; Failed: Boolean;
begin
  Db := TSqlDataBase.Create(':memory:');
  try
    Db.UseCache := False;
    Db.Execute('PRAGMA foreign_keys=ON');
    Db.Execute(MAIL_OUTBOX_DDL);
    Db.Execute(MAIL_ATTEMPT_DDL);
    Db.Execute(MAIL_OUTBOX_DUE_DDL);
    Db.Execute(MAIL_ATTEMPT_ACTIVE_DDL);
    I := ItemFixture;
    Check(I.Valid);
    Failed := False;
    try AppendMailOutboxInTransaction(Db,I);
    except on E: EMailOutboxStore do Failed := True; end;
    Check(Failed);
    Db.TransactionBegin(tbImmediate);
    AppendMailOutboxInTransaction(Db,I);
    Db.RollBack;
    Db.Execute('SELECT count(*) FROM MailOutbox',N);
    CheckEqual(N,0);
    Db.TransactionBegin(tbImmediate);
    AppendMailOutboxInTransaction(Db,I);
    Db.Commit;
    Db.TransactionBegin(tbImmediate);
    Failed := False;
    try AppendMailOutboxInTransaction(Db,I);
    except on E: EMailOutboxStore do Failed := True; end;
    Db.RollBack;
    Check(Failed);
    Store := TSqliteMailOutbox.Create(Db);
    Check(not Store.Claim(I.CreatedUtc-1,C));
    if not Check(Store.Claim(I.CreatedUtc,C)) then Exit;
    CheckEqual(C.AttemptNo,1);
    Check(C.Item.JobId=I.JobId);
    Check(C.Item.Payload=I.Payload);
    Check(not Store.Claim(I.CreatedUtc,Other));
    F := Default(TMailFinish);
    F.FinishedUtc := I.CreatedUtc+1;
    F.Outcome := moRetryableNotAccepted;
    F.Report.Outcome := F.Outcome;
    Other := C; Other.AttemptId := NewMailId;
    Check(Store.Finish(Other,F)=mfsStale);
    Check(Store.Finish(C,F)=mfsCommitted);
    Check(Store.Finish(C,F)=mfsStale);
    Check(not Store.Claim(F.FinishedUtc+59,Other));
    if not Check(Store.Claim(F.FinishedUtc+60,Other)) then Exit;
    CheckEqual(Other.AttemptNo,2);
    Check(Other.AttemptId<>C.AttemptId);
    Check(Store.Finish(C,F)=mfsStale);
    // Simulate process restart: release adapter; no completion of attempt 2.
    Store := nil;
    Store := TSqliteMailOutbox.Create(Db);
    Store.RecoverInterrupted(Other.StartedUtc+1);
    Store.RecoverInterrupted(Other.StartedUtc+2);
    Check(not Store.Claim(Other.StartedUtc+3600,C));
    Db.Execute('SELECT count(*) FROM MailOutbox WHERE State=5',N);
    CheckEqual(N,1);
    Db.Execute('SELECT count(*) FROM MailDeliveryAttempt WHERE Outcome=4 AND FinishedUtc IS NOT NULL',N);
    CheckEqual(N,1);
    Db.Execute('SELECT count(*) FROM MailDeliveryAttempt',N);
    CheckEqual(N,2);
    // Accepted stays terminal; subsequent stale finish cannot overwrite it.
    I := ItemFixture;
    Db.TransactionBegin(tbImmediate); AppendMailOutboxInTransaction(Db,I); Db.Commit;
    if not Check(Store.Claim(I.CreatedUtc,C)) then Exit;
    F.FinishedUtc := C.StartedUtc+1; F.Outcome := moAccepted; F.Report.Outcome := F.Outcome;
    F.Report.HasDiagnostics := True; F.Report.Phase := 12; F.Report.ReplyCode := 250;
    Check(Store.Finish(C,F)=mfsCommitted);
    Check(Store.Finish(C,F)=mfsStale);
    Db.Execute('SELECT count(*) FROM MailOutbox WHERE State=3',N);
    CheckEqual(N,1);
    Db.Execute('SELECT count(*) FROM MailDeliveryAttempt WHERE Outcome=1 AND ReplyCode=250',N);
    CheckEqual(N,1);
    Check(not Store.Claim(I.CreatedUtc+86400,C));
  finally Store := nil; Db.Free; end;
end;

procedure TMailOutboxTests.ReopenAndFinishRollback;
var Db: TSqlDataBase; Store: IMailOutboxStore; I: TMailQueueItem;
    C, Other: TMailClaim; F: TMailFinish; N: Int64; Failed: Boolean; Path: string;
begin
  Path := GetEnvironmentVariable('EMAIL_TEST_ROOT')+'/outbox-'+NewMailId+'.sqlite3';
  Db := TSqlDataBase.Create(Path);
  try
    Db.UseCache := False;
    Db.Execute('PRAGMA foreign_keys=ON');
    Db.Execute('PRAGMA synchronous=FULL');
    Db.Execute(MAIL_OUTBOX_DDL);
    Db.Execute(MAIL_ATTEMPT_DDL);
    Db.Execute(MAIL_OUTBOX_DUE_DDL);
    Db.Execute(MAIL_ATTEMPT_ACTIVE_DDL);
    I := ItemFixture;
    Db.TransactionBegin(tbImmediate);
    AppendMailOutboxInTransaction(Db,I);
    Db.Commit;
    Store := TSqliteMailOutbox.Create(Db);
    if not Check(Store.Claim(I.CreatedUtc,C)) then Exit;
    Db.Execute('CREATE TRIGGER FailMailFinish BEFORE UPDATE OF State ON MailOutbox WHEN NEW.State=3 BEGIN SELECT RAISE(ABORT,''injected''); END');
    F := Default(TMailFinish);
    F.FinishedUtc := C.StartedUtc+1;
    F.Outcome := moAccepted; F.Report.Outcome := F.Outcome;
    F.Report.HasDiagnostics := True; F.Report.ReplyCode := 250;
    Failed := False;
    try Store.Finish(C,F);
    except on E: EMailOutboxStore do Failed := True; end;
    Check(Failed);
    Check(not Db.TransactionActive);
    Db.Execute('SELECT count(*) FROM MailDeliveryAttempt WHERE FinishedUtc IS NULL',N);
    CheckEqual(N,1);
    Db.Execute('SELECT count(*) FROM MailOutbox WHERE State=1',N);
    CheckEqual(N,1);
    // Reopen the real file, not just the adapter. A previous 250 is possible.
    Store := nil; FreeAndNil(Db);
    Db := TSqlDataBase.Create(Path);
    Db.UseCache := False;
    Db.Execute('PRAGMA foreign_keys=ON');
    Store := TSqliteMailOutbox.Create(Db);
    Store.RecoverInterrupted(C.StartedUtc+2);
    Check(Store.Finish(C,F)=mfsStale);
    Check(not Store.Claim(C.StartedUtc+86400,Other));
    Db.Execute('SELECT count(*) FROM MailDeliveryAttempt WHERE Outcome=4 AND Reason=6',N);
    CheckEqual(N,1);
    Db.Execute('SELECT count(*) FROM MailOutbox WHERE State=5',N);
    CheckEqual(N,1);
  finally Store := nil; Db.Free; end;
end;

end.
