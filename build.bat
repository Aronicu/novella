@echo off
setlocal

set MODE=%~1
if "%MODE%"=="" set MODE=release

if /I "%MODE%"=="release" (
    odin build . -out:novella.exe -o:speed -subsystem:windows -resource:novella.rc
    exit /b %ERRORLEVEL%
)

if /I "%MODE%"=="debug" (
    odin build . -out:novella.exe -debug -o:none -subsystem:windows -resource:novella.rc
    exit /b %ERRORLEVEL%
)

if /I "%MODE%"=="console" (
    odin build . -out:novella.exe -debug -o:none -subsystem:console -resource:novella.rc
    exit /b %ERRORLEVEL%
)

if /I "%MODE%"=="test" (
    odin test . -out:novella_test.exe
    exit /b %ERRORLEVEL%
)

echo Usage: build.bat [release^|debug^|console^|test]
exit /b 1
