$ErrorActionPreference = 'Stop'

$winPy = @(
  (Get-Command python.exe -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source -ErrorAction SilentlyContinue),
  (Get-ChildItem 'C:\Program Files\Python3*\python.exe','C:\Python3*\python.exe','C:\Users\gregwi\AppData\Local\Programs\Python\Python3*\python.exe' -ErrorAction SilentlyContinue | Select-Object -ExpandProperty FullName)
) | Where-Object { $_ -and (Test-Path $_) -and ($_ -notmatch 'WindowsApps') } | Select-Object -First 1

if (-not $winPy) { throw "No native Windows python.exe found" }

$bridgePy = @'
import socket, struct, sys, threading
LISTEN_PORT = int(sys.argv[1])
DST_HOST, DST_PORT = sys.argv[2], int(sys.argv[3])

def pipe(a, b):
    try:
        while True:
            d = a.recv(16384)
            if not d: break
            b.sendall(d)
    except Exception:
        pass
    for x in (a, b):
        try: x.shutdown(socket.SHUT_RDWR)
        except Exception: pass

def handle(cli):
    try:
        s = socket.create_connection(("127.0.0.1", 1080), 15)
        s.sendall(b"\x05\x01\x00")
        if s.recv(2) != b"\x05\x00": raise RuntimeError("socks auth")
        hb = DST_HOST.encode()
        s.sendall(b"\x05\x01\x00\x03" + bytes([len(hb)]) + hb + struct.pack("!H", DST_PORT))
        r = s.recv(4)
        if len(r) < 4 or r[1] != 0: raise RuntimeError(f"socks connect rc={r}")
        al = {1: 4, 4: 16}.get(r[3]) or (s.recv(1)[0])
        s.recv(al + 2)
        t = threading.Thread(target=pipe, args=(cli, s), daemon=True)
        t.start()
        pipe(s, cli)
    except Exception as e:
        sys.stderr.write(f"bridge err: {e}\n")
    finally:
        try: cli.close()
        except Exception: pass

srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
srv.bind(("127.0.0.1", LISTEN_PORT))
srv.listen(5)
while True:
    c, _ = srv.accept()
    threading.Thread(target=handle, args=(c,), daemon=True).start()
'@

$pyPath = Join-Path $env:TEMP 's5bridge.py'
Set-Content -Path $pyPath -Value $bridgePy -Encoding Ascii

Write-Host "Starting local TCP->SOCKS5 bridge on 127.0.0.1:28000 -> 192.168.0.65:8000..."
$proc = Start-Process -FilePath $winPy -ArgumentList @('-u', $pyPath, '28000', '192.168.0.65', '8000') -PassThru -NoNewWindow
Start-Sleep -Milliseconds 700

try {
  Write-Host "Opening revtun -> greg@127.0.0.1:28000 (10022 -> local :22)"
  Write-Host "Enter greg-media password if prompted. When it sits silently, tunnel is UP!"
  & ssh -N -o ExitOnForwardFailure=yes -o ServerAliveInterval=15 -o ServerAliveCountMax=3 -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=NUL -R 0.0.0.0:10022:127.0.0.1:22 -p 28000 greg@127.0.0.1
} finally {
  if ($proc -and -not $proc.HasExited) { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue }
}
