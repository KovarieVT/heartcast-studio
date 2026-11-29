<#
  Installs a Qt 6 MSVC build straight from Qt's official online repository (download.qt.io),
  the same packages the Qt Online Installer uses.

  Why not aqtinstall: from Qt 6.11 the repository is split per compiler
  (qt6_6111/qt6_6111_msvc2022_64/Updates.xml) and aqtinstall 3.3.0 can't find it yet.

  Every archive is checked against the SHA-1 the repository publishes next to it before it
  is extracted; a mismatch stops the install.

  Usage:
    pwsh tools/install_qt.ps1 -Version 6.11.1 -OutDir C:\Qt -Modules qtmultimedia,qtwebsockets,qtimageformats
  Writes QT_ROOT_DIR to $env:GITHUB_ENV when running in GitHub Actions.
#>
param(
  [Parameter(Mandatory)] [string] $Version,
  [Parameter(Mandatory)] [string] $OutDir,
  [string[]] $Modules = @(),
  [string] $Compiler = "msvc2022_64",           # folder name inside the Qt prefix
  [string] $Base = "https://download.qt.io/online/qtsdkrepository/windows_x86/desktop"
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$Modules = @($Modules | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$v = $Version -replace '\.', ''                  # 6.11.1 -> 6111
$repo = "$Base/qt6_$v/qt6_${v}_$Compiler"
$prefix = Join-Path $OutDir "$Version\$Compiler"
$stamp = Join-Path $prefix ".kovalive-qt-install.txt"
$wanted = @("qt.qt6.$v.win64_$Compiler") + ($Modules | ForEach-Object { "qt.qt6.$v.addons.$_.win64_$Compiler" })

if ((Test-Path $stamp) -and ((Get-Content $stamp -Raw).Trim() -eq ($wanted -join ','))) {
  Write-Host "Qt $Version already installed at $prefix"
} else {
  $tmp = Join-Path ([IO.Path]::GetTempPath()) "kovalive-qt-$v"
  New-Item -ItemType Directory -Force $tmp, $prefix | Out-Null
  Write-Host "Reading $repo/Updates.xml"
  Invoke-WebRequest "$repo/Updates.xml" -OutFile "$tmp\Updates.xml" -UseBasicParsing
  [xml] $updates = Get-Content "$tmp\Updates.xml" -Raw
  $packages = @{}
  foreach ($p in $updates.Updates.PackageUpdate) { $packages["$($p.Name)"] = $p }
  $sevenZip = (Get-Command 7z -ErrorAction SilentlyContinue).Source
  if (-not $sevenZip) { $sevenZip = "C:\Program Files\7-Zip\7z.exe" }
  if (-not (Test-Path $sevenZip)) { throw "7-Zip is required to unpack Qt archives" }

  foreach ($name in $wanted) {
    $pkg = $packages[$name]
    if (-not $pkg) {
      $near = ($packages.Keys | Where-Object { $_ -like "*$($name.Split('.')[-2])*" } | Sort-Object) -join "`n  "
      throw "Package $name is not in $repo/Updates.xml. Similar names:`n  $near"
    }
    $archives = "$($pkg.DownloadableArchives)".Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ }
    if (-not $archives) { throw "Package $name lists no archives" }
    foreach ($a in $archives) {
      $url = "$repo/$name/$($pkg.Version)$a"
      $file = Join-Path $tmp $a
      Write-Host "  $name  ->  $a"
      Invoke-WebRequest $url -OutFile $file -UseBasicParsing
      Invoke-WebRequest "$url.sha1" -OutFile "$file.sha1" -UseBasicParsing
      $expected = ((Get-Content "$file.sha1" -Raw).Trim() -split '\s+')[0].ToLowerInvariant()
      $actual = (Get-FileHash $file -Algorithm SHA1).Hash.ToLowerInvariant()
      if ($expected -ne $actual) { throw "SHA-1 mismatch for $a (expected $expected, got $actual)" }
      # Older repositories put "<version>/<compiler>/" inside each archive; Qt 6.11's extract
      # straight into the prefix (the package's Extract operation names the target folder).
      $listing = & $sevenZip l -ba $file
      if ($LASTEXITCODE -ne 0) { throw "7-Zip could not read $a" }
      $nested = [bool]($listing | Select-String -SimpleMatch "$Version\$Compiler\" -Quiet)
      $dest = if ($nested) { $OutDir } else { $prefix }
      & $sevenZip x -y -bso0 -bsp0 "-o$dest" $file
      if ($LASTEXITCODE -ne 0) { throw "7-Zip failed on $a" }
      Remove-Item -Force $file, "$file.sha1"
    }
  }
  # Qt 6 prefixes are relocatable; qt.conf just makes qmake/qtpaths report this location.
  if (-not (Test-Path "$prefix\bin\qt.conf")) { Set-Content "$prefix\bin\qt.conf" "[Paths]`nPrefix=.." }
  if (-not (Test-Path "$prefix\lib\cmake\Qt6\Qt6Config.cmake")) { throw "Qt6Config.cmake missing after install — unexpected archive layout" }
  if (-not (Test-Path "$prefix\bin\windeployqt.exe")) { throw "windeployqt.exe missing after install" }
  Set-Content $stamp ($wanted -join ',')
  Write-Host "Installed Qt $Version ($($wanted.Count) packages) to $prefix"
}

if ($env:GITHUB_ENV) {
  "QT_ROOT_DIR=$prefix" | Out-File -Append -Encoding utf8 $env:GITHUB_ENV
  "$prefix\bin" | Out-File -Append -Encoding utf8 $env:GITHUB_PATH
}
