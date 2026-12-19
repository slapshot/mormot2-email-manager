unit email.oracle.peer;

{$mode delphi}{$H+}

interface

uses
  SysUtils, Classes, BaseUnix, Sockets, Base64, mormot.core.base,
  mormot.lib.openssl11;

type
  EOracleError = class(Exception);

  TOraclePeer = class
  private
    fListener, fClient: integer;
    fPort: word;
    fContext: PSSL_CTX;
    fSsl: PSSL;
    procedure Upgrade;
    procedure Send(const Data: RawByteString);
    function ReadLine: RawByteString;
    procedure Expect(const Command: RawByteString);
    procedure Connect;
    procedure CloseClient;
  public
    constructor Create(const Cert, Key: string);
    destructor Destroy; override;
    function Exchange(const Mode, Scenario: string): RawByteString;
    property Port: word read fPort;
  end;

procedure RequireOracle(Condition: boolean; const Message: string);
procedure ParseHtmlMessage(const Wire: RawByteString;
  out MessageId, Subject, Body: RawByteString);

implementation

const
  EOL = #13#10;

procedure RequireOracle(Condition: boolean; const Message: string);
begin
  if not Condition then
    raise EOracleError.Create(Message);
end;

constructor TOraclePeer.Create(const Cert, Key: string);
var
  address: TInetSockAddr;
  size: TSockLen;
begin
  inherited Create;
  fListener := -1;
  fClient := -1;
  RequireOracle(OpenSslInitialize, 'OpenSSL unavailable');
  fContext := SSL_CTX_new(TLS_server_method);
  RequireOracle(fContext <> nil, 'TLS context');
  RequireOracle(SSL_CTX_set_min_proto_version(fContext, TLS1_2_VERSION) = 1,
    'TLS minimum version');
  RequireOracle(SSL_CTX_use_certificate_file(fContext, PUtf8Char(Cert),
    SSL_FILETYPE_PEM) = 1, 'fixture certificate');
  RequireOracle(SSL_CTX_use_PrivateKey_file(fContext, PUtf8Char(Key),
    SSL_FILETYPE_PEM) = 1, 'fixture key');
  RequireOracle(SSL_CTX_check_private_key(fContext) = 1, 'fixture key mismatch');
  fListener := fpSocket(AF_INET, SOCK_STREAM, 0);
  RequireOracle(fListener >= 0, 'listener socket');
  FillChar(address, SizeOf(address), 0);
  address.sin_family := AF_INET;
  address.sin_addr := StrToNetAddr('127.0.0.1');
  address.sin_port := 0;
  RequireOracle(fpBind(fListener, @address, SizeOf(address)) = 0, 'loopback bind');
  RequireOracle(fpListen(fListener, 1) = 0, 'listen');
  size := SizeOf(address);
  RequireOracle(fpGetSockName(fListener, @address, @size) = 0, 'listener port');
  fPort := Ntohs(address.sin_port);
  RequireOracle(fPort <> 0, 'ephemeral port');
  RequireOracle(fpFcntl(fListener, F_SETFL, O_NONBLOCK) = 0, 'listener nonblocking');
end;

procedure TOraclePeer.CloseClient;
begin
  if fSsl <> nil then
  begin
    SSL_free(fSsl);
    fSsl := nil;
  end;
  if fClient >= 0 then
  begin
    fpClose(fClient);
    fClient := -1;
  end;
end;

destructor TOraclePeer.Destroy;
begin
  CloseClient;
  if fListener >= 0 then
    fpClose(fListener);
  if fContext <> nil then
    SSL_CTX_free(fContext);
  inherited Destroy;
end;

procedure TOraclePeer.Connect;
var
  deadline: QWord;
  limit: TTimeVal;
