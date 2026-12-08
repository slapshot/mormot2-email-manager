{ Event-driven worker lifecycle. Caller owns exclusive recovery admission and
  underlying resources until pool destruction; the pool retains port interfaces. }
unit mormot.ext.email.worker;

{$mode delphi}{$H+}

interface

uses Classes, mormot.ext.email.core, mormot.ext.email.delivery, mormot.ext.email.outbox;

const
  MAIL_WORKER_COUNT = 4;

type
  TMailWorkerPool = class;

  /// Un processor e un tentativo alla volta per thread.
  TMailWorker = class(TThread)
  private
    FPool: TMailWorkerPool;
    FProcessor: TMailDeliveryProcessor;
  protected
    procedure Execute; override;
  public
    constructor Create(Pool: TMailWorkerPool; const Profiles: IMailQueueProfileReader;
      const Payload: IMailQueuePayloadCodec; const Transport: IEmailTransport;
      const Credentials: IMailCredentialReader);
    destructor Destroy; override;
  end;

  /// Il notifier è borrowed e valido fino al join. Nessuna rete dal callback.
  TMailWorkerPool = class
  private
    FStore: IMailOutboxStore;
    FSchedule: IMailOutboxSchedule;
    FClock: IMailQueueClock;
    FWorkers: array of TMailWorker;
    FAdmissionReady: Boolean;
    FStarted, FState: Integer;
    FCanStart: Boolean; // sotto FAdmission, lifecycle one-shot
    // Ordina lo stop con il claim duraturo. Mai mantenuto durante SMTP.
    FAdmission: TRTLCriticalSection;
    {$ifdef EMAIL_NATIVE_TESTS}
    FBeforeClaim: TThreadMethod;
    {$endif}
    FGeneration: Cardinal;
    FSignal: TMailQueueChanged;
    procedure Invalidate;
    procedure Wake;
    /// Claim dopo il controllo di stato nello stesso intervallo critico.
    function TryClaim(out Claim: TMailClaim): Boolean;
    /// Chiude l'ammissione preservando l'esito di un guasto già rilevato.
    procedure SetUnavailable(Faulted: Boolean);
  public
    /// Recovery sincrono prima che esista un worker in esecuzione.
    constructor Create(const Store: IMailOutboxStore;
      const Profiles: IMailQueueProfileReader; const Payload: IMailQueuePayloadCodec;
      const Transport: IEmailTransport; const Credentials: IMailCredentialReader;
      WorkerCount: Integer = MAIL_WORKER_COUNT; const Clock: IMailQueueClock = nil);
    destructor Destroy; override;
    /// Pubblica lo stato operativo prima che parta il primo worker.
    procedure Start(Signal: TMailQueueChanged);
    /// Snapshot atomico, senza attendere una scrittura SQLite.
    function State: TMailQueueServiceState;
    {$ifdef EMAIL_NATIVE_TESTS}
    /// Barriera di test, impostabile prima di Start.
    property BeforeClaim: TThreadMethod write FBeforeClaim;
    {$endif}
    procedure RequestStop;
    procedure Join;
    /// Dopo il commit di enqueue risveglia i worker e invalida lo snapshot.
    procedure Enqueued;
  end;

implementation

uses SysUtils, mormot.core.base, mormot.core.os;

type
  /// UTC Linux per le scadenze persistite, monotono per la durata.
  TMailSystemClock = class(TInterfacedObject,IMailQueueClock)
    function UtcSeconds: Int64;
    function MonotonicMs: QWord;
  end;

function TMailSystemClock.UtcSeconds: Int64;
begin
  Result := UnixTimeUtc;
end;

function TMailSystemClock.MonotonicMs: QWord;
begin
  Result := GetTickCount64;
end;

constructor TMailWorker.Create(Pool: TMailWorkerPool; const Profiles: IMailQueueProfileReader;
  const Payload: IMailQueuePayloadCodec; const Transport: IEmailTransport;
  const Credentials: IMailCredentialReader);
begin
  inherited Create(True);
  FPool := Pool;
  FProcessor := TMailDeliveryProcessor.Create(Pool.FStore,Profiles,Payload,Pool.FClock,
    Transport,Credentials);
end;

destructor TMailWorker.Destroy;
begin
  inherited Destroy;
  FProcessor.Free;
end;

