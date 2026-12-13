@echo off
setlocal EnableExtensions DisableDelayedExpansion
rem Read the actual child status even if the caller defined ERRORLEVEL.
set "ERRORLEVEL="
set "PSModuleAnalysisCachePath=NUL"
title OptiMiyoo
set "OPTIMIYOO_SCRIPT=%~dp0app\launch.ps1"
if not exist "%OPTIMIYOO_SCRIPT%" (
    echo ERROR: Extract the entire ZIP before running this launcher.
    pause
    exit /b 1
)
set "OPTIMIYOO_ROOT="
set "OPTIMIYOO_NO_ANIMATION="
:parse_arguments
if "%~1"=="" goto end_arguments
if /I "%~1"=="-NoAnimation" goto no_animation
if defined OPTIMIYOO_ROOT goto invalid_arguments
set "OPTIMIYOO_ROOT=%~1"
shift
goto parse_arguments
:no_animation
if defined OPTIMIYOO_NO_ANIMATION goto invalid_arguments
set "OPTIMIYOO_NO_ANIMATION=1"
shift
goto parse_arguments
:end_arguments
if not "%1"=="" goto invalid_arguments
:launch
rem Pass literal paths through the environment, not PowerShell source or native quoting.
rem Windows PowerShell can expand brackets in both the entry script and later imports.
rem Probe only the install directory. No wildcard match leaves literal lookup intact.
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -ExecutionPolicy Bypass -Command ^
    "$ErrorActionPreference='Stop';" ^
    "if($env:OPTIMIYOO_SCRIPT.Contains('[')){" ^
    "    $install=[IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName($env:OPTIMIYOO_SCRIPT));" ^
    "    try{$ambiguous=[bool](Resolve-Path -Path $install | Select-Object -First 1)}catch{$ambiguous=$true};" ^
    "    if($ambiguous){" ^
    "        Write-Host 'ERROR: Windows PowerShell cannot reliably select this install path. Extract the ZIP into a new empty folder with no square brackets in the full path.';" ^
    "        if($Host.Name -eq 'ConsoleHost' -and -not [Console]::IsInputRedirected -and -not [Console]::IsOutputRedirected){[void](Read-Host 'Press Enter to close')};" ^
    "        exit 1" ^
    "    }" ^
    "};" ^
    "$p=@{NoAnimation=[bool]$env:OPTIMIYOO_NO_ANIMATION}; if($env:OPTIMIYOO_ROOT){$p.Root=$env:OPTIMIYOO_ROOT};" ^
    "& $env:OPTIMIYOO_SCRIPT @p; exit $LASTEXITCODE"
set "OPTIMIYOO_RESULT=%ERRORLEVEL%"
endlocal & exit /b %OPTIMIYOO_RESULT%
:invalid_arguments
echo ERROR: Use one collection folder and/or -NoAnimation.
endlocal & exit /b 1
