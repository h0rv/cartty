# Run on Windows. Downloads are replaced with local archives.
$ErrorActionPreference = 'Stop'
$installer = Join-Path $PSScriptRoot '../site/install.ps1'
$root = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
$zipName = 'cartty-windows-x86_64.zip'
$fixtureZip = Join-Path $root $zipName
$source = Join-Path $root 'cartty.exe'
$userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
$oldDir = $env:CARTTY_INSTALL_DIR
$oldPath = $env:Path
function Invoke-RestMethod($Uri) {
    if ($Uri -ne 'https://api.github.com/repos/h0rv/cartty/releases/latest') { throw "Unexpected URL: $Uri" }
    return @{ tag_name = 'v1.2.3' }
}
function Invoke-WebRequest {
    param([Parameter(Position=0)] [string]$Uri, [switch]$UseBasicParsing, [string]$OutFile)
    $base = 'https://github.com/h0rv/cartty/releases/download/v1.2.3'
    if ($Uri -eq "$base/$zipName") { Copy-Item $fixtureZip $OutFile; return }
    if ($Uri -eq "$base/SHA256SUMS") { return @{ Content = "$digest  $zipName`n" } }
    throw "Unexpected URL: $Uri"
}
try {
    [void][IO.Directory]::CreateDirectory($root)
    $env:CARTTY_INSTALL_DIR = Join-Path $root 'install dir'
    $exe = Join-Path $env:CARTTY_INSTALL_DIR 'cartty.exe'
    foreach ($contents in @('first', 'updated')) {
        [IO.File]::WriteAllText($source, $contents)
        Compress-Archive -Path $source -DestinationPath $fixtureZip -Force
        $digest = (Get-FileHash $fixtureZip).Hash
        & $installer
        if ([IO.File]::ReadAllText($exe) -ne $contents) { throw 'Wrong installed binary' }
    }
    $digest = '0' * 64
    try { & $installer; throw 'Accepted a bad checksum' }
    catch { if ($_.Exception.Message -notmatch 'checksum did not match') { throw } }
    if ([IO.File]::ReadAllText($exe) -ne 'updated') { throw 'Damaged existing install' }
} finally {
    [Environment]::SetEnvironmentVariable('Path', $userPath, 'User')
    $env:CARTTY_INSTALL_DIR = $oldDir
    $env:Path = $oldPath
    Remove-Item $root -Recurse -Force
}
Write-Host 'Installer tests passed.'
