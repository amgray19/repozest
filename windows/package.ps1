# Builds a folder that runs without the development tools: dist\windows\RepoZest\app\RepoZest.App.exe
# The PC still needs Git for Windows and Python from python.org. Nothing is signed, installed, or published.
# With -Msix it also builds dist\windows\RepoZest.msix, unsigned: the Store signs what is uploaded to it.
# For the Store, pass the three identity values exactly as Partner Center shows them.
param(
    [switch]$Msix,
    [string]$IdentityName = "LeftwardLabs.RepoZest.Dev",
    [string]$Publisher = "CN=RepoZest Development",
    [string]$PublisherDisplayName = "Leftward Labs LLC"
)
$ErrorActionPreference = "Stop"
$repo = Split-Path $PSScriptRoot -Parent
$out = Join-Path $repo "dist\windows\RepoZest"
$app = Join-Path $out "app"
if (Test-Path $out) { Remove-Item -Recurse -Force $out }
New-Item -ItemType Directory -Force "$out\Resources\Licenses" | Out-Null

Push-Location $repo
try {
    # No debug files and no build paths in what ships: they carry the builder's account name.
    swift build -c release --build-system native --product RepoZestCLI -debug-info-format none -Xswiftc -file-prefix-map -Xswiftc "$repo=."
    if ($LASTEXITCODE) { throw "The engine did not build." }
    $bin = (swift build -c release --build-system native --show-bin-path).Trim()
    dotnet publish windows\RepoZest.App\RepoZest.App.csproj -c Release -p:Platform=x64 --self-contained -o $app `
        -p:DebugType=none -p:DebugSymbols=false "-p:PathMap=$repo=C:\src"
    if ($LASTEXITCODE) { throw "The app did not build." }
} finally { Pop-Location }

# WinUI's publish step leaves its compiled XAML and resource index behind.
$built = Join-Path $repo "windows\RepoZest.App\bin\x64\Release\net10.0-windows10.0.19041.0\win-x64"
Get-ChildItem $built -Include *.xbf, *.pri -Recurse | ForEach-Object {
    $target = Join-Path $app $_.FullName.Substring($built.Length + 1)
    New-Item -ItemType Directory -Force (Split-Path $target) | Out-Null
    Copy-Item $_.FullName $target -Force
}

# The engine sits beside the app as repozest.exe, so "repozest" also works from a terminal in that folder.
Copy-Item "$bin\RepoZestCLI.exe" "$app\repozest.exe"
# The Swift runtime the engine was built with, not just the first swiftCore.dll on PATH: a PC can hold several.
if ((swift --version | Out-String) -notmatch "Swift version (\d+(\.\d+)+)") { throw "The Swift version couldn't be read." }
$swift = $Matches[1]
if ((Get-Content "$PSScriptRoot\licenses\SOURCES.txt" -Raw) -notmatch "swift-$([regex]::Escape($swift))-RELEASE") {
    throw "windows\licenses is not for Swift $swift. Refresh it (see SOURCES.txt), then package again."
}
$runtime = Get-Command swiftCore.dll -All -ErrorAction Stop | ForEach-Object { Split-Path $_.Source } |
    Where-Object { $_ -like "*\Runtimes\$swift\*" } | Select-Object -First 1
if (-not $runtime) { throw "The Swift $swift runtime is not on PATH." }
Copy-Item "$runtime\*.dll" $app
# The engine looks for filter-repo in Resources, one level above its own folder.
Copy-Item "$repo\Resources\git-filter-repo" "$out\Resources"
Copy-Item "$repo\Resources\Licenses\*" "$out\Resources\Licenses" -Recurse
Copy-Item "$repo\LICENSE" $out

# Third-party notices. The Swift runtime and C#/WinRT carry none, so theirs are in windows\licenses; every NuGet package and
# the .NET runtime bring their own, taken from the versions this publish used.
$licenses = "$out\Resources\Licenses"
Copy-Item "$PSScriptRoot\licenses\*" $licenses
$cache = (dotnet nuget locals global-packages --list) -replace "^global-packages: "
$deps = Get-Content "$app\RepoZest.App.deps.json" -Raw | ConvertFrom-Json
foreach ($library in $deps.libraries.PSObject.Properties) {
    if ($library.Value.type -notin "package", "runtimepack") { continue }
    $name, $version = ($library.Name -replace "^runtimepack\.").Split("/")
    if ($name -eq "Microsoft.Windows.SDK.NET.Ref") { continue }   # C#/WinRT, above, and the Windows SDK's own projection
    $texts = Get-ChildItem (Join-Path $cache "$name\$version") -File | Where-Object Name -Match "^(license|notice|third-?party-?notices)"
    if (-not $texts) { throw "No license text was found for $name $version." }
    New-Item -ItemType Directory -Force "$licenses\$name" | Out-Null
    $texts | Copy-Item -Destination "$licenses\$name"
}

if ($Msix) {
    # The File Explorer menu entry is a small native library; it needs the Visual Studio C++ tools, as Swift does.
    $vs = & "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    if (-not $vs) { throw "The Visual Studio C++ tools were not found." }
    $objects = "$repo\dist\windows\obj"
    New-Item -ItemType Directory -Force $objects | Out-Null
    cmd /c "`"$vs\VC\Auxiliary\Build\vcvars64.bat`" >nul && cl /nologo /LD /O2 /MT /EHsc /W4 /DUNICODE /D_UNICODE /Fo`"$objects\\`" `"$PSScriptRoot\shell\RepoZestMenu.cpp`" /link /OUT:`"$app\RepoZestMenu.dll`" /IMPLIB:`"$objects\RepoZestMenu.lib`" /EXPORT:DllGetClassObject,PRIVATE /EXPORT:DllCanUnloadNow,PRIVATE runtimeobject.lib ole32.lib shell32.lib shlwapi.lib"
    if ($LASTEXITCODE) { throw "The File Explorer menu library did not build." }
}

