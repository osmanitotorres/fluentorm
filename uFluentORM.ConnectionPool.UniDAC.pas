{******************************************************************************}
{                                                                              }
{  FluentORM                                                                   }
{  --------------------------------------------------------------------------  }
{  Minimalist and high-performance Micro ORM for Delphi                        }
{                                                                              }
{  Author: Osmanito Torres                                                     }
{                                                                              }
{  Description:                                                                }
{    FluentORM is a lightweight and efficient micro-ORM designed to provide    }
{    type-safe CRUD operations, SQL generation, and metadata-based mapping     }
{    for Delphi applications. It emphasizes simplicity, performance, and       }
{    explicit behavior over hidden abstractions.                               }
{                                                                              }
{    The framework includes:                                                   }
{      - Fluent SQL Builder                                                    }
{      - Generic Repository pattern                                            }
{      - Metadata caching via RTTI                                             }
{      - Transaction support                                                   }
{      - Multi-database dialect handling                                       }
{                                                                              }
{  Disclaimer:                                                                 }
{    This software is provided "as is", without warranty of any kind,          }
{    express or implied, including but not limited to the warranties of        }
{    merchantability, fitness for a particular purpose and noninfringement.    }
{                                                                              }
{    The author assumes no responsibility or liability for any damages         }
{    arising from the use of this component in any environment, including      }
{    production systems. Use at your own risk.                                 }
{                                                                              }
{  Notes:                                                                      }
{    This component was designed with a minimalist philosophy and does not     }
{    aim to replicate the complexity of full-scale ORM frameworks.             }
{                                                                              }
{******************************************************************************}
unit uFluentORM.ConnectionPool.UniDAC;

{ Fabrica de conexoes UniDAC com pool, para servidores multithread (Horse,
  DataSnap, servicos). Equivalente ao uFluentORM.ConnectionPool.FireDAC.

  O pool e o nativo do UniDAC (TUniConnection.Pooling): conexoes com a mesma
  configuracao compartilham o mesmo pool, entao criar e liberar uma
  TUniConnection por requisicao e barato.

  Uso:
    var
      Params: TStringList;
      Factory: IUniDACConnectionFactory;   // crie uma vez (ex.: ao iniciar o servidor)
      Exec: ISQLExecutor;                  // um por requisicao
    begin
      Params := TStringList.Create;
      try
        Params.Values['ProviderName'] := 'SQL Server';
        Params.Values['Server'] := 'localhost';
        Params.Values['Database'] := 'MinhaBase';
        Params.Values['SQL Server.Authentication'] := 'auWindows';
        Factory := TUniDACPooledConnectionFactory.Create(Params, TUniDACPoolOptions.Default);
      finally
        Params.Free;
      end;
      ...
      Exec := TUniDACSQLExecutor.CreateFromFactory(Factory);
      Repo := TRepository<TClienteDTO>.Create(Exec);

  Parametros reconhecidos em ABaseParams:
    ProviderName (obrigatorio: 'SQL Server', 'MySQL', 'PostgreSQL', 'InterBase', 'SQLite'...)
    Server, Port, Database, Username (ou User_Name), Password
    Qualquer opcao especifica do provider no formato "<Provider>.<Opcao>=valor",
    copiada para TUniConnection.SpecificOptions, ex.:
      SQL Server.Authentication=auWindows
      SQL Server.Provider=prMSOLEDB
      SQL Server.ApplicationName=MinhaApi
      MySQL.Direct=True

  Requisitos: UniDAC instalado e a unit do provider declarada no projeto
  (ex.: SQLServerUniProvider). Assim como o executor UniDAC, esta unit NAO
  faz parte do build.bat.

  SQL Server com provider OLE DB (prAuto/prMSOLEDB/prNativeClient): o COM
  precisa estar iniciado na thread que abre a conexao (CoInitializeEx).
  Em threads de servidor, inicie o COM no inicio da requisicao ou use o
  provider prDirect, que nao usa COM. }

interface

uses
  System.SysUtils,
  System.Classes,
  Uni,
  uFluentORM.Executor.UniDAC;

type
  TUniDACPoolOptions = record
    /// <summary> Liga o pool do UniDAC (TUniConnection.Pooling). </summary>
    Pooled: Boolean;
    /// <summary> Conexoes mantidas abertas no pool mesmo sem uso. </summary>
    MinPoolSize: Integer;
    /// <summary> Maximo de conexoes no pool. </summary>
    MaxPoolSize: Integer;
    /// <summary> Tempo de vida da conexao em ms (0 = sem limite). </summary>
    ConnectionLifetime: Integer;
    /// <summary> Valida a conexao ao retira-la do pool (descarta conexoes quebradas). </summary>
    Validate: Boolean;
    class function Default: TUniDACPoolOptions; static;
  end;

  /// <summary> Ajuste opcional de cada conexao antes de abrir (ex.: opcoes extras). </summary>
  TUniDACConfigureProc = reference to procedure(AConnection: TUniConnection);

  TUniDACPooledConnectionFactory = class(TInterfacedObject, IUniDACConnectionFactory)
  private
    FParams: TStringList;
    FPoolOptions: TUniDACPoolOptions;
    FOnConfigure: TUniDACConfigureProc;
    procedure Configure(AConnection: TUniConnection);
  public
    constructor Create(const ABaseParams: TStrings;
      const APoolOptions: TUniDACPoolOptions); overload;
    constructor Create(const ABaseParams: TStrings;
      const APoolOptions: TUniDACPoolOptions;
      const AOnConfigure: TUniDACConfigureProc); overload;
    destructor Destroy; override;
    /// <summary>
    /// Cria e abre uma conexao (vinda do pool quando Pooled = True).
    /// Quem chama passa a ser o dono e deve libera-la (o executor criado
    /// com CreateFromFactory faz isso).
    /// </summary>
    function CreateConnection: TUniConnection;
    property PoolOptions: TUniDACPoolOptions read FPoolOptions;
  end;

