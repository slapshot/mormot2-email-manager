{ Canonical non-zero lowercase UUID identifiers for durable mail records. }
unit mormot.ext.email.identity;
{$mode delphi}{$H+}
interface
function ValidMailId(const Value: string): Boolean;
function NewMailId: string;
implementation
uses SysUtils;
function ValidMailId(const Value: string): Boolean;
var I: Integer;
begin
  Result := False;
  if Length(Value) <> 36 then Exit;
  for I := 1 to 36 do
    if I in [9,14,19,24] then
    begin
      if Value[I] <> '-' then Exit;
    end
    else if not (Value[I] in ['0'..'9','a'..'f']) then Exit;
  Result := Value <> '00000000-0000-0000-0000-000000000000';
end;

function NewMailId: string;
var G: TGUID;
begin
  if CreateGUID(G) <> 0 then
    raise Exception.Create('Cannot generate mail identity');
  Result := LowerCase(Copy(GUIDToString(G), 2, 36));
  if not ValidMailId(Result) then
    raise Exception.Create('Invalid generated mail identity');
end;
end.
