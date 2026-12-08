{ Esito bounded di validazione. Chiavi e codici appartengono al contratto
  applicativo e non contengono valori ricevuti da utenti. }
unit mormot.ext.email.validation;

{$mode delphi}{$H+}

interface

const
  VALIDATION_MAX_ISSUES = 16;

type
  /// Chiave del campo e codice stabile, senza testo localizzato.
  TValidationIssue = record
    FieldKey, Code: string;
  end;

  /// Valore per comando. La copia possiede i riferimenti alle stringhe
  /// immutabili. Gli errori eccedenti non sostituiscono quelli conservati.
  TValidationResult = record
  private
    FIssues: array[0..VALIDATION_MAX_ISSUES-1] of TValidationIssue;
    FCount: Integer;
    FOverflow: Boolean;
  public
    procedure Add(const FieldKey, Code: string);
    function IsValid: Boolean;
    function IssueAt(Index: Integer): TValidationIssue;
    function FirstCode(const FieldKey: string): string;
    property Count: Integer read FCount;
    property Overflow: Boolean read FOverflow;
  end;

  PValidationResult = ^TValidationResult;

implementation

uses SysUtils;

procedure TValidationResult.Add(const FieldKey, Code: string);
begin
  if FCount=VALIDATION_MAX_ISSUES then
  begin
    FOverflow := True;
    Exit;
  end;
  FIssues[FCount].FieldKey := FieldKey;
  FIssues[FCount].Code := Code;
  Inc(FCount);
end;

function TValidationResult.IsValid: Boolean;
begin
  Result := FCount=0;
end;

function TValidationResult.IssueAt(Index: Integer): TValidationIssue;
begin
  if (Index<0) or (Index>=FCount) then
    raise EArgumentOutOfRangeException.Create('Validation issue index');
  Result := FIssues[Index];
end;

function TValidationResult.FirstCode(const FieldKey: string): string;
var I: Integer;
begin
  for I := 0 to FCount-1 do
    if FIssues[I].FieldKey=FieldKey then Exit(FIssues[I].Code);
  Result := '';
end;

end.
