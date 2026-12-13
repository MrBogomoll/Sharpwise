#requires -Version 7.3
param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$GoogleDesktopJson,
    [Parameter(Mandatory)][string]$WebView2,
    [string]$MakeNsis = 'makensis.exe',
    [string]$Output = "$PSScriptRoot\..\dist"
)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path "$PSScriptRoot\..").Path
$source = Get-Item -LiteralPath $GoogleDesktopJson
if ($source.Length -lt 1 -or $source.Length -gt 65536 -or $source.FullName.StartsWith("$root\", [StringComparison]::OrdinalIgnoreCase)) {
    throw 'Используй регистрационный JSON вне репозитория размером до 64 КБ.'
}
try {
    $google = (Get-Content -LiteralPath $source.FullName -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable -Depth 8).installed
} catch { throw 'Не удалось прочитать JSON клиента Sharpwise Windows.' }
$expected = (Get-Content -LiteralPath "$root\cloud-sync.defaults.json" -Raw | ConvertFrom-Json).googleDesktopClientId
if (!$expected -or $google.client_id -isnot [string] -or $google.client_id -cne $expected) {
    throw 'Нужен JSON настольного клиента Sharpwise Windows из этого проекта Google Cloud.'
}
if ($google.client_secret -isnot [string] -or $google.client_secret.Length -lt 8 -or
    $google.client_secret.Length -gt 4096 -or $google.client_secret -match '[\s*•]') {
    throw 'В файле нет полного ключа приложения.'
}
$runtime = (Resolve-Path -LiteralPath $WebView2).Path
$signature = Get-AuthenticodeSignature -LiteralPath $runtime
if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch '(^|, )O=Microsoft Corporation(,|$)') {
    throw 'Проверь цифровую подпись загрузчика WebView2.'
}
$outputDir = [IO.Directory]::CreateDirectory($Output).FullName
$temp = [IO.Directory]::CreateTempSubdirectory('Sharpwise-').FullName
try {
    # Keep only the two desktop fields. Never include a profile or the original JSON in the file tree.
    $registration = Join-Path $temp 'google-desktop.json'
    @{installed=@{client_id=$expected; client_secret=$google.client_secret}} |
        ConvertTo-Json -Compress | Set-Content -LiteralPath $registration -Encoding utf8NoBOM
    $publish = Join-Path $temp 'app'
    dotnet publish "$root\host\CSharpBook.csproj" -c Release -r win-x64 --self-contained true -o $publish `
        -p:PublishSingleFile=true -p:EnableCompressionInSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true `
        -p:UseSharedCompilation=false "-p:SharpwiseGoogleDesktopConfig=$registration" --artifacts-path "$temp\build"
    if ($LASTEXITCODE) { throw 'Не удалось собрать Sharpwise.' }
    $exe = Get-Item -LiteralPath "$publish\Sharpwise.exe"
    $version = $exe.VersionInfo.ProductVersion
    if ($version -notmatch '^\d+\.\d+\.\d+(_b\.\d+)?$') { throw 'Проверь версию Sharpwise.exe.' }
    $dll = @(Get-ChildItem "$temp\build\bin" -File -Recurse -Filter Sharpwise.dll)
    if ($dll.Count -ne 1) { throw 'Не удалось проверить ресурсы приложения.' }
    $assembly = [Reflection.Assembly]::Load([IO.File]::ReadAllBytes($dll[0].FullName))
    $stream = $assembly.GetManifestResourceStream('Sharpwise.GoogleDesktop.json')
    if (!$stream) { throw 'В приложении нет регистрации Google.' }
    try {
        if ((Get-FileHash -InputStream $stream).Hash -ne (Get-FileHash -LiteralPath $registration).Hash) {
            throw 'Встроенная регистрация не совпадает с выбранной.'
        }
    } finally { $stream.Dispose() }
    $publicConfig = $assembly.GetManifestResourceStream('CSharpBook.CloudSync.json')
    if (!$publicConfig) { throw 'Нет публичных параметров синхронизации.' }
    $reader = [IO.StreamReader]::new($publicConfig)
    try { $settings = $reader.ReadToEnd() | ConvertFrom-Json } finally { $reader.Dispose() }
    if ($settings.googleDesktopClientSecret -or $settings.googleDesktopClientId -cne $expected -or !$settings.yandexClientId) {
        throw 'Проверь публичные параметры синхронизации. Они не должны содержать секретный ключ.'
    }
    Copy-Item -LiteralPath "$root\host\Начало работы.txt","$root\host\licenses" -Destination $publish -Recurse
    Copy-Item -LiteralPath "$root\LICENSE" -Destination "$publish\licenses\Sharpwise-LICENSE.txt"
    $filename = "Sharpwise-$version-Windows-x64-Setup.exe"
    $setup = Join-Path $temp $filename
    & $MakeNsis /V2 /INPUTCHARSET UTF8 "/DVERSION=$version" "/DAPP_DIR=$publish" `
        "/DFILE_VERSION=$($exe.VersionInfo.FileVersion)" "/DWEBVIEW2_BOOTSTRAPPER=$runtime" "/DOUT_FILE=$setup" "$PSScriptRoot\Sharpwise.nsi"
    if ($LASTEXITCODE) { throw 'Не удалось собрать установщик.' }
    $info = (Get-Item -LiteralPath $setup).VersionInfo
    if ($info.ProductVersion -cne $version -or $info.FileVersion -cne $exe.VersionInfo.FileVersion) {
        throw 'Версии установщика и приложения различаются.'
    }
    # The updater accepts files only, with the same four top-level items as Setup.
    $archive = Join-Path $temp "Sharpwise-$version-Windows-x64-Portable.zip"
    $zip = [IO.Compression.ZipFile]::Open($archive, [IO.Compression.ZipArchiveMode]::Create)
    try {
        $items = @($exe; Get-Item -LiteralPath "$publish\Начало работы.txt"
            Get-ChildItem -LiteralPath "$publish\wwwroot","$publish\licenses" -Recurse -File -Force)
        foreach ($item in $items) {
            $entry = 'Sharpwise/' + [IO.Path]::GetRelativePath($publish, $item.FullName).Replace('\', '/')
            [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $item.FullName, $entry, [IO.Compression.CompressionLevel]::Fastest)
        }
    } finally { $zip.Dispose() }
    foreach ($artifact in @($setup, $archive)) {
        Copy-Item -LiteralPath $artifact -Destination $outputDir -PassThru | Get-FileHash
    }
} finally {
    $resolved = (Resolve-Path -LiteralPath $temp).Path
    if ([IO.Path]::GetDirectoryName($resolved) -eq [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath()) -and
        [IO.Path]::GetFileName($resolved) -like 'Sharpwise-*') {
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
