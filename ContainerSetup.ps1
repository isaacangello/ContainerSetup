#Requires -Version 5.1
<#
.SYNOPSIS
  ContainerSetup - instala e configura Docker, Podman e Container Desktop no Windows.

.DESCRIPTION
  Acoes de console:
    Gui
    Check
    Status
    Docker
    Podman
    ContainerDesktop
    Registries
    Restart
    Uninstall
    Help

.PARAMETER Target
  Usado por Uninstall. Valores: Docker, Podman, ContainerDesktop,
  ContainerDesktopGitHub, ContainerDesktopStore.

.PARAMETER ContainerDesktopSource
  Fonte do Container Desktop. GitHub e o padrao recomendado.

.PARAMETER PipeGroup
  Usuario ou grupo liberado no named pipe do Docker.

.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File .\ContainerSetup.ps1 -Action Check

.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File .\ContainerSetup.ps1 -Action Registries

.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File .\ContainerSetup.ps1 -Action Uninstall -Target Docker
#>
[CmdletBinding()]
param(
    [ValidateSet('Gui', 'Check', 'Status', 'Docker', 'Podman', 'ContainerDesktop', 'Registries', 'Restart', 'Uninstall', 'Help')]
    [string]$Action = 'Gui',

    [ValidateSet('Docker', 'Podman', 'ContainerDesktop', 'ContainerDesktopGitHub', 'ContainerDesktopStore')]
    [string[]]$Target = @('Docker', 'Podman', 'ContainerDesktop'),

    [ValidateSet('GitHub', 'Store')]
    [string]$ContainerDesktopSource = 'GitHub',

    [string]$PipeGroup = $env:USERNAME
)

$ErrorActionPreference = 'Stop'
$AppDir = $PSScriptRoot
if (-not $AppDir) { $AppDir = (Get-Location).Path }
$LogDir = Join-Path $AppDir 'logs'
$LogFile = Join-Path $LogDir 'container-setup.log'
$ToolsDir = Join-Path $AppDir 'tools\container-desktop'
$VersionsDir = Join-Path $ToolsDir 'versions'
$CurrentMarker = Join-Path $ToolsDir 'current.txt'

# Workaround temporario para a issue upstream #292. Enquanto a issue estiver
# aberta, o instalador usa esta build local corrigida; ao ser encerrada pelo
# mantenedor, volta automaticamente para a release oficial.
$ContainerDesktopOfficialRepo = 'iongion/container-desktop'
$ContainerDesktopPatchRepo = 'isaacangello/container-desktop'
$ContainerDesktopPatchTag = 'registry-search-fix-7.2.1'
$ContainerDesktopPatchVersion = '7.2.1-patched'
$ContainerDesktopPatchAsset = 'container-desktop-x64-7.2.1-patched.zip'
$ContainerDesktopPatchShaAsset = 'container-desktop-x64-7.2.1-patched.zip.sha256'
$ContainerDesktopPatchZipSha256 = '6596fcb4474d52b2fa4bb9243b384953a81b780c044e19bb66e76de2c8017c6a'
$ContainerDesktopPatchExeSha256 = '77882f23e449b0b9182c8bfa07d5017aee32f3704250e5ae7c1b89af119970d7'
$ContainerDesktopPatchIssue = 292

# ---------- logging ----------
function Initialize-LogFile {
    if (-not (Test-Path $LogDir)) {
        New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
    }
}

function Write-Log([string]$Message) {
    $ts = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $line = "[$ts] $Message"
    try { Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8 } catch {}
    Write-Host $line
}

Initialize-LogFile
Write-Log "ContainerSetup iniciado. Acao=$Action Dir=$AppDir"

# ---------- helpers ----------
function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p = New-Object Security.Principal.WindowsPrincipal($id)
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Invoke-Native {
    param(
        [Parameter(Mandatory = $true)][string]$Exe,
        [string[]]$Arguments = @(),
        [string]$Label = 'cmd',
        [switch]$Quiet
    )

    $tmp = Join-Path $env:TEMP ("container-setup-" + [Guid]::NewGuid().ToString('N') + ".log")
    $oldEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $code = 1
    try {
        & $Exe @Arguments *> $tmp
        if ($null -ne $LASTEXITCODE) { $code = [int]$LASTEXITCODE } else { $code = 0 }
    } catch {
        $code = 1
        try { Add-Content -LiteralPath $tmp -Value $_.Exception.Message } catch {}
    } finally {
        $ErrorActionPreference = $oldEap
    }

    $out = @()
    if (Test-Path $tmp) {
        $out = @(Get-Content -LiteralPath $tmp)
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    }

    foreach ($l in $out) {
        if ($null -eq $l) { continue }
        $s = ([string]$l).TrimEnd()
        if (-not $s.Trim()) { continue }
        if ($s -match '^\s*\+') { continue }
        if ($s -match 'CategoryInfo|FullyQualifiedErrorId|At line|No such host is known|Uma operacao de soquete') { continue }
        if (-not $Quiet) { Write-Log "[$Label] $s" }
    }

    return [pscustomobject]@{
        Code = $code
        Output = $out
        Text = (($out -join "`n"))
    }
}

