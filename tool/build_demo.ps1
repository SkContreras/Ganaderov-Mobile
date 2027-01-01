# Build a signed, offline-only test APK without loading .env or a client key.
[CmdletBinding()]
param(
    [string]$OutputDirectory = (Join-Path $PSScriptRoot '..\build\demo'),
    [switch]$NoPub
)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path
$sdk = if ($env:ANDROID_HOME) { $env:ANDROID_HOME } else { $env:ANDROID_SDK_ROOT }
if (!$sdk) { throw 'Define ANDROID_HOME o ANDROID_SDK_ROOT.' }
$tools = Get-ChildItem -LiteralPath (Join-Path $sdk 'build-tools') -Directory |
    Where-Object { $_.Name -match '^\d+\.\d+\.\d+$' -and [version]$_.Name -ge [version]'35.0.0' } |
    Sort-Object -Property { [version]$_.Name } -Descending |
    Select-Object -First 1
if (!$tools) { throw 'Instala Android SDK Build Tools 35 o superior.' }

$destination = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDirectory)
Push-Location -LiteralPath $root
try {
    $arguments = @('build', 'apk', '--release', '--flavor', 'demo', '--target', 'lib/demo.dart')
    if ($NoPub) { $arguments += '--no-pub' }
    & flutter @arguments
    if ($LASTEXITCODE -ne 0) { throw 'Fallo al compilar la demo.' }

    $apk = Join-Path $root 'build\app\outputs\flutter-apk\app-demo-release.apk'
    & (Join-Path $tools.FullName 'apksigner.bat') verify --verbose $apk
    if ($LASTEXITCODE -ne 0) { throw 'Firma de prueba no valida.' }
    & (Join-Path $tools.FullName 'zipalign.exe') -c -P 16 4 $apk
    if ($LASTEXITCODE -ne 0) { throw 'Alineacion del APK incorrecta.' }
    $aapt = Join-Path $tools.FullName 'aapt.exe'
    $permissions = & $aapt dump permissions $apk
    if ($LASTEXITCODE -ne 0 -or !$permissions -or ($permissions -match 'android\.permission\.INTERNET')) {
        throw 'No se pudo verificar el aislamiento de la demo.'
    }
    $badging = & $aapt dump badging $apk
    if ($LASTEXITCODE -ne 0 -or !$badging -or
        $badging[0] -notmatch "^package: name='com\.ganaderov\.mobile\.demo'.*versionName='([0-9.]+)-demo'") {
        throw 'El paquete no corresponde a Ganaderov Demo.'
    }
    $name = "Ganaderov-$($Matches[1])-Demo.apk"
    $null = New-Item -ItemType Directory -Force -Path $destination
    $target = Join-Path $destination $name
    Copy-Item -LiteralPath $apk -Destination $target
    $hash = (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash.ToLowerInvariant()
    "$hash  $name" | Set-Content -LiteralPath "$target.sha256" -Encoding ASCII
    $badging | Select-String "^package:|^application-label:|^sdkVersion:|^native-code:|^targetSdkVersion:"
    Get-Item -LiteralPath $target | Select-Object FullName, Length
    Write-Output "SHA256 $hash"
} finally {
    Pop-Location
}
