<#
  Instala o widget do Hello, Mãe! para abrir junto com o Windows e já o abre agora.
    Instalar:  powershell -ExecutionPolicy Bypass -File instalar-widget.ps1
    Remover:   powershell -ExecutionPolicy Bypass -File instalar-widget.ps1 -Remover
  Remover apaga o atalho de inicialização e a senha salva (%APPDATA%\HelloMae-Widget).
#>
param([switch]$Remover)

$widget   = Join-Path $PSScriptRoot 'HelloMae-Widget.ps1'
$startup  = [Environment]::GetFolderPath('Startup')
$shortcut = Join-Path $startup 'Hello, Mae - widget.lnk'
$data     = Join-Path $env:APPDATA 'HelloMae-Widget'

# Fecha a cópia que estiver aberta
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
  Where-Object { $_.CommandLine -like '*HelloMae-Widget.ps1*' -and $_.ProcessId -ne $PID } |
  ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }

if ($Remover) {
  Remove-Item $shortcut -ErrorAction SilentlyContinue
  Remove-Item $data -Recurse -Force -ErrorAction SilentlyContinue
  Write-Host 'Widget removido.'
  return
}

$ps   = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$argLine = "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$widget`""

$sh = New-Object -ComObject WScript.Shell
$lnk = $sh.CreateShortcut($shortcut)
$lnk.TargetPath = $ps
$lnk.Arguments = $argLine
$lnk.WorkingDirectory = $PSScriptRoot
$lnk.WindowStyle = 7
$lnk.Description = 'Avisa quando a Mãe manda mensagem pelo app Hello, Mãe!'
$lnk.Save()

Start-Process -FilePath $ps -ArgumentList $argLine -WindowStyle Hidden
Write-Host "Pronto: o widget abre junto com o Windows (atalho em $shortcut) e já está aberto agora."
Write-Host 'Procure o ícone verde com a letra M perto do relógio (pode estar na setinha ^).'
