@echo off
rem Registers the Tsuzuri text service (Tsuzuri.dll) with regsvr32, as administrator.
rem Layout (the installer's and `cmake --install`-free manual layout alike), next to this file:
rem   x64\Tsuzuri.dll    64-bit apps on x64 Windows
rem   arm64\Tsuzuri.dll  64-bit apps on ARM64 Windows (optional)
rem   x86\Tsuzuri.dll    32-bit apps (optional)
rem   model.tsz          the packed model (or in %ProgramFiles%\Tsuzuri)
rem A single Tsuzuri.dll next to this file is registered as the native one.
setlocal EnableExtensions
set "HERE=%~dp0"

fltmc >nul 2>&1
if errorlevel 1 (
  echo Asking for administrator rights...
  powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
  exit /b
)

rem 64-bit regsvr32 even when this runs in a 32-bit cmd
set "SYS64=%SystemRoot%\System32"
if exist "%SystemRoot%\Sysnative\regsvr32.exe" set "SYS64=%SystemRoot%\Sysnative"
set "SYS32=%SystemRoot%\SysWOW64"

set "NATIVE=x64"
if /i "%PROCESSOR_ARCHITECTURE%"=="ARM64" set "NATIVE=arm64"
if /i "%PROCESSOR_ARCHITEW6432%"=="ARM64" set "NATIVE=arm64"

set FAILED=0
set DONE=0
if exist "%HERE%%NATIVE%\Tsuzuri.dll" (
  call :reg "%SYS64%\regsvr32.exe" "%HERE%%NATIVE%\Tsuzuri.dll"
) else if exist "%HERE%Tsuzuri.dll" (
  call :reg "%SYS64%\regsvr32.exe" "%HERE%Tsuzuri.dll"
)
if exist "%HERE%x86\Tsuzuri.dll" if exist "%SYS32%\regsvr32.exe" call :reg "%SYS32%\regsvr32.exe" "%HERE%x86\Tsuzuri.dll"

if %DONE%==0 (
  echo No Tsuzuri.dll found next to this script ^(%NATIVE%\Tsuzuri.dll or Tsuzuri.dll^).
  set FAILED=1
)
if not exist "%HERE%model.tsz" if not exist "%ProgramFiles%\Tsuzuri\model.tsz" (
  echo Warning: model.tsz is neither next to this script nor in "%ProgramFiles%\Tsuzuri": typing will show the keys unconverted.
)
if %FAILED%==0 (
  echo Done. Add the keyboard in Settings ^> Time ^& language ^> Language ^& region ^> Chinese ^(Traditional, Taiwan^) ^> Language options ^> Keyboards.
)
pause
exit /b %FAILED%

:reg
echo %~2
"%~1" /s "%~2"
if errorlevel 1 (
  echo   failed ^(regsvr32 exit code %errorlevel%^)
  set FAILED=1
) else (
  echo   registered
  set /a DONE+=1
)
exit /b 0
