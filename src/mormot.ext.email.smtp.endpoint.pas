{ Policy di egress SMTP indipendente da GUI e persistenza.
  Risolve solo il profilo salvato; la connessione usa l'IPv4 verificato.
  Un'eccezione privata richiede configurazione locale esplicita. }
unit mormot.ext.email.smtp.endpoint;
{$mode delphi}{$H+}
interface
uses mormot.ext.email.core;
type
  TSmtpEndpointDecision = (sedDenied, sedUnresolved, sedAllowed);
  TMailEndpoint = record
    Ip, Ehlo: RawByteString;
    Pinned: Boolean; // il canale verifica il pin con una risoluzione bounded
  end;

  /// Porta per la risoluzione di un singolo IPv4.
  ISmtpAddressResolver = interface
    ['{F2826B22-0C97-4C75-A6C8-655967D82061}']
    function Resolve(const Host: RawByteString; Deadline: QWord): RawByteString;
  end;

  /// Strategy immutabile e condivisibile fra i worker.
  ISmtpEndpointPolicy = interface
    ['{073C069E-A8CF-4BC2-8E1B-A55673809E6E}']
    function Authorize(const Profile: TMailProfile; Deadline: QWord;
      out Endpoint: TMailEndpoint): TSmtpEndpointDecision;
  end;

  TFixedSmtpEndpointPolicy = class(TInterfacedObject,ISmtpEndpointPolicy)
  private
    FHost, FIp, FEhlo: RawByteString;
    FPort: Word;
  public
    constructor Create(const Host, Ip, Ehlo: RawByteString; Port: Word);
    function Authorize(const Profile: TMailProfile; Deadline: QWord;
      out Endpoint: TMailEndpoint): TSmtpEndpointDecision;
  end;

  /// Default: submission pubblica 465/587; DNS risolto a ogni tentativo.
  TPublicSmtpEndpointPolicy = class(TInterfacedObject,ISmtpEndpointPolicy)
  private
    FResolver: ISmtpAddressResolver;
    FException: ISmtpEndpointPolicy;
    FEhlo: RawByteString;
  public
    constructor Create(const Ehlo: RawByteString;
      const Resolver: ISmtpAddressResolver = nil;
      const ExplicitException: ISmtpEndpointPolicy = nil);
    function Authorize(const Profile: TMailProfile; Deadline: QWord;
      out Endpoint: TMailEndpoint): TSmtpEndpointDecision;
  end;

/// Abilitato soltanto nell'eseguibile separato per fixture TLS loopback.
function SmtpLoopbackFixture(const Host, Ip: RawByteString): Boolean;
function PublicSmtpIPv4(const Value: RawByteString): Boolean;
function DefaultSmtpEhlo: RawByteString;

implementation
uses SysUtils, StrUtils, Unix, mormot.ext.smtp.endpoint, mormot.ext.smtp.dns;
type
  TMormotSmtpAddressResolver = class(TInterfacedObject,ISmtpAddressResolver)
  public
    function Resolve(const Host: RawByteString; Deadline: QWord): RawByteString;
  end;

function TMormotSmtpAddressResolver.Resolve(const Host: RawByteString; Deadline: QWord): RawByteString;
begin
  Result := ResolveSmtpIPv4(Host,Deadline);
end;

function DefaultSmtpEhlo: RawByteString;
begin
  Result := RawByteString(Unix.GetHostName);
  if not ValidSmtpHost(Result) then Result := 'email.invalid';
end;

function SmtpLoopbackFixture(const Host, Ip: RawByteString): Boolean;
begin
  {$ifdef EMAIL_SMTP_RUNTIME_FIXTURE}
  Result := (Host='localhost') and (Ip='127.0.0.1');
  {$else}
  Result := False;
  {$endif}
end;

function PublicSmtpIPv4(const Value: RawByteString): Boolean;
var O: array[0..3] of Integer; I, N: Integer;
begin
  Result := False;
  if not ValidSmtpIPv4(Value,False) then Exit;
  FillChar(O,SizeOf(O),0);
  N := 0;
  for I := 1 to Length(Value) do
    if Value[I]='.' then Inc(N)
    else O[N] := O[N]*10+Ord(Value[I])-Ord('0');
  // Special-use ranges denied in addition to the native endpoint checks.
  if (O[0]=10) or (O[0]=127) or
    ((O[0]=100) and (O[1]>=64) and (O[1]<=127)) or
    ((O[0]=172) and (O[1]>=16) and (O[1]<=31)) or
    ((O[0]=192) and ((O[1]=168) or
      ((O[1]=0) and ((O[2]=0) or (O[2]=2))) or
      ((O[1]=88) and (O[2]=99)))) or
    ((O[0]=198) and ((O[1]=18) or (O[1]=19) or
      ((O[1]=51) and (O[2]=100)))) or
    ((O[0]=203) and (O[1]=0) and (O[2]=113)) then Exit;
  Result := True;
end;

function PublicHost(const Host: RawByteString): Boolean;
var H: string;
begin
  H := LowerCase(string(Host));
  Result := ValidSmtpHost(Host) and (Pos('.',H)>0) and
    not EndsText('.invalid',H) and not EndsText('.localhost',H) and
    not EndsText('.local',H) and not EndsText('.test',H) and
    not EndsText('.example',H) and not EndsText('.onion',H) and
    not EndsText('.internal',H) and not EndsText('.home.arpa',H);
end;

constructor TFixedSmtpEndpointPolicy.Create(const Host, Ip, Ehlo: RawByteString;
  Port: Word);
begin
  inherited Create;
  if not ValidSmtpHost(Host) or (not ValidSmtpIPv4(Ip,False) and not SmtpLoopbackFixture(Host,Ip)) or
     not ValidSmtpHost(Ehlo) or (Port=0) then
    raise Exception.Create('Invalid approved SMTP endpoint');
  {$ifdef EMAIL_SMTP_RUNTIME_FIXTURE}
  if not SmtpLoopbackFixture(Host,Ip) then
    raise Exception.Create('SMTP fixture requires loopback');
  {$endif}
  FHost := Host; FIp := Ip; FEhlo := Ehlo; FPort := Port;
end;

function TFixedSmtpEndpointPolicy.Authorize(const Profile: TMailProfile; Deadline: QWord;
  out Endpoint: TMailEndpoint): TSmtpEndpointDecision;
begin
  Endpoint := Default(TMailEndpoint);
  if not SameText(Profile.Host,string(FHost)) or (Profile.Port<>FPort) then
    Exit(sedDenied);
  Endpoint.Ip := FIp; Endpoint.Ehlo := FEhlo; Endpoint.Pinned := True;
  Result := sedAllowed;
end;

constructor TPublicSmtpEndpointPolicy.Create(const Ehlo: RawByteString;
  const Resolver: ISmtpAddressResolver; const ExplicitException: ISmtpEndpointPolicy);
begin
  inherited Create;
  if not ValidSmtpHost(Ehlo) then raise Exception.Create('Invalid SMTP EHLO');
  FEhlo := Ehlo;
  FResolver := Resolver;
  if FResolver=nil then FResolver := TMormotSmtpAddressResolver.Create;
  FException := ExplicitException;
end;

function TPublicSmtpEndpointPolicy.Authorize(const Profile: TMailProfile; Deadline: QWord;
  out Endpoint: TMailEndpoint): TSmtpEndpointDecision;
{$ifndef EMAIL_SMTP_RUNTIME_FIXTURE}
var Ip: RawByteString;
{$endif}
begin
  Endpoint := Default(TMailEndpoint);
  if FException<>nil then
  begin
    Result := FException.Authorize(Profile,Deadline,Endpoint);
    if Result<>sedDenied then Exit;
  end;
  Endpoint := Default(TMailEndpoint);
  {$ifdef EMAIL_SMTP_RUNTIME_FIXTURE}
  // L'eseguibile di fixture effettua soltanto submission espressamente
  // configurata sul relay locale. Non risolve endpoint pubblici.
  Exit(sedDenied);
  {$else}
  if ((Profile.Port<>465) and (Profile.Port<>587)) or
     not PublicHost(RawByteString(Profile.Host)) then Exit(sedDenied);
  Ip := FResolver.Resolve(RawByteString(Profile.Host),Deadline);
  if Ip='' then Exit(sedUnresolved);
  if not PublicSmtpIPv4(Ip) then Exit(sedDenied);
  Endpoint.Ip := Ip; Endpoint.Ehlo := FEhlo;
  Result := sedAllowed;
  {$endif}
end;
end.
