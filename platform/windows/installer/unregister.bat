@echo off
rem Unregisters the Tsuzuri text service registered by register.bat, as administrator. Applications that
rem still have Tsuzuri.dll loaded keep it until they exit; delete the files after signing out (or a restart).
setlocal EnableExtensions
set "HERE=%~dp0"

fltmc >nul 2>&1
if errorlevel 1 (
  echo Asking for administrator rights...
  powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
  exit /b
)

set "SYS64=%SystemRoot%\System32"
if exist "%SystemRoot%\Sysnative\regsvr32.exe" set "SYS64=%SystemRoot%\Sysnative"
set "SYS32=%SystemRoot%\SysWOW64"

for %%A in (x64 arm64) do if exist "%HERE%%%A\Tsuzuri.dll" call :unreg "%SYS64%\regsvr32.exe" "%HERE%%%A\Tsuzuri.dll"
if exist "%HERE%Tsuzuri.dll" call :unreg "%SYS64%\regsvr32.exe" "%HERE%Tsuzuri.dll"
if exist "%HERE%x86\Tsuzuri.dll" if exist "%SYS32%\regsvr32.exe" call :unreg "%SYS32%\regsvr32.exe" "%HERE%x86\Tsuzuri.dll"
echo Done.
pause
exit /b 0

:unreg
echo %~2
"%~1" /u /s "%~2"
if errorlevel 1 (echo   failed ^(regsvr32 exit code %errorlevel%^)) else (echo   unregistered)
exit /b 0