# Fails the build rather than shipping the builder's folders, as UTF-8 or UTF-16. Latin-1 reads every byte as one character.
$latin1 = [Text.Encoding]::GetEncoding(28591)
$private = (@($repo, $env:USERPROFILE) | ForEach-Object { $_; $_.Replace('\', '/') } |
    ForEach-Object { [regex]::Escape($_); [regex]::Escape($latin1.GetString([Text.Encoding]::Unicode.GetBytes($_))) }) -join "|"
$leaks = Get-ChildItem $out -File -Recurse | Where-Object { [regex]::IsMatch([IO.File]::ReadAllText($_.FullName, $latin1), $private, "IgnoreCase") }
if ($leaks) { throw "Build paths are in: $($leaks.Name -join ', ')" }

"Built $out"

if ($Msix) {
    Add-Type -AssemblyName System.Drawing
    New-Item -ItemType Directory -Force "$out\Images" | Out-Null
    $icon = [Drawing.Image]::FromFile("$repo\Resources\AppIcon-1024.png")
    foreach ($tile in @{ StoreLogo = 50; Square44x44Logo = 44; Square150x150Logo = 150 }.GetEnumerator()) {
        $bitmap = New-Object Drawing.Bitmap $tile.Value, $tile.Value
        $g = [Drawing.Graphics]::FromImage($bitmap)
        $g.InterpolationMode = "HighQualityBicubic"
        $g.DrawImage($icon, 0, 0, $tile.Value, $tile.Value)
        $bitmap.Save("$out\Images\$($tile.Key).png")
        $g.Dispose(); $bitmap.Dispose()
    }
    $icon.Dispose()

    # The same version as the Mac app; the Store wants four parts, the last one zero.
    [xml]$plist = Get-Content "$repo\Info.plist"
    $key = $plist.plist.dict.key | Where-Object { $_ -eq "CFBundleShortVersionString" }
    $version = [version]$plist.SelectSingleNode("//key[text()='$key']/following-sibling::string[1]").InnerText
    $four = "{0}.{1}.{2}.0" -f $version.Major, $version.Minor, [Math]::Max(0, $version.Build)

    $manifest = Get-Content "$PSScriptRoot\msix\AppxManifest.xml" -Raw
    foreach ($value in @{ IdentityName = $IdentityName; Publisher = $Publisher; PublisherDisplayName = $PublisherDisplayName; Version = $four }.GetEnumerator()) {
        $manifest = $manifest.Replace("{$($value.Key)}", [Security.SecurityElement]::Escape($value.Value))
    }
    [IO.File]::WriteAllText("$out\AppxManifest.xml", $manifest)

    # The version the app pins, from the cache this build restored into.
    [xml]$project = Get-Content "$PSScriptRoot\RepoZest.App\RepoZest.App.csproj"
    $pinned = ($project.Project.ItemGroup.PackageReference | Where-Object Include -EQ "Microsoft.Windows.SDK.BuildTools").Version
    $tools = Get-ChildItem (Join-Path $cache "microsoft.windows.sdk.buildtools\$pinned\bin\*\x64\makeappx.exe") | Select-Object -First 1
    if (-not $tools) { throw "makeappx.exe was not found in the Windows SDK build tools package." }
    $package = "$repo\dist\windows\RepoZest.msix"
    & $tools.FullName pack /d $out /p $package /o | Select-Object -Last 1
    if ($LASTEXITCODE) { throw "The package did not build." }
    "Built $package (version $four)"
}
