<#
  Widget do Hello, Mãe! para o Windows.
  Fica como um ícone perto do relógio, confere a planilha de comentários de tempos em tempos
  e mostra uma notificação quando chega mensagem nova. Clique no ícone para ver as mensagens.

  A senha de administrador é pedida na primeira vez e fica guardada só neste computador,
  criptografada pelo Windows (em %APPDATA%\HelloMae-Widget). Nada disso vai para o GitHub.

  Para instalar (abrir junto com o Windows), rode instalar-widget.ps1.
  Teste sem internet nem senha:  powershell -ExecutionPolicy Bypass -File HelloMae-Widget.ps1 -Demo
#>
param([switch]$Demo)

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$AppUrl      = 'https://guilherme-paiva1999.github.io/hello-mae/'
$AdminUrl    = $AppUrl + '#admin'
# Mesmo endereço do config.js. O widget tenta ler o config.js do site; este é o reserva.
$FeedbackUrl = 'https://script.google.com/macros/s/AKfycbyyFWCOTxMW53on2PDYm_vaw8kuDWXy7pSdrYLAmhgg30g5CJ3hVoNUnWXn9mh8rS1B/exec'
$IntervalMin = 3
$MaxShown    = 40

$Dir      = Join-Path $env:APPDATA 'HelloMae-Widget'
$KeyFile  = Join-Path $Dir 'admin.key'
$SeenFile = Join-Path $Dir 'seen.txt'
New-Item -ItemType Directory -Force $Dir | Out-Null
if ($Demo) { $SeenFile = Join-Path $Dir 'seen-demo.txt'; 'd1' | Set-Content $SeenFile }   # no demo, 2 mensagens aparecem como novas

# Só uma cópia aberta por vez
$created = $false
$script:Mutex = New-Object System.Threading.Mutex($true, 'Local\HelloMaeWidget', [ref]$created)
if (-not $created -and -not $Demo) { exit }

$script:Items    = @()
$script:Unread   = @()
$script:Notified = New-Object 'System.Collections.Generic.HashSet[string]'
$script:LastOk   = $null
$script:LastErr  = $null
$script:Drafts   = @{}   # rascunhos de resposta, por id do comentário

# ---------- Senha (guardada com DPAPI: só este usuário, neste PC, consegue ler) ----------
function Get-AdminKey {
  if (-not (Test-Path $KeyFile)) { return $null }
  try {
    $s = Get-Content $KeyFile -ErrorAction Stop | ConvertTo-SecureString -ErrorAction Stop
    $b = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($s)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($b) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b) }
  } catch { return $null }
}

function Request-AdminKey([string]$why) {
  $f = New-Object Windows.Forms.Form
  $f.Text = 'Hello, Mãe! — senha'
  $f.ClientSize = New-Object Drawing.Size(360, 150)
  $f.FormBorderStyle = 'FixedDialog'; $f.StartPosition = 'CenterScreen'
  $f.MaximizeBox = $false; $f.MinimizeBox = $false; $f.TopMost = $true
  $f.Font = New-Object Drawing.Font('Segoe UI', 9.5)
  $l = New-Object Windows.Forms.Label
  $l.Text = ($why + "Digite a senha de administrador (a mesma da Área do Gui no app):").Trim()
  $l.SetBounds(14, 12, 332, 44)
  $t = New-Object Windows.Forms.TextBox
  $t.UseSystemPasswordChar = $true; $t.SetBounds(14, 62, 332, 26)
  $ok = New-Object Windows.Forms.Button
  $ok.Text = 'Salvar'; $ok.DialogResult = 'OK'; $ok.SetBounds(186, 104, 76, 30)
  $no = New-Object Windows.Forms.Button
  $no.Text = 'Cancelar'; $no.DialogResult = 'Cancel'; $no.SetBounds(270, 104, 76, 30)
  $f.Controls.AddRange(@($l, $t, $ok, $no)); $f.AcceptButton = $ok; $f.CancelButton = $no
  $res = $f.ShowDialog(); $k = $t.Text.Trim(); $f.Dispose()
  if ($res -ne 'OK' -or -not $k) { return $null }
  ConvertTo-SecureString $k -AsPlainText -Force | ConvertFrom-SecureString | Set-Content $KeyFile
  return $k
}

# ---------- Dados ----------
function Update-FeedbackUrl {
  try {
    $r = Invoke-WebRequest -Uri ($AppUrl + 'config.js') -UseBasicParsing -TimeoutSec 20
    $m = [regex]::Match($r.Content, "feedbackUrl:\s*'([^']+)'")
    if ($m.Success) { $script:FeedbackUrl = $m.Groups[1].Value }
  } catch {}
}

function Get-DemoItems {
  $now = [DateTime]::UtcNow
  @(
    [pscustomobject]@{ id='d3'; at=$now.AddMinutes(-4).ToString('o');  name='Mãe'; title='Notícia da semana'; step=''; rating='😍 Adorei'; text='Adorei a notícia do mercado de Natal! Quero ir patinar 😄'; progress='3 de 6 etapas'; reply=''; repliedAt='' }
    [pscustomobject]@{ id='d2'; at=$now.AddHours(-20).ToString('o');   name='Mãe'; title='Etapa 3 · Bagagem'; step='Exercício 4: ouvir'; rating='😕 Difícil'; text='Não entendi a palavra "reclaim".'; progress='3 de 6 etapas'; reply=''; repliedAt='' }
    [pscustomobject]@{ id='d1'; at=$now.AddDays(-3).ToString('o');     name='Mãe'; title='Tela inicial'; step=''; rating='🙂 Bom'; text='Bom dia, filho! O app está ótimo.'; progress='2 de 6 etapas'; reply='Que bom, mãe! Beijo'; repliedAt=$now.AddDays(-3).ToString('o') }
  )
}

# Chama a planilha com a senha e devolve a resposta (JSON). Erro "senha" = senha errada.
function Invoke-Sheet([string]$query) {
  if (-not $script:Key) { throw 'sem senha' }
  $u = $script:FeedbackUrl + '?key=' + [uri]::EscapeDataString($script:Key) + $query
  $r = Invoke-WebRequest -Uri $u -UseBasicParsing -TimeoutSec 30
  $ms = New-Object IO.MemoryStream; $r.RawContentStream.CopyTo($ms)
  $d = [Text.Encoding]::UTF8.GetString($ms.ToArray()) | ConvertFrom-Json
  if (-not $d.ok) { throw ([string]$d.error) }
  return $d
}

function Get-Messages {
  if ($Demo) { return Get-DemoItems }
  return @((Invoke-Sheet '').items | Where-Object { $_.id })
}

# Grava a resposta do Gui na planilha. Ela aparece no app da Mãe, no cartão Respostas, por 24 horas.
function Send-Reply([string]$id, [string]$text) {
  if ($Demo) { Start-Sleep -Milliseconds 300; return }
  [void](Invoke-Sheet ('&action=reply&id=' + [uri]::EscapeDataString($id) + '&text=' + [uri]::EscapeDataString($text)))
}

function Get-Seen {
  $set = New-Object 'System.Collections.Generic.HashSet[string]'
  if (Test-Path $SeenFile) { Get-Content $SeenFile -Encoding UTF8 | ForEach-Object { [void]$set.Add($_) } }
  return ,$set
}

function Save-Seen([string[]]$ids) { $ids | Set-Content $SeenFile -Encoding UTF8 }

function Format-When([string]$s) {
  try {
    $d = [datetime]::Parse($s, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).ToLocalTime()
    $days = ([datetime]::Today - $d.Date).Days
    if ($days -eq 0) { return 'hoje, ' + $d.ToString('HH:mm') }
    if ($days -eq 1) { return 'ontem, ' + $d.ToString('HH:mm') }
    return $d.ToString('dd/MM/yyyy HH:mm')
  } catch { return $s }
}

function Limit-Text([string]$s, [int]$n) { if ($s.Length -le $n) { $s } else { $s.Substring(0, $n - 1) + '…' } }

# ---------- Ícones ----------
function New-TrayIcon([bool]$unread) {
  $bmp = New-Object Drawing.Bitmap 32, 32
  $g = [Drawing.Graphics]::FromImage($bmp)
  $g.SmoothingMode = 'AntiAlias'; $g.TextRenderingHint = 'AntiAliasGridFit'
  $g.FillEllipse((New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(46, 125, 91))), 1, 1, 30, 30)
  $font = New-Object Drawing.Font('Segoe UI', 17, [Drawing.FontStyle]::Bold, [Drawing.GraphicsUnit]::Pixel)
  $sf = New-Object Drawing.StringFormat; $sf.Alignment = 'Center'; $sf.LineAlignment = 'Center'
  $g.DrawString('M', $font, [Drawing.Brushes]::White, (New-Object Drawing.RectangleF(0, 1, 32, 32)), $sf)
  if ($unread) {
    $g.FillEllipse([Drawing.Brushes]::White, 16, 0, 16, 16)
    $g.FillEllipse((New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(220, 38, 38))), 18, 2, 12, 12)
  }
  $g.Dispose()
  return [Drawing.Icon]::FromHandle($bmp.GetHicon())
}
$IconNormal = New-TrayIcon $false
$IconUnread = New-TrayIcon $true

