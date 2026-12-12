[CmdletBinding()]
param(
    [string] $Tag
)

$ErrorActionPreference = 'Stop'
$project = Join-Path $PSScriptRoot 'WinSniffer/WinSniffer.csproj'
$version = ([xml](Get-Content -LiteralPath $project -Raw)).Project.PropertyGroup.Version
if ($version -notmatch '^\d+\.\d+\.\d+(-rc\.\d+)?$') {
    throw "Expected a three-part version, optionally ending in -rc.N, in $project."
}
if ($Tag -and $Tag -cne "windows-v$version") {
    throw "Tag $Tag does not match project version $version."
}

$output = Join-Path $PSScriptRoot '../dist/windows-release'
$tempRoot = (Resolve-Path -LiteralPath ([IO.Path]::GetTempPath())).ProviderPath
$build = Join-Path $tempRoot "WinSniffer-build-$([guid]::NewGuid())"
New-Item -ItemType Directory -Force -Path $output, $build | Out-Null
try {
    $checksums = foreach ($rid in 'win-x64', 'win-arm64') {
        $publish = Join-Path $build $rid
        dotnet publish $project -c Release -r $rid --self-contained -o $publish `
            -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true -p:DebugType=None |
            Out-Host
        if ($LASTEXITCODE -ne 0) {
            throw "Publish failed for $rid."
        }

        $name = "WinSniffer-$version-$rid.zip"
        $archive = Join-Path $output $name
        Compress-Archive -LiteralPath (Join-Path $publish 'WinSniffer.exe') -DestinationPath $archive -Force
        $sha256 = (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.ToLowerInvariant()
        "$sha256  $name"
    }
    Set-Content -LiteralPath (Join-Path $output 'SHA256SUMS.txt') -Value $checksums -Encoding ascii
}
finally {
    $staging = (Resolve-Path -LiteralPath $build).ProviderPath
    if ((Split-Path -Parent $staging).TrimEnd('\') -ne $tempRoot.TrimEnd('\') -or
        (Split-Path -Leaf $staging) -notmatch '^WinSniffer-build-[0-9a-f-]{36}$') {
        throw "Unexpected staging directory $staging."
    }
    Remove-Item -LiteralPath $staging -Recurse -Force
}
