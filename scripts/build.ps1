#!/usr/bin/env pwsh
#
# MultiCord build (PowerShell version)
#
#   1. fetches the latest upstream BungeeCord
#   2. applies patches/ on a clean copy
#   3. builds
#

$ErrorActionPreference = "Stop"

$ROOT = Split-Path -Parent $MyInvocation.MyCommand.Definition | Split-Path -Parent
$WORK = Join-Path $ROOT "work\BungeeCord"
$PATCHES = Join-Path $ROOT "patches"
$UPSTREAM = "https://github.com/SpigotMC/BungeeCord.git"
$MVN_CMD = Join-Path $ROOT "tools\apache-maven-3.9.11\bin\mvn.cmd"

Write-Host "==> Preparing upstream"
if (-not (Test-Path "$WORK\.git")) {
    git clone $UPSTREAM $WORK
} else {
    git -C $WORK fetch origin
}

Set-Location $WORK

Write-Host "==> Resetting to the latest upstream/master"
# work/ is disposable: clean up after an earlier build or an interrupted git am
if (Test-Path ".git/rebase-apply") { git am --abort }
git reset --hard -q
git checkout -q -B multicord origin/master
git reset --hard -q origin/master

git config user.email "dev@multicord.local"
git config user.name "MultiCord"

Write-Host "==> Applying patches"
$patchFiles = Get-ChildItem "$PATCHES\*.patch" | Sort-Object Name
foreach ($patch in $patchFiles) {
    Write-Host "Applying: $($patch.Name)"
    if ($LASTEXITCODE -ne 0) {
        Write-Host "!!! Patch conflict !!!"
        exit 1
    }
    git am --3way $patch.FullName
    if ($LASTEXITCODE -ne 0) {
        Write-Host "!!! Patch conflict !!!"
        exit 1
    }
}

# Apply rebrand changes directly with sed (avoids patch format issues)
Write-Host "==> Applying rebranding"
$files = @{
    "bootstrap/pom.xml" = @("<finalName>BungeeCord</finalName>", "<finalName>MultiCord-`${project.version}</finalName>")
    "bootstrap/src/main/java/net/md_5/bungee/Bootstrap.java" = @("BungeeCord requires Java 17", "MultiCord requires Java 17")
    "log/src/main/java/net/md_5/bungee/log/LogDispatcher.java" = @("BungeeCord Logger Thread", "MultiCord Logger Thread")
    "proxy/pom.xml" = @("<name>BungeeCord-Proxy</name>", "<name>MultiCord-Proxy</name>")
    "proxy/src/main/java/net/md_5/bungee/BungeeCord.java" = @(
        @("Cannot use BungeeCord in directory with ! in path.", "Cannot use MultiCord in directory with ! in path."),
        @('return "BungeeCord";', 'return "MultiCord";')
    )
    "proxy/src/main/java/net/md_5/bungee/BungeeCordLauncher.java" = @("Enabled BungeeCord version", "Enabled MultiCord version")
    "proxy/src/main/java/net/md_5/bungee/command/CommandBungee.java" = @("This server is running BungeeCord version", "This server is running MultiCord version")
    "proxy/src/main/java/net/md_5/bungee/command/CommandReload.java" = @(
        @("BungeeCord has been reloaded.", "MultiCord has been reloaded."),
        @("Please restart BungeeCord ASAP.", "Please restart MultiCord ASAP.")
    )
    "proxy/src/main/java/net/md_5/bungee/conf/YamlConfig.java" = @(
        @("Just another BungeeCord - Forced Host", "Just another MultiCord - Forced Host"),
        @("Another Bungee server", "Another MultiCord server")
    )
}

foreach ($file in $files.Keys) {
    $content = Get-Content $file -Raw
    $replacements = $files[$file]
    if ($replacements -is [array] -and $replacements.Count -gt 0 -and $replacements[0] -is [array]) {
        # Multiple replacements for this file
        foreach ($pair in $replacements) {
            $content = $content -replace [regex]::Escape($pair[0]), $pair[1]
        }
    } else {
        # Single replacement
        $content = $content -replace [regex]::Escape($replacements[0]), $replacements[1]
    }
    Set-Content $file -Value $content
}

Write-Host "==> Building"
& $MVN_CMD -B -DskipTests clean install

# The rebranding only exists for the jar - undo it so work/ is clean again
# (export-patches.sh refuses to export from a dirty tree).
git checkout -- .

[xml]$pom = Get-Content (Join-Path $WORK "bootstrap\pom.xml")
$JAR = Join-Path $WORK "bootstrap\target\MultiCord-$($pom.project.version).jar"
if (Test-Path $JAR) {
    Write-Host ""
    Write-Host "Done: $JAR"
} else {
    Write-Host ""
    Write-Host "Build finished, but the jar was not found where expected."
}