begin
  deadline := GetTickCount64 + 8000;
  repeat
    fClient := fpAccept(fListener, nil, nil);
    if fClient >= 0 then
      break;
    RequireOracle((fpGetErrNo = ESysEAgain) or (fpGetErrNo = ESysEIntr),
      'accept failed');
    Sleep(5);
  until GetTickCount64 >= deadline;
  RequireOracle(fClient >= 0, 'accept deadline');
  RequireOracle(fpFcntl(fClient, F_SETFL, 0) = 0, 'blocking peer');
  limit.tv_sec := 5;
  limit.tv_usec := 0;
  RequireOracle(fpSetSockOpt(fClient, SOL_SOCKET, SO_RCVTIMEO, @limit,
    SizeOf(limit)) = 0, 'receive deadline');
  RequireOracle(fpSetSockOpt(fClient, SOL_SOCKET, SO_SNDTIMEO, @limit,
    SizeOf(limit)) = 0, 'send deadline');
end;

procedure TOraclePeer.Upgrade;
begin
  fSsl := SSL_new(fContext);
  RequireOracle(fSsl <> nil, 'TLS session');
  RequireOracle(SSL_set_fd(fSsl, fClient) = 1, 'TLS socket');
  RequireOracle(SSL_accept(fSsl) = 1, 'TLS accept');
end;

procedure TOraclePeer.Send(const Data: RawByteString);
var
  offset, n: integer;
begin
  offset := 1;
  while offset <= Length(Data) do
  begin
    if fSsl = nil then
      n := fpSend(fClient, @Data[offset], Length(Data) - offset + 1, MSG_NOSIGNAL)
    else
      n := SSL_write(fSsl, @Data[offset], Length(Data) - offset + 1);
    RequireOracle(n > 0, 'peer reply failed');
    Inc(offset, n);
  end;
end;

function TOraclePeer.ReadLine: RawByteString;
var
  c: AnsiChar;
  n: integer;
  deadline: QWord;
begin
  result := '';
  deadline := GetTickCount64 + 5000;
  repeat
    RequireOracle(GetTickCount64 < deadline, 'SMTP line deadline');
    if fSsl = nil then
      n := fpRecv(fClient, @c, 1, 0)
    else
      n := SSL_read(fSsl, @c, 1);
    RequireOracle(n = 1, 'unexpected SMTP EOF or deadline');
    result := result + c;
    RequireOracle(Length(result) <= 4096, 'SMTP line bound');
  until (Length(result) >= 2) and (Copy(result, Length(result)-1, 2) = EOL);
end;

procedure TOraclePeer.Expect(const Command: RawByteString);
begin
  // Never report actual command bytes: AUTH is synthetic but still secret-shaped.
  RequireOracle(ReadLine = Command + EOL, 'unexpected SMTP command');
end;

function TOraclePeer.Exchange(const Mode, Scenario: string): RawByteString;
var
  row: RawByteString;