procedure TMailWorker.Execute;
var Generation, WaitMs: Cardinal; Due, Delay: Int64; Claim: TMailClaim; Claimed: Boolean;
begin
  while not Terminated and (FPool.State=mwsRunning) do
    try
      // Leggere la generazione prima del lookup evita wake persi tra
      // il commit concorrente e l'attesa, anche quando la coda era vuota.
      Generation := Cardinal(InterlockedCompareExchange(PInteger(@FPool.FGeneration)^,0,0));
      WaitMs := INFINITE;
      Claimed := False;
      try
        Due := FPool.FSchedule.NextDueUtc;
        if Due<>0 then
        begin
          Delay := Due-FPool.FClock.UtcSeconds;
          if Delay<=0 then
          begin
            Claimed := FPool.TryClaim(Claim);
            if not Claimed then Continue;
          end
          else
          begin
            if Delay>High(Integer) div 1000 then Delay := High(Integer) div 1000;
            WaitMs := Cardinal(Delay*1000);
          end;
        end;
      except
        // Solo contesa in lettura o claim, senza effetti SMTP. Attesa
        // interrompibile dal wake di stop e chiusura del ciclo.
        on E: EMailOutboxBusy do WaitMs := 100;
      end;
      if Claimed then
      begin
        FPool.Invalidate;
        if FProcessor.ProcessClaim(Claim)<>mfsCommitted then
          raise EMailOutboxStore.Create('Mail finish lost claim fence');
        FPool.Wake;
        FPool.Invalidate;
      end
      else if FPool.State=mwsRunning then
        OsWaitOnValue(@FPool.FGeneration,Generation,WaitMs);
    except
      on Exception do
      begin
        // Il finish fallito può seguire l'accettazione remota.
        // Il claim resta in-flight e il recovery al riavvio è fail-closed.
        FPool.SetUnavailable(True);
        Exit;
      end;
    end;
end;

constructor TMailWorkerPool.Create(const Store: IMailOutboxStore;
  const Profiles: IMailQueueProfileReader; const Payload: IMailQueuePayloadCodec;
  const Transport: IEmailTransport; const Credentials: IMailCredentialReader;
  WorkerCount: Integer; const Clock: IMailQueueClock);
var I: Integer;
begin
  inherited Create;
  InitCriticalSection(FAdmission);
  FAdmissionReady := True;
  if (WorkerCount<1) or (WorkerCount>64) or
     (Store=nil) or (Profiles=nil) or (Payload=nil) or (Transport=nil) or (Credentials=nil) or
     not Assigned(OsWaitOnValue) or not Assigned(OsWakeAllOnValue) or
     not Supports(Store,IMailOutboxSchedule,FSchedule) then
    raise EArgumentException.Create('Email worker runtime unavailable');
  FStore := Store;
  FClock := Clock;
  if FClock=nil then FClock := TMailSystemClock.Create;
  FStore.RecoverInterrupted(FClock.UtcSeconds);
  SetLength(FWorkers,WorkerCount);
  for I := Low(FWorkers) to High(FWorkers) do
    FWorkers[I] := TMailWorker.Create(Self,Profiles,Payload,Transport,Credentials);
  FCanStart := True;
end;

destructor TMailWorkerPool.Destroy;
var I: Integer;
begin
  if FAdmissionReady then RequestStop;
  Join;
  for I := Low(FWorkers) to High(FWorkers) do FWorkers[I].Free;
  FSchedule := nil;
  FStore := nil;
  if FAdmissionReady then DoneCriticalSection(FAdmission);
  inherited Destroy;
end;

procedure TMailWorkerPool.Start(Signal: TMailQueueChanged);
var I: Integer;
begin
  EnterCriticalSection(FAdmission);
  try
    if not FCanStart then raise EInvalidOpException.Create('Email worker pool already started or stopped');
    FCanStart := False;
    FSignal := Signal;
    InterlockedExchange(FState,Ord(mwsRunning));
    for I := Low(FWorkers) to High(FWorkers) do
    begin
      FWorkers[I].Start;
      Inc(FStarted);
    end;
  finally LeaveCriticalSection(FAdmission); end;
end;

function TMailWorkerPool.TryClaim(out Claim: TMailClaim): Boolean;
begin
  {$ifdef EMAIL_NATIVE_TESTS}
  if Assigned(FBeforeClaim) then FBeforeClaim;
  {$endif}
  EnterCriticalSection(FAdmission);
  try
    Result := (State=mwsRunning) and FStore.Claim(FClock.UtcSeconds,Claim);
  finally LeaveCriticalSection(FAdmission); end;
end;

procedure TMailWorkerPool.SetUnavailable(Faulted: Boolean);
var ChangedToFault: Boolean;
begin
  EnterCriticalSection(FAdmission);
  try
    FCanStart := False;
    ChangedToFault := Faulted and (State<>mwsFaulted);
    if ChangedToFault then InterlockedExchange(FState,Ord(mwsFaulted))
    else if State=mwsRunning then InterlockedExchange(FState,Ord(mwsStopped));
  finally LeaveCriticalSection(FAdmission); end;
  if Assigned(OsWakeAllOnValue) then Wake;
  if ChangedToFault then
    Invalidate;
end;

procedure TMailWorkerPool.RequestStop;
begin
  SetUnavailable(False);
end;

procedure TMailWorkerPool.Join;
var I: Integer;
begin
  for I := 0 to FStarted-1 do FWorkers[I].WaitFor;
  FStarted := 0;
end;

function TMailWorkerPool.State: TMailQueueServiceState;
begin
  Result := TMailQueueServiceState(InterlockedCompareExchange(FState,0,0));
end;

procedure TMailWorkerPool.Wake;
begin
  LockedAdd32(FGeneration,1);
  OsWakeAllOnValue(@FGeneration);
end;

procedure TMailWorkerPool.Invalidate;
begin
  if not Assigned(FSignal) then Exit;
  try FSignal;
  except
    // A best-effort observer is not the authoritative durable state.
    on Exception do begin end;
  end;
end;

procedure TMailWorkerPool.Enqueued;
begin
  Wake;
  Invalidate;
end;

end.
