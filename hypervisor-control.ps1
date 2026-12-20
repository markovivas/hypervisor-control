Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms

$AppName = "Controle do Hypervisor"
$AppDataPath = Join-Path $env:LOCALAPPDATA "HypervisorControl"
$StateFile = Join-Path $AppDataPath "state.json"
$LogFile = Join-Path $AppDataPath "hypervisor-control.log"

function Initialize-AppStorage {
    if (-not (Test-Path -LiteralPath $AppDataPath)) {
        New-Item -Path $AppDataPath -ItemType Directory -Force | Out-Null
    }
}

function Write-AppLog {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Message
    )

    try {
        Initialize-AppStorage
        $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
        Add-Content -LiteralPath $LogFile -Value "$timestamp - $Message" -Encoding UTF8
    }
    catch {
        # Logging must never block the main action.
    }
}

function Get-LastBootTime {
    try {
        return (Get-CimInstance -ClassName Win32_OperatingSystem).LastBootUpTime
    }
    catch {
        return $null
    }
}

function Read-PendingState {
    try {
        if (-not (Test-Path -LiteralPath $StateFile)) {
            return $null
        }

        $state = Get-Content -LiteralPath $StateFile -Raw | ConvertFrom-Json
        $lastBoot = Get-LastBootTime

        if ($lastBoot -and $state.ChangeTime) {
            $changeTime = [datetime]$state.ChangeTime
            if ($lastBoot -gt $changeTime) {
                Remove-Item -LiteralPath $StateFile -Force -ErrorAction SilentlyContinue
                return $null
            }
        }

        return $state
    }
    catch {
        Remove-Item -LiteralPath $StateFile -Force -ErrorAction SilentlyContinue
        return $null
    }
}

function Save-PendingState {
    param(
        [Parameter(Mandatory = $true)]
        [string]$PreviousValue,

        [Parameter(Mandatory = $true)]
        [string]$TargetValue
    )

    try {
        Initialize-AppStorage
        $state = [ordered]@{
            PreviousValue = $PreviousValue
            TargetValue = $TargetValue
            ChangeTime = (Get-Date).ToString("o")
        }
        $state | ConvertTo-Json | Set-Content -LiteralPath $StateFile -Encoding UTF8
    }
    catch {
        Write-AppLog "Nao foi possivel salvar estado pendente: $($_.Exception.Message)"
    }
}

