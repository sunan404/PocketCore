$ErrorActionPreference = 'Stop'
$project = Split-Path -Parent $PSScriptRoot
$app = Join-Path $project 'PocketCore'
$work = Join-Path ([System.IO.Path]::GetTempPath()) ('pocketcore-cores-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work | Out-Null
$xray = Join-Path $work 'libxray.aar'
$archive = Join-Path $work 'sing-box.tar.gz'
$singbox = Join-Path $work 'sing-box-1.12.22-android-arm64\sing-box'
try {
    Invoke-WebRequest -Uri 'https://repo.maven.apache.org/maven2/io/github/toolshubofficial/libxray/26.6.1/libxray-26.6.1.aar' -OutFile $xray
    if ((Get-FileHash -LiteralPath $xray -Algorithm SHA256).Hash -ne '36C921A0F0EA635FA545482DC4A61450EA1106260FB8DFADB038DE821FC94A13') { throw 'libXray SHA-256 mismatch' }
    Invoke-WebRequest -Uri 'https://github.com/SagerNet/sing-box/releases/download/v1.12.22/sing-box-1.12.22-android-arm64.tar.gz' -OutFile $archive
    if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne '937A76213C08609E1696949B1D601B1851EB8387004717B4CFBBBB10A472B383') { throw 'sing-box archive SHA-256 mismatch' }
    & tar.exe -xzf $archive -C $work 'sing-box-1.12.22-android-arm64/sing-box'
    if ($LASTEXITCODE -ne 0) { throw 'Could not extract sing-box' }
    if ((Get-FileHash -LiteralPath $singbox -Algorithm SHA256).Hash -ne '9CC14F612301C29207369CB628D4B6FAB66CBAE50829E5EC202DF3CC206198BA') { throw 'sing-box executable SHA-256 mismatch' }
    $xrayDest = Join-Path $app 'android\app\libs'
    $singboxDest = Join-Path $app 'android\app\src\main\jniLibs\arm64-v8a'
    New-Item -ItemType Directory -Force -Path $xrayDest, $singboxDest | Out-Null
    Copy-Item -LiteralPath $xray -Destination (Join-Path $xrayDest 'libxray.aar') -Force
    Copy-Item -LiteralPath $singbox -Destination (Join-Path $singboxDest 'libsingbox.so') -Force
    Write-Host 'Android arm64 core files are ready.'
} finally {
    $resolved = (Resolve-Path -LiteralPath $work).Path
    $expected = [System.IO.Path]::GetFullPath($work).TrimEnd('\')
    if ($resolved -eq $expected) { Remove-Item -LiteralPath $resolved -Recurse -Force }
}
