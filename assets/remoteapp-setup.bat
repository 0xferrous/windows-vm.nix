@echo off
fltmc >nul 2>&1 || (
  echo Requesting administrator privileges...
  powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
  exit /b
)

echo Enabling Windows RemoteApp support...
reg add "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Terminal Server\TSAppAllowList" /v fDisabledAllowList /t REG_DWORD /d 1 /f
if errorlevel 1 goto fail
reg add "HKLM\SOFTWARE\Policies\Microsoft\Windows NT\Terminal Services" /v fAllowUnlistedRemotePrograms /t REG_DWORD /d 1 /f
if errorlevel 1 goto fail
reg add "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon" /v AutoAdminLogon /t REG_SZ /d 0 /f
if errorlevel 1 goto fail

echo RemoteApp support enabled.
pause
exit /b 0

:fail
echo Failed to enable RemoteApp support.
pause
exit /b 1