function Test-IsAdministrator {
    $currentIdentity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($currentIdentity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Restart-AsAdministrator {
    $scriptPath = $PSCommandPath
    $isExecutable = $false

    try {
        $currentProcessPath = [Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
        if ($currentProcessPath -and ([IO.Path]::GetExtension($currentProcessPath) -ieq ".exe") -and ($currentProcessPath -notmatch "\\powershell(_ise)?\.exe$")) {
            $scriptPath = $currentProcessPath
            $isExecutable = $true
        }
    }
    catch {
    }

    if (-not $scriptPath) {
        [System.Windows.Forms.MessageBox]::Show(
            "Nao foi possivel localizar o script para reiniciar como administrador.",
            $AppName,
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error
        ) | Out-Null
        exit
    }

    if ($isExecutable) {
        Start-Process -FilePath $scriptPath -Verb RunAs | Out-Null
    }
    else {
        Start-Process -FilePath "powershell.exe" -ArgumentList "-ExecutionPolicy Bypass -File `"$scriptPath`"" -Verb RunAs | Out-Null
    }

    exit
}

function Get-HypervisorStatus {
    try {
        $output = bcdedit 2>&1 | Out-String

        if ($LASTEXITCODE -ne 0) {
            return @{
                Code = "ERRO"
                Value = ""
                Label = "Erro ao consultar"
                Details = $output.Trim()
                Recommendation = "Verifique se o aplicativo foi aberto como administrador."
            }
        }

        if ($output -match '(?im)^\s*hypervisorlaunchtype\s+(\w+)') {
            switch ($matches[1].ToLowerInvariant()) {
                "auto" {
                    return @{
                        Code = "ATIVO"
                        Value = "auto"
                        Label = "Ativo"
                        Details = "Configurado para iniciar com o Windows."
                        Recommendation = "Ideal para WSL2, Docker Desktop e Hyper-V."
                    }
                }
                "off" {
                    return @{
                        Code = "DESATIVADO"
                        Value = "off"
                        Label = "Desativado"
                        Details = "Configurado para nao iniciar com o Windows."
                        Recommendation = "Pode ajudar em VMware, VirtualBox e emuladores que exigem isso."
                    }
                }
                default {
                    return @{
                        Code = "DESCONHECIDO"
                        Value = $matches[1]
                        Label = "Valor inesperado: $($matches[1])"
                        Details = "hypervisorlaunchtype $($matches[1])"
                        Recommendation = "Revise o valor antes de aplicar uma alteracao."
                    }
                }
            }
        }

        return @{
            Code = "DESCONHECIDO"
            Value = ""
            Label = "Nao encontrado no BCDEdit"
            Details = "A chave hypervisorlaunchtype nao apareceu na saida."
            Recommendation = "Voce ainda pode definir um novo valor manualmente."
        }
    }
    catch {
        return @{
            Code = "ERRO"
            Value = ""
            Label = "Falha ao consultar"
            Details = $_.Exception.Message
            Recommendation = "Tente abrir novamente como administrador."
        }
    }
}

function Set-HypervisorState {
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet("auto", "off")]
        [string]$Value
    )

    try {
        $output = bcdedit /set hypervisorlaunchtype $Value 2>&1 | Out-String

        if ($LASTEXITCODE -ne 0) {
            throw ($output.Trim())
        }

        Write-AppLog "Set hypervisorlaunchtype $Value - sucesso"
        return @{
            Success = $true
            Message = if ($Value -eq "auto") { "Hypervisor ativado." } else { "Hypervisor desativado." }
        }
    }
    catch {
        Write-AppLog "Set hypervisorlaunchtype $Value - erro: $($_.Exception.Message)"
        return @{
            Success = $false
            Message = $_.Exception.Message
        }
    }
}

function Show-RestartPrompt {
    $answer = [System.Windows.Forms.MessageBox]::Show(
        "A alteracao foi aplicada no boot.`n`nDeseja reiniciar o computador agora?",
        $AppName,
        [System.Windows.Forms.MessageBoxButtons]::YesNo,
        [System.Windows.Forms.MessageBoxIcon]::Question
    )

    if ($answer -eq [System.Windows.Forms.DialogResult]::Yes) {
        Write-AppLog "Reinicializacao solicitada pelo usuario"
        Start-Process -FilePath "shutdown.exe" -ArgumentList "/r /t 0" | Out-Null
    }
}

function New-Label {
    param(
        [string]$Text,
        [int]$Left,
        [int]$Top,
        [int]$Width,
        [int]$Height,
        [float]$Size = 9,
        [System.Drawing.FontStyle]$Style = [System.Drawing.FontStyle]::Regular
    )

    $label = New-Object System.Windows.Forms.Label
    $label.Text = $Text
    $label.Left = $Left
    $label.Top = $Top
    $label.Width = $Width
    $label.Height = $Height
    $label.Font = New-Object System.Drawing.Font("Segoe UI", $Size, $Style)
    return $label
}

if (-not (Test-IsAdministrator)) {
    Restart-AsAdministrator
}

Initialize-AppStorage
[System.Windows.Forms.Application]::EnableVisualStyles()

$form = New-Object System.Windows.Forms.Form
$form.Text = $AppName
$form.StartPosition = "CenterScreen"
$form.ClientSize = New-Object System.Drawing.Size(470, 310)
$form.FormBorderStyle = "FixedDialog"
$form.MaximizeBox = $false
$form.BackColor = [System.Drawing.Color]::FromArgb(246, 248, 250)
$form.TopMost = $true

try {
    $currentProcessPath = [Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
    $isExe = $currentProcessPath -and ([IO.Path]::GetExtension($currentProcessPath) -ieq ".exe") -and ($currentProcessPath -notmatch "\\powershell(_ise)?\.exe$")

    if ($isExe) {
        $form.Icon = [System.Drawing.Icon]::ExtractAssociatedIcon($currentProcessPath)
    }
    elseif ($PSCommandPath) {
        $iconPath = Join-Path (Split-Path -Parent $PSCommandPath) "hypervisor-control.ico"
        if (Test-Path -LiteralPath $iconPath) {
            $form.Icon = New-Object System.Drawing.Icon($iconPath)
        }
    }
}
catch {
    # Icone opcional: falha nao deve impedir a abertura.
}

$form.Add_Shown({
    $form.Activate()
    $form.BringToFront()
    $form.TopMost = $false
})

$headerPanel = New-Object System.Windows.Forms.Panel
$headerPanel.Left = 0
$headerPanel.Top = 0
$headerPanel.Width = 470
$headerPanel.Height = 74
$headerPanel.BackColor = [System.Drawing.Color]::FromArgb(31, 41, 55)

$titleLabel = New-Label "Hypervisor do Windows" 20 14 310 26 13 ([System.Drawing.FontStyle]::Bold)
$titleLabel.ForeColor = [System.Drawing.Color]::White
$subtitleLabel = New-Label "Controle rapido para WSL2, Docker, Hyper-V e virtualizadores." 20 42 420 20 9
$subtitleLabel.ForeColor = [System.Drawing.Color]::FromArgb(209, 213, 219)
$headerPanel.Controls.AddRange(@($titleLabel, $subtitleLabel))

$statusPanel = New-Object System.Windows.Forms.Panel
$statusPanel.Left = 18
$statusPanel.Top = 92
$statusPanel.Width = 434
$statusPanel.Height = 126
$statusPanel.BackColor = [System.Drawing.Color]::White
$statusPanel.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle

$statusCaptionLabel = New-Label "Status atual" 18 14 120 18 8 ([System.Drawing.FontStyle]::Bold)
$statusCaptionLabel.ForeColor = [System.Drawing.Color]::FromArgb(75, 85, 99)

$statusLabel = New-Label "Consultando..." 18 34 390 28 14 ([System.Drawing.FontStyle]::Bold)
$detailsLabel = New-Label "" 18 68 392 22 9
$detailsLabel.ForeColor = [System.Drawing.Color]::FromArgb(55, 65, 81)
$recommendationLabel = New-Label "" 18 92 392 24 9
$recommendationLabel.ForeColor = [System.Drawing.Color]::FromArgb(75, 85, 99)

$statusPanel.Controls.AddRange(@(
    $statusCaptionLabel,
    $statusLabel,
    $detailsLabel,
    $recommendationLabel
))

$enableButton = New-Object System.Windows.Forms.Button
$enableButton.Text = "Ativar"
$enableButton.Left = 18
$enableButton.Top = 236
$enableButton.Width = 102
$enableButton.Height = 34
$enableButton.Font = New-Object System.Drawing.Font("Segoe UI", 9, [System.Drawing.FontStyle]::Bold)

$disableButton = New-Object System.Windows.Forms.Button
$disableButton.Text = "Desativar"
$disableButton.Left = 130
$disableButton.Top = 236
$disableButton.Width = 102
$disableButton.Height = 34
$disableButton.Font = New-Object System.Drawing.Font("Segoe UI", 9, [System.Drawing.FontStyle]::Bold)

$refreshButton = New-Object System.Windows.Forms.Button
$refreshButton.Text = "Atualizar"
$refreshButton.Left = 242
$refreshButton.Top = 236
$refreshButton.Width = 96
$refreshButton.Height = 34

$restartButton = New-Object System.Windows.Forms.Button
$restartButton.Text = "Reiniciar"
$restartButton.Left = 348
$restartButton.Top = 236
$restartButton.Width = 102
$restartButton.Height = 34

$footerLabel = New-Label "Log: $LogFile" 18 282 434 18 8
$footerLabel.ForeColor = [System.Drawing.Color]::FromArgb(107, 114, 128)

$script:CurrentStatus = $null

$refreshStatus = {
    $status = Get-HypervisorStatus
    $pending = Read-PendingState
    $script:CurrentStatus = $status

    $statusLabel.Text = $status.Label
    $detailsLabel.Text = $status.Details
    $recommendationLabel.Text = $status.Recommendation
    $restartButton.Enabled = $false

    switch ($status.Code) {
        "ATIVO" {
            $statusLabel.ForeColor = [System.Drawing.Color]::ForestGreen
            $enableButton.Enabled = $false
            $disableButton.Enabled = $true
        }
        "DESATIVADO" {
            $statusLabel.ForeColor = [System.Drawing.Color]::Firebrick
            $enableButton.Enabled = $true
            $disableButton.Enabled = $false
        }
        default {
            $statusLabel.ForeColor = [System.Drawing.Color]::DarkGoldenrod
            $enableButton.Enabled = $true
            $disableButton.Enabled = $true
        }
    }

    if ($pending) {
        $targetLabel = if ($pending.TargetValue -eq "auto") { "Ativo" } else { "Desativado" }
        $statusLabel.Text = "$targetLabel - aguardando reinicio"
        $pendingDate = ([datetime]$pending.ChangeTime).ToString("dd/MM/yyyy HH:mm")
        $detailsLabel.Text = "Alteracao aplicada em $pendingDate."
        $recommendationLabel.Text = "Reinicie o computador para concluir a mudanca."
        $statusLabel.ForeColor = [System.Drawing.Color]::DarkGoldenrod
        $restartButton.Enabled = $true

        if ($pending.TargetValue -eq "auto") {
            $enableButton.Enabled = $false
            $disableButton.Enabled = $true
        }
        elseif ($pending.TargetValue -eq "off") {
            $enableButton.Enabled = $true
            $disableButton.Enabled = $false
        }
    }
}

$applyChange = {
    param([string]$targetValue)

    $targetLabel = if ($targetValue -eq "auto") { "ativar" } else { "desativar" }
    $impactText = if ($targetValue -eq "auto") {
        "Isso favorece WSL2, Docker Desktop e Hyper-V, mas pode afetar alguns virtualizadores."
    }
    else {
        "Isso pode ajudar VMware, VirtualBox e alguns emuladores, mas pode afetar WSL2, Docker Desktop e Hyper-V."
    }

    $confirmation = [System.Windows.Forms.MessageBox]::Show(
        "Deseja $targetLabel o Hypervisor do Windows?`n`n$impactText`n`nA mudanca so vale depois de reiniciar.",
        $AppName,
        [System.Windows.Forms.MessageBoxButtons]::YesNo,
        [System.Windows.Forms.MessageBoxIcon]::Warning
    )

    if ($confirmation -ne [System.Windows.Forms.DialogResult]::Yes) {
        Write-AppLog "Alteracao para $targetValue cancelada pelo usuario"
        return
    }

    $previousValue = if ($script:CurrentStatus -and $script:CurrentStatus.Value) { $script:CurrentStatus.Value } else { "desconhecido" }

    $enableButton.Enabled = $false
    $disableButton.Enabled = $false
    $refreshButton.Enabled = $false
    $restartButton.Enabled = $false
    $statusLabel.Text = "Aplicando alteracao..."
    $statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(31, 41, 55)
    $form.Refresh()

    $result = Set-HypervisorState -Value $targetValue
    $refreshButton.Enabled = $true

    if ($result.Success) {
        Save-PendingState -PreviousValue $previousValue -TargetValue $targetValue
        & $refreshStatus
        [System.Windows.Forms.MessageBox]::Show(
            "$($result.Message)`n`nReinicie o computador para aplicar a mudanca.",
            $AppName,
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Information
        ) | Out-Null
        Show-RestartPrompt
    }
    else {
        & $refreshStatus
        [System.Windows.Forms.MessageBox]::Show(
            "Nao foi possivel alterar o Hypervisor.`n`n$($result.Message)",
            $AppName,
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error
        ) | Out-Null
    }
}

$enableButton.Add_Click({
    & $applyChange "auto"
})

$disableButton.Add_Click({
    & $applyChange "off"
})

$refreshButton.Add_Click({
    & $refreshStatus
})

$restartButton.Add_Click({
    Show-RestartPrompt
})

$form.Controls.AddRange(@(
    $headerPanel,
    $statusPanel,
    $enableButton,
    $disableButton,
    $refreshButton,
    $restartButton,
    $footerLabel
))

& $refreshStatus
Write-AppLog "Aplicativo aberto"

[void]$form.ShowDialog()
