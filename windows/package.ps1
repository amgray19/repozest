# Builds a folder that runs without the development tools: dist\windows\RepoZest\app\RepoZest.App.exe
# The PC still needs Git for Windows and Python from python.org. Nothing is signed, installed, or published.
$ErrorActionPreference = "Stop"
$repo = Split-Path $PSScriptRoot -Parent
$out = Join-Path $repo "dist\windows\RepoZest"
$app = Join-Path $out "app"
if (Test-Path $out) { Remove-Item -Recurse -Force $out }
New-Item -ItemType Directory -Force "$out\Resources\Licenses" | Out-Null

Push-Location $repo
try {
    swift build -c release --build-system native --product RepoZestCLI
    if ($LASTEXITCODE) { throw "The engine did not build." }
    $bin = (swift build -c release --build-system native --show-bin-path).Trim()
    dotnet publish windows\RepoZest.App\RepoZest.App.csproj -c Release -p:Platform=x64 --self-contained -o $app
    if ($LASTEXITCODE) { throw "The app did not build." }
} finally { Pop-Location }

# WinUI's publish step leaves its compiled XAML and resource index behind.
$built = Join-Path $repo "windows\RepoZest.App\bin\x64\Release\net8.0-windows10.0.19041.0\win-x64"
Get-ChildItem $built -Include *.xbf, *.pri -Recurse | ForEach-Object {
    $target = Join-Path $app $_.FullName.Substring($built.Length + 1)
    New-Item -ItemType Directory -Force (Split-Path $target) | Out-Null
    Copy-Item $_.FullName $target -Force
}

# The engine sits beside the app as repozest.exe, so "repozest" also works from a terminal in that folder.
Copy-Item "$bin\RepoZestCLI.exe" "$app\repozest.exe"
# The Swift runtime the engine was built with: the folder of the first swiftCore.dll on PATH.
$runtime = Split-Path (Get-Command swiftCore.dll -ErrorAction Stop).Source
Copy-Item "$runtime\*.dll" $app
# The engine looks for filter-repo in Resources, one level above its own folder.
Copy-Item "$repo\Resources\git-filter-repo" "$out\Resources"
Copy-Item "$repo\Resources\Licenses\*" "$out\Resources\Licenses" -Recurse
Copy-Item "$repo\LICENSE" $out

"Built $out"
