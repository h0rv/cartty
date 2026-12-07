# Install the Windows x64 release. Run from PowerShell.
& {
    $ErrorActionPreference = 'Stop'
    if ($env:OS -ne 'Windows_NT') { throw 'Use install.sh on macOS or Linux.' }
    $arch = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
    if ($arch -ne 'AMD64') { throw "No Windows build is available for $arch." }
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $release = Invoke-RestMethod 'https://api.github.com/repos/h0rv/cartty/releases/latest'
    $tag = $release.tag_name
    if ($tag -notmatch '^v[0-9]+\.[0-9]+\.[0-9]+$') { throw 'Unexpected release tag.' }
    $base = "https://github.com/h0rv/cartty/releases/download/$tag"
    $name = 'cartty-windows-x86_64.zip'
    $dir = if ($env:CARTTY_INSTALL_DIR) { $env:CARTTY_INSTALL_DIR } else { Join-Path $env:LOCALAPPDATA 'Programs\cartty' }
    $dir = [IO.Path]::GetFullPath($dir)
    $id = [Guid]::NewGuid().ToString('N')
    $tmp = Join-Path ([IO.Path]::GetTempPath()) "cartty-$id"
    $stage = Join-Path $dir "cartty-$id.tmp"
    $exe = Join-Path $dir 'cartty.exe'
    [void][IO.Directory]::CreateDirectory($tmp)
    try {
        $zip = Join-Path $tmp $name
        Invoke-WebRequest -UseBasicParsing "$base/$name" -OutFile $zip
        $sums = (Invoke-WebRequest -UseBasicParsing "$base/SHA256SUMS").Content
        if ($sums -is [byte[]]) { $sums = [Text.Encoding]::ASCII.GetString($sums) }
        $entry = [regex]::Matches($sums, "(?m)^([a-fA-F0-9]{64})  $([regex]::Escape($name))\r?$")
        if ($entry.Count -ne 1 -or (Get-FileHash -Algorithm SHA256 $zip).Hash -ne $entry[0].Groups[1].Value) {
            throw 'Release checksum did not match. Nothing was installed.'
        }
        Expand-Archive -LiteralPath $zip -DestinationPath (Join-Path $tmp 'bin')
        [void][IO.Directory]::CreateDirectory($dir)
        [IO.File]::Copy((Join-Path $tmp 'bin/cartty.exe'), $stage)
        if ([IO.File]::Exists($exe)) { [IO.File]::Replace($stage, $exe, "$stage.bak") }
        else { [IO.File]::Move($stage, $exe) }
    } finally {
        Remove-Item -Force -Recurse -LiteralPath $tmp
        Remove-Item -Force -LiteralPath $stage, "$stage.bak" -ErrorAction SilentlyContinue
    }
    $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    if ($dir -notin ($userPath -split ';')) {
        [Environment]::SetEnvironmentVariable('Path', ("$userPath;$dir").TrimStart(';'), 'User')
    }
    if ($dir -notin ($env:Path -split ';')) { $env:Path = "$dir;$env:Path" }
    Write-Host "Installed cartty $tag to $exe"
}
