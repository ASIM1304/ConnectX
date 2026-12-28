@echo off
cd /d "%~dp0"
docker compose up -d
cd backend
call npm install
timeout /t 8
call npm start
pause
