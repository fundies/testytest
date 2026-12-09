param(
  [string]$TargetHost = "192.168.0.65",
  [int]$TargetPort = 8000,
  [string]$TargetUser = "greg",
  [switch]$DiagOnly
)
$ErrorActionPreference = 'Continue'

Write-Host "=== [1/4] Testing local SOCKS5 127.0.0.1:1080 ==="
$ip = & curl.exe --ssl-no-revoke -sS -m 10 --socks5-hostname 127.0.0.1:1080 https://api.ipify.org 2>&1
$proxyOk = ($LASTEXITCODE -eq 0 -and ($ip -match '^\d+\.\d+\.\d+\.\d+$'))
if ($proxyOk) {
  Write-Host "  1080 OK -> egress IP: $ip"
} else {
  Write-Host "  1080 FAILED (rc=$LASTEXITCODE): $ip"
}

if (-not $proxyOk -or $DiagOnly) {
  Write-Host "`n=== [DIAG] Inspecting WSL2 gp-vpn + upstream :443 ==="
  $wslScript = @'
echo "--- listeners (1080/11080/1082/8889) ---"
ss -ltnp 2>/dev/null | grep -E ':1080|:11080|:1082|:8889' || echo "(none)"
echo "--- processes ---"
ps -ef | grep -E 'gp-vpn|homelab|openconnect|ocproxy|smart_proxy|edge-' | grep -v grep || echo "(none)"
echo "--- gp-vpn-ctl status ---"
gp-vpn-ctl status 2>&1 || true
echo "--- homelab script config ---"
H=$(grep -hEo '[a-zA-Z0-9.-]+\.(ddns\.net|org|com|net)' /opt/gp-vpn/homelab* 2>/dev/null | grep -vE '^(127\.|192\.168\.)' | head -n 1)
echo "detected upstream host: ${H:-NONE}"
if [ -n "$H" ]; then
  echo "--- WSL DNS ---"
  getent hosts "$H" 2>&1 || echo "DNS FAILED"
  echo "--- WSL TLS probe to $H:443 ---"
  curl -vk -m 6 "https://$H:443" 2>&1 | grep -iE 'Trying|Connected|subject:|issuer:|SSL|TLS|error|timed|refused|reset' | head -n 15
fi
echo "--- WSL internet probe (1.1.1.1:443) ---"
curl -Isk -m 5 https://1.1.1.1 2>&1 | head -n 3
echo "--- recent logs ---"
ls -lt /var/log/gp-vpn/ /tmp/*homelab* /tmp/*gp-vpn* 2>/dev/null | head -n 10
for f in /var/log/gp-vpn/*; do
  [ -f "$f" ] || continue
  echo ">>> $f"
  tail -n 12 "$f"
done
'@
  $wslTmp = Join-Path $env:TEMP 'diag_gp.sh'
  [System.IO.File]::WriteAllText($wslTmp, ($wslScript -replace "`r`n","`n"))
  $wslPath = (& wsl.exe -d gp-vpn -- wslpath -u $wslTmp).Trim()
  & wsl.exe -d gp-vpn -- bash $wslPath

  Write-Host "`n--- Windows-side check ---"
  $h = (& wsl.exe -d gp-vpn -- bash -c "grep -hEo '[a-zA-Z0-9.-]+\.(ddns\.net|org|com|net)' /opt/gp-vpn/homelab* 2>/dev/null | head -n 1").Trim()
  if ($h) {
    Write-Host "Windows DNS for ${h}:"
    & nslookup $h 2>&1 | Select-Object -Last 6
    Write-Host "Windows curl TLS probe to https://${h}:443:"
    & curl.exe --ssl-no-revoke -vk -m 6 "https://${h}:443" 2>&1 | Select-String -Pattern 'Trying|Connected|subject:|issuer:|SSL|TLS|schannel|error|timed|refused|reset' | Select-Object -First 12
  }
  if (-not $proxyOk) {
    Write-Host "`n1080 proxy is down; paste the output above to AgentHub so we can fix 1080 first."
    exit 1
  }
}

Write-Host "`n=== [2/4] Checking Windows OpenSSH (sshd) ==="
$svc = Get-Service sshd -ErrorAction SilentlyContinue
if ($svc) { Write-Host "  sshd: $($svc.Status)" } else { Write-Host "  WARNING: sshd service not found" }

Write-Host "=== [3/4] Picking SOCKS5 ProxyCommand ==="
$connect = @(
  'C:\Program Files\Git\mingw64\bin\connect.exe',
  'C:\Program Files (x86)\Git\mingw64\bin\connect.exe'
) | Where-Object { Test-Path $_ } | Select-Object -First 1

if ($connect) {
  Write-Host "  Using $connect"
  $proxyCmd = "`"$connect`" -S 127.0.0.1:1080 %h %p"
} else {
  Write-Host "  connect.exe not found; using gp-vpn python3 SOCKS5 helper"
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
  $pyWsl = (& wsl.exe -d gp-vpn -- wslpath -u $pyWin).Trim()
  $proxyCmd = "wsl.exe -d gp-vpn -- python3 `"$pyWsl`" %h %p"
}

$cfg = Join-Path $env:TEMP 'revtun.ssh'
@"
Host revtun-home
  HostName $TargetHost
  Port $TargetPort
  User $TargetUser
  ProxyCommand $proxyCmd
  RemoteForward 0.0.0.0:10022 127.0.0.1:22
  ExitOnForwardFailure yes
  ServerAliveInterval 15
  ServerAliveCountMax 3
  StrictHostKeyChecking accept-new
"@ | Set-Content -Path $cfg -Encoding Ascii

Write-Host "=== [4/4] Opening revtun -> ${TargetUser}@${TargetHost}:${TargetPort} (10022 -> local :22) ==="
Write-Host "  Enter password if prompted. When it sits silently, tunnel is UP!"
& ssh -N -F $cfg revtun-home
