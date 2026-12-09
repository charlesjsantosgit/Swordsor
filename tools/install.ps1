# Swordsor for Windows. Install with one line in PowerShell:
#   irm https://github.com/charlesjsantosgit/Swordsor/releases/latest/download/install.ps1 | iex
# (ASCII only on purpose: Windows PowerShell 5.1 misreads UTF-8 piped into iex.)
& {
    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch {}

    $url = $env:SWORDSOR_EXE_URL
    if (-not $url) { $url = 'https://github.com/charlesjsantosgit/Swordsor/releases/latest/download/Swordsor-Windows.exe' }
    $dir = Join-Path $env:LOCALAPPDATA 'Programs\Swordsor'
    $exe = Join-Path $dir 'Swordsor.exe'

    Write-Host ''
    Write-Host '  ===|>  SWORDSOR  <|===' -ForegroundColor Cyan
    Write-Host '  Cursor sword fights between computers.' -ForegroundColor DarkCyan
    Write-Host ''

    if (-not [Environment]::Is64BitOperatingSystem) { Write-Host 'Sorry, Swordsor needs 64-bit Windows.' -ForegroundColor Red; return }

    New-Item -ItemType Directory -Force -Path $dir | Out-Null

    # Close a running copy so the file can be replaced.
    Get-Process -Name Swordsor -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $exe } | ForEach-Object {
        Write-Host '  Closing the running Swordsor...'
        $_ | Stop-Process -Force
        Start-Sleep -Milliseconds 600
    }

    Write-Host '  Downloading Swordsor (about 70 MB)...'
    $tmp = "$exe.download"
    try {
        Invoke-WebRequest -Uri $url -OutFile $tmp -UseBasicParsing
    } catch {
        Write-Host "  Download failed: $($_.Exception.Message)" -ForegroundColor Red
        Remove-Item $tmp -ErrorAction SilentlyContinue
        return
    }
    $head = [byte[]]::new(2)
    $fs = [IO.File]::OpenRead($tmp); [void]$fs.Read($head, 0, 2); $len = $fs.Length; $fs.Close()
    if ($len -lt 1000000 -or $head[0] -ne 0x4D -or $head[1] -ne 0x5A) {
        Write-Host '  That download is not a Windows program. Try again in a minute.' -ForegroundColor Red
        Remove-Item $tmp -ErrorAction SilentlyContinue
        return
    }
    Move-Item -Force $tmp $exe
    Remove-Item "$exe.old" -ErrorAction SilentlyContinue
    Unblock-File $exe -ErrorAction SilentlyContinue

    # Start Menu shortcut
    try {
        $lnk = Join-Path ([Environment]::GetFolderPath('Programs')) 'Swordsor.lnk'
        $sh = New-Object -ComObject WScript.Shell
        $s = $sh.CreateShortcut($lnk); $s.TargetPath = $exe; $s.WorkingDirectory = $dir; $s.Description = 'Cursor sword fights'; $s.Save()
    } catch {}

    # swordsor:// join links open the app (it re-registers itself on every launch too)
    $k = 'HKCU:\Software\Classes\swordsor'
    New-Item -Force -Path "$k\shell\open\command" | Out-Null
    Set-ItemProperty -Path $k -Name '(default)' -Value 'URL:Swordsor'
    Set-ItemProperty -Path $k -Name 'URL Protocol' -Value ''
    Set-ItemProperty -Path "$k\shell\open\command" -Name '(default)' -Value "`"$exe`" `"%1`""

    # Uninstall entry (Settings > Apps)
    try {
        $u = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Swordsor'
        New-Item -Force -Path $u | Out-Null
        $ver = (Get-Item $exe).VersionInfo.ProductVersion
        $un = "powershell -NoProfile -Command `"Stop-Process -Name Swordsor -Force -ErrorAction SilentlyContinue; Start-Sleep 1; Remove-Item -Recurse -Force '$dir'; Remove-Item -Force '$lnk' -ErrorAction SilentlyContinue; Remove-Item -Recurse -Force 'HKCU:\Software\Classes\swordsor','$u' -ErrorAction SilentlyContinue; Remove-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name Swordsor -ErrorAction SilentlyContinue`""
        Set-ItemProperty -Path $u -Name DisplayName -Value 'Swordsor'
        Set-ItemProperty -Path $u -Name DisplayVersion -Value "$ver"
        Set-ItemProperty -Path $u -Name Publisher -Value 'Swordsor'
        Set-ItemProperty -Path $u -Name DisplayIcon -Value $exe
        Set-ItemProperty -Path $u -Name UninstallString -Value $un
        Set-ItemProperty -Path $u -Name NoModify -Value 1 -Type DWord
        Set-ItemProperty -Path $u -Name NoRepair -Value 1 -Type DWord
    } catch {}

    # Let friends on the same network find you. Needs admin once; skip quietly if declined.
    if (-not $env:SWORDSOR_NO_FIREWALL) {
        $have = $null
        try { $have = Get-NetFirewallApplicationFilter -Program $exe -ErrorAction SilentlyContinue } catch {}
        if (-not $have) {
            Write-Host '  Windows will ask to let Swordsor through the firewall (so friends nearby can find you).'
            Write-Host '  Click Yes. (No is fine too: online play and join links still work.)'
            $cmd = "New-NetFirewallRule -DisplayName 'Swordsor' -Direction Inbound -Program '$exe' -Action Allow -Profile Any | Out-Null"
            try { Start-Process powershell -Verb RunAs -WindowStyle Hidden -Wait -ArgumentList '-NoProfile', '-Command', $cmd } catch { Write-Host '  Skipped the firewall step.' -ForegroundColor DarkGray }
        }
    }

    Write-Host ''
    Write-Host "  Installed to $exe" -ForegroundColor Green
    Write-Host '  Look for the sword icon in the system tray (bottom-right, maybe under the ^ arrow).'
    Write-Host '  Right-click it: Practice vs Sir Pointsalot, or Copy a Join Link for a friend.'
    Write-Host ''
    if (-not $env:SWORDSOR_NO_LAUNCH) { Start-Process -FilePath $exe }
}
