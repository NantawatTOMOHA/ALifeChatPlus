@echo off
title A-Life HD voice speed test
rem Testers: measures HD voices (Chatterbox) on YOUR graphics card. Needs HD voices installed (AI tab > NPC voices > Quality > HD).
rem Takes 2-4 minutes. Leave the game closed or paused. Result: Zomboid\Lua\alifeai_hd_bench.txt (send it to Joe).
set "HD=%LOCALAPPDATA%\ALifeNPCOverhaul\voice_hd"
if not exist "%HD%\venv\Scripts\python.exe" (
  echo HD voices are not installed yet. In game: AI tab ^> NPC voices ^> Quality ^> HD.
  pause
  exit /b 1
)
set "HF_HOME=%HD%\hf"
set HF_HUB_OFFLINE=1
echo Testing HD voices on your graphics card, 2-4 minutes...
"%HD%\venv\Scripts\python.exe" -I "%~dp0alifetalk_hd_check.py" bench "%HD%" "%~dp0voices\hd_refs" "%USERPROFILE%\Zomboid\Lua\alifeai_hd_bench.txt"
echo.
echo Saved: %USERPROFILE%\Zomboid\Lua\alifeai_hd_bench.txt
pause
