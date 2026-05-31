# Hypervisor Control Tool

Ferramenta simples para ativar, desativar e consultar o status do Hypervisor no Windows por uma interface grafica.

## O que melhorou no sistema

- Elevacao automatica para administrador
- Consulta de status com tratamento de erro
- Botoes habilitados de acordo com o estado atual
- Botao de atualizacao manual
- Confirmacao antes de ativar ou desativar
- Aviso de impacto para WSL2, Docker Desktop, Hyper-V, VMware, VirtualBox e emuladores
- Estado "aguardando reinicio" apos uma alteracao
- Botao para reiniciar o computador quando houver mudanca pendente
- Log simples em `%LOCALAPPDATA%\HypervisorControl\hypervisor-control.log`
- Interface visual mais organizada

## Requisitos

- Windows 10 ou Windows 11
- PowerShell 5.1 ou superior
- Permissao de administrador
- Modulo `ps2exe` para gerar o `.exe`

## Executar o script

```powershell
powershell -ExecutionPolicy Bypass -File .\hypervisor-control.ps1
```

## Gerar o `.exe`

Se o modulo ainda nao estiver instalado:

```powershell
Install-Module ps2exe -Scope CurrentUser
```

Para gerar o executavel sem console:

```powershell
Invoke-PS2EXE `
  -InputFile .\hypervisor-control.ps1 `
  -OutputFile .\hypervisor-control.exe `
  -NoConsole `
  -Title "Controle do Hypervisor" `
  -Description "Ativa ou desativa o Hypervisor do Windows" `
  -Company "Local" `
  -Product "Hypervisor Control" `
  -Version "1.1.0"
```

## Comandos usados internamente

Para ativar:

```powershell
bcdedit /set hypervisorlaunchtype auto
```

Para desativar:

```powershell
bcdedit /set hypervisorlaunchtype off
```

Depois da mudanca, e necessario reiniciar o computador.

## Arquivos locais

O app grava dados somente no perfil do usuario:

```text
%LOCALAPPDATA%\HypervisorControl\state.json
%LOCALAPPDATA%\HypervisorControl\hypervisor-control.log
```

O arquivo `state.json` serve para indicar que existe uma alteracao aguardando reinicializacao. Depois que o Windows reinicia, o app remove esse estado automaticamente.

## Observacoes

- Docker Desktop, Hyper-V e WSL2 dependem do Hypervisor ativo
- VirtualBox, VMware e alguns emuladores podem exigir o Hypervisor desativado, dependendo da configuracao
- O app so reinicia o PC se o usuario confirmar essa acao