function Invoke-PodmanMachineSshRaw {
    param(
        [Parameter(Mandatory = $true)][string]$Podman,
        [Parameter(Mandatory = $true)][string]$Command
    )

    $token = [Guid]::NewGuid().ToString('N')
    $cmdPath = Join-Path $env:TEMP ("container-setup-podman-$token.cmd")
    $stdoutPath = Join-Path $env:TEMP ("container-setup-podman-$token.out")
    $stderrPath = Join-Path $env:TEMP ("container-setup-podman-$token.err")
    try {
        # O cmd redireciona a saida antes de ela passar pelo formatador do
        # PowerShell 5.1, que pode inserir quebras em linhas Base64 longas.
        $cmdText = "@echo off`r`n`"$Podman`" machine ssh -- `"$Command`" > `"$stdoutPath`" 2> `"$stderrPath`"`r`nexit /b %errorlevel%`r`n"
        [IO.File]::WriteAllText($cmdPath, $cmdText, (New-Object Text.UTF8Encoding($false)))
        & cmd.exe /d /c $cmdPath | Out-Null
        $code = $LASTEXITCODE
        $stdout = ''
        $stderr = ''
        if (Test-Path $stdoutPath) { $stdout = [IO.File]::ReadAllText($stdoutPath) }
        if (Test-Path $stderrPath) { $stderr = [IO.File]::ReadAllText($stderrPath) }
        return [pscustomobject]@{
            Code = $code
            Text = $stdout
            Error = $stderr
        }
    } finally {
        Remove-Item -LiteralPath $cmdPath -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $stdoutPath -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $stderrPath -Force -ErrorAction SilentlyContinue
    }
}

function Get-GitHubHeaders {
    $headers = @{ 'User-Agent' = 'ContainerSetup' }
    $gh = Get-Command gh.exe -ErrorAction SilentlyContinue
    if ($gh) {
        try {
            $token = (& $gh.Source auth token 2>$null | Select-Object -First 1)
            if ($token -and ([string]$token).Trim()) {
                $headers.Authorization = 'Bearer ' + ([string]$token).Trim()
            }
        } catch {}
    }
    return $headers
}

function Get-WingetExe {
    $c = Get-Command winget.exe -ErrorAction SilentlyContinue
    if ($c) { return $c.Source }
    return $null
}

function Get-WingetPackage {
    param([Parameter(Mandatory = $true)][string]$Id)

    $winget = Get-WingetExe
    if (-not $winget) { return $false }
    $r = Invoke-Native $winget @('list', '--exact', '--id', $Id, '--accept-source-agreements') 'winget'
    return ($r.Code -eq 0 -and ($r.Text -match [Regex]::Escape($Id)))
}

function Install-WingetPackage {
    param(
        [Parameter(Mandatory = $true)][string]$Id,
        [string]$Source
    )

    if (Get-WingetPackage -Id $Id) {
        Write-Log "winget: $Id ja instalado"
        return $true
    }

    $winget = Get-WingetExe
    if (-not $winget) {
        throw 'winget nao encontrado. Instale o App Installer pela Microsoft Store.'
    }

    $args = @('install', '--exact', '--id', $Id, '--silent', '--accept-source-agreements', '--accept-package-agreements')
    if ($Source) { $args += @('--source', $Source) }

    Write-Log "winget: instalando $Id"
    $r = Invoke-Native $winget $args 'winget'
    if ($r.Code -ne 0) {
        # winget as vezes retorna 0x8A150009 ou codigos nao zero em reinstalacao.
        if (Get-WingetPackage -Id $Id) {
            Write-Log "winget: instalacao de $Id concluida apesar do codigo $($r.Code)"
            return $true
        }
        throw "falha ao instalar $Id pelo winget. Codigo $($r.Code)"
    }
    return $true
}

function Uninstall-WingetPackage {
    param(
        [Parameter(Mandatory = $true)][string]$Id,
        [string]$Source
    )

    if (-not (Get-WingetPackage -Id $Id)) {
        Write-Log "winget: $Id nao esta instalado"
        return $true
    }

    $winget = Get-WingetExe
    if (-not $winget) { throw 'winget nao encontrado' }

    $args = @('uninstall', '--exact', '--id', $Id, '--silent', '--accept-source-agreements')
    if ($Source) { $args += @('--source', $Source) }

    Write-Log "winget: desinstalando $Id"
    $r = Invoke-Native $winget $args 'winget'
    if ($r.Code -ne 0 -and (Get-WingetPackage -Id $Id)) {
        throw "falha ao desinstalar $Id. Codigo $($r.Code)"
    }
    return $true
}

function Get-DockerdPath {
    $c = Get-Command dockerd.exe -ErrorAction SilentlyContinue
    if ($c) { return $c.Source }

    $link = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links\dockerd.exe'
    if (Test-Path $link) { return $link }

    $pkgRoot = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages'
    if (Test-Path $pkgRoot) {
        $found = Get-ChildItem -LiteralPath $pkgRoot -Recurse -Filter 'dockerd.exe' -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTime -Descending |
            Select-Object -First 1
        if ($found) { return $found.FullName }
    }
    return $null
}

function Get-DockerCliPath {
    $c = Get-Command docker.exe -ErrorAction SilentlyContinue
    if ($c) { return $c.Source }
    $link = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links\docker.exe'
    if (Test-Path $link) { return $link }

    $pkgRoot = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages'
    if (Test-Path $pkgRoot) {
        $found = Get-ChildItem -LiteralPath $pkgRoot -Recurse -Filter 'docker.exe' -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTime -Descending |
            Select-Object -First 1
        if ($found) { return $found.FullName }
    }
    return $null
}

function Wait-ServiceState {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][System.ServiceProcess.ServiceControllerStatus]$Status,
        [int]$TimeoutSeconds = 60
    )

    for ($i = 0; $i -lt $TimeoutSeconds; $i++) {
        $svc = Get-Service -Name $Name -ErrorAction SilentlyContinue
        if ($svc -and $svc.Status -eq $Status) { return $true }
        Start-Sleep -Seconds 1
    }
    return $false
}

function Remove-ObsoleteDockerWslTask {
    try {
        $tasks = @(Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskName -ieq 'init Docker WSL' })
    } catch {
        Write-Log 'modulo de tarefas agendadas indisponivel'
        return
    }

    foreach ($t in $tasks) {
        $arg = ''
        foreach ($a in $t.Actions) {
            if ($a.Arguments) { $arg = ("$arg " + $a.Arguments) }
        }
        if ($arg -match 'systemctl start docker') {
            Unregister-ScheduledTask -TaskName $t.TaskName -Confirm:$false -ErrorAction Stop
            Write-Log "tarefa obsoleta removida: $($t.TaskName)"
        } else {
            Write-Log "tarefa encontrada, mas nao reconhecida como obsoleta: $($t.TaskName)"
        }
    }
}

function Register-DockerService {
    $dockerd = Get-DockerdPath
    if (-not $dockerd) { throw 'dockerd.exe nao encontrado' }

    Get-Process -Name dockerd -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 1

    $svc = Get-Service -Name docker -ErrorAction SilentlyContinue
    if ($svc) {
        Write-Log "servico docker encontrado: status=$($svc.Status)"
        if ($svc.Status -ne 'Stopped') {
            Stop-Service -Name docker -Force -ErrorAction SilentlyContinue
            if (-not (Wait-ServiceState -Name docker -Status Stopped -TimeoutSeconds 45)) {
                Write-Log 'aviso: docker nao parou em 45s'
            }
        }
        $unreg = Invoke-Native $dockerd @('--unregister-service') 'dockerd'
        if ($unreg.Code -ne 0) {
            Write-Log "aviso: unregister-service retornou $($unreg.Code)"
        }
        Start-Sleep -Seconds 2
    }

    Write-Log "registrando servico docker com grupo do pipe: $PipeGroup"
    $reg = Invoke-Native $dockerd @('--register-service', '--group', $PipeGroup) 'dockerd'
    if ($reg.Code -ne 0) {
        throw "falha ao registrar o servico Docker. Codigo $($reg.Code)"
    }

    $svc = Get-Service -Name docker -ErrorAction SilentlyContinue
    if (-not $svc) { throw 'servico docker nao foi criado' }

    if ($svc.Status -ne 'Running') {
        Start-Service -Name docker -ErrorAction Stop
    }

    if (-not (Wait-ServiceState -Name docker -Status Running -TimeoutSeconds 60)) {
        throw 'servico docker nao ficou Running'
    }

    $info = Invoke-Native 'docker.exe' @('info') 'docker'
    if ($info.Code -ne 0) {
        throw 'docker instalado, mas docker info falhou'
    }
    Write-Log 'servico docker ativo e docker info OK'
}

function Install-DockerAction {
    if (-not (Test-Admin)) { throw 'Instalar/configurar Docker exige administrador.' }

    Install-WingetPackage -Id 'Docker.DockerCLI' | Out-Null
    $dockerCli = Get-DockerCliPath
    $dockerd = Get-DockerdPath
    if (-not $dockerCli -or -not $dockerd) {
        throw 'Docker CLI/Engine incompleto. Repare o pacote winget em um PowerShell NAO administrativo com: winget install --exact --id Docker.DockerCLI --force; depois execute esta acao novamente.'
    }

    Register-DockerService
    Remove-ObsoleteDockerWslTask
}

function Get-PodmanPath {
    $c = Get-Command podman.exe -ErrorAction SilentlyContinue
    if ($c) { return $c.Source }

    $fixed = Join-Path ${env:ProgramFiles} 'RedHat\Podman\podman.exe'
    if (Test-Path $fixed) { return $fixed }
    return $null
}

function Get-PodmanMachines {
    param([Parameter(Mandatory = $true)][string]$Podman)

    $r = Invoke-Native $Podman @('machine', 'list', '--quiet') 'podman'
    if ($r.Code -ne 0) { return @() }

    $names = @()
    foreach ($l in $r.Output) {
        if ($null -eq $l) { continue }
        $s = [string]$l
        if ($s.Trim() -eq '') { continue }
        if ($s -match '^\s*NAME\s*$') { continue }
        if ($s -match '^\s*NAME\s+VM TYPE') { continue }
        $names += ($s.Trim() -replace '\*+$', '')
    }
    return $names
}

function Get-PodmanMachineApiState {
    param(
        [Parameter(Mandatory = $true)][string]$Podman,
        [Parameter(Mandatory = $true)][string]$Machine
    )

    $r = Invoke-Native $Podman @('machine', 'inspect', $Machine) 'podman-machine-inspect' -Quiet
    if ($r.Code -ne 0) {
        return [pscustomobject]@{
            Machine = $Machine
            Available = $false
            Running = $false
            PipePath = ''
            PipePresent = $false
            ProxyRunning = $false
            SocketPath = ''
            Detail = "nao foi possivel inspecionar a maquina $Machine"
        }
    }

    $machineInfo = $null
    try {
        $parsed = ConvertFrom-Json -InputObject $r.Text
        foreach ($item in $parsed) {
            if ($item -and ([string]$item.Name -ieq $Machine)) {
                $machineInfo = $item
                break
            }
        }
    } catch {
        $machineInfo = $null
    }

    if (-not $machineInfo) {
        return [pscustomobject]@{
            Machine = $Machine
            Available = $false
            Running = $false
            PipePath = ''
            PipePresent = $false
            ProxyRunning = $false
            SocketPath = ''
            Detail = "a maquina $Machine nao foi encontrada no inspect"
        }
    }

    $connectionInfo = $machineInfo.ConnectionInfo
    $pipePath = [string]$connectionInfo.PodmanPipe.Path
    $socketPath = [string]$connectionInfo.PodmanSocket.Path
    $pipeName = ''
    if ($pipePath) {
        $normalizedPipe = ($pipePath -replace '^npipe://', '') -replace '/', '\'
        $separator = $normalizedPipe.LastIndexOf('\')
        if ($separator -ge 0) {
            $pipeName = $normalizedPipe.Substring($separator + 1)
        }
    }

    $pipePresent = $false
    if ($pipeName) {
        # Enumerar o namespace de pipes nao abre uma conexao e, portanto, nao
        # consome uma instancia do engine. Test-Path faria exatamente isso.
        $pipeNames = @(Get-ChildItem '\\.\pipe\' -ErrorAction SilentlyContinue | ForEach-Object { [string]$_.Name })
        foreach ($existingName in $pipeNames) {
            if ($existingName -ieq $pipeName) {
                $pipePresent = $true
                break
            }
        }
    }

    $proxyRunning = @(Get-Process -Name 'win-sshproxy' -ErrorAction SilentlyContinue).Count -gt 0
    $running = ([string]$machineInfo.State -ieq 'running')
    $available = ($pipePresent -and $proxyRunning)

    $detail = "running=$running pipe=$pipePresent proxy=$proxyRunning"
    if (-not $available) {
        $detail = "API forwarding indisponivel ($detail)"
    }

    return [pscustomobject]@{
        Machine = $Machine
        Available = $available
        Running = $running
        PipePath = $pipePath
        PipePresent = $pipePresent
        ProxyRunning = $proxyRunning
        SocketPath = $socketPath
        Detail = $detail
    }
}

function Remove-PodmanMachineApiSocket {
    param([string]$SocketPath)

    if (-not $SocketPath) { return }

    $socketRoot = [IO.Path]::GetFullPath((Join-Path $env:TEMP 'podman')).TrimEnd('\') + '\'
    $fullSocketPath = [IO.Path]::GetFullPath($SocketPath)
    if (-not $fullSocketPath.StartsWith($socketRoot, [StringComparison]::OrdinalIgnoreCase)) {
        throw "socket de API do Podman fora do diretorio esperado: $fullSocketPath"
    }
    if (-not $fullSocketPath.EndsWith('-api.sock', [StringComparison]::OrdinalIgnoreCase)) {
        throw "socket de API do Podman com nome inesperado: $fullSocketPath"
    }

    $socketItem = Get-Item -LiteralPath $fullSocketPath -Force -ErrorAction SilentlyContinue
    if ($socketItem) {
        Remove-Item -LiteralPath $fullSocketPath -Force
        Write-Log "socket local obsoleto do Podman removido: $fullSocketPath"
    }
}

function Wait-PodmanMachineApiForwarding {
    param(
        [Parameter(Mandatory = $true)][string]$Podman,
        [Parameter(Mandatory = $true)][string]$Machine,
        [int]$TimeoutSeconds = 30
    )

    $state = Get-PodmanMachineApiState -Podman $Podman -Machine $Machine
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        if ($state.Available) { return $state }
        Start-Sleep -Seconds 1
        $state = Get-PodmanMachineApiState -Podman $Podman -Machine $Machine
    }
    return $state
}

function Ensure-PodmanMachineApiForwarding {
    param(
        [Parameter(Mandatory = $true)][string]$Podman,
        [Parameter(Mandatory = $true)][string]$Machine,
        [switch]$ForceRestart
    )

    $state = Get-PodmanMachineApiState -Podman $Podman -Machine $Machine
    if (-not $ForceRestart -and $state.Available) {
        Write-Log "API forwarding do Podman ativo: $Machine ($($state.Detail))"
        return $state
    }

    if ($state.Available) {
        Write-Log "reiniciando API forwarding do Podman: $Machine"
    } elseif ($state.Running) {
        Write-Log "maquina Podman $Machine esta running, mas o API forwarding esta indisponivel ($($state.Detail))"
    } else {
        Write-Log "iniciando maquina Podman com API forwarding: $Machine"
    }

    for ($attempt = 1; $attempt -le 2; $attempt++) {
        # O socket local e um reparse point AF_UNIX orfao. Depois de uma
        # atualizacao ou encerramento nao limpo, ele impede o win-sshproxy de
        # criar os named pipes. Ele fica fora do disco da VM e pode ser removido
        # com seguranca depois que a maquina foi parada.
        $stop = Invoke-Native $Podman @('machine', 'stop', $Machine) 'podman-machine-stop' -Quiet
        if ($stop.Code -ne 0 -and $stop.Text -notmatch 'not running|nao esta rodando|does not exist') {
            throw "falha ao parar a maquina Podman $Machine para reparar o API forwarding"
        }

        Remove-PodmanMachineApiSocket -SocketPath $state.SocketPath

        $start = Invoke-Native $Podman @('machine', 'start', $Machine) 'podman-machine-start'
        if ($start.Code -ne 0) {
            throw "falha ao iniciar a maquina Podman $Machine"
        }

        $state = Wait-PodmanMachineApiForwarding -Podman $Podman -Machine $Machine -TimeoutSeconds 30
        if ($state.Available) {
            Write-Log "API forwarding do Podman restaurado: $Machine ($($state.Detail))"
            return $state
        }

        Write-Log "API forwarding do Podman ainda indisponivel apos a tentativa $attempt ($($state.Detail))"
    }

    throw "API forwarding do Podman nao pode ser restaurado na maquina $Machine"
}

function Start-PodmanMachines {
    $podman = Get-PodmanPath
    if (-not $podman) { throw 'podman.exe nao encontrado' }

    $machines = @(Get-PodmanMachines -Podman $podman)
    if ($machines.Count -eq 0) {
        Write-Log 'nenhuma maquina Podman encontrada; criando podman-machine-default'
        $r = Invoke-Native $podman @('machine', 'init', '--now') 'podman'
        if ($r.Code -ne 0) { throw 'falha ao criar/iniciar a maquina Podman' }
        $machines = @(Get-PodmanMachines -Podman $podman)
    }

    foreach ($m in $machines) {
        Write-Log "verificando maquina Podman: $m"
        Ensure-PodmanMachineApiForwarding -Podman $podman -Machine $m | Out-Null
    }

    $info = Invoke-Native $podman @('info') 'podman'
    if ($info.Code -ne 0) {
        throw 'podman instalado, mas podman info falhou'
    }
    Write-Log 'Podman ativo e podman info OK'
}

function Install-PodmanAction {
    Install-WingetPackage -Id 'RedHat.Podman' | Out-Null
    Start-PodmanMachines
}

function Stop-ContainerDesktopProcesses {
    $procs = @(Get-Process -Name container-desktop -ErrorAction SilentlyContinue)
    if ($procs.Count -eq 0) { return }

    Write-Log 'fechando Container Desktop para aplicar configuracao'
    $procs | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 1
}

function Get-ContainerDesktopLocalVersion {
    if (Test-Path $CurrentMarker) {
        return (Get-Content -LiteralPath $CurrentMarker -Raw).Trim()
    }
    return ''
}

function Get-ContainerDesktopLocalExe {
    $ver = Get-ContainerDesktopLocalVersion
    if (-not $ver) { return $null }

    $dir = Join-Path $VersionsDir $ver
    $exe = Join-Path $dir 'container-desktop.exe'
    if (Test-Path $exe) { return $exe }

    $found = Get-ChildItem -LiteralPath $dir -Recurse -Filter 'container-desktop.exe' -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if ($found) { return $found.FullName }
    return $null
}

function Test-ContainerDesktopArm64 {
    if ($env:PROCESSOR_ARCHITECTURE -match 'ARM64') { return $true }
    if ($env:PROCESSOR_ARCHITEW6432 -match 'ARM64') { return $true }
    return $false
}

function Get-ContainerDesktopArpRegistryPath {
    return 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\ContainerDesktopGitHub'
}

function Register-ContainerDesktopArpEntry {
    param(
        [Parameter(Mandatory = $true)][string]$Version,
        [Parameter(Mandatory = $true)][string]$Exe
    )

    if (-not $PSCommandPath) { throw 'caminho do script nao identificado para o desinstalador' }

    $verDir = Split-Path -Parent $Exe
    $regPath = Get-ContainerDesktopArpRegistryPath

    $sizeKb = 0
    if (Test-Path $verDir) {
        $sum = Get-ChildItem -LiteralPath $verDir -Recurse -File -ErrorAction SilentlyContinue |
            Measure-Object -Property Length -Sum
        if ($sum -and $sum.Sum) { $sizeKb = [int][math]::Ceiling($sum.Sum / 1KB) }
    }

    $uninstall = ('"powershell.exe" -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" -Action Uninstall -Target ContainerDesktopGitHub' -f $PSCommandPath)

    if (Test-Path $regPath) {
        Remove-Item -LiteralPath $regPath -Recurse -Force
    }

    New-Item -Path $regPath -Force | Out-Null
    $displayName = 'Container Desktop (GitHub)'
    if ($Version -match '-patched$') {
        $displayName = "Container Desktop (GitHub, local build $Version)"
    }
    Set-ItemProperty -Path $regPath -Name 'DisplayName' -Value $displayName -Type String
    Set-ItemProperty -Path $regPath -Name 'DisplayVersion' -Value $Version -Type String
    Set-ItemProperty -Path $regPath -Name 'Publisher' -Value 'Ionut Stoica' -Type String
    Set-ItemProperty -Path $regPath -Name 'DisplayIcon' -Value ($Exe + ',0') -Type String
    Set-ItemProperty -Path $regPath -Name 'InstallLocation' -Value $verDir -Type String
    Set-ItemProperty -Path $regPath -Name 'UninstallString' -Value $uninstall -Type String
    Set-ItemProperty -Path $regPath -Name 'QuietUninstallString' -Value $uninstall -Type String
    Set-ItemProperty -Path $regPath -Name 'EstimatedSize' -Value $sizeKb -Type DWord
    Set-ItemProperty -Path $regPath -Name 'NoModify' -Value 1 -Type DWord
    Set-ItemProperty -Path $regPath -Name 'NoRepair' -Value 1 -Type DWord

    Write-Log "registro de desinstalacao criado no ARP: $regPath"
}

function Remove-ContainerDesktopArpEntry {
    $regPath = Get-ContainerDesktopArpRegistryPath
    if (Test-Path $regPath) {
        Remove-Item -LiteralPath $regPath -Recurse -Force
        Write-Log 'registro de desinstalacao removido do ARP'
    }
}

function Uninstall-ContainerDesktopGitHub {
    Stop-ContainerDesktopProcesses

    if (Test-Path $VersionsDir) {
        Remove-Item -LiteralPath $VersionsDir -Recurse -Force
        Write-Log "removido: $VersionsDir"
    }
    if (Test-Path $CurrentMarker) {
        Remove-Item -LiteralPath $CurrentMarker -Force
    }
    Remove-ContainerDesktopArpEntry
}

function Uninstall-ContainerDesktopStore {
    if (Get-WingetPackage -Id '9MTG4QX6D3KS') {
        try {
            Uninstall-WingetPackage -Id '9MTG4QX6D3KS' -Source 'msstore' | Out-Null
        } catch {
            Write-Log 'aviso: winget nao removeu Container Desktop; tentando Remove-AppxPackage'
            $pkg = Get-AppxPackage -Name 'IonutStoica.ContainerDesktop' -ErrorAction SilentlyContinue
            if ($pkg) { $pkg | Remove-AppxPackage -ErrorAction SilentlyContinue }
        }
    } else {
        Write-Log 'Container Desktop nao encontrado no winget'
    }

    $pkg = Get-AppxPackage -Name 'IonutStoica.ContainerDesktop' -ErrorAction SilentlyContinue
    if ($pkg) {
        $pkg | Remove-AppxPackage -ErrorAction SilentlyContinue
        Write-Log 'Container Desktop da loja removido'
    }
}

function Install-ContainerDesktopBundle {
    param(
        [Parameter(Mandatory = $true)][string]$Repo,
        [Parameter(Mandatory = $true)][string]$Tag,
        [Parameter(Mandatory = $true)][string]$AssetName,
        [string]$ShaAssetName,
        [Parameter(Mandatory = $true)][string]$TargetVersion,
        [string]$ExpectedSha256,
        [string]$ExpectedExeSha256
    )

    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 -bor [Net.SecurityProtocolType]::Tls12
    # URLs de assets sao deterministicas e nao consomem o limite da API do
    # GitHub. O checksum continua sendo conferido contra o sidecar publicado.
    $assetUrl = "https://github.com/$Repo/releases/download/$Tag/$AssetName"
    $shaAssetUrl = $null
    if ($ShaAssetName) {
        $shaAssetUrl = "https://github.com/$Repo/releases/download/$Tag/$ShaAssetName"
    }

    $tmp = Join-Path $env:TEMP ("container-desktop-" + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tmp -Force | Out-Null

    try {
        $zip = Join-Path $tmp $AssetName
        Write-Log "baixando $AssetName"
        Invoke-WebRequest -Uri $assetUrl -OutFile $zip -UseBasicParsing

        $expected = ''
        if ($ExpectedSha256) { $expected = $ExpectedSha256.ToLowerInvariant() }
        if ($shaAssetUrl) {
            $shaFile = Join-Path $tmp $ShaAssetName
            Invoke-WebRequest -Uri $shaAssetUrl -OutFile $shaFile -UseBasicParsing
            $assetExpected = ((Get-Content -LiteralPath $shaFile -Raw).Trim() -split '\s+')[0].ToLowerInvariant()
            if ($expected -and $assetExpected -ne $expected) {
                throw "SHA256 publicado diverge do esperado. Esperado=$expected Publicado=$assetExpected"
            }
            if (-not $expected) { $expected = $assetExpected }
        } elseif (-not $expected) {
            throw "asset .sha256 nao encontrado: $ShaAssetName"
        }

        $actual = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($expected -ne $actual) {
            throw "SHA256 nao confere. Esperado=$expected Atual=$actual"
        }
        Write-Log "SHA256 validado: $actual"

        if (-not (Test-Path $VersionsDir)) {
            New-Item -ItemType Directory -Path $VersionsDir -Force | Out-Null
        }
        $verDir = Join-Path $VersionsDir $TargetVersion
        $token = [Guid]::NewGuid().ToString('N')
        $stageDir = Join-Path $VersionsDir (".staging-$TargetVersion-$token")
        $previousDir = Join-Path $VersionsDir (".previous-$TargetVersion-$token")

        try {
            Write-Log "extraindo para staging: $stageDir"
            Expand-Archive -LiteralPath $zip -DestinationPath $stageDir -Force

            $exe = Get-ChildItem -LiteralPath $stageDir -Recurse -Filter 'container-desktop.exe' -ErrorAction SilentlyContinue |
                Select-Object -First 1
            if (-not $exe) { throw 'container-desktop.exe nao encontrada apos extracao' }

            if ($ExpectedExeSha256) {
                $exeHash = (Get-FileHash -LiteralPath $exe.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
                $expectedExe = $ExpectedExeSha256.ToLowerInvariant()
                if ($exeHash -ne $expectedExe) {
                    throw "SHA256 do executavel nao confere. Esperado=$expectedExe Atual=$exeHash"
                }
            }

            $hadPrevious = $false
            if (Test-Path $verDir) {
                Move-Item -LiteralPath $verDir -Destination $previousDir
                $hadPrevious = $true
            }
            try {
                Move-Item -LiteralPath $stageDir -Destination $verDir
            } catch {
                if ($hadPrevious -and (Test-Path $previousDir)) {
                    Move-Item -LiteralPath $previousDir -Destination $verDir
                }
                throw
            }
            if ($hadPrevious) {
                Remove-Item -LiteralPath $previousDir -Recurse -Force -ErrorAction SilentlyContinue
            }

            $installedExe = Get-ChildItem -LiteralPath $verDir -Recurse -Filter 'container-desktop.exe' -ErrorAction SilentlyContinue |
                Select-Object -First 1
            return [pscustomobject]@{
                Directory = $verDir
                Exe = $installedExe.FullName
            }
        } finally {
            Remove-Item -LiteralPath $stageDir -Recurse -Force -ErrorAction SilentlyContinue
            if (Test-Path $verDir) {
                Remove-Item -LiteralPath $previousDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    } finally {
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Test-UsePatchedContainerDesktop {
    if ($env:CONTAINER_DESKTOP_FORCE_PATCHED -eq '1') {
        Write-Log 'build corrigida forcada por CONTAINER_DESKTOP_FORCE_PATCHED=1'
        return $true
    }
    if ($env:CONTAINER_DESKTOP_FORCE_OFFICIAL -eq '1') {
        Write-Log 'release oficial forcada por CONTAINER_DESKTOP_FORCE_OFFICIAL=1'
        return $false
    }

    $api = "https://api.github.com/repos/$ContainerDesktopOfficialRepo/issues/$ContainerDesktopPatchIssue"
    try {
        $issue = Invoke-RestMethod -Uri $api -Headers (Get-GitHubHeaders)
        $state = ([string]$issue.state).ToLowerInvariant()
        $reason = ([string]$issue.state_reason).ToLowerInvariant()
        Write-Log "issue upstream #${ContainerDesktopPatchIssue}: $state"
        if ($state -eq 'closed') {
            if ($reason -and $reason -ne 'completed') {
                Write-Log "issue upstream encerrada como '$reason'; mantendo a build corrigida"
                return $true
            }

            $releaseApi = "https://api.github.com/repos/$ContainerDesktopOfficialRepo/releases/latest"
            $release = Invoke-RestMethod -Uri $releaseApi -Headers (Get-GitHubHeaders)
            $officialVersion = ([string]$release.tag_name).TrimStart('v')
            $knownBrokenVersion = '7.2.1'
            try {
                $hasNewerRelease = ([version]$officialVersion -gt [version]$knownBrokenVersion)
            } catch {
                $hasNewerRelease = $false
            }

            if (-not $hasNewerRelease) {
                Write-Log "issue encerrada, mas a release oficial atual ainda e $knownBrokenVersion; mantendo a build corrigida"
                return $true
            }

            Write-Log "release oficial corrigida disponivel: $officialVersion; usando a release oficial"
            return $false
        }
    } catch {
        Write-Log "aviso: nao foi possivel consultar a issue #$ContainerDesktopPatchIssue; mantendo workaround corrigido"
    }

    Write-Log "usando build corrigida temporaria $ContainerDesktopPatchVersion ate o upstream corrigir a issue"
    return $true
}

function Install-ContainerDesktopPatched {
    $current = Get-ContainerDesktopLocalVersion
    if ($current -ieq $ContainerDesktopPatchVersion) {
        $installedExe = Get-ContainerDesktopLocalExe
        if ($installedExe) {
            $exeHash = (Get-FileHash -LiteralPath $installedExe -Algorithm SHA256).Hash.ToLowerInvariant()
            if ($exeHash -eq $ContainerDesktopPatchExeSha256) {
                Write-Log "Container Desktop $ContainerDesktopPatchVersion ja instalado"
                $officialDir = Join-Path $VersionsDir '7.2.1'
                if (Test-Path $officialDir) {
                    Remove-Item -LiteralPath $officialDir -Recurse -Force
                    Write-Log "removida a 7.2.1 oficial substituida: $officialDir"
                }
                Register-ContainerDesktopArpEntry -Version $current -Exe $installedExe
                return $installedExe
            }
            Write-Log "build corrigida local divergente; sera reinstalada"
        }
    }

    $bundle = Install-ContainerDesktopBundle `
        -Repo $ContainerDesktopPatchRepo `
        -Tag $ContainerDesktopPatchTag `
        -AssetName $ContainerDesktopPatchAsset `
        -ShaAssetName $ContainerDesktopPatchShaAsset `
        -TargetVersion $ContainerDesktopPatchVersion `
        -ExpectedSha256 $ContainerDesktopPatchZipSha256 `
        -ExpectedExeSha256 $ContainerDesktopPatchExeSha256

    $exeHash = (Get-FileHash -LiteralPath $bundle.Exe -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($exeHash -ne $ContainerDesktopPatchExeSha256) {
        throw "SHA256 da build corrigida nao confere. Esperado=$ContainerDesktopPatchExeSha256 Atual=$exeHash"
    }

    Set-Content -LiteralPath $CurrentMarker -Value $ContainerDesktopPatchVersion -Encoding ASCII
    Register-ContainerDesktopArpEntry -Version $ContainerDesktopPatchVersion -Exe $bundle.Exe

    $officialDir = Join-Path $VersionsDir '7.2.1'
    if (Test-Path $officialDir) {
        Remove-Item -LiteralPath $officialDir -Recurse -Force
        Write-Log "removida a 7.2.1 oficial substituida: $officialDir"
    }

    Write-Log "Container Desktop $ContainerDesktopPatchVersion (build corrigida temporaria) instalado"
    return $bundle.Exe
}

function Install-ContainerDesktopOfficial {
    $api = "https://api.github.com/repos/$ContainerDesktopOfficialRepo/releases/latest"
    Write-Log "consultando release mais recente: $api"

    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 -bor [Net.SecurityProtocolType]::Tls12
    $release = Invoke-RestMethod -Uri $api -Headers (Get-GitHubHeaders)

    if (-not $release.tag_name) { throw 'release do GitHub sem tag_name' }
    $version = [string]$release.tag_name

    $arch = 'x64'
    if (Test-ContainerDesktopArm64) { $arch = 'arm64' }
    $assetName = "container-desktop-$arch-$version.zip"
    $shaName = "$assetName.sha256"

    $current = Get-ContainerDesktopLocalVersion
    if ($current -ieq $version -and (Get-ContainerDesktopLocalExe)) {
        Write-Log "Container Desktop $version ja instalado"
        $installedExe = Get-ContainerDesktopLocalExe
        $patchedDir = Join-Path $VersionsDir $ContainerDesktopPatchVersion
        if (Test-Path $patchedDir) {
            Remove-Item -LiteralPath $patchedDir -Recurse -Force
            Write-Log "removida a build corrigida temporaria: $patchedDir"
        }
        Register-ContainerDesktopArpEntry -Version $version -Exe $installedExe
        return $installedExe
    }

    $bundle = Install-ContainerDesktopBundle `
        -Repo $ContainerDesktopOfficialRepo `
        -Tag $version `
        -AssetName $assetName `
        -ShaAssetName $shaName `
        -TargetVersion $version

    Set-Content -LiteralPath $CurrentMarker -Value $version -Encoding ASCII
    Register-ContainerDesktopArpEntry -Version $version -Exe $bundle.Exe

    $patchedDir = Join-Path $VersionsDir $ContainerDesktopPatchVersion
    if (Test-Path $patchedDir) {
        Remove-Item -LiteralPath $patchedDir -Recurse -Force
        Write-Log "removida a build corrigida temporaria: $patchedDir"
    }

    Write-Log "Container Desktop $version oficial instalado"
    return $bundle.Exe
}

function Install-ContainerDesktopGitHub {
    if (Test-ContainerDesktopArm64) {
        Write-Log 'a build corrigida temporaria e x64; usando a release oficial no ARM64 ate existir build corrigida ARM64'
        return (Install-ContainerDesktopOfficial)
    }

    if (Test-UsePatchedContainerDesktop) {
        return (Install-ContainerDesktopPatched)
    }
    return (Install-ContainerDesktopOfficial)
}

function Install-ContainerDesktopStore {
    Install-WingetPackage -Id '9MTG4QX6D3KS' -Source 'msstore' | Out-Null
    $pkg = Get-AppxPackage -Name 'IonutStoica.ContainerDesktop' -ErrorAction SilentlyContinue
    if (-not $pkg) { throw 'Container Desktop nao encontrado apos instalacao pela loja' }
    Write-Log "Container Desktop da loja instalado: $($pkg.Version)"
    return $pkg
}

function Install-ContainerDesktopAction {
    if ($ContainerDesktopSource -ieq 'Store') {
        Stop-ContainerDesktopProcesses
        Install-ContainerDesktopStore | Out-Null
        return
    }

    # Feche a versao anterior antes de trocar/excluir a pasta: no Windows, o
    # executavel em uso bloqueia a remocao do arquivo.
    Stop-ContainerDesktopProcesses
    $exe = Install-ContainerDesktopGitHub
    Write-Log "abrindo Container Desktop: $exe"
    Start-Process -FilePath $exe
}

function Get-ContainerDesktopUserDataDir {
    if ($env:CONTAINER_DESKTOP_USER_DATA_DIR) { return $env:CONTAINER_DESKTOP_USER_DATA_DIR }
    return (Join-Path $env:APPDATA 'container-desktop')
}

function Backup-JsonFile {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [string]$Stamp
    )

    if (Test-Path $Path) {
        $backupPath = "$Path.bak-$Stamp"
        Copy-Item -LiteralPath $Path -Destination $backupPath -Force
        Write-Log "backup criado: $backupPath"
        return $backupPath
    }
    return $null
}

function Get-FileJson {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [string]$Default = '{}'
    )

    if (-not (Test-Path $Path)) {
        return (ConvertFrom-Json $Default)
    }

    $raw = Get-Content -LiteralPath $Path -Raw
    if (-not $raw -or -not $raw.Trim()) {
        return (ConvertFrom-Json $Default)
    }

    try {
        return (ConvertFrom-Json $raw)
    } catch {
        throw "JSON invalido em $Path. Corrija ou restaure o backup antes de continuar."
    }
}

function Set-JsonProperty {
    param(
        [Parameter(Mandatory = $true)]$Object,
        [Parameter(Mandatory = $true)][string]$Name,
        $Value
    )

    if ($Object.PSObject.Properties.Name -contains $Name) {
        $Object.$Name = $Value
    } else {
        $Object | Add-Member -MemberType NoteProperty -Name $Name -Value $Value -Force
    }
}

function ConvertTo-JsonArrayText {
    param([array]$Items)

    $parts = @()
    foreach ($it in $Items) {
        $parts += ($it | ConvertTo-Json -Depth 20 -Compress)
    }
    return ('[' + ($parts -join ',') + ']')
}

function Write-TextNoBom {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Text
    )

    [IO.File]::WriteAllText($Path, $Text, (New-Object Text.UTF8Encoding($false)))
}

function Get-TomlBracketDelta {
    param([Parameter(Mandatory = $true)][string]$Text)

    $delta = 0
    $inString = $false
    $escaped = $false
    for ($i = 0; $i -lt $Text.Length; $i++) {
        $ch = $Text[$i]
        if ($inString) {
            if ($escaped) {
                $escaped = $false
            } elseif ($ch -eq '\') {
                $escaped = $true
            } elseif ($ch -eq '"') {
                $inString = $false
            }
            continue
        }

        if ($ch -eq '"') {
            $inString = $true
        } elseif ($ch -eq '#') {
            break
        } elseif ($ch -eq '[') {
            $delta++
        } elseif ($ch -eq ']') {
            $delta--
        }
    }
    return $delta
}

function ConvertFrom-TomlStringList {
    param([Parameter(Mandatory = $true)][string]$Text)

    $values = @()
    $current = ''
    $inString = $false
    $escaped = $false
    for ($i = 0; $i -lt $Text.Length; $i++) {
        $ch = $Text[$i]
        if ($inString) {
            if ($escaped) {
                $current += $ch
                $escaped = $false
            } elseif ($ch -eq '\') {
                $escaped = $true
            } elseif ($ch -eq '"') {
                $inString = $false
                $values += $current
                $current = ''
            } else {
                $current += $ch
            }
            continue
        }

        if ($ch -eq '"') {
            $inString = $true
            $current = ''
        } elseif ($ch -eq '#') {
            break
        }
    }
    return @($values)
}

function Update-PodmanSearchRegistriesText {
    param(
        [AllowEmptyString()][string]$Text,
        [Parameter(Mandatory = $true)][string[]]$Names,
        [string[]]$RemoveNames = @()
    )

    $newline = if ($Text.Contains("`r`n")) { "`r`n" } else { "`n" }
    $hadTrailingNewline = $Text.EndsWith("`n")
    $lines = @()
    if ($Text.Trim()) {
        $lines = @([regex]::Split($Text, "`r?`n"))
        if ($hadTrailingNewline -and $lines.Count -gt 0 -and $lines[$lines.Count - 1] -eq '') {
            $lines = @($lines[0..($lines.Count - 2)])
        }
    }

    $result = @()
    $insertAt = $null
    $topLevel = $true
    $found = $false
    $i = 0
    while ($i -lt $lines.Count) {
        $line = [string]$lines[$i]
        if ($line -match '^\s*\[') {
            if ($null -eq $insertAt) { $insertAt = $result.Count }
            $topLevel = $false
        }

        if ($topLevel -and $line -match '^\s*unqualified-search-registries\s*=') {
            if ($found) { throw 'registries.conf possui duplicatas de unqualified-search-registries' }
            $found = $true

            $combined = $line
            $depth = Get-TomlBracketDelta -Text $line
            $lastLine = $i
            while ($depth -gt 0 -and $lastLine + 1 -lt $lines.Count) {
                $lastLine++
                $combined += "`n" + [string]$lines[$lastLine]
                $depth += Get-TomlBracketDelta -Text ([string]$lines[$lastLine])
            }
            if ($depth -ne 0) { throw 'registries.conf possui array unqualified-search-registries malformado' }

            $existing = @(ConvertFrom-TomlStringList -Text $combined)
            $managed = @{}
            foreach ($name in $Names) { $managed[$name.ToLowerInvariant()] = $true }
            $removed = @{}
            foreach ($name in $RemoveNames) { $removed[$name.ToLowerInvariant()] = $true }

            $preserved = @($existing | Where-Object {
                -not $managed.ContainsKey(([string]$_).ToLowerInvariant()) -and
                -not $removed.ContainsKey(([string]$_).ToLowerInvariant())
            })
            $merged = @($preserved) + @($Names)
            $escaped = @($merged | ForEach-Object { ([string]$_).Replace('\', '\\').Replace('"', '\"') })
            $canonical = 'unqualified-search-registries = ["' + ($escaped -join '", "') + '"]'
            $result += $canonical
            $i = $lastLine + 1
            continue
        }

        $result += $line
        $i++
    }

    if (-not $found) {
        if ($null -eq $insertAt) { $insertAt = $result.Count }
        $canonical = 'unqualified-search-registries = ["' + (($Names | ForEach-Object { ([string]$_).Replace('\', '\\').Replace('"', '\"') }) -join '", "') + '"]'
        $before = @()
        $after = @()
        if ($insertAt -gt 0) { $before = @($result[0..($insertAt - 1)]) }
        if ($insertAt -lt $result.Count) { $after = @($result[$insertAt..($result.Count - 1)]) }
        $result = @($before) + @($canonical) + @($after)
    }

    $output = $result -join $newline
    if ($hadTrailingNewline -or -not $Text.Trim()) { $output += $newline }
    return $output
}

function Write-PodmanSearchRegistries {
    param(
        [string[]]$Names = @('docker.io', 'ghcr.io', 'quay.io'),
        [string[]]$RemoveNames = @('ghrc.io'),
        [string]$Stamp = (Get-Date -Format 'yyyyMMdd-HHmmss')
    )

    $podman = Get-PodmanPath
    if (-not $podman) {
        throw 'podman.exe nao encontrado; registries.conf do Podman machine nao foi alterado'
    }

    $readSh = 'if [ -f $HOME/.config/containers/registries.conf ]; then printf FILE:; base64 -w 0 $HOME/.config/containers/registries.conf; else printf MISSING:; fi'
    $read = Invoke-PodmanMachineSshRaw -Podman $podman -Command $readSh
    if ($read.Code -ne 0) { throw "falha ao ler registries.conf do Podman machine. Codigo $($read.Code)" }

    $readPayload = (([string]$read.Text) -replace '\s', '')
    $hadExistingFile = $readPayload.StartsWith('FILE:')
    $existingText = ''
    if ($hadExistingFile) {
        $encodedExisting = $readPayload.Substring(5)
        try {
            $existingText = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($encodedExisting))
        } catch {
            throw 'registries.conf do Podman machine esta corrompido; nenhuma alteracao foi aplicada'
        }
    } elseif (-not $readPayload.StartsWith('MISSING:')) {
        throw 'resposta inesperada ao ler registries.conf do Podman machine; nenhuma alteracao foi aplicada'
    }

    $updatedText = Update-PodmanSearchRegistriesText -Text $existingText -Names $Names -RemoveNames $RemoveNames
    $line = (($updatedText -split "`r?`n") | Where-Object { $_ -match '^\s*unqualified-search-registries\s*=' } | Select-Object -First 1)
    Write-Log "configurando registries.conf no Podman machine: $line"

    $contentBase64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($updatedText))
    $remoteScript = @'
set -eu
dir="$HOME/.config/containers"
file="$dir/registries.conf"
backup="$dir/registries.conf.bak-__STAMP__"
tmp="$dir/registries.conf.tmp.__TOKEN__"
mkdir -p "$dir"
if [ -f "$file" ]; then
    cp -- "$file" "$backup"
    test -f "$backup"
fi
printf %s '__CONTENT__' | base64 -d > "$tmp"
if [ -f "$file" ]; then
    chmod --reference="$file" "$tmp"
else
    chmod 600 "$tmp"
fi
mv -f -- "$tmp" "$file"
'@
    $remoteScript = $remoteScript.Replace('__STAMP__', $Stamp).Replace('__TOKEN__', ([Guid]::NewGuid().ToString('N'))).Replace('__CONTENT__', $contentBase64)
    $scriptBase64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($remoteScript))
    $writeSh = "printf %s $scriptBase64 | base64 -d | sh"

    $backupRemote = '$HOME/.config/containers/registries.conf.bak-' + $Stamp
    $write = Invoke-Native $podman @('machine', 'ssh', '--', $writeSh) 'podman-registries' -Quiet
    if ($write.Code -ne 0) {
        if ($hadExistingFile) {
            $restoreSh = "if [ -f $backupRemote ]; then cp -- $backupRemote `$HOME/.config/containers/registries.conf; fi"
        } else {
            $restoreSh = 'rm -f $HOME/.config/containers/registries.conf'
        }
        Invoke-Native $podman @('machine', 'ssh', '--', $restoreSh) 'podman-registries-rollback' | Out-Null
        throw "falha ao escrever registries.conf no Podman machine. Codigo $($write.Code)"
    }

    $verify = Invoke-PodmanMachineSshRaw -Podman $podman -Command $readSh
    if ($verify.Code -ne 0) {
        if ($hadExistingFile) {
            $restoreSh = "if [ -f $backupRemote ]; then cp -- $backupRemote `$HOME/.config/containers/registries.conf; fi"
        } else {
            $restoreSh = 'rm -f $HOME/.config/containers/registries.conf'
        }
        Invoke-Native $podman @('machine', 'ssh', '--', $restoreSh) 'podman-registries-rollback' | Out-Null
        throw 'nao foi possivel validar registries.conf do Podman machine; arquivo anterior restaurado'
    }

    $verifyPayload = (([string]$verify.Text) -replace '\s', '')
    $verifiedText = ''
    if ($verifyPayload.StartsWith('FILE:')) {
        try {
            $verifiedText = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($verifyPayload.Substring(5)))
        } catch {
            $verifiedText = ''
        }
    }
    if (-not $verifiedText.Contains($line)) {
        if ($hadExistingFile) {
            $restoreSh = "if [ -f $backupRemote ]; then cp -- $backupRemote `$HOME/.config/containers/registries.conf; fi"
        } else {
            $restoreSh = 'rm -f $HOME/.config/containers/registries.conf'
        }
        Invoke-Native $podman @('machine', 'ssh', '--', $restoreSh) 'podman-registries-rollback' | Out-Null
        throw 'validacao do registries.conf falhou; arquivo anterior restaurado'
    }

    # `podman info` faz o engine ler e validar o registries.conf efetivo.
    $podmanInfo = Invoke-Native $podman @('info') 'podman-info' -Quiet
    if ($podmanInfo.Code -ne 0) {
        if ($hadExistingFile) {
            $restoreSh = "if [ -f $backupRemote ]; then cp -- $backupRemote `$HOME/.config/containers/registries.conf; fi"
        } else {
            $restoreSh = 'rm -f $HOME/.config/containers/registries.conf'
        }
        Invoke-Native $podman @('machine', 'ssh', '--', $restoreSh) 'podman-registries-rollback' | Out-Null
        throw 'o Podman rejeitou o registries.conf atualizado; arquivo anterior restaurado'
    }

    Write-Log 'registries.conf do Podman machine validado; demais configuracoes preservadas'
    return $true
}

function Add-RegistryItem {
    param(
        [array]$List,
        [Parameter(Mandatory = $true)][string]$Name,
        [string[]]$Engines,
        [int]$Weight = 0
    )

    $items = @($List)
    $entry = $items | Where-Object { $_.name -ieq $Name } | Select-Object -First 1

    if ($entry) {
        Set-JsonProperty -Object $entry -Name 'enabled' -Value $true
        Set-JsonProperty -Object $entry -Name 'weight' -Value $Weight
        Set-JsonProperty -Object $entry -Name 'isSystem' -Value $false
        Set-JsonProperty -Object $entry -Name 'isRemovable' -Value $true
        Set-JsonProperty -Object $entry -Name 'engine' -Value @($Engines)
        return $items
    }

    $created = (Get-Date).ToString('s')
    $new = [pscustomobject][ordered]@{
        id           = $Name
        name         = $Name
        created      = $created
        weight       = $Weight
        enabled      = $true
        isRemovable  = $true
        isSystem     = $false
        engine       = @($Engines)
    }

    return (@($items) + $new)
}

function Expand-RegistryItems {
    param($Items)

    $expanded = @()
    foreach ($item in @($Items)) {
        if ($null -eq $item) { continue }
        if ($item -is [System.Array]) {
            foreach ($nested in $item) {
                if ($null -ne $nested) { $expanded += $nested }
            }
        } else {
            $expanded += $item
        }
    }
    return @($expanded)
}

function Merge-RegistryItems {
    param(
        [array]$Primary,
        [array]$Secondary,
        [string[]]$RemoveNames = @()
    )

    $merged = @()
    $positions = @{}
    $removed = @{}
    foreach ($name in $RemoveNames) { $removed[$name.ToLowerInvariant()] = $true }

    foreach ($source in @($Primary, $Secondary)) {
        foreach ($item in @(Expand-RegistryItems -Items $source)) {
            $name = [string]$item.name
            if (-not $name) { continue }
            if ($removed.ContainsKey($name.ToLowerInvariant())) { continue }
            $key = $name.ToLowerInvariant()
            if ($positions.ContainsKey($key)) {
                # A primeira fonte (registries.json) e a fonte de verdade; a
                # segunda apenas adiciona entradas que existem somente nela.
                continue
            } else {
                $positions[$key] = $merged.Count
                $merged += $item
            }
        }
    }
    return @($merged)
}

function New-RegistryTrustEntry {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [int]$Order = 0
    )

    return [pscustomobject][ordered]@{
        name    = $Name
        tls     = 'verify'
        order   = $Order
        enabled = $true
    }
}

function Set-RegistryTrust {
    param(
        [Parameter(Mandatory = $true)]$Settings,
        [Parameter(Mandatory = $true)][string[]]$Names,
        [string[]]$RemoveNames = @()
    )

    if (-not ($Settings.PSObject.Properties.Name -contains 'registries')) {
        Set-JsonProperty -Object $Settings -Name 'registries' -Value @()
    }
    if ($null -eq $Settings.registries) {
        Set-JsonProperty -Object $Settings -Name 'registries' -Value @()
    }

    $list = @($Settings.registries)
    foreach ($name in $Names) {
        $entry = $list | Where-Object { $_.name -ieq $name } | Select-Object -First 1
        if (-not $entry) {
            $entry = New-RegistryTrustEntry -Name $name -Order 1000
            $list += $entry
        } else {
            Set-JsonProperty -Object $entry -Name 'tls' -Value 'verify'
            Set-JsonProperty -Object $entry -Name 'order' -Value 1000
            Set-JsonProperty -Object $entry -Name 'enabled' -Value $true
        }
    }

    foreach ($removeName in $RemoveNames) {
        $list = @($list | Where-Object { $_.name -ine $removeName })
    }

    Set-JsonProperty -Object $Settings -Name 'registries' -Value $list
}

function New-LocalConnection {
    param(
        [Parameter(Mandatory = $true)][string]$Engine,
        [Parameter(Mandatory = $true)][string]$EngineHost,
        [Parameter(Mandatory = $true)][string]$Program,
        [Parameter(Mandatory = $true)][string]$ApiBase,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$Label,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Controller,
        [Parameter(Mandatory = $true)][string[]]$RegistryNames
    )

    $id = "host.$Engine.local"

    $settings = [pscustomobject][ordered]@{
        api = [pscustomobject][ordered]@{
            baseURL = $ApiBase
            connection = [pscustomobject][ordered]@{
                uri = ''
                relay = ''
            }
            autoStart = $true
            autoReconnect = $true
        }
        program = [pscustomobject][ordered]@{
            name = $Program
            path = ''
            version = ''
        }
        rootfull = $false
        mode = 'mode.automatic'
    }

    if ($Controller) {
        $settings | Add-Member -MemberType NoteProperty -Name 'controller' -Value (
            [pscustomobject][ordered]@{
                name = $Controller
                path = ''
                version = ''
                scope = ''
            }
        ) -Force
    }

    $trust = @()
    foreach ($r in $RegistryNames) {
        $trust += New-RegistryTrustEntry -Name $r -Order 1000
    }
    $settings | Add-Member -MemberType NoteProperty -Name 'registries' -Value $trust -Force

    return [pscustomobject]@{
        id = $id
        name = $Name
        label = $Label
        description = "Conexao local criada pelo ContainerSetup"
        engine = $Engine
        host = $EngineHost
        settings = $settings
    }
}

function Ensure-ConnectionSettings {
    param(
        [Parameter(Mandatory = $true)]$Conn,
        [Parameter(Mandatory = $true)][string]$ApiBase,
        [Parameter(Mandatory = $true)][string]$Program,
        [string]$Controller
    )

    if (-not ($Conn.PSObject.Properties.Name -contains 'settings') -or $null -eq $Conn.settings) {
        Set-JsonProperty -Object $Conn -Name 'settings' -Value ([pscustomobject]@{})
    }

    if (-not ($Conn.settings.PSObject.Properties.Name -contains 'api') -or $null -eq $Conn.settings.api) {
        Set-JsonProperty -Object $Conn.settings -Name 'api' -Value ([pscustomobject]@{})
    }
    if (-not ($Conn.settings.api.PSObject.Properties.Name -contains 'connection') -or $null -eq $Conn.settings.api.connection) {
        Set-JsonProperty -Object $Conn.settings.api -Name 'connection' -Value ([pscustomobject]@{})
    }
    Set-JsonProperty -Object $Conn.settings.api -Name 'baseURL' -Value $ApiBase
    Set-JsonProperty -Object $Conn.settings.api.connection -Name 'uri' -Value ''
    Set-JsonProperty -Object $Conn.settings.api.connection -Name 'relay' -Value ''
    Set-JsonProperty -Object $Conn.settings.api -Name 'autoStart' -Value $true
    Set-JsonProperty -Object $Conn.settings.api -Name 'autoReconnect' -Value $true

    if (-not ($Conn.settings.PSObject.Properties.Name -contains 'program') -or $null -eq $Conn.settings.program) {
        Set-JsonProperty -Object $Conn.settings -Name 'program' -Value ([pscustomobject]@{})
    }
    Set-JsonProperty -Object $Conn.settings.program -Name 'name' -Value $Program
    Set-JsonProperty -Object $Conn.settings.program -Name 'path' -Value ''
    Set-JsonProperty -Object $Conn.settings.program -Name 'version' -Value ''

    if ($Controller) {
        if (-not ($Conn.settings.PSObject.Properties.Name -contains 'controller') -or $null -eq $Conn.settings.controller) {
            Set-JsonProperty -Object $Conn.settings -Name 'controller' -Value ([pscustomobject]@{})
        }
        Set-JsonProperty -Object $Conn.settings.controller -Name 'name' -Value $Controller
        Set-JsonProperty -Object $Conn.settings.controller -Name 'path' -Value ''
        Set-JsonProperty -Object $Conn.settings.controller -Name 'version' -Value ''
        Set-JsonProperty -Object $Conn.settings.controller -Name 'scope' -Value ''
    }

    Set-JsonProperty -Object $Conn.settings -Name 'rootfull' -Value $false
    Set-JsonProperty -Object $Conn.settings -Name 'mode' -Value 'mode.automatic'
}

function Set-RegistriesConfiguration {
    $dataDir = Get-ContainerDesktopUserDataDir
    if (-not (Test-Path $dataDir)) {
        New-Item -ItemType Directory -Path $dataDir -Force | Out-Null
        Write-Log "diretorio de dados do Container Desktop criado: $dataDir"
    } else {
        Write-Log "diretorio de dados do Container Desktop: $dataDir"
    }

    Stop-ContainerDesktopProcesses

    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'

    # registries.json - lista personalizada de registries mostrada na area Registries.
    $registriesPath = Join-Path $dataDir 'registries.json'
    $registries = @()
    if (Test-Path $registriesPath) {
        $raw = Get-Content -LiteralPath $registriesPath -Raw
        if ($raw -and $raw.Trim()) {
            try {
                $parsedRegistries = ConvertFrom-Json $raw
                # No Windows PowerShell 5.1, ConvertFrom-Json devolve o array JSON
                # como um unico array aninhado. Enumerar com foreach mantém cada
                # registry como um item separado para os filtros abaixo.
                foreach ($registryItem in $parsedRegistries) {
                    $registries += $registryItem
                }
            } catch {
                throw "registries.json invalido: $registriesPath"
            }
        }
    }

    # Remove o nome incorreto anterior sem alterar os demais registries.
    $registries = @($registries | Where-Object { $_.name -ine 'ghrc.io' })
    Write-Log ("registries apos migracao: " + ((@($registries) | ForEach-Object { $_.name }) -join ', '))
    $registries = Add-RegistryItem -List $registries -Name 'docker.io' -Engines @('podman', 'docker', 'container') -Weight 1000
    $registries = Add-RegistryItem -List $registries -Name 'quay.io' -Engines @('podman') -Weight 900
    $registries = Add-RegistryItem -List $registries -Name 'ghcr.io' -Engines @('podman') -Weight 800

    # user-settings.json - conexoes Docker e Podman.
    $settingsPath = Join-Path $dataDir 'user-settings.json'
    $settings = Get-FileJson -Path $settingsPath -Default '{}'

    # Preserve registries existentes somente em user-settings.json sem
    # sobrescrever as entradas carregadas de registries.json.
    $settingsRegistries = @()
    if (($settings.PSObject.Properties.Name -contains 'registries') -and $null -ne $settings.registries) {
        $settingsRegistries = @(Expand-RegistryItems -Items $settings.registries)
    }
    $registries = @(Merge-RegistryItems -Primary $registries -Secondary $settingsRegistries -RemoveNames @('ghrc.io'))

    # Faça backups dos dois JSONs antes da primeira escrita.
    $registriesBackup = Backup-JsonFile -Path $registriesPath -Stamp $stamp
    $settingsBackup = Backup-JsonFile -Path $settingsPath -Stamp $stamp

    try {
        Write-TextNoBom -Path $registriesPath -Text (ConvertTo-JsonArrayText -Items $registries)
        Write-Log "registries.json configurado: docker.io, quay.io, ghcr.io"

    if (-not ($settings.PSObject.Properties.Name -contains 'connections') -or $null -eq $settings.connections) {
        Set-JsonProperty -Object $settings -Name 'connections' -Value @()
    }

    # O Container Desktop já cria conexões padrão "System Docker" e "System Podman".
# Criar conexões locas duplicadas pode esgotar as instâncias do named pipe e travar a UI.
# Por isso, as conexões antigas host.docker.local / host.podman.local ficam desativadas.
foreach ($old in @($settings.connections)) {
        if ($old.id -ieq 'host.docker.local' -or $old.id -ieq 'host.podman.local') {
            Set-JsonProperty -Object $old -Name 'disabled' -Value $true
            if ($old.settings -and $old.settings.api) {
                Set-JsonProperty -Object $old.settings.api -Name 'autoStart' -Value $false
                Set-JsonProperty -Object $old.settings.api -Name 'autoReconnect' -Value $false
            }
        }
    }

    $oldDockerConn = @($settings.connections) |
        Where-Object { $_.id -ieq 'host.docker.local' } |
        Select-Object -First 1
    if ($oldDockerConn -and $oldDockerConn.settings) {
        Set-RegistryTrust -Settings $oldDockerConn.settings -Names @('docker.io') -RemoveNames @('ghrc.io')
    }

    $oldPodmanConn = @($settings.connections) |
        Where-Object { $_.id -ieq 'host.podman.local' } |
        Select-Object -First 1
    if ($oldPodmanConn -and $oldPodmanConn.settings) {
        Set-RegistryTrust -Settings $oldPodmanConn.settings -Names @('docker.io', 'quay.io', 'ghcr.io') -RemoveNames @('ghrc.io')
    }

    if (-not ($settings.PSObject.Properties.Name -contains 'connector') -or $null -eq $settings.connector) {
        Set-JsonProperty -Object $settings -Name 'connector' -Value ([pscustomobject]@{})
    }
    Set-JsonProperty -Object $settings.connector -Name 'default' -Value 'system-default.docker'

    if (-not ($settings.PSObject.Properties.Name -contains 'reconnect') -or $null -eq $settings.reconnect) {
        Set-JsonProperty -Object $settings -Name 'reconnect' -Value (
            [pscustomobject][ordered]@{
                enabled = $true
                initialMs = 1000
                maxMs = 30000
                factor = 2
                maxRetries = 0
            }
        )
    } else {
        Set-JsonProperty -Object $settings.reconnect -Name 'enabled' -Value $true
    }

    Set-JsonProperty -Object $settings -Name 'registries' -Value $registries

    $settingsJson = $settings | ConvertTo-Json -Depth 30
    Write-TextNoBom -Path $settingsPath -Text $settingsJson
    Write-Log "user-settings.json configurado com conexoes Docker e Podman"

    try {
        $null = ConvertFrom-Json (Get-Content -LiteralPath $settingsPath -Raw)
        $null = ConvertFrom-Json (Get-Content -LiteralPath $registriesPath -Raw)
        Write-Log 'JSON final validado'
    } catch {
        throw 'falha ao validar JSON gerado'
    }

    $podmanRegistriesOk = Write-PodmanSearchRegistries -Stamp $stamp
    if (-not $podmanRegistriesOk) {
        throw 'nao foi possivel configurar e validar registries.conf no Podman machine'
    }
    } catch {
        if ($settingsBackup -and (Test-Path $settingsBackup)) {
            Copy-Item -LiteralPath $settingsBackup -Destination $settingsPath -Force
        } elseif (Test-Path $settingsPath) {
            Remove-Item -LiteralPath $settingsPath -Force
        }
        if ($registriesBackup -and (Test-Path $registriesBackup)) {
            Copy-Item -LiteralPath $registriesBackup -Destination $registriesPath -Force
        } elseif (Test-Path $registriesPath) {
            Remove-Item -LiteralPath $registriesPath -Force
        }
        Write-Log 'erro ao aplicar registries; JSONs anteriores restaurados'
        throw
    }
}

function Test-RegistriesSearch {
    $docker = Get-DockerCliPath
    $ok = $true

    if ($docker) {
        $r = Invoke-Native 'docker.exe' @('search', '--format', 'json', '--limit', '1', 'alpine') 'docker-search'
        if ($r.Code -eq 0 -and $r.Text -match '"Name"') {
            Write-Log 'busca Docker Hub via Docker OK'
        } else {
            $ok = $false
            Write-Log 'busca Docker Hub via Docker falhou'
        }
    } else {
        $ok = $false
        Write-Log 'docker.exe nao encontrado'
    }

    $podman = Get-PodmanPath
    if (-not $podman) {
        $ok = $false
        Write-Log 'podman.exe nao encontrado'
        return $ok
    }

    # O GHCR permite consultar/puxar imagens, mas nao expoe o catalogo publico
    # usado pelo comando `search`. Valide o acesso real ao registry separadamente.
    $ghcrManifest = Invoke-Native $podman @('manifest', 'inspect', 'ghcr.io/actions/actions-runner') 'podman-ghcr-manifest' -Quiet
    if ($ghcrManifest.Code -eq 0) {
        Write-Log 'acesso ao registry ghcr.io OK (manifest consultado)'
    } else {
        Write-Log 'aviso: nao foi possivel consultar um manifest publico no ghcr.io'
    }

    $unqualified = Invoke-Native $podman @('search', 'alpine', '--limit', '1', '--format', 'json') 'podman-unqualified-search'
    if ($unqualified.Code -eq 0 -and $unqualified.Text -match '"Name"') {
        Write-Log 'busca Podman sem namespace usando unqualified-search-registries OK'
    } else {
        $ok = $false
        Write-Log 'busca Podman sem namespace usando unqualified-search-registries falhou'
    }

    $podmanRegistries = @(
        @{ Name = 'docker.io'; Critical = $true },
        @{ Name = 'quay.io'; Critical = $true },
        @{ Name = 'ghcr.io'; Critical = $false }
    )

    foreach ($item in $podmanRegistries) {
        $registry = "$($item.Name)/alpine"
        $r = Invoke-Native $podman @('search', $registry, '--limit', '1', '--format', 'json') 'podman-search'
        if ($r.Code -eq 0 -and $r.Text -match '"Name"') {
            Write-Log "busca Podman em $($item.Name) OK"
        } elseif ($item.Critical) {
            $ok = $false
            Write-Log "busca Podman em $($item.Name) falhou"
        } else {
            Write-Log "aviso: catalogo publico do $($item.Name) nao suportado; acesso ao registry permanece valido"
        }
    }

    return $ok
}

function Install-RegistriesAction {
    try {
        Install-DockerAction
        Install-PodmanAction
        Install-ContainerDesktopAction
        Set-RegistriesConfiguration
        if (-not (Test-RegistriesSearch)) {
            Write-Log 'aviso: busca de imagens nao passou no teste; revise Docker/Podman/conexoes'
        }
    } finally {
        $cdExe = Get-ContainerDesktopLocalExe
        $running = @(Get-Process -Name 'container-desktop' -ErrorAction SilentlyContinue).Count -gt 0
        if ($cdExe -and -not $running) {
            Write-Log "reabrindo Container Desktop: $cdExe"
            Start-Process -FilePath $cdExe
        }
    }
}

function Restart-ContainerEngines {
    if (-not (Test-Admin)) { throw 'Reiniciar Docker exige administrador.' }

    $svc = Get-Service -Name docker -ErrorAction SilentlyContinue
    if ($svc) {
        Write-Log "reiniciando servico docker: status=$($svc.Status)"
        if ($svc.Status -ne 'Stopped') {
            Restart-Service -Name docker -Force -ErrorAction SilentlyContinue
        } else {
            Start-Service -Name docker -ErrorAction SilentlyContinue
        }
        if (-not (Wait-ServiceState -Name docker -Status Running -TimeoutSeconds 60)) {
            throw 'docker nao voltou a rodar'
        }
        Write-Log 'docker reiniciado'
    } else {
        Write-Log 'servico docker nao encontrado'
    }

    $podman = Get-PodmanPath
    if ($podman) {
        $machines = @(Get-PodmanMachines -Podman $podman)
        if ($machines.Count -eq 0) {
            Write-Log 'nenhuma maquina Podman para reiniciar'
        } else {
            foreach ($m in $machines) {
                Ensure-PodmanMachineApiForwarding -Podman $podman -Machine $m -ForceRestart | Out-Null
            }
            Write-Log 'maquinas Podman reiniciadas'
        }
    } else {
        Write-Log 'podman.exe nao encontrado'
    }
}

function Uninstall-ContainerDesktop {
    Uninstall-ContainerDesktopGitHub
    Uninstall-ContainerDesktopStore
}

function Uninstall-Products {
    param([string[]]$Targets)

    foreach ($t in $Targets) {
        if ($t -ieq 'Docker') {
            Write-Log 'desinstalando Docker Engine'
            $svc = Get-Service -Name docker -ErrorAction SilentlyContinue
            if ($svc) {
                if ($svc.Status -ne 'Stopped') { Stop-Service -Name docker -Force -ErrorAction SilentlyContinue }
                $dockerd = Get-DockerdPath
                if ($dockerd) {
                    Invoke-Native $dockerd @('--unregister-service') 'dockerd' | Out-Null
                } else {
                    Invoke-Native 'sc.exe' @('delete', 'docker') 'sc' | Out-Null
                }
            }
            Get-Process -Name dockerd -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
            Uninstall-WingetPackage -Id 'Docker.DockerCLI' | Out-Null
        }

        if ($t -ieq 'Podman') {
            Write-Log 'desinstalando Podman'
            $podman = Get-PodmanPath
            if ($podman) {
                foreach ($m in @(Get-PodmanMachines -Podman $podman)) {
                    Invoke-Native $podman @('machine', 'stop', $m) 'podman' | Out-Null
                }
            }
            Uninstall-WingetPackage -Id 'RedHat.Podman' | Out-Null
        }

        if ($t -ieq 'ContainerDesktopGitHub') {
            Write-Log 'desinstalando Container Desktop do GitHub'
            Uninstall-ContainerDesktopGitHub
        }

        if ($t -ieq 'ContainerDesktopStore') {
            Write-Log 'desinstalando Container Desktop da loja'
            Uninstall-ContainerDesktopStore
        }

        if ($t -ieq 'ContainerDesktop') {
            Write-Log 'desinstalando Container Desktop'
            Uninstall-ContainerDesktop
        }
    }
}

function Get-ContainerStatus {
    $checks = New-Object System.Collections.Generic.List[object]

    function Add-Check {
        param($Name, $Ok, $Detail)
        $checks.Add([pscustomobject]@{
            Name = $Name
            Ok = [bool]$Ok
            Detail = [string]$Detail
        }) | Out-Null
    }

    $winget = Get-WingetExe
    $wingetDetail = 'nao encontrado'
    if ($winget) { $wingetDetail = $winget }
    Add-Check 'winget disponivel' ([bool]$winget) $wingetDetail

    $dockerCli = Get-DockerCliPath
    $dockerCliDetail = 'nao encontrado'
    if ($dockerCli) { $dockerCliDetail = $dockerCli }
    Add-Check 'docker.exe' ([bool]$dockerCli) $dockerCliDetail

    $svc = Get-Service -Name docker -ErrorAction SilentlyContinue
    $dockerSvcDetail = 'nao instalado'
    if ($svc) { $dockerSvcDetail = "status=$($svc.Status) start=$($svc.StartType)" }
    Add-Check 'servico docker' ($svc -and $svc.Status -eq 'Running') $dockerSvcDetail

    $podman = Get-PodmanPath
    $podmanDetail = 'nao encontrado'
    if ($podman) { $podmanDetail = $podman }
    Add-Check 'podman.exe' ([bool]$podman) $podmanDetail

    if ($podman) {
        $machines = @(Get-PodmanMachines -Podman $podman)
        $podmanMachinesDetail = 'nenhuma'
        if ($machines.Count -gt 0) { $podmanMachinesDetail = "total=$($machines.Count)" }
        Add-Check 'maquinas Podman' ($machines.Count -gt 0) $podmanMachinesDetail

        if ($machines.Count -gt 0) {
            try {
                $apiState = Get-PodmanMachineApiState -Podman $podman -Machine $machines[0]
                Add-Check 'API forwarding Podman' $apiState.Available $apiState.Detail
            } catch {
                Add-Check 'API forwarding Podman' $false $_.Exception.Message
            }
        }
    }

    $cdVer = Get-ContainerDesktopLocalVersion
    $cdGitHubDetail = 'nao instalado localmente'
    if ($cdVer) { $cdGitHubDetail = $cdVer }
    Add-Check 'Container Desktop GitHub' ([bool]$cdVer) $cdGitHubDetail

    $cdStore = Get-AppxPackage -Name 'IonutStoica.ContainerDesktop' -ErrorAction SilentlyContinue
    $cdStoreDetail = 'nao instalado'
    if ($cdStore) { $cdStoreDetail = [string]$cdStore.Version }
    Add-Check 'Container Desktop loja' ([bool]$cdStore) $cdStoreDetail

    $cdRegPath = Get-ContainerDesktopArpRegistryPath
    $cdRegOk = Test-Path $cdRegPath
    $cdRegDetail = 'sem registro no ARP'
    if ($cdRegOk) {
        $cdReg = Get-ItemProperty -Path $cdRegPath -ErrorAction SilentlyContinue
        if ($cdReg -and $cdReg.DisplayVersion) {
            $cdRegDetail = [string]$cdReg.DisplayVersion
        } else {
            $cdRegDetail = 'registrado'
        }
    }
    Add-Check 'Container Desktop GitHub no ARP' $cdRegOk $cdRegDetail

    $dataDir = Get-ContainerDesktopUserDataDir
    Add-Check 'diretorio de dados Container Desktop' (Test-Path $dataDir) $dataDir

    try {
        $tasks = @(Get-ScheduledTask -TaskName 'init Docker WSL' -ErrorAction SilentlyContinue)
        $taskDetail = 'ausente'
        if ($tasks.Count -gt 0) { $taskDetail = 'presente' }
        Add-Check 'tarefa obsoleta init Docker WSL' ($tasks.Count -eq 0) $taskDetail
    } catch {
        Add-Check 'tarefa obsoleta init Docker WSL' $true 'modulo indisponivel'
    }

    return $checks
}

function Show-Status {
    Write-Log '== status =='
    foreach ($c in (Get-ContainerStatus)) {
        $mark = if ($c.Ok) { 'OK  ' } else { 'FALHA' }
        Write-Log ("[{0}] {1} :: {2}" -f $mark, $c.Name, $c.Detail)
    }
}

function Show-Help {
    Write-Log '== ajuda =='
    Write-Log 'Gui                  abre a interface grafica'
    Write-Log 'Check                alias de Status'
    Write-Log 'Status               mostra estado atual sem alterar nada'
    Write-Log 'Docker               instala Docker CLI e registra o servico docker'
    Write-Log 'Podman               instala Podman e inicia a maquina'
    Write-Log 'ContainerDesktop     instala Container Desktop pela fonte escolhida'
    Write-Log 'Registries           instala Docker/Podman/Container Desktop e configura Registries'
    Write-Log 'Restart              reinicia Docker e as maquinas Podman'
    Write-Log 'Uninstall            remove produtos selecionados em -Target'
    Write-Log 'Exemplo: .\ContainerSetup.ps1 -Action Registries'
    Write-Log 'Exemplo: .\ContainerSetup.ps1 -Action Uninstall -Target Docker'
    Write-Log 'Exemplo: .\ContainerSetup.ps1 -Action Uninstall -Target ContainerDesktopStore'
    Write-Log 'Exemplo: .\ContainerSetup.ps1 -Action Uninstall -Target ContainerDesktopGitHub'
}

# ---------- acoes de console ----------
if ($Action -eq 'Help') {
    Show-Help
    exit 0
}

if ($Action -eq 'Check' -or $Action -eq 'Status') {
    Show-Status
    exit 0
}

if ($Action -eq 'Docker') {
    try { Install-DockerAction } catch { Write-Log "[ERRO] $($_.Exception.Message)"; exit 1 }
    exit 0
}

if ($Action -eq 'Podman') {
    try { Install-PodmanAction } catch { Write-Log "[ERRO] $($_.Exception.Message)"; exit 1 }
    exit 0
}

if ($Action -eq 'ContainerDesktop') {
    try { Install-ContainerDesktopAction } catch { Write-Log "[ERRO] $($_.Exception.Message)"; exit 1 }
    exit 0
}

if ($Action -eq 'Registries') {
    try { Install-RegistriesAction } catch { Write-Log "[ERRO] $($_.Exception.Message)"; exit 1 }
    exit 0
}

if ($Action -eq 'Restart') {
    try { Restart-ContainerEngines } catch { Write-Log "[ERRO] $($_.Exception.Message)"; exit 1 }
    exit 0
}

if ($Action -eq 'Uninstall') {
    try { Uninstall-Products -Targets $Target } catch { Write-Log "[ERRO] $($_.Exception.Message)"; exit 1 }
    exit 0
}

# ---------- GUI ----------
if ($Action -eq 'Gui') {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    [System.Windows.Forms.Application]::EnableVisualStyles()

    $form = New-Object System.Windows.Forms.Form
    $form.Text = "Container Setup - Docker, Podman, Container Desktop"
    $form.Size = New-Object System.Drawing.Size(900, 760)
    $form.StartPosition = 'CenterScreen'

    function Add-LogLine([string]$Msg) {
        $line = ("[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), $Msg)
        try { $script:txtLog.AppendText($line + "`r`n") } catch {}
        try { Add-Content -LiteralPath $LogFile -Value ("[{0}] {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Msg) -Encoding UTF8 } catch {}
    }

    Set-Item function:Write-Log -Value ${function:Add-LogLine}

    $lblTitle = New-Object System.Windows.Forms.Label
    $lblTitle.Text = 'Instalar, configurar e desinstalar Docker, Podman e Container Desktop'
    $lblTitle.Location = New-Object System.Drawing.Point(12, 10)
    $lblTitle.Size = New-Object System.Drawing.Size(860, 20)
    $form.Controls.Add($lblTitle)

    $lblInfo = New-Object System.Windows.Forms.Label
    $lblInfo.Location = New-Object System.Drawing.Point(12, 34)
    $lblInfo.Size = New-Object System.Drawing.Size(860, 20)
    $lblInfo.Text = "Fonte Container Desktop: $ContainerDesktopSource   Grupo pipe Docker: $PipeGroup"
    $form.Controls.Add($lblInfo)

    $lblStatus = New-Object System.Windows.Forms.Label
    $lblStatus.Location = New-Object System.Drawing.Point(12, 58)
    $lblStatus.Size = New-Object System.Drawing.Size(860, 20)
    $form.Controls.Add($lblStatus)

    $btnStatus = New-Object System.Windows.Forms.Button
    $btnStatus.Text = 'Verificar status'
    $btnStatus.Location = New-Object System.Drawing.Point(12, 88)
    $btnStatus.Size = New-Object System.Drawing.Size(150, 30)
    $form.Controls.Add($btnStatus)

    $btnDocker = New-Object System.Windows.Forms.Button
    $btnDocker.Text = 'Instalar Docker'
    $btnDocker.Location = New-Object System.Drawing.Point(172, 88)
    $btnDocker.Size = New-Object System.Drawing.Size(150, 30)
    $form.Controls.Add($btnDocker)

    $btnPodman = New-Object System.Windows.Forms.Button
    $btnPodman.Text = 'Instalar Podman'
    $btnPodman.Location = New-Object System.Drawing.Point(332, 88)
    $btnPodman.Size = New-Object System.Drawing.Size(150, 30)
    $form.Controls.Add($btnPodman)

    $btnCd = New-Object System.Windows.Forms.Button
    $btnCd.Text = 'Instalar Container Desktop'
    $btnCd.Location = New-Object System.Drawing.Point(492, 88)
    $btnCd.Size = New-Object System.Drawing.Size(200, 30)
    $form.Controls.Add($btnCd)

    $btnRegistries = New-Object System.Windows.Forms.Button
    $btnRegistries.Text = 'Configurar Registries'
    $btnRegistries.Location = New-Object System.Drawing.Point(702, 88)
    $btnRegistries.Size = New-Object System.Drawing.Size(170, 30)
    $form.Controls.Add($btnRegistries)

    $btnRestart = New-Object System.Windows.Forms.Button
    $btnRestart.Text = 'Reiniciar servicos'
    $btnRestart.Location = New-Object System.Drawing.Point(12, 128)
    $btnRestart.Size = New-Object System.Drawing.Size(150, 30)
    $form.Controls.Add($btnRestart)

    $btnUninstall = New-Object System.Windows.Forms.Button
    $btnUninstall.Text = 'Desinstalar selecionados'
    $btnUninstall.Location = New-Object System.Drawing.Point(172, 128)
    $btnUninstall.Size = New-Object System.Drawing.Size(190, 30)
    $form.Controls.Add($btnUninstall)

    $btnExit = New-Object System.Windows.Forms.Button
    $btnExit.Text = 'Sair'
    $btnExit.Location = New-Object System.Drawing.Point(372, 128)
    $btnExit.Size = New-Object System.Drawing.Size(110, 30)
    $form.Controls.Add($btnExit)

    $grpUninstall = New-Object System.Windows.Forms.GroupBox
    $grpUninstall.Text = 'Desinstalar'
    $grpUninstall.Location = New-Object System.Drawing.Point(12, 170)
    $grpUninstall.Size = New-Object System.Drawing.Size(860, 110)
    $form.Controls.Add($grpUninstall)

    $chkDocker = New-Object System.Windows.Forms.CheckBox
    $chkDocker.Text = 'Docker'
    $chkDocker.Location = New-Object System.Drawing.Point(12, 22)
    $chkDocker.Size = New-Object System.Drawing.Size(160, 20)
    $grpUninstall.Controls.Add($chkDocker)

    $chkPodman = New-Object System.Windows.Forms.CheckBox
    $chkPodman.Text = 'Podman'
    $chkPodman.Location = New-Object System.Drawing.Point(182, 22)
    $chkPodman.Size = New-Object System.Drawing.Size(160, 20)
    $grpUninstall.Controls.Add($chkPodman)

    $chkCd = New-Object System.Windows.Forms.CheckBox
    $chkCd.Text = 'Container Desktop GitHub'
    $chkCd.Location = New-Object System.Drawing.Point(352, 22)
    $chkCd.Size = New-Object System.Drawing.Size(180, 20)
    $grpUninstall.Controls.Add($chkCd)

    $chkCdStore = New-Object System.Windows.Forms.CheckBox
    $chkCdStore.Text = 'Container Desktop Loja'
    $chkCdStore.Location = New-Object System.Drawing.Point(352, 44)
    $chkCdStore.Size = New-Object System.Drawing.Size(180, 20)
    $grpUninstall.Controls.Add($chkCdStore)

    $chkClearData = New-Object System.Windows.Forms.CheckBox
    $chkClearData.Text = 'Nao apagar dados de container nesta versao'
    $chkClearData.Location = New-Object System.Drawing.Point(12, 70)
    $chkClearData.Size = New-Object System.Drawing.Size(420, 20)
    $chkClearData.Checked = $true
    $chkClearData.Enabled = $false
    $grpUninstall.Controls.Add($chkClearData)

    $txtLog = New-Object System.Windows.Forms.TextBox
    $txtLog.Multiline = $true
    $txtLog.ReadOnly = $true
    $txtLog.ScrollBars = 'Vertical'
    $txtLog.Location = New-Object System.Drawing.Point(12, 264)
    $txtLog.Size = New-Object System.Drawing.Size(860, 430)
    $form.Controls.Add($txtLog)

    if (Test-Path $LogFile) {
        try { $txtLog.Text = [IO.File]::ReadAllText($LogFile) } catch {}
    }

    function Start-ElevatedAction {
        param(
            [Parameter(Mandatory = $true)][string]$ActionName,
            [string[]]$ActionTargets
        )

        if (-not $PSCommandPath) {
            Add-LogLine '[ERRO] caminho do script nao identificado'
            return
        }

        $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $PSCommandPath + '"'), '-Action', $ActionName)
        if ($ActionTargets -and $ActionTargets.Count -gt 0) {
            $argList += '-Target'
            foreach ($t in $ActionTargets) { $argList += $t }
        }

        try {
            $p = Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList $argList -Wait -PassThru
            if ($p.ExitCode -ne 0) {
                Add-LogLine "[ERRO] acao $ActionName terminou com codigo $($p.ExitCode)"
            } else {
                Add-LogLine "acao $ActionName concluida"
            }
        } catch {
            Add-LogLine "[ERRO] nao foi possivel elevar: $($_.Exception.Message)"
        }

        try {
            $txtLog.Text = [IO.File]::ReadAllText($LogFile)
        } catch {}

        try {
            $checks = @(Get-ContainerStatus)
            $ok = (@($checks | Where-Object { -not $_.Ok })).Count
            $lblStatus.Text = ("Itens com falha: " + $ok)
        } catch {}
    }

    $btnStatus.Add_Click({
        try {
            $checks = @(Get-ContainerStatus)
            Add-LogLine '== status =='
            foreach ($c in $checks) {
                $mark = if ($c.Ok) { 'OK  ' } else { 'FALHA' }
                Add-LogLine ("[{0}] {1} :: {2}" -f $mark, $c.Name, $c.Detail)
            }
            $fails = (@($checks | Where-Object { -not $_.Ok })).Count
            $lblStatus.Text = "Itens com falha: $fails"
        } catch {
            Add-LogLine "[ERRO] $($_.Exception.Message)"
        }
    })

    $btnDocker.Add_Click({
        $r = [System.Windows.Forms.MessageBox]::Show($form, "Instalar Docker CLI e registrar o servico docker?`r`n`r`nPode elevar por UAC.", 'Docker', 'YesNo', 'Question')
        if ($r -eq 'Yes') { Start-ElevatedAction -ActionName 'Docker' }
    })

    $btnPodman.Add_Click({
        $r = [System.Windows.Forms.MessageBox]::Show($form, "Instalar Podman e iniciar a maquina Podman?`r`n`r`nPode elevar por UAC.", 'Podman', 'YesNo', 'Question')
        if ($r -eq 'Yes') { Start-ElevatedAction -ActionName 'Podman' }
    })

    $btnCd.Add_Click({
        $msg = "Instalar Container Desktop pela fonte $ContainerDesktopSource?"
        $r = [System.Windows.Forms.MessageBox]::Show($form, $msg, 'Container Desktop', 'YesNo', 'Question')
        if ($r -eq 'Yes') { Start-ElevatedAction -ActionName 'ContainerDesktop' }
    })

    $btnRegistries.Add_Click({
        $r = [System.Windows.Forms.MessageBox]::Show($form, "Configurar Registries para Docker e Podman?`r`n`r`nVai instalar/atualizar os componentes e fechar o Container Desktop.", 'Registries', 'YesNo', 'Question')
        if ($r -eq 'Yes') { Start-ElevatedAction -ActionName 'Registries' }
    })

    $btnRestart.Add_Click({
        $r = [System.Windows.Forms.MessageBox]::Show($form, "Reiniciar Docker e as maquinas Podman?", 'Reiniciar', 'YesNo', 'Question')
        if ($r -eq 'Yes') { Start-ElevatedAction -ActionName 'Restart' }
    })

    $btnUninstall.Add_Click({
        $targets = @()
        if ($chkDocker.Checked) { $targets += 'Docker' }
        if ($chkPodman.Checked) { $targets += 'Podman' }
        if ($chkCd.Checked) { $targets += 'ContainerDesktopGitHub' }
        if ($chkCdStore.Checked) { $targets += 'ContainerDesktopStore' }

        if ($targets.Count -eq 0) {
            [System.Windows.Forms.MessageBox]::Show($form, 'Marque pelo menos um produto.', 'Desinstalar', 'OK', 'Warning') | Out-Null
            return
        }

        $msg = "Desinstalar: " + ($targets -join ', ') + "?`r`n`r`nImagens e volumes nao serao apagados."
        $r = [System.Windows.Forms.MessageBox]::Show($form, $msg, 'Desinstalar', 'YesNo', 'Warning')
        if ($r -eq 'Yes') { Start-ElevatedAction -ActionName 'Uninstall' -ActionTargets $targets }
    })

    $btnExit.Add_Click({ $form.Close() })

    Add-LogLine 'Pronto. Use os botoes para instalar, configurar ou desinstalar.'
    [void]$form.ShowDialog()
}