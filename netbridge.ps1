param([int]$HubPort=0)
# comtool netbridge (WSL mode DUT network access). Started by the WSL hub (comhub.py NetBridge) at net_open,
# runs until stdin is closed (net_close, or the hub exits).
#   stdin  (from hub): OPEN <id> <NIC2 address> <DUT IP> <port>
#   stdout (to hub)  : READY | PROBE_FAIL <msg> | FAIL <id> <refused|timeout|unreachable|hub> <msg>
#   stderr           : human readable messages (hub appends them to log/netbridge.out)
# On OPEN: bind the NIC2 address, connect to the DUT (5 s), then connect back to the hub at 127.0.0.1:HubPort
# (WSL localhostForwarding), send "<id>\n" and relay raw bytes both ways (half close supported).
# Keep this file pure ASCII: PowerShell 5.1 reads a .ps1 without BOM as cp950.
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false } catch {}
$ConnectTimeout = 5   # seconds, connect to DUT (same as comhub.NET_CONNECT_TIMEOUT)
$ProbeTimeout = 5     # seconds, retry the first connection back to the hub

function Say([string]$s) { [Console]::Out.WriteLine($s); [Console]::Out.Flush() }
function Note([string]$s) { [Console]::Error.WriteLine((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' ' + $s); [Console]::Error.Flush() }
function OneLine([string]$s) { return ($s -replace '[\r\n]+', ' ').Trim() }
function Fail([string]$id, [string]$reason, [string]$msg) {
  $msg = OneLine $msg
  Say "FAIL $id $reason $msg"; Note "FAIL $id $reason $msg"
}
function Back([string]$line) {
  # connect back to the hub and send the first line
  $c = New-Object Net.Sockets.TcpClient
  $c.NoDelay = $true
  $c.Connect('127.0.0.1', $HubPort)
  $b = [Text.Encoding]::ASCII.GetBytes($line + "`n")
  $c.GetStream().Write($b, 0, $b.Length)
  return $c
}
function Reason($ex) {
  while ($ex -ne $null -and -not ($ex -is [Net.Sockets.SocketException])) { $ex = $ex.InnerException }
  if ($ex -eq $null) { return 'unreachable' }
  switch ($ex.SocketErrorCode.ToString()) {
    'ConnectionRefused' { return 'refused' }
    'TimedOut' { return 'timeout' }
    default { return 'unreachable' }
  }
}
function Close-Quiet($c) { try { $c.Close() } catch {} }

# ---- probe: make sure the connection back to the hub works before reporting READY
$deadline = (Get-Date).AddSeconds($ProbeTimeout)
$ok = $false; $err = 'no attempt'
while (-not $ok -and (Get-Date) -lt $deadline) {
  try {
    $c = Back 'PROBE'
    $c.ReceiveTimeout = 2000
    $s = $c.GetStream()
    $buf = New-Object byte[] 8
    $n = $s.Read($buf, 0, 8)
    if ($n -ge 2 -and [Text.Encoding]::ASCII.GetString($buf, 0, 2) -eq 'OK') { $ok = $true } else { $err = 'unexpected reply' }
    Close-Quiet $c
  } catch {
    $err = $_.Exception.Message
  }
  if (-not $ok) { Start-Sleep -Milliseconds 300 }
}
if (-not $ok) {
  $err = OneLine $err
  Note "PROBE FAIL 127.0.0.1:${HubPort}: $err"
  Say "PROBE_FAIL $err"
  exit 2
}
Note "READY (hub 127.0.0.1:$HubPort, pid $PID)"
Say 'READY'

# ---- main loop
$sr = New-Object IO.StreamReader([Console]::OpenStandardInput())
$rt = $sr.ReadLineAsync()
$pend = New-Object Collections.ArrayList   # connecting to DUT
$rel = New-Object Collections.ArrayList    # relaying
while ($true) {
  $busy = $false
  if ($rt.IsCompleted) {
    $line = $null
    try { $line = $rt.Result } catch {}
    if ($line -eq $null) { break }
    $f = $line.Trim() -split '\s+'
    if ($f.Count -eq 5 -and $f[0] -eq 'OPEN') {
      $id = $f[1]
      try {
        $src = [Net.IPAddress]::Parse($f[2]); $dst = [Net.IPAddress]::Parse($f[3]); $port = [int]$f[4]
        $c = New-Object Net.Sockets.TcpClient (New-Object Net.IPEndPoint ($src, 0))
        $c.NoDelay = $true
        $t = $c.ConnectAsync($dst, $port)
        [void]$pend.Add(@{ id = $id; c = $c; t = $t; dl = (Get-Date).AddSeconds($ConnectTimeout); dst = "$($f[3]):$port"; src = $f[2] })
      } catch {
        Fail $id (Reason $_.Exception) $_.Exception.Message
      }
    } elseif ($line.Trim() -ne '') {
      Note "unknown command: $line"
    }
    $rt = $sr.ReadLineAsync()
    $busy = $true
  }

  foreach ($p in @($pend)) {
    if ($p.t.IsCompleted) {
      $pend.Remove($p)
      $busy = $true
      if ($p.t.IsFaulted -or $p.t.IsCanceled) {
        $ex = $p.t.Exception
        $msg = if ($ex -and $ex.InnerException) { $ex.InnerException.Message } else { 'connect failed' }
        Close-Quiet $p.c
        Fail $p.id (Reason $ex) "$($p.dst): $msg"
        continue
      }
      try {
        $h = Back $p.id
      } catch {
        Close-Quiet $p.c
        Fail $p.id 'hub' "connected to $($p.dst) but cannot connect back to hub 127.0.0.1:${HubPort}: $($_.Exception.Message)"
        continue
      }
      $sd = $p.c.GetStream(); $sh = $h.GetStream()
      [void]$rel.Add(@{ d = $p.c; h = $h; t1 = $sd.CopyToAsync($sh); t2 = $sh.CopyToAsync($sd); f1 = $false; f2 = $false })
    } elseif ((Get-Date) -gt $p.dl) {
      $pend.Remove($p)
      Close-Quiet $p.c
      Fail $p.id 'timeout' "connect $($p.dst) timed out ($ConnectTimeout s)"
      $busy = $true
    }
  }

  foreach ($r in @($rel)) {
    # t1: DUT -> hub, t2: hub -> DUT
    if (-not $r.f1 -and $r.t1.IsCompleted) {
      $r.f1 = $true; $busy = $true
      if ($r.t1.Status -eq 'RanToCompletion') { try { $r.h.Client.Shutdown([Net.Sockets.SocketShutdown]::Send) } catch {} }
      else { Close-Quiet $r.d; Close-Quiet $r.h }
    }
    if (-not $r.f2 -and $r.t2.IsCompleted) {
      $r.f2 = $true; $busy = $true
      if ($r.t2.Status -eq 'RanToCompletion') { try { $r.d.Client.Shutdown([Net.Sockets.SocketShutdown]::Send) } catch {} }
      else { Close-Quiet $r.d; Close-Quiet $r.h }
    }
    if ($r.f1 -and $r.f2) { Close-Quiet $r.d; Close-Quiet $r.h; $rel.Remove($r) }
  }

  if (-not $busy) { Start-Sleep -Milliseconds 5 }
}

foreach ($p in @($pend)) { Close-Quiet $p.c }
foreach ($r in @($rel)) { Close-Quiet $r.d; Close-Quiet $r.h }
Note 'stdin closed, exit'