# ---------- Janela de mensagens ----------
$Green  = [Drawing.Color]::FromArgb(46, 125, 91)
$Muted  = [Drawing.Color]::FromArgb(110, 110, 110)
$Orange = [Drawing.Color]::FromArgb(194, 94, 0)

$form = New-Object Windows.Forms.Form
$form.Text = 'Hello, Mãe! — mensagens'
$form.Icon = $IconNormal
$form.ClientSize = New-Object Drawing.Size(420, 540)
$form.FormBorderStyle = 'SizableToolWindow'; $form.MinimumSize = New-Object Drawing.Size(340, 320)
$form.StartPosition = 'Manual'; $form.ShowInTaskbar = $false; $form.TopMost = $true
$form.BackColor = [Drawing.Color]::FromArgb(246, 246, 243)
$form.Font = New-Object Drawing.Font('Segoe UI', 9.5)

$list = New-Object Windows.Forms.FlowLayoutPanel
$list.Dock = 'Fill'; $list.AutoScroll = $true; $list.FlowDirection = 'TopDown'; $list.WrapContents = $false
$list.Padding = New-Object Windows.Forms.Padding(10, 6, 10, 10)

$top = New-Object Windows.Forms.Panel
$top.Dock = 'Top'; $top.Height = 54; $top.BackColor = $Green
$title = New-Object Windows.Forms.Label
$title.Text = 'Mensagens da Mãe'; $title.ForeColor = [Drawing.Color]::White
$title.Font = New-Object Drawing.Font('Segoe UI Semibold', 13); $title.SetBounds(12, 4, 380, 28)
$status = New-Object Windows.Forms.Label
$status.ForeColor = [Drawing.Color]::FromArgb(220, 240, 230); $status.SetBounds(13, 31, 390, 20)
$top.Controls.AddRange(@($title, $status))

$bottom = New-Object Windows.Forms.FlowLayoutPanel
$bottom.Dock = 'Bottom'; $bottom.Height = 46; $bottom.Padding = New-Object Windows.Forms.Padding(8, 7, 8, 6)
$bottom.BackColor = [Drawing.Color]::White
$btnAdmin = New-Object Windows.Forms.Button
$btnAdmin.Text = 'Abrir a Área do Gui'; $btnAdmin.AutoSize = $true; $btnAdmin.Height = 30; $btnAdmin.FlatStyle = 'Flat'
$btnRefresh = New-Object Windows.Forms.Button
$btnRefresh.Text = 'Atualizar'; $btnRefresh.AutoSize = $true; $btnRefresh.Height = 30; $btnRefresh.FlatStyle = 'Flat'
$bottom.Controls.AddRange(@($btnAdmin, $btnRefresh))

# A área que preenche vem primeiro, para o topo e o rodapé ocuparem as bordas
$form.Controls.Add($list); $form.Controls.Add($top); $form.Controls.Add($bottom)

