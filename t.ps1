$ErrorActionPreference = 'Stop'
$connect = @(
  'C:\Program Files\Git\mingw64\bin\connect.exe',
  'C:\Program Files (x86)\Git\mingw64\bin\connect.exe'
) | Where-Object { Test-Path $_ } | Select-Object -First 1

if ($connect) {
  $proxyCmd = "`"$connect`" -S 127.0.0.1:1080 %h %p"
} else {
  $pyHelper = @'
import os, select, socket, struct, sys
h, p = sys.argv[1], int(sys.argv[2])
s = socket.create_connection(("127.0.0.1", 1080), 15)
s.sendall(b"\x05\x01\x00")
if s.recv(2) != b"\x05\x00": sys.exit(1)
hb = h.encode()
s.sendall(b"\x05\x01\x00\x03" + bytes([len(hb)]) + hb + struct.pack("!H", p))
r = s.recv(4)
if len(r) < 4 or r[1] != 0: sys.exit(2)
al = {1: 4, 4: 16}.get(r[3]) or (s.recv(1)[0])
s.recv(al + 2)
si, so = sys.stdin.buffer.fileno(), sys.stdout.buffer.fileno()
while True:
    rd, _, _ = select.select([si, s], [], [])
    if si in rd:
        d = os.read(si, 16384)
        if not d: break
        s.sendall(d)
    if s in rd:
        d = s.recv(16384)
        if not d: break
        os.write(so, d)
'@
  $pyWin = Join-Path $env:TEMP 's5proxy.py'
  Set-Content -Path $pyWin -Value $pyHelper -Encoding Ascii
  $pyFwd = $pyWin -replace '\\','/'
  $pyWsl = (& wsl.exe -d gp-vpn -- wslpath -u $pyFwd).Trim()
  $proxyCmd = "wsl.exe -d gp-vpn -- python3 `"$pyWsl`" %h %p"
}

$cfg = Join-Path $env:TEMP 'revtun.ssh'
@"
Host revtun-home
  HostName 192.168.0.65
  Port 8000
  User greg
  ProxyCommand $proxyCmd
  RemoteForward 0.0.0.0:10022 127.0.0.1:22
  ExitOnForwardFailure yes
  ServerAliveInterval 15
  ServerAliveCountMax 3
  StrictHostKeyChecking accept-new
"@ | Set-Content -Path $cfg -Encoding Ascii

Write-Host "Using ProxyCommand: $proxyCmd"
Write-Host "Opening revtun -> greg@192.168.0.65:8000 (10022 -> local :22)"
Write-Host "Enter greg-media password if prompted. When it sits silently, tunnel is UP!"
& ssh -N -F $cfg revtun-home
