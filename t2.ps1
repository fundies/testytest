$ErrorActionPreference = 'Stop'

$connect = @(
  'C:\Program Files\Git\mingw64\bin\connect.exe',
  'C:\Program Files\Git\usr\bin\connect.exe',
  'C:\Program Files (x86)\Git\mingw64\bin\connect.exe',
  'C:\Users\gregwi\AppData\Local\Programs\Git\mingw64\bin\connect.exe',
  'C:\Users\gregwi\AppData\Local\Programs\Git\usr\bin\connect.exe'
) | Where-Object { Test-Path $_ } | Select-Object -First 1

if ($connect) {
  $proxyCmd = "`"$connect`" -S 127.0.0.1:1080 %h %p"
} else {
  $pyHelper = @'
import os, socket, struct, sys, threading
if os.name == "nt":
    import msvcrt
    msvcrt.setmode(0, os.O_BINARY)
    msvcrt.setmode(1, os.O_BINARY)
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
def up():
    try:
        while True:
            d = os.read(0, 16384)
            if not d: break
            s.sendall(d)
    except Exception:
        pass
    try: s.shutdown(socket.SHUT_WR)
    except Exception: pass
threading.Thread(target=up, daemon=True).start()
try:
    while True:
        d = s.recv(16384)
        if not d: break
        os.write(1, d)
except Exception:
    pass
'@
  $pyWin = Join-Path $env:TEMP 's5proxy.py'
  Set-Content -Path $pyWin -Value $pyHelper -Encoding Ascii

  $winPy = @(
    (Get-Command python.exe -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source -ErrorAction SilentlyContinue),
    (Get-ChildItem 'C:\Program Files\Python3*\python.exe','C:\Python3*\python.exe','C:\Users\gregwi\AppData\Local\Programs\Python\Python3*\python.exe' -ErrorAction SilentlyContinue | Select-Object -ExpandProperty FullName)
  ) | Where-Object { $_ -and (Test-Path $_) -and ($_ -notmatch 'WindowsApps') } | Select-Object -First 1

  if ($winPy) {
    $proxyCmd = "`"$winPy`" -u `"$pyWin`" %h %p"
  } else {
    $pyFwd = $pyWin -replace '\\','/'
    $pyWsl = (& C:\Windows\System32\wsl.exe --cd /tmp -d gp-vpn -- wslpath -u $pyFwd).Trim()
    $proxyCmd = "C:\Windows\System32\wsl.exe --cd /tmp -d gp-vpn -- python3 -u `"$pyWsl`" %h %p"
  }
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
