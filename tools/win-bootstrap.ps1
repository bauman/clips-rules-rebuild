<powershell>
# EC2 user-data: bring a Windows Server 2022 spot host far enough to ssh in and
# build/test this repo. Pass it to spot.sh with --user-data.
#
#   PUB=$(ssh-keygen -y -f ~/.ssh/lion.pem)
#   sed "s|__SSH_PUBKEY__|$PUB|" tools/win-bootstrap.ps1 > /tmp/ud.ps1
#   tools/spot.sh --windows --type m6i.large --ami <win-ami> \
#                 --user-data /tmp/ud.ps1 --name clips-win --root-gb 40
#
# ⚠ THIS SCRIPT IS THE ONLY WAY IN. The security group opens TCP 22 and NOT 3389,
# and a stock Windows AMI has no ssh server at all -- so if this fails to install
# OpenSSH the host is unreachable and can only be thrown away. Keep it boring.
#
# ⚠ Windows user-data is capped at 16 KB and cannot be gzipped (EC2Launch parses
# the XML tags directly), unlike Linux cloud-init. Keep it small.
#
# Modelled on idzip-c's honeypot collector-win-agent.ps1, minus its hardening: this
# host is a short-lived build box, so password auth is left alone rather than
# disabled. That is deliberate -- that script's own hard-won rule is "never remove
# the last access path", and it disables password auth only after proving a key
# landed. Not doing the hardening at all is the safer version of the same rule.
Start-Transcript -Path C:\provision.log -Append

# ---- OpenSSH Server: an optional Windows capability, absent by default --------
Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0
Set-Service -Name sshd -StartupType Automatic
Start-Service sshd

# ---- authorized key ----------------------------------------------------------
# ⚠ For a member of Administrators, sshd reads administrators_authorized_keys --
# NOT the user's ~/.ssh/authorized_keys -- and silently REFUSES the file unless its
# ACL grants Administrators and SYSTEM only, with inheritance removed.
# ⚠ ASCII, no BOM: a BOM makes sshd reject the file with no useful message.
$akf = "C:\ProgramData\ssh\administrators_authorized_keys"
[System.IO.File]::WriteAllText($akf, "__SSH_PUBKEY__`n", (New-Object System.Text.ASCIIEncoding))
icacls $akf /inheritance:r /grant "Administrators:F" /grant "SYSTEM:F"

# PowerShell rather than cmd as the ssh shell, so remote one-liners behave.
New-ItemProperty -Path "HKLM:\SOFTWARE\OpenSSH" -Name DefaultShell `
  -Value "C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe" `
  -PropertyType String -Force
Restart-Service sshd

# ---- toolchain ---------------------------------------------------------------
# Git matters most here: it is what ships patch.exe in <Git>/usr/bin, which is the
# path core-6.4.2/CMakeLists.txt's find_program HINTS rely on for patch-642.
# NOTE: no MSVC by default -- substitute __MSVC_PKG__ / __MSVC_PARAMS__, see below.
Set-ExecutionPolicy Bypass -Scope Process -Force
[System.Net.ServicePointManager]::SecurityProtocol = 3072
iex ((New-Object System.Net.WebClient).DownloadString('https://community.chocolatey.org/install.ps1'))
choco install -y --no-progress git cmake

# Early marker, written as soon as the host is USABLE: ssh is up, git + cmake are in.
# A caller can upload a tree and check patch application while a long MSVC install is
# still running. (Before 2026-12-23 the only marker was at the very end, so an MSVC
# build meant 20+ minutes of waiting before the host could be touched at all.)
Set-Content -Path C:\provision-done.txt -Value "ok"

# ⚠ MSVC goes on its OWN line. choco applies --package-parameters to EVERY package on
# a line, so git and cmake must not share it with visualstudio2022buildtools.
#
# ⚠ TWO placeholders, each inside SINGLE quotes, and that is not a style choice. The
# first version of this block was `if ("__CHOCO_EXTRA__".Trim())` with the whole
# `visualstudio2022buildtools --package-parameters "..."` string substituted in. That
# string CONTAINS double quotes, so the result was
#     if ("visualstudio2022buildtools --package-parameters "--add ...""..Trim())
# which is a PowerShell parse error. The script then failed as a WHOLE -- OpenSSH was
# never installed, and because the security group opens only port 22, the host was
# unreachable and had to be thrown away. Cost one instance on 2026-12-23.
# Single quotes are safe here because the substituted values contain double quotes
# but no single quotes. Keep it that way, and never put a placeholder inside "".
$msvcPkg    = '__MSVC_PKG__'
$msvcParams = '__MSVC_PARAMS__'

# An unsubstituted placeholder still looks like __MSVC_PKG__, which is how "no MSVC
# requested" is distinguished from a real package name.
if ($msvcPkg -notlike '__MSVC_*') {
    if ($msvcParams -like '__MSVC_*') {
        choco install -y --no-progress $msvcPkg
    } else {
        choco install -y --no-progress $msvcPkg --package-parameters $msvcParams
    }
    Set-Content -Path C:\msvc-done.txt -Value "ok"
}

# ⚠ MSVC is NOT installed by default. To add it, substitute BOTH placeholders:
#   PUB=$(ssh-keygen -y -f ~/.ssh/lion.pem)
#   sed -e "s|__SSH_PUBKEY__|$PUB|" \
#       -e 's|__MSVC_PKG__|visualstudio2022buildtools|' \
#       -e 's|__MSVC_PARAMS__|--add Microsoft.VisualStudio.Workload.VCTools --includeRecommended|' \
#       tools/win-bootstrap.ps1 > /tmp/ud.ps1
# Leave either placeholder unsubstituted and MSVC is skipped. ⚠ Never fold them back
# into one placeholder holding the whole `--package-parameters "..."` string: the
# quotes in it break whatever PowerShell string it lands in. See the note above.
# Measured 2026-12-23 on c6a.xlarge: ~3 min, not the 20-30 once assumed, and needs
# --root-gb 60 or more. Leave it out
# unless a real compile is the question: CI already builds on three Windows runners.
# With it, cmake picks the "Visual Studio 17 2022" generator on its own -- no
# vcvars/msvc-dev-cmd needed, which is what CI's `--target ALL_BUILD` implies too.

# Written LAST, so a poller can block on it:
#   until ssh ... "Test-Path C:\provision-done.txt" | grep -q True; do sleep 20; done
Stop-Transcript
</powershell>
<persist>true</persist>