function New-Card($m, [bool]$isNew, [int]$w) {
  $c = New-Object Windows.Forms.FlowLayoutPanel
  $c.FlowDirection = 'TopDown'; $c.WrapContents = $false; $c.AutoSize = $true
  $c.MinimumSize = New-Object Drawing.Size($w, 0); $c.MaximumSize = New-Object Drawing.Size($w, 0)
  $c.Padding = New-Object Windows.Forms.Padding(10, 8, 10, 8); $c.Margin = New-Object Windows.Forms.Padding(0, 4, 0, 4)
  $c.BackColor = if ($isNew) { [Drawing.Color]::FromArgb(255, 247, 214) } else { [Drawing.Color]::White }
  $inner = $w - 22
  $add = {
    param([string]$text, $color, $font)
    $l = New-Object Windows.Forms.Label
    $l.Text = $text; $l.AutoSize = $true; $l.MaximumSize = New-Object Drawing.Size($inner, 0)
    $l.Margin = New-Object Windows.Forms.Padding(0, 1, 0, 1); $l.UseMnemonic = $false
    if ($color) { $l.ForeColor = $color }
    if ($font) { $l.Font = $font }
    $c.Controls.Add($l)
  }
  $meta = (@((Format-When ([string]$m.at)), [string]$m.name, [string]$m.rating) | Where-Object { $_ }) -join '  ·  '
  if ($isNew) { $meta = 'NOVA  ·  ' + $meta }
  & $add $meta $Muted (New-Object Drawing.Font('Segoe UI', 8.5))
  $where = (@([string]$m.title, [string]$m.step) | Where-Object { $_ }) -join ' · '
  if ($where) { & $add $where $null (New-Object Drawing.Font('Segoe UI Semibold', 9.5)) }
  if ($m.text) { & $add ([string]$m.text) $null (New-Object Drawing.Font('Segoe UI', 10.5)) }
  if ($m.reply) {
    & $add ('✓ Você respondeu: ' + (Limit-Text ([string]$m.reply) 140)) $Green (New-Object Drawing.Font('Segoe UI', 8.5))
    # Já respondida: o campo só aparece se ele quiser mudar (ou se já tinha um rascunho)
    if ($script:Drafts.ContainsKey([string]$m.id)) { Add-ReplyBox $c ([string]$m.id) $inner $true }
    else {
      $chg = New-Object Windows.Forms.LinkLabel
      $chg.Text = 'Mudar resposta'; $chg.AutoSize = $true; $chg.LinkColor = $Green
      $chg.Margin = New-Object Windows.Forms.Padding(0, 4, 0, 0)
      $chg.Tag = @{ card = $c; id = [string]$m.id; inner = $inner }
      $chg.add_LinkClicked({ param($s, $e) $t = $s.Tag; $t.card.Controls.Remove($s); Add-ReplyBox $t.card $t.id $t.inner $true; $s.Dispose() })
      $c.Controls.Add($chg)
    }
  } else {
    & $add 'Sem resposta ainda' $Orange (New-Object Drawing.Font('Segoe UI', 8.5))
    Add-ReplyBox $c ([string]$m.id) $inner $false
  }
  return $c
}

# Campo de resposta dentro do cartão. O texto digitado fica guardado em $script:Drafts,
# para não se perder quando a lista é refeita (a cada conferência ou ao redimensionar).
function Add-ReplyBox($c, [string]$id, [int]$inner, [bool]$isChange) {
  $box = New-Object Windows.Forms.TextBox
  $box.Multiline = $true; $box.ScrollBars = 'Vertical'; $box.MaxLength = 600
  $box.Width = $inner; $box.Height = 50; $box.Margin = New-Object Windows.Forms.Padding(0, 6, 0, 4)
  $box.Font = New-Object Drawing.Font('Segoe UI', 10)
  if ($script:Drafts.ContainsKey($id)) { $box.Text = $script:Drafts[$id] }
  $box.Tag = $id
  $box.add_TextChanged({ param($s, $e) if ($s.Text) { $script:Drafts[[string]$s.Tag] = $s.Text } else { [void]$script:Drafts.Remove([string]$s.Tag) } })
  $btn = New-Object Windows.Forms.Button
  $btn.Text = if ($isChange) { 'Enviar nova resposta' } else { 'Responder' }
  $btn.AutoSize = $true; $btn.Height = 30; $btn.FlatStyle = 'Flat'
  $btn.BackColor = $Green; $btn.ForeColor = [Drawing.Color]::White
  $btn.Tag = @{ id = $id; box = $box; label = $btn.Text }
  $btn.add_Click({ param($s, $e) Submit-Reply $s })
  # Ctrl+Enter também envia
  $box.add_KeyDown({ param($s, $e) if ($e.Control -and $e.KeyCode -eq 'Return') { $e.SuppressKeyPress = $true; $s.Parent.Controls | Where-Object { $_ -is [Windows.Forms.Button] } | Select-Object -First 1 | ForEach-Object { Submit-Reply $_ } } })
  $c.Controls.AddRange(@($box, $btn))
}

