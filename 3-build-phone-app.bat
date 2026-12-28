@echo off
setlocal
cd /d "%~dp0"
for /f %%i in ('powershell -NoProfile -Command "(Get-NetIPConfiguration | Where-Object IPv4DefaultGateway | Select-Object -First 1).IPv4Address.IPAddress"') do set IP=%%i
echo Building for http://%IP%:5000
cd mobile
call flutter pub get
if errorlevel 1 exit /b 1
call flutter build apk --dart-define=SERVER=http://%IP%:5000
if errorlevel 1 exit /b 1
echo APK: build\app\outputs\flutter-apk\app-release.apk
pause
