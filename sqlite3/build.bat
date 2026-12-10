@echo off
setlocal enabledelayedexpansion

pushd "%~dp0" || exit /b 1

where cl >nul 2>nul
if errorlevel 1 (
    set "VSWHERE=%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe"
    if not exist "!VSWHERE!" (
        popd
        exit /b 1
    )
    set "VS_PATH="
    for /f "usebackq delims=" %%I in (`"!VSWHERE!" -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath`) do (
        set "VS_PATH=%%I"
    )
    if "!VS_PATH!"=="" (
        popd
        exit /b 1
    )
    if not exist "!VS_PATH!\VC\Auxiliary\Build\vcvars64.bat" (
        popd
        exit /b 1
    )
    call "!VS_PATH!\VC\Auxiliary\Build\vcvars64.bat" >nul
    if errorlevel 1 (
        popd
        exit /b 1
    )
)

if not exist "lib" mkdir "lib"

cl -nologo -MT -TC -O2 -DSQLITE_THREADSAFE=1 -DSQLITE_ENABLE_FTS5 -DSQLITE_ENABLE_RTREE -DSQLITE_ENABLE_MATH_FUNCTIONS -DSQLITE_ENABLE_STAT4 -c src\sqlite3.c -Fo:lib\sqlite3.obj
if errorlevel 1 (
    popd
    exit /b 1
)

lib -nologo lib\sqlite3.obj -out:lib\sqlite3.lib
if errorlevel 1 (
    popd
    exit /b 1
)

del /q lib\sqlite3.obj
popd