function Submit-Reply($btn) {
  $t = $btn.Tag; $text = $t.box.Text.Trim()
  if (-not $text) { $tray.ShowBalloonTip(3000, 'Hello, Mãe!', 'Escreva a resposta antes de enviar.', 'None'); [void]$t.box.Focus(); return }
  $btn.Enabled = $false; $btn.Text = 'Enviando…'; $t.box.ReadOnly = $true
  [Windows.Forms.Application]::DoEvents()
  try { Send-Reply $t.id $text }
  catch {
    $msg = $_.Exception.Message
    $btn.Enabled = $true; $btn.Text = $t.label; $t.box.ReadOnly = $false
    if ($msg -eq 'senha' -or $msg -eq 'sem senha') {
      $k = Request-AdminKey "A senha salva não funcionou.`n"
      if ($k) { $script:Key = $k; Submit-Reply $btn }
      return
    }
    $tray.ShowBalloonTip(6000, 'Hello, Mãe!', 'Não consegui enviar a resposta. Confira a internet e tente de novo; o texto continua no campo.', 'Warning')
    return
  }
  [void]$script:Drafts.Remove($t.id)
  $it = $script:Items | Where-Object { [string]$_.id -eq $t.id } | Select-Object -First 1
  if ($it) { $it.reply = $text; $it.repliedAt = [DateTime]::UtcNow.ToString('o') }
  Update-List
  $tray.ShowBalloonTip(5000, 'Resposta enviada 💌', 'Ela vai ver no app, no cartão "Respostas do Gui", por 24 horas.', 'Info')
}

# Se ele estiver digitando uma resposta, a lista não é refeita (para não perder o cursor)
function Test-Typing { return ($form.Visible -and $form.ActiveControl -is [Windows.Forms.TextBox]) }

function Update-List {
  $list.SuspendLayout()
  $old = @($list.Controls); $list.Controls.Clear(); $old | ForEach-Object { $_.Dispose() }
  $w = $list.ClientSize.Width - $list.Padding.Horizontal - [Windows.Forms.SystemInformation]::VerticalScrollBarWidth
  $unread = New-Object 'System.Collections.Generic.HashSet[string]'
  $script:Unread | ForEach-Object { [void]$unread.Add([string]$_.id) }
  $shown = @($script:Items | Select-Object -First $MaxShown)
  if (-not $shown.Count) {
    $l = New-Object Windows.Forms.Label
    $l.AutoSize = $true; $l.ForeColor = $Muted; $l.Margin = New-Object Windows.Forms.Padding(4, 12, 4, 4)
    $l.Text = if ($script:LastErr) { $script:LastErr } else { 'Nenhuma mensagem ainda.' }
    $list.Controls.Add($l)
  }
  foreach ($m in $shown) { $list.Controls.Add((New-Card $m $unread.Contains([string]$m.id) $w)) }
  $list.ResumeLayout()
  $status.Text = if ($script:LastErr) { '⚠ ' + (Limit-Text $script:LastErr 60) }
                 elseif ($script:LastOk) { 'Conferido às ' + $script:LastOk.ToString('HH:mm') + '  ·  confere a cada ' + $IntervalMin + ' min' }
                 else { 'Conferindo…' }
}

function Show-Window {
  $wa = [Windows.Forms.Screen]::PrimaryScreen.WorkingArea
  if (-not $form.Visible) { $form.Location = New-Object Drawing.Point(($wa.Right - $form.Width - 12), ($wa.Bottom - $form.Height - 12)) }
  Update-List
  $form.Show(); $form.Activate()
  # Abriu a janela = leu tudo
  Save-Seen (@($script:Items | ForEach-Object { [string]$_.id }))
  $script:Unread = @()
  Update-Tray
}

$form.add_FormClosing({ param($s, $e) if ($e.CloseReason -eq 'UserClosing') { $e.Cancel = $true; $form.Hide(); Update-List } })
$form.add_Resize({ if ($form.Visible -and -not (Test-Typing)) { Update-List } })
$btnAdmin.add_Click({ Start-Process $AdminUrl })
$btnRefresh.add_Click({ Invoke-Check $true; if ($form.Visible) { Show-Window } })

# ---------- Bandeja ----------
$tray = New-Object Windows.Forms.NotifyIcon
$tray.Icon = $IconNormal; $tray.Text = 'Hello, Mãe!'; $tray.Visible = $true

function Update-Tray {
  $n = @($script:Unread).Count
  $tray.Icon = if ($n) { $IconUnread } else { $IconNormal }
  $tray.Text = if ($n -eq 1) { 'Hello, Mãe! — 1 mensagem nova' } elseif ($n) { "Hello, Mãe! — $n mensagens novas" }
               elseif ($script:LastErr) { Limit-Text ('Hello, Mãe! — ' + $script:LastErr) 63 } else { 'Hello, Mãe! — nada novo' }
}

