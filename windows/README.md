# RepoZest for Windows

A WinUI 3 app that drives the Swift engine through `repozest serve` (JSON over stdin and stdout). The app makes no Git decisions. The contract is `docs/design/serve-protocol.md`; the screens are `docs/design/windows-ui.md`.

## Layout

| Folder | What it is |
|---|---|
| `RepoZest.Engine` | .NET 8 library, no UI: `ServeClient` (process, correlation, events, cancel), typed models, and the view models that hold all window logic. |
| `RepoZest.Engine.Tests` | xUnit. Unit tests on an in-memory fake engine; integration tests against the real engine when `REPOZEST_ENGINE` is set (skipped with a reason otherwise). |
| `RepoZest.App` | The WinUI 3 window (unpackaged, self-contained Windows App SDK, x64). XAML and click handlers only. |

## Build and run

Requirements: Windows 10 1809 or later (Windows 11 for Mica), the .NET 8 SDK or newer, Git for Windows, and Python from python.org (the engine's own requirements). Visual Studio 2022 needs the ".NET desktop development" workload.

Visual Studio: open `windows/RepoZest.sln`, choose `x64`, set `RepoZest.App` as the startup project, press F5.

Command line, from the repository root:

```
dotnet build windows/RepoZest.sln -c Release -p:Platform=x64
dotnet test windows/RepoZest.Engine.Tests/RepoZest.Engine.Tests.csproj -c Release -p:Platform=x64 --no-build
dotnet run --project windows/RepoZest.App/RepoZest.App.csproj -c Release -p:Platform=x64
```

## The engine

The app looks for the engine in this order:

1. The `REPOZEST_ENGINE` environment variable (a full path to the executable).
2. `repozest.exe` beside the app.
3. `RepoZestCLI.exe` beside the app.

To use an engine you built from the Swift package (`swift build --product RepoZestCLI`):

```
set REPOZEST_ENGINE=C:\path\to\repozest\.build\debug\RepoZestCLI.exe
```

The same variable switches on the integration tests. The app uses the engine's default data folder (`%APPDATA%\RepoZest`).

## A build that runs without the development tools

```
powershell -ExecutionPolicy Bypass -File windows/package.ps1
```

It builds `dist\windows\RepoZest` with the app, the engine (as `repozest.exe`), the Swift runtime, and git-filter-repo. The PC it runs on still needs Git for Windows and Python from python.org. It is unsigned.

Add `-Msix` to also build `dist\windows\RepoZest.msix`. For the Store, pass `-IdentityName`, `-Publisher`, and `-PublisherDisplayName` exactly as Partner Center shows them; the defaults are for local trials only. To try the package on a PC with Developer Mode on:

```
Add-AppxPackage -Register dist\windows\RepoZest\AppxManifest.xml
Get-AppxPackage LeftwardLabs.RepoZest.Dev | Remove-AppxPackage   # when done
```

The File Explorer right-click entry is hidden in the packaged app: Windows keeps a package's registry writes to itself, and a packaged menu entry needs a shell extension that is not written yet. The Store listing is not written either.
