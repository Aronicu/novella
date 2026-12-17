@echo off
setlocal enabledelayedexpansion

set MODE=%~1
if "%MODE%"=="" set MODE=release

if /I "%MODE%"=="release" (
    if not exist build mkdir build
    odin build . -out:build\novella.exe -o:speed -subsystem:windows -resource:novella.rc
    exit /b !ERRORLEVEL!
)

if /I "%MODE%"=="debug" (
    if not exist build mkdir build
    odin build . -out:build\novella.exe -debug -o:none -subsystem:windows -resource:novella.rc
    exit /b !ERRORLEVEL!
)

if /I "%MODE%"=="console" (
    if not exist build mkdir build
    odin build . -out:build\novella.exe -debug -o:none -subsystem:console -resource:novella.rc
    exit /b !ERRORLEVEL!
)

if /I "%MODE%"=="test" (
    if not exist build mkdir build
    odin test . -out:build\novella_test.exe
    exit /b !ERRORLEVEL!
)

echo Usage: build.bat [release^|debug^|console^|test]
exit /b 1