begin
  result := '';
  RequireOracle((Mode = 'implicit') or (Mode = 'starttls'), 'invalid TLS mode');
  Connect;
  try
    if Mode = 'implicit' then
      Upgrade;
    Send('220 fixture' + EOL);
    Expect('EHLO fixture.invalid');
    if Mode = 'starttls' then
    begin
      Send('250-fixture' + EOL + '250 STARTTLS' + EOL);
      Expect('STARTTLS');
      Send('220 ready' + EOL);
      Upgrade;
      Expect('EHLO fixture.invalid');
    end;
    Send('250-fixture' + EOL + '250 AUTH PLAIN' + EOL);
    Expect('AUTH PLAIN ' + EncodeStringBase64(#0'fixture-user'#0'fixture-password'));
    Send('235 authenticated' + EOL);
    Expect('MAIL FROM:<sender@fixture.invalid>');
    Send('250 ok' + EOL);
    Expect('RCPT TO:<receiver@fixture.invalid>');
    Send('250 ok' + EOL);
    Expect('DATA');
    Send('354 go' + EOL);
    repeat
      row := ReadLine;
      if row = '.' + EOL then
        break;
      if Copy(row, 1, 2) = '..' then
        Delete(row, 1, 1)
      else
        RequireOracle(row[1] <> '.', 'invalid dot transparency');
      result := result + row;
      RequireOracle(Length(result) <= 32768, 'MIME size bound');
    until false;
    if Scenario = 'uncertain' then
      exit;
    if Scenario = 'rejected' then
      Send('550 rejected' + EOL)
    else if Scenario = 'retry' then
      Send('451 temporary' + EOL)
    else
    begin
      RequireOracle((Scenario = 'accepted') or (Scenario = 'crash'), 'scenario');
      Send('250 accepted' + EOL);
      Expect('QUIT');
      // The client is permitted to close immediately after its one-shot QUIT.
      try
        Send('221 bye' + EOL);
      except
        on E: EOracleError do
          ; // a final reply is not part of the accepted DATA outcome
      end;
    end;
  finally
    CloseClient;
  end;
end;

function StrictBase64(const Encoded: RawByteString): RawByteString;
var
  i: integer;
begin
  RequireOracle((Encoded <> '') and (Length(Encoded) mod 4 = 0), 'base64 length');
  for i := 1 to Length(Encoded) do
    RequireOracle(Encoded[i] in ['A'..'Z','a'..'z','0'..'9','+','/','='],
      'invalid base64 alphabet');
  result := DecodeStringBase64(Encoded);
  RequireOracle(EncodeStringBase64(result) = Encoded, 'noncanonical base64');
end;

procedure ParseHtmlMessage(const Wire: RawByteString;
  out MessageId, Subject, Body: RawByteString);
var
  separator, i, colon, index: integer;
  headers, rows: TStringList;
  line, key, value, encoded, contentType, transfer, version: RawByteString;
begin
  // Fixture contract: a single HTML entity, no multipart or attachments.
  // Independently unfold headers and decode transfer encoding using FPC, not
  // the SMTP composer's helper or product code.
  MessageId := '';
  Subject := '';
  Body := '';
  contentType := '';
  transfer := '';
  version := '';
  separator := Pos(EOL + EOL, Wire);
  RequireOracle(separator > 0, 'missing MIME separator');
  headers := TStringList.Create;
  rows := TStringList.Create;
  try
    rows.Text := Copy(Wire, 1, separator - 1);
    index := -1;
    for i := 0 to rows.Count - 1 do
    begin
      line := rows[i];
      RequireOracle(line <> '', 'empty MIME header');
      if line[1] in [' ', #9] then
      begin
        RequireOracle(index >= 0, 'orphan folded header');
        headers[index] := headers[index] + ' ' + Trim(line);
      end
      else
        index := headers.Add(line);
    end;
    headers.NameValueSeparator := ':';
    for i := 0 to headers.Count - 1 do
    begin
      line := headers[i];
      colon := Pos(':', line);
      RequireOracle(colon > 1, 'invalid MIME header');
      key := LowerCase(Copy(line, 1, colon-1));
      value := Trim(Copy(line, colon+1, MaxInt));
      if key = 'message-id' then
      begin
        RequireOracle((MessageId = '') and (Length(value) > 2) and
          (value[1] = '<') and (value[Length(value)] = '>'), 'message ID header');
        MessageId := Copy(value, 2, Length(value)-2);
      end
      else if key = 'subject' then
      begin
        RequireOracle((Subject = '') and (Copy(value,1,10) = '=?UTF-8?B?') and
          (Copy(value,Length(value)-1,2) = '?='), 'subject encoded word');
        Subject := StrictBase64(Copy(value,11,Length(value)-12));
      end
      else if key = 'content-type' then
      begin
        RequireOracle(contentType = '', 'duplicate content type');
        contentType := LowerCase(value);
      end
      else if key = 'content-transfer-encoding' then
      begin
        RequireOracle(transfer = '', 'duplicate transfer encoding');
        transfer := LowerCase(value);
      end
      else if key = 'mime-version' then
      begin
        RequireOracle(version = '', 'duplicate MIME version');
        version := value;
      end;
    end;
    RequireOracle((MessageId <> '') and (Subject <> '') and (version = '1.0') and
      (contentType = 'text/html; charset=utf-8') and (transfer = 'base64'),
      'MIME HTML headers');
    rows.Text := Copy(Wire, separator + 4, MaxInt);
    encoded := '';
    for i := 0 to rows.Count - 1 do
    begin
      RequireOracle((rows[i] <> '') and (Length(rows[i]) <= 76), 'base64 line');
      encoded := encoded + rows[i];
    end;
    Body := StrictBase64(encoded);
  finally
    rows.Free;
    headers.Free;
  end;
end;

end.