function Invoke-Check([bool]$manual) {
  try {
    $items = Get-Messages
    $script:Items = $items; $script:LastOk = Get-Date; $script:LastErr = $null
  } catch {
    $msg = $_.Exception.Message
    if ($msg -eq 'senha' -or $msg -eq 'sem senha') {
      $script:LastErr = 'Senha de administrador errada ou não informada.'
      $tray.Text = 'Hello, Mãe! — falta a senha'
      $k = Request-AdminKey $(if ($msg -eq 'senha') { "A senha salva não funcionou.`n" } else { '' })
      if ($k) { $script:Key = $k; Invoke-Check $manual }
      return
    }
    $script:LastErr = 'Sem conexão com a planilha agora. Tento de novo daqui a pouco.'
    Update-Tray
    if ($manual) { $tray.ShowBalloonTip(5000, 'Hello, Mãe!', $script:LastErr, 'Warning') }
    return
  }

  $first = -not (Test-Path $SeenFile)
  if ($first) { Save-Seen (@($script:Items | ForEach-Object { [string]$_.id })) }   # 1ª vez: o que já existe conta como lido
  $seen = Get-Seen
  $script:Unread = @($script:Items | Where-Object { -not $seen.Contains([string]$_.id) })
  Update-Tray

  $fresh = @($script:Unread | Where-Object { -not $script:Notified.Contains([string]$_.id) })
  $fresh | ForEach-Object { [void]$script:Notified.Add([string]$_.id) }
  if ($form.Visible) { if (Test-Typing) { Update-Tray } else { Show-Window } }
  elseif ($fresh.Count -eq 1) {
    $m = $fresh[0]
    $body = if ($m.text) { [string]$m.text } else { "$($m.rating) em: $($m.title)" }
    $tray.ShowBalloonTip(10000, ('Nova mensagem de ' + $(if ($m.name) { $m.name } else { 'Mãe' })), (Limit-Text $body 200), 'Info')
  } elseif ($fresh.Count -gt 1) {
    $tray.ShowBalloonTip(10000, "$($fresh.Count) mensagens novas da Mãe", (Limit-Text ([string]$fresh[0].text) 200), 'Info')
  } elseif ($manual -and $first) {
    $tray.ShowBalloonTip(6000, 'Hello, Mãe! está ativo', 'Vou avisar aqui quando chegar mensagem nova. Clique no ícone M para ver as mensagens.', 'Info')
  }
}

$menu = New-Object Windows.Forms.ContextMenuStrip
[void]$menu.Items.Add('Ver mensagens', $null, { Show-Window })
[void]$menu.Items.Add('Conferir agora', $null, { Invoke-Check $true; if (-not @($script:Unread).Count -and -not $script:LastErr) { $tray.ShowBalloonTip(3000, 'Hello, Mãe!', 'Nenhuma mensagem nova.', 'None') } })
[void]$menu.Items.Add('Abrir a Área do Gui no app', $null, { Start-Process $AdminUrl })
[void]$menu.Items.Add('-')
[void]$menu.Items.Add('Trocar a senha', $null, { $k = Request-AdminKey ''; if ($k) { $script:Key = $k; Invoke-Check $true } })
[void]$menu.Items.Add('Sair', $null, { $timer.Stop(); $tray.Visible = $false; $tray.Dispose(); $script:Ctx.ExitThread() })
$tray.ContextMenuStrip = $menu

$tray.add_MouseClick({ param($s, $e) if ($e.Button -eq 'Left') { if ($form.Visible) { $form.Hide() } else { Show-Window } } })
$tray.add_BalloonTipClicked({ Show-Window })

# ---------- Começo ----------
$script:Key = Get-AdminKey
$timer = New-Object Windows.Forms.Timer
$timer.Interval = $IntervalMin * 60 * 1000
$timer.add_Tick({ Invoke-Check $false })

$startup = New-Object Windows.Forms.Timer
$startup.Interval = 1500
$startup.add_Tick({
  $startup.Stop()
  if (-not $Demo) { Update-FeedbackUrl }
  Invoke-Check $true
  $timer.Start()
  if ($Demo) { Show-Window }
})
$startup.Start()

$script:Ctx = New-Object Windows.Forms.ApplicationContext
[Windows.Forms.Application]::Run($script:Ctx)