implementation

{ TUniDACPoolOptions }

class function TUniDACPoolOptions.Default: TUniDACPoolOptions;
begin
  Result.Pooled := True;
  Result.MinPoolSize := 0;
  Result.MaxPoolSize := 50;
  Result.ConnectionLifetime := 0;
  Result.Validate := True;
end;

{ TUniDACPooledConnectionFactory }

constructor TUniDACPooledConnectionFactory.Create(const ABaseParams: TStrings;
  const APoolOptions: TUniDACPoolOptions);
begin
  Create(ABaseParams, APoolOptions, nil);
end;

constructor TUniDACPooledConnectionFactory.Create(const ABaseParams: TStrings;
  const APoolOptions: TUniDACPoolOptions; const AOnConfigure: TUniDACConfigureProc);
begin
  inherited Create;
  if not Assigned(ABaseParams) then
    raise Exception.Create('ABaseParams cannot be nil.');
  if Trim(ABaseParams.Values['ProviderName']) = '' then
    raise Exception.Create('ProviderName is required in connection params for UniDAC pooled factory.');
  if (APoolOptions.MaxPoolSize > 0) and (APoolOptions.MinPoolSize > APoolOptions.MaxPoolSize) then
    raise Exception.Create('MinPoolSize cannot be greater than MaxPoolSize.');
  FParams := TStringList.Create;
  FParams.Assign(ABaseParams);
  FPoolOptions := APoolOptions;
  FOnConfigure := AOnConfigure;
end;

destructor TUniDACPooledConnectionFactory.Destroy;
begin
  FParams.Free;
  inherited;
end;

procedure TUniDACPooledConnectionFactory.Configure(AConnection: TUniConnection);
var
  I: Integer;
  Name, Value, Provider: string;
begin
  Provider := Trim(FParams.Values['ProviderName']);
  AConnection.LoginPrompt := False;
  AConnection.ProviderName := Provider;

  for I := 0 to FParams.Count - 1 do
  begin
    Name := Trim(FParams.Names[I]);
    Value := FParams.ValueFromIndex[I];
    if Name = '' then
      Continue;
    if SameText(Name, 'ProviderName') then
      Continue
    else if SameText(Name, 'Server') then
      AConnection.Server := Value
    else if SameText(Name, 'Port') then
    begin
      if StrToIntDef(Value, 0) > 0 then
        AConnection.Port := StrToInt(Value);
    end
    else if SameText(Name, 'Database') then
      AConnection.Database := Value
    else if SameText(Name, 'Username') or SameText(Name, 'User_Name') then
      AConnection.Username := Value
    else if SameText(Name, 'Password') then
      AConnection.Password := Value
    else if Pos('.', Name) > 0 then
      // opcao especifica do provider: "SQL Server.Authentication", "MySQL.Direct"...
      AConnection.SpecificOptions.Values[Name] := Value
    else
      raise Exception.CreateFmt('Unknown UniDAC connection parameter "%s". ' +
        'Use Server, Port, Database, Username, Password or "<Provider>.<Option>".', [Name]);
  end;

  // Mesmos padroes do TUniDACSQLExecutor.CreateConnected, quando nao informados.
  if SameText(Provider, 'MySQL') then
  begin
    if AConnection.SpecificOptions.Values['MySQL.Direct'] = '' then
      AConnection.SpecificOptions.Values['MySQL.Direct'] := 'True';
    if AConnection.SpecificOptions.Values['MySQL.UseUnicode'] = '' then
      AConnection.SpecificOptions.Values['MySQL.UseUnicode'] := 'True';
  end
  else if SameText(Provider, 'PostgreSQL') then
  begin
    if AConnection.SpecificOptions.Values['PostgreSQL.UseUnicode'] = '' then
      AConnection.SpecificOptions.Values['PostgreSQL.UseUnicode'] := 'True';
  end;

  AConnection.Pooling := FPoolOptions.Pooled;
  if FPoolOptions.Pooled then
  begin
    if FPoolOptions.MaxPoolSize > 0 then
      AConnection.PoolingOptions.MaxPoolSize := FPoolOptions.MaxPoolSize;
    AConnection.PoolingOptions.MinPoolSize := FPoolOptions.MinPoolSize;
    AConnection.PoolingOptions.ConnectionLifetime := FPoolOptions.ConnectionLifetime;
    AConnection.PoolingOptions.Validate := FPoolOptions.Validate;
  end;

  if Assigned(FOnConfigure) then
    FOnConfigure(AConnection);
end;

function TUniDACPooledConnectionFactory.CreateConnection: TUniConnection;
begin
  Result := TUniConnection.Create(nil);
  try
    Configure(Result);
    Result.Connect;
  except
    Result.Free;
    raise;
  end;
end;

end.
