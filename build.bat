@echo off
setlocal enabledelayedexpansion

set MODE=%~1
if "%MODE%"=="" set MODE=release

set NOVELLA_VERSION=
for /f "delims=" %%i in ('git describe --tags --exact-match --match "release*" 2^>nul') do set NOVELLA_VERSION=%%i
if "%NOVELLA_VERSION%"=="" (
    set GIT_DATE=
    set GIT_HASH=
    for /f "delims=" %%i in ('git log -1 "--format=%%cd" "--date=format:%%Y-%%m" 2^>nul') do set GIT_DATE=%%i
    for /f "delims=" %%i in ('git rev-parse --short HEAD 2^>nul') do set GIT_HASH=%%i
    if not "!GIT_DATE!"=="" if not "!GIT_HASH!"=="" set NOVELLA_VERSION=dev-!GIT_DATE!-!GIT_HASH!
)
if "%NOVELLA_VERSION%"=="" set NOVELLA_VERSION=dev

if /I "%MODE%"=="release" (
    if not exist build mkdir build
    odin build src -out:build\novella.exe -o:speed -subsystem:windows -resource:novella.rc -define:NOVELLA_VERSION=%NOVELLA_VERSION%
    exit /b !ERRORLEVEL!
)

if /I "%MODE%"=="debug" (
    if not exist build mkdir build
    odin build src -out:build\novella.exe -debug -o:none -subsystem:windows -resource:novella.rc -define:NOVELLA_VERSION=%NOVELLA_VERSION%
    exit /b !ERRORLEVEL!
)

if /I "%MODE%"=="console" (
    if not exist build mkdir build
    odin build src -out:build\novella.exe -debug -o:none -subsystem:console -resource:novella.rc -define:NOVELLA_VERSION=%NOVELLA_VERSION%
    exit /b !ERRORLEVEL!
)

if /I "%MODE%"=="test" (
    if not exist build mkdir build
    odin test src -out:build\novella_test.exe -define:NOVELLA_VERSION=%NOVELLA_VERSION%
    exit /b !ERRORLEVEL!
)

echo Usage: build.bat [release^|debug^|console^|test]
exit /b 1
