@echo off
:: Windows 网络一键重置工具 - 启动器
:: 自动以管理员身份运行 PowerShell 脚本

title Windows 网络一键重置工具

echo ========================================
echo   Windows 网络一键重置工具
echo ========================================
echo.
echo   正在请求管理员权限...
echo.

cd /d "%~dp0"

:: 检查是否已经是管理员
net session >nul 2>&1
if %errorlevel% == 0 (
    :: 已经是管理员，直接运行
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0NetworkReset.ps1"
) else (
    :: 不是管理员，通过 PowerShell 自提升
    powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-Process PowerShell -Verb RunAs -ArgumentList '-NoProfile -ExecutionPolicy Bypass -File \"\"%~dp0NetworkReset.ps1\"\"'"
)

if %errorlevel% neq 0 (
    echo.
    echo ❌ 启动失败！请尝试以下方法：
    echo    1. 右键 NetworkReset.ps1 → "使用 PowerShell 运行"
    echo    2. 以管理员身份打开 PowerShell 并执行脚本
    echo.
    pause
)
