#Requires -Version 5.0
<#
.SYNOPSIS
    Windows 网络一键重置工具
.DESCRIPTION
    一键重置 hosts 文件、DNS 缓存、Winsock、TCP/IP 协议栈、代理设置、
    IP 地址、ARP 缓存、网络适配器，快速恢复网络到可用状态。
.NOTES
    必须以管理员身份运行，部分操作完成后需要重启计算机。
#>

# ============================================================
# 管理员权限检查与自提升
# ============================================================
function Test-Admin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

if (-not (Test-Admin)) {
    $arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    try {
        Start-Process PowerShell -Verb RunAs -ArgumentList $arguments -ErrorAction Stop
    }
    catch {
        [System.Windows.MessageBox]::Show(
            "需要管理员权限才能运行此工具。`n请右键此脚本，选择'以管理员身份运行'。",
            "权限不足",
            [System.Windows.MessageBoxButton]::OK,
            [System.Windows.MessageBoxImage]::Warning
        )
    }
    Exit
}

# ============================================================
# 主机信息（用于设置窗口标题等）
# ============================================================
$HostName = [System.Net.Dns]::GetHostName()
$CurrentUser = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name

# ============================================================
# Windows 默认 Hosts 文件内容
# ============================================================
$DefaultHostsContent = @"
# Copyright (c) 1993-2009 Microsoft Corp.
#
# This is a sample HOSTS file used by Microsoft TCP/IP for Windows.
#
# This file contains the mappings of IP addresses to host names. Each
# entry should be kept on an individual line. The IP address should
# be placed in the first column followed by the corresponding host name.
# The IP address and the host name should be separated by at least one
# space.
#
# Additionally, comments (such as these) may be inserted on individual
# lines or following the machine name denoted by a '#' symbol.
#
# For example:
#
#      102.54.94.97     rhino.acme.com          # source server
#       38.25.63.10     x.acme.com              # x client host

# localhost name resolution is handled within DNS itself.
#	127.0.0.1       localhost
#	::1             localhost
"@

# ============================================================
# 任务定义
# 每个任务包含: DisplayName, Description, Action(ScriptBlock), RequiresRestart
# ============================================================
$Tasks = @(
    @{
        Id               = "hosts"
        DisplayName      = "重置 Hosts 文件（恢复默认）"
        Description      = "将 hosts 文件恢复为 Windows 默认状态，备份原文件"
        RequiresRestart  = $false
        Action           = {
            $hostsPath = "$env:SystemRoot\System32\drivers\etc\hosts"
            $backupDir  = "$env:TEMP"
            $timestamp  = Get-Date -Format "yyyyMMdd_HHmmss"
            $backupName = "hosts_backup_$timestamp"
            $backupPath = Join-Path $backupDir $backupName

            # 备份当前 hosts
            if (Test-Path $hostsPath) {
                Copy-Item -Path $hostsPath -Destination $backupPath -Force
                Log-Info "已备份当前 hosts 文件到: $backupPath"
            }
            else {
                Log-Warning "hosts 文件不存在，将创建新文件"
            }

            # 移除只读属性
            if (Test-Path $hostsPath) {
                $attr = Get-ItemProperty -Path $hostsPath -Name Attributes -ErrorAction SilentlyContinue
                if ($attr.Attributes -band [System.IO.FileAttributes]::ReadOnly) {
                    Set-ItemProperty -Path $hostsPath -Name Attributes -Value ($attr.Attributes -bxor [System.IO.FileAttributes]::ReadOnly)
                    Log-Info "已移除 hosts 文件只读属性"
                }
            }

            # 写入默认内容
            try {
                $script:DefaultHostsContent | Out-File -FilePath $hostsPath -Encoding ASCII -Force
                Log-Success "Hosts 文件已恢复为默认状态"
            }
            catch {
                throw "写入 hosts 文件失败: $_"
            }
        }
    },
    @{
        Id               = "dns"
        DisplayName      = "清除 DNS 缓存"
        Description      = "刷新 DNS 解析器缓存（ipconfig /flushdns）"
        RequiresRestart  = $false
        Action           = {
            $result = Invoke-Cmd "ipconfig" "/flushdns"
            if ($result.ExitCode -ne 0) {
                # 尝试重启 DNS 客户端服务
                Log-Warning "flushdns 返回非零退出码，尝试重启 DNS 客户端服务..."
                Invoke-Cmd "net" "stop dnscache" | Out-Null
                Invoke-Cmd "net" "start dnscache" | Out-Null
                $result = Invoke-Cmd "ipconfig" "/flushdns"
            }
            if ($result.ExitCode -eq 0) {
                Log-Success "DNS 缓存已清除"
            }
            else {
                throw "清除 DNS 缓存失败 (退出码: $($result.ExitCode))"
            }
        }
    },
    @{
        Id               = "winsock"
        DisplayName      = "重置 Winsock 目录"
        Description      = "将 Windows Sockets 恢复到默认配置（netsh winsock reset）"
        RequiresRestart  = $true
        Action           = {
            $result = Invoke-Cmd "netsh" "winsock reset"
            if ($result.ExitCode -eq 0 -and $result.Output -match "成功") {
                Log-Success "Winsock 目录已重置（需要重启生效）"
            }
            elseif ($result.Output -match "成功") {
                Log-Success "Winsock 目录已重置（需要重启生效）"
            }
            else {
                throw "Winsock 重置失败`n输出: $($result.Output)"
            }
        }
    },
    @{
        Id               = "tcpip"
        DisplayName      = "重置 TCP/IP 协议栈"
        Description      = "重置 IPv4/IPv6 协议栈到默认状态（netsh int ip reset）"
        RequiresRestart  = $true
        Action           = {
            $errors = @()
            # 重置 TCP/IP
            $r1 = Invoke-Cmd "netsh" "int ip reset"
            if ($r1.ExitCode -ne 0 -and $r1.Output -notmatch "成功|重启") { $errors += "IPv4: $($r1.Output)" }

            # 重置 IPv4
            $r2 = Invoke-Cmd "netsh" "int ipv4 reset"
            if ($r2.ExitCode -ne 0 -and $r2.Output -notmatch "成功|重启") { $errors += "IPv4: $($r2.Output)" }

            # 重置 IPv6
            $r3 = Invoke-Cmd "netsh" "int ipv6 reset"
            if ($r3.ExitCode -ne 0 -and $r3.Output -notmatch "成功|重启") { $errors += "IPv6: $($r3.Output)" }

            if ($errors.Count -eq 0) {
                Log-Success "TCP/IP 协议栈已重置（需要重启生效）"
            }
            else {
                throw "TCP/IP 重置部分失败:`n$($errors -join "`n")"
            }
        }
    },
    @{
        Id               = "proxy"
        DisplayName      = "清除 WinHTTP 代理设置"
        Description      = "清除系统级 HTTP 代理配置（netsh winhttp reset proxy）"
        RequiresRestart  = $false
        Action           = {
            $result = Invoke-Cmd "netsh" "winhttp reset proxy"
            if ($result.ExitCode -eq 0 -or $result.Output -match "成功|直接") {
                Log-Success "WinHTTP 代理已重置为直接连接"
            }
            else {
                throw "代理重置失败`n输出: $($result.Output)"
            }
        }
    },
    @{
        Id               = "ip"
        DisplayName      = "释放并更新 IP 地址"
        Description      = "释放 DHCP 租约并重新获取 IP 地址"
        RequiresRestart  = $false
        Action           = {
            Log-Info "正在释放 IP 地址 (ipconfig /release)..."
            $r1 = Invoke-Cmd "ipconfig" "/release"
            # release 即使失败也继续，可能有些适配器没有 DHCP
            Log-Info "IP 地址已释放"

            Start-Sleep -Seconds 2

            Log-Info "正在更新 IP 地址 (ipconfig /renew)..."
            $r2 = Invoke-Cmd "ipconfig" "/renew"

            if ($r2.ExitCode -eq 0) {
                Log-Success "IP 地址已更新"
            }
            else {
                Log-Warning "IP 更新可能未完全成功（部分适配器可能无 DHCP）"
                Log-Success "IP 释放与更新操作已完成"
            }
        }
    },
    @{
        Id               = "arp"
        DisplayName      = "清除 ARP 缓存"
        Description      = "清除 ARP 地址解析表（arp -d *）"
        RequiresRestart  = $false
        Action           = {
            $result = Invoke-Cmd "arp" "-d *"
            # arp -d 对某些条目失败是正常的
            if ($result.ExitCode -eq 0) {
                Log-Success "ARP 缓存已清除"
            }
            else {
                Log-Warning "部分 ARP 条目未能清除（这是正常的）"
                Log-Success "ARP 缓存清除操作已完成"
            }
        }
    },
    @{
        Id               = "adapter"
        DisplayName      = "重启网络适配器"
        Description      = "禁用并重新启用所有物理网络适配器（跳过虚拟适配器）"
        RequiresRestart  = $false
        Action           = {
            # 获取所有非虚拟物理网络适配器
            $skipPatterns = @(
                "*vEthernet*", "*Hyper-V*", "VMnet*", "VirtualBox*",
                "*Loopback*", "*Bluetooth*", "*WSL*", "*Wintun*",
                "*TAP*", "*Tunnel*", "*PANGP*", "*ISATAP*"
            )

            try {
                $adapters = Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object {
                    $adapter = $_
                    $skip = $false
                    foreach ($pattern in $skipPatterns) {
                        if ($adapter.Name -like $pattern) {
                            Log-Info "跳过虚拟适配器: $($adapter.Name)"
                            $skip = $true
                            break
                        }
                    }
                    return (-not $skip)
                }

                if (-not $adapters) {
                    Log-Warning "未找到可用于重启的物理网络适配器，尝试所有适配器..."
                    $adapters = Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object {
                        $adapter = $_
                        $skip = $false
                        foreach ($pattern in $skipPatterns) {
                            if ($adapter.Name -like $pattern) { $skip = $true; break }
                        }
                        return (-not $skip)
                    }
                }

                if (-not $adapters) {
                    Log-Warning "未找到任何网络适配器"
                    return
                }

                $count = ($adapters | Measure-Object).Count
                Log-Info "找到 $count 个网络适配器，开始重启..."

                foreach ($adapter in $adapters) {
                    $name = $adapter.Name
                    Log-Info "  正在重启: $name"
                    try {
                        Restart-NetAdapter -Name $name -Confirm:$false -ErrorAction Stop
                        Log-Info "  ✓ $name 已重启"
                    }
                    catch {
                        # 回退方案：手动禁用/启用
                        Log-Warning "  Restart-NetAdapter 失败，尝试 Disable/Enable: $name"
                        try {
                            Disable-NetAdapter -Name $name -Confirm:$false -ErrorAction Stop
                            Start-Sleep -Seconds 1
                            Enable-NetAdapter -Name $name -Confirm:$false -ErrorAction Stop
                            Log-Info "  ✓ $name 已重启（Disable/Enable 方式）"
                        }
                        catch {
                            Log-Error "  无法重启适配器 $name : $_"
                        }
                    }
                    Start-Sleep -Milliseconds 500
                }

                Log-Success "网络适配器重启完成"
            }
            catch {
                throw "适配器操作失败: $_"
            }
        }
    },
    @{
        Id               = "firewall"
        DisplayName      = "重置 Windows 防火墙（可选）"
        Description      = "将 Windows 防火墙恢复到默认设置（netsh advfirewall reset）"
        RequiresRestart  = $false
        Action           = {
            $result = Invoke-Cmd "netsh" "advfirewall reset"
            if ($result.ExitCode -eq 0 -or $result.Output -match "确定|成功") {
                Log-Success "Windows 防火墙已重置为默认设置"
            }
            else {
                throw "防火墙重置失败`n输出: $($result.Output)"
            }
        }
    }
)

# ============================================================
# 辅助函数
# ============================================================
function Invoke-Cmd {
    param([string]$FileName, [string]$Arguments)

    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = New-Object System.Diagnostics.ProcessStartInfo
    $proc.StartInfo.FileName = $FileName
    $proc.StartInfo.Arguments = $Arguments
    $proc.StartInfo.UseShellExecute = $false
    $proc.StartInfo.RedirectStandardOutput = $true
    $proc.StartInfo.RedirectStandardError = $true
    $proc.StartInfo.CreateNoWindow = $true
    $proc.StartInfo.StandardOutputEncoding = [System.Text.Encoding]::GetEncoding(936)
    $proc.StartInfo.StandardErrorEncoding  = [System.Text.Encoding]::GetEncoding(936)

    try {
        $proc.Start() | Out-Null
        $stdout = $proc.StandardOutput.ReadToEnd()
        $stderr = $proc.StandardError.ReadToEnd()
        $proc.WaitForExit(30000) | Out-Null

        $output = if ($stdout) { $stdout.Trim() } else { $stderr.Trim() }
        if (-not $output) { $output = "(无输出)" }

        return @{
            ExitCode = $proc.ExitCode
            Output   = $output
            StdOut   = $stdout.Trim()
            StdErr   = $stderr.Trim()
        }
    }
    catch {
        return @{
            ExitCode = -1
            Output   = $_.Exception.Message
            StdOut   = ""
            StdErr   = $_.Exception.Message
        }
    }
    finally {
        if ($proc -and -not $proc.HasExited) { $proc.Kill() }
        $proc.Dispose()
    }
}

# 日志函数（通过 syncHash 从后台线程写入 UI）
function Log-Info    { param($Msg) $syncHash.LogEntries.Add(@{Level="INFO"; Message=$Msg; Time=Get-Date}) }
function Log-Success { param($Msg) $syncHash.LogEntries.Add(@{Level="SUCCESS"; Message=$Msg; Time=Get-Date}) }
function Log-Warning { param($Msg) $syncHash.LogEntries.Add(@{Level="WARNING"; Message=$Msg; Time=Get-Date}) }
function Log-Error   { param($Msg) $syncHash.LogEntries.Add(@{Level="ERROR"; Message=$Msg; Time=Get-Date}) }

# ============================================================
# WPF XAML 界面定义
# ============================================================
[xml]$XAML = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Windows 网络一键重置工具"
        Width="620" Height="640"
        WindowStartupLocation="CenterScreen"
        ResizeMode="CanMinimize"
        Background="#F5F5F5">
    <Window.Resources>
        <Style x:Key="TitleStyle" TargetType="TextBlock">
            <Setter Property="FontSize" Value="16"/>
            <Setter Property="FontWeight" Value="Bold"/>
            <Setter Property="Foreground" Value="#1A73E8"/>
            <Setter Property="Margin" Value="15,12,0,5"/>
        </Style>
        <Style x:Key="SubtitleStyle" TargetType="TextBlock">
            <Setter Property="FontSize" Value="12"/>
            <Setter Property="Foreground" Value="#666666"/>
            <Setter Property="Margin" Value="15,0,0,10"/>
        </Style>
        <Style x:Key="GroupStyle" TargetType="TextBlock">
            <Setter Property="FontSize" Value="13"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="Foreground" Value="#333333"/>
            <Setter Property="Margin" Value="12,10,0,4"/>
        </Style>
        <Style x:Key="CheckBoxStyle" TargetType="CheckBox">
            <Setter Property="FontSize" Value="12"/>
            <Setter Property="Margin" Value="25,3,10,3"/>
            <Setter Property="Foreground" Value="#333333"/>
        </Style>
        <Style x:Key="PrimaryButtonStyle" TargetType="Button">
            <Setter Property="Width" Value="120"/>
            <Setter Property="Height" Value="36"/>
            <Setter Property="FontSize" Value="13"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="Background" Value="#1A73E8"/>
            <Setter Property="Foreground" Value="White"/>
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Margin" Value="5,0"/>
        </Style>
        <Style x:Key="SecondaryButtonStyle" TargetType="Button">
            <Setter Property="Width" Value="80"/>
            <Setter Property="Height" Value="30"/>
            <Setter Property="FontSize" Value="12"/>
            <Setter Property="Background" Value="#E0E0E0"/>
            <Setter Property="Foreground" Value="#333333"/>
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Margin" Value="5,0"/>
        </Style>
    </Window.Resources>

    <Grid>
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <!-- 标题 -->
        <StackPanel Grid.Row="0" Orientation="Horizontal" Margin="0,5,0,0">
            <TextBlock Text="🔧" FontSize="20" Margin="15,10,5,0" VerticalAlignment="Center"/>
            <StackPanel>
                <TextBlock Style="{StaticResource TitleStyle}" Text="Windows 网络一键重置工具"/>
                <TextBlock Style="{StaticResource SubtitleStyle}">
                    选择需要修复的项目，点击"一键修复"自动恢复网络
                </TextBlock>
            </StackPanel>
        </StackPanel>

        <!-- 分隔线 -->
        <Rectangle Grid.Row="1" Height="1" Fill="#E0E0E0" Margin="15,5,15,5"/>

        <!-- 操作列表（可滚动） -->
        <ScrollViewer Grid.Row="2" VerticalScrollBarVisibility="Auto" Margin="5,0">
            <StackPanel x:Name="TaskPanel">
                <!-- 基础修复 -->
                <TextBlock Style="{StaticResource GroupStyle}" Text="📋 基础网络修复"/>
                <CheckBox x:Name="ChkHosts"     Style="{StaticResource CheckBoxStyle}" IsChecked="True"/>
                <CheckBox x:Name="ChkDNS"       Style="{StaticResource CheckBoxStyle}" IsChecked="True"/>
                <CheckBox x:Name="ChkWinsock"   Style="{StaticResource CheckBoxStyle}" IsChecked="True"/>
                <CheckBox x:Name="ChkTCPIP"     Style="{StaticResource CheckBoxStyle}" IsChecked="True"/>

                <!-- 高级修复 -->
                <TextBlock Style="{StaticResource GroupStyle}" Text="⚙️ 高级网络修复"/>
                <CheckBox x:Name="ChkProxy"     Style="{StaticResource CheckBoxStyle}" IsChecked="True"/>
                <CheckBox x:Name="ChkIP"        Style="{StaticResource CheckBoxStyle}" IsChecked="True"/>
                <CheckBox x:Name="ChkARP"       Style="{StaticResource CheckBoxStyle}" IsChecked="True"/>
                <CheckBox x:Name="ChkAdapter"   Style="{StaticResource CheckBoxStyle}" IsChecked="True"/>

                <!-- 危险操作 -->
                <TextBlock Style="{StaticResource GroupStyle}" Text="⚠️ 高级操作（谨慎选择）"/>
                <CheckBox x:Name="ChkFirewall"  Style="{StaticResource CheckBoxStyle}" IsChecked="False"/>
            </StackPanel>
        </ScrollViewer>

        <!-- 按钮行 -->
        <StackPanel Grid.Row="3" Orientation="Horizontal" HorizontalAlignment="Center" Margin="10,10,10,5">
            <Button x:Name="BtnSelectAll"   Style="{StaticResource SecondaryButtonStyle}" Content="全选"/>
            <Button x:Name="BtnDeselectAll" Style="{StaticResource SecondaryButtonStyle}" Content="取消全选"/>
            <Button x:Name="BtnExecute"     Style="{StaticResource PrimaryButtonStyle}"   Content="▶ 一键修复"/>
        </StackPanel>

        <!-- 进度条 -->
        <StackPanel Grid.Row="4" Margin="15,5,15,0">
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <ProgressBar x:Name="ProgressBar" Height="20" Minimum="0" Maximum="100" Value="0"
                             Foreground="#34A853" Background="#E8E8E8"
                             BorderThickness="0"/>
                <TextBlock x:Name="ProgressText" Grid.Column="1" Text="0%"
                           FontSize="12" Foreground="#666" Margin="8,0,0,0" VerticalAlignment="Center"/>
            </Grid>
            <TextBlock x:Name="StatusText" Text="就绪，等待操作..."
                       FontSize="12" Foreground="#888" Margin="0,3,0,0"/>
        </StackPanel>

        <!-- 日志输出 -->
        <RichTextBox x:Name="LogBox" Grid.Row="5"
                     Height="150" Margin="15,8,15,5"
                     IsReadOnly="True"
                     Background="#1E1E1E"
                     Foreground="#D4D4D4"
                     FontFamily="Consolas"
                     FontSize="11"
                     BorderBrush="#CCCCCC"
                     BorderThickness="1"
                     VerticalScrollBarVisibility="Auto">
            <RichTextBox.Resources>
                <Style TargetType="{x:Type Paragraph}">
                    <Setter Property="Margin" Value="0"/>
                </Style>
            </RichTextBox.Resources>
        </RichTextBox>

        <!-- 底部状态 -->
        <Border Grid.Row="6" Background="#E8F0FE" Padding="8,5" Margin="0,0,0,0">
            <TextBlock x:Name="FooterText" FontSize="11" Foreground="#1A73E8" TextWrapping="Wrap">
                ⚠ 提示：执行完成后，如网络仍未恢复，建议重启计算机。Winsock/TCP/IP 重置后必须重启生效。
            </TextBlock>
        </Border>
    </Grid>
</Window>
"@

# ============================================================
# 加载 XAML 并创建窗口
# ============================================================
Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase

$reader = New-Object System.Xml.XmlNodeReader $XAML
$Window = [Windows.Markup.XamlReader]::Load($reader)

# 获取控件引用
$ChkHosts      = $Window.FindName("ChkHosts")
$ChkDNS        = $Window.FindName("ChkDNS")
$ChkWinsock    = $Window.FindName("ChkWinsock")
$ChkTCPIP      = $Window.FindName("ChkTCPIP")
$ChkProxy      = $Window.FindName("ChkProxy")
$ChkIP         = $Window.FindName("ChkIP")
$ChkARP        = $Window.FindName("ChkARP")
$ChkAdapter    = $Window.FindName("ChkAdapter")
$ChkFirewall   = $Window.FindName("ChkFirewall")
$BtnSelectAll  = $Window.FindName("BtnSelectAll")
$BtnDeselectAll = $Window.FindName("BtnDeselectAll")
$BtnExecute    = $Window.FindName("BtnExecute")
$ProgressBar   = $Window.FindName("ProgressBar")
$ProgressText  = $Window.FindName("ProgressText")
$StatusText    = $Window.FindName("StatusText")
$LogBox        = $Window.FindName("LogBox")
$FooterText    = $Window.FindName("FooterText")

# 设置 CheckBox 的 Content（文本）
$ChkHosts.Content    = "1. 重置 Hosts 文件（恢复默认）"
$ChkDNS.Content      = "2. 清除 DNS 缓存"
$ChkWinsock.Content  = "3. 重置 Winsock 目录"
$ChkTCPIP.Content    = "4. 重置 TCP/IP 协议栈"
$ChkProxy.Content    = "5. 清除 WinHTTP 代理设置"
$ChkIP.Content       = "6. 释放并更新 IP 地址"
$ChkARP.Content      = "7. 清除 ARP 缓存"
$ChkAdapter.Content  = "8. 重启网络适配器"
$ChkFirewall.Content = "9. 重置 Windows 防火墙（可选，会清除自定义规则）"

# 控件 ID 映射到任务 ID
$CheckBoxTaskMap = @{
    $ChkHosts    = "hosts"
    $ChkDNS      = "dns"
    $ChkWinsock  = "winsock"
    $ChkTCPIP    = "tcpip"
    $ChkProxy    = "proxy"
    $ChkIP       = "ip"
    $ChkARP      = "arp"
    $ChkAdapter  = "adapter"
    $ChkFirewall = "firewall"
}

# ============================================================
# 同步哈希表（跨线程通信）
# ============================================================
$syncHash = [hashtable]::Synchronized(@{
    Window       = $Window
    LogBox       = $LogBox
    ProgressBar  = $ProgressBar
    ProgressText = $ProgressText
    StatusText   = $StatusText
    BtnExecute   = $BtnExecute
    FooterText   = $FooterText
    LogEntries   = [System.Collections.ArrayList]::Synchronized([System.Collections.ArrayList]::new())
    IsRunning    = $false
    StopRequested = $false
})

# ============================================================
# 日志写入 UI（通过 Dispatcher 定时刷新）
# ============================================================
$LogColors = @{
    "INFO"    = "#82AAFF"    # 蓝色
    "SUCCESS" = "#C3E88D"    # 绿色
    "WARNING" = "#FFCB6B"    # 黄色
    "ERROR"   = "#F07178"    # 红色
}

function Write-LogToUI {
    param($Level, $Message, $Time)

    $color = $LogColors[$Level]
    if (-not $color) { $color = "#D4D4D4" }

    $timeStr = $Time.ToString("HH:mm:ss")
    $paragraph = New-Object Windows.Documents.Paragraph

    # 时间
    $timeRun = New-Object Windows.Documents.Run("[$timeStr] ")
    $timeRun.Foreground = "#808080"
    $paragraph.Inlines.Add($timeRun)

    # 级别标签
    $levelRun = New-Object Windows.Documents.Run("[$Level] ")
    $levelRun.Foreground = $color
    $levelRun.FontWeight = "Bold"
    $paragraph.Inlines.Add($levelRun)

    # 消息
    $msgRun = New-Object Windows.Documents.Run($Message)
    $msgRun.Foreground = "#D4D4D4"
    $paragraph.Inlines.Add($msgRun)

    $syncHash.LogBox.Document.Blocks.Add($paragraph)
    $syncHash.LogBox.ScrollToEnd()
}

# 定时器：每 100ms 检查是否有新日志条目需要写入 UI
$logTimer = New-Object Windows.Threading.DispatcherTimer
$logTimer.Interval = [TimeSpan]::FromMilliseconds(100)
$logTimer.Add_Tick({
    while ($syncHash.LogEntries.Count -gt 0) {
        $entry = $syncHash.LogEntries[0]
        $syncHash.LogEntries.RemoveAt(0)
        Write-LogToUI -Level $entry.Level -Message $entry.Message -Time $entry.Time
    }
})
$logTimer.Start()

# ============================================================
# 进度和状态更新
# ============================================================
function Update-Progress {
    param($Current, $Total, $StatusMessage)

    $syncHash.Window.Dispatcher.Invoke([Action]{
        $percent = if ($Total -gt 0) { [Math]::Round(($Current / $Total) * 100) } else { 0 }
        $syncHash.ProgressBar.Value = $percent
        $syncHash.ProgressText.Text = "$percent%"
        $syncHash.StatusText.Text = $StatusMessage
    }, "Normal")
}

# ============================================================
# 按钮事件处理
# ============================================================
# 全选
$BtnSelectAll.Add_Click({
    $ChkHosts.IsChecked    = $true
    $ChkDNS.IsChecked      = $true
    $ChkWinsock.IsChecked  = $true
    $ChkTCPIP.IsChecked    = $true
    $ChkProxy.IsChecked    = $true
    $ChkIP.IsChecked       = $true
    $ChkARP.IsChecked      = $true
    $ChkAdapter.IsChecked  = $true
    $ChkFirewall.IsChecked = $true
})

# 取消全选
$BtnDeselectAll.Add_Click({
    $ChkHosts.IsChecked    = $false
    $ChkDNS.IsChecked      = $false
    $ChkWinsock.IsChecked  = $false
    $ChkTCPIP.IsChecked    = $false
    $ChkProxy.IsChecked    = $false
    $ChkIP.IsChecked       = $false
    $ChkARP.IsChecked      = $false
    $ChkAdapter.IsChecked  = $false
    $ChkFirewall.IsChecked = $false
})

# ============================================================
# 核心执行引擎（后台 Runspace）
# ============================================================
$ExecuteScript = {
    param($syncHash, $Tasks, $CheckBoxTaskMap, $DefaultHostsContent)

    # 将 DefaultHostsContent 设置为脚本作用域变量，供任务 Action 闭包访问
    $script:DefaultHostsContent = $DefaultHostsContent

    # ---- 在后台 Runspace 中重定义辅助函数 ----
    function Invoke-Cmd {
        param([string]$FileName, [string]$Arguments)
        $proc = New-Object System.Diagnostics.Process
        $proc.StartInfo = New-Object System.Diagnostics.ProcessStartInfo
        $proc.StartInfo.FileName = $FileName
        $proc.StartInfo.Arguments = $Arguments
        $proc.StartInfo.UseShellExecute = $false
        $proc.StartInfo.RedirectStandardOutput = $true
        $proc.StartInfo.RedirectStandardError = $true
        $proc.StartInfo.CreateNoWindow = $true
        $proc.StartInfo.StandardOutputEncoding = [System.Text.Encoding]::GetEncoding(936)
        $proc.StartInfo.StandardErrorEncoding  = [System.Text.Encoding]::GetEncoding(936)

        try {
            $proc.Start() | Out-Null
            $stdout = $proc.StandardOutput.ReadToEnd()
            $stderr = $proc.StandardError.ReadToEnd()
            $proc.WaitForExit(30000) | Out-Null
            $output = if ($stdout) { $stdout.Trim() } else { $stderr.Trim() }
            if (-not $output) { $output = "(无输出)" }
            return @{ ExitCode = $proc.ExitCode; Output = $output; StdOut = $stdout.Trim(); StdErr = $stderr.Trim() }
        }
        catch {
            return @{ ExitCode = -1; Output = $_.Exception.Message; StdOut = ""; StdErr = $_.Exception.Message }
        }
        finally {
            if ($proc -and -not $proc.HasExited) { $proc.Kill() }
            $proc.Dispose()
        }
    }

    function Log-Info    { param($Msg) $syncHash.LogEntries.Add(@{Level="INFO"; Message=$Msg; Time=Get-Date}) }
    function Log-Success { param($Msg) $syncHash.LogEntries.Add(@{Level="SUCCESS"; Message=$Msg; Time=Get-Date}) }
    function Log-Warning { param($Msg) $syncHash.LogEntries.Add(@{Level="WARNING"; Message=$Msg; Time=Get-Date}) }
    function Log-Error   { param($Msg) $syncHash.LogEntries.Add(@{Level="ERROR"; Message=$Msg; Time=Get-Date}) }

    function Update-Progress {
        param($Current, $Total, $StatusMessage)
        $syncHash.Window.Dispatcher.Invoke([Action]{
            $percent = if ($Total -gt 0) { [Math]::Round(($Current / $Total) * 100) } else { 0 }
            $syncHash.ProgressBar.Value = $percent
            $syncHash.ProgressText.Text = "$percent%"
            $syncHash.StatusText.Text = $StatusMessage
        }, "Normal")
    }

    # ---- 确定要执行的任务 ----
    $selectedTasks = @()
    foreach ($kv in $CheckBoxTaskMap.GetEnumerator()) {
        $isChecked = $syncHash.Window.Dispatcher.Invoke([Func[bool]]{ return $kv.Key.IsChecked })
        if ($isChecked) {
            $task = $Tasks | Where-Object { $_.Id -eq $kv.Value } | Select-Object -First 1
            if ($task) { $selectedTasks += $task }
        }
    }

    if ($selectedTasks.Count -eq 0) {
        $syncHash.Window.Dispatcher.Invoke([Action]{
            [System.Windows.MessageBox]::Show("请至少选择一个修复项目。", "提示", [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Information)
            $syncHash.BtnExecute.IsEnabled = $true
        }, "Normal")
        $syncHash.IsRunning = $false
        return
    }

    $total = $selectedTasks.Count
    Log-Info "============================================"
    Log-Info "开始执行网络修复，共 $total 项任务"
    Log-Info "计算机: $env:COMPUTERNAME | 用户: $env:USERNAME"
    Log-Info "============================================"

    $completed = 0
    $failedCount = 0
    $successCount = 0
    $needsRestart = $false

    foreach ($task in $selectedTasks) {
        if ($syncHash.StopRequested) {
            Log-Warning "用户取消了操作"
            break
        }

        $currentIndex = $completed + 1
        Update-Progress -Current $completed -Total $total -StatusMessage "正在执行第 $currentIndex/$total 项: $($task.DisplayName)"

        Log-Info ""
        Log-Info ">>> [$currentIndex/$total] $($task.DisplayName)"
        Log-Info "    $($task.Description)"

        try {
            & $task.Action

            # 脚本内部作用域问题：$DefaultHostsContent 需传入
            # 我们通过任务的 Action 闭包来保留变量访问
            $successCount++
            if ($task.RequiresRestart) { $needsRestart = $true }
        }
        catch {
            $failedCount++
            Log-Error "    ✗ 失败: $_"
        }

        $completed++
        Update-Progress -Current $completed -Total $total -StatusMessage "已完成 $completed/$total 项"
    }

    # ---- 完成汇总 ----
    Update-Progress -Current $total -Total $total -StatusMessage "执行完毕"

    $summaryLines = @()
    $summaryLines += ""
    $summaryLines += "============================================"
    $summaryLines += "  网络修复完成"
    $summaryLines += "  成功: $successCount 项 | 失败: $failedCount 项 | 总计: $total 项"
    $summaryLines += "============================================"

    if ($needsRestart) {
        $summaryLines += ""
        $summaryLines += "  ⚠ 部分操作(Winsock/TCP-IP重置)需要重启计算机才能生效！"
    }

    $summaryText = $summaryLines -join "`n"
    Log-Info $summaryText

    $finalMessage = "修复完成！`n`n成功: $successCount 项`n失败: $failedCount 项`n总计: $total 项"
    if ($needsRestart) {
        $finalMessage += "`n`n⚠ 建议立即重启计算机以使所有更改生效。`n是否现在重启？"
    }
    else {
        $finalMessage += "`n`n网络已刷新，请测试网络连接是否恢复正常。"
    }

    $syncHash.Window.Dispatcher.Invoke([Action]{
        $syncHash.BtnExecute.IsEnabled = $true
        $syncHash.StatusText.Text = "执行完毕 - 成功: $successCount, 失败: $failedCount"

        if ($needsRestart) {
            $result = [System.Windows.MessageBox]::Show(
                $finalMessage,
                "网络修复完成",
                [System.Windows.MessageBoxButton]::YesNo,
                [System.Windows.MessageBoxImage]::Question
            )
            if ($result -eq [System.Windows.MessageBoxResult]::Yes) {
                Log-Info "用户选择立即重启..."
                Restart-Computer -Force
            }
            else {
                Log-Info "用户选择稍后重启"
            }
        }
        else {
            [System.Windows.MessageBox]::Show(
                $finalMessage,
                "网络修复完成",
                [System.Windows.MessageBoxButton]::OK,
                [System.Windows.MessageBoxImage]::Information
            )
        }
    }, "Normal")

    $syncHash.IsRunning = $false
}

# ============================================================
# "一键修复"按钮点击事件
# ============================================================
$BtnExecute.Add_Click({
    if ($syncHash.IsRunning) {
        # 如果正在运行，则请求停止
        $syncHash.StopRequested = $true
        $BtnExecute.IsEnabled = $false
        $StatusText.Text = "正在停止..."
        return
    }

    # 检查是否有选中项
    $anyChecked = $false
    foreach ($kv in $CheckBoxTaskMap.GetEnumerator()) {
        if ($kv.Key.IsChecked) { $anyChecked = $true; break }
    }
    if (-not $anyChecked) {
        [System.Windows.MessageBox]::Show("请至少选择一个修复项目。", "提示", [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Information)
        return
    }

    # 如果选中了防火墙重置，再次确认
    if ($ChkFirewall.IsChecked) {
        $confirm = [System.Windows.MessageBox]::Show(
            "你选择了重置 Windows 防火墙，这将清除所有自定义防火墙规则。`n`n确定要继续吗？",
            "危险操作确认",
            [System.Windows.MessageBoxButton]::YesNo,
            [System.Windows.MessageBoxImage]::Warning
        )
        if ($confirm -ne [System.Windows.MessageBoxResult]::Yes) {
            return
        }
    }

    # 禁用按钮，准备执行
    $syncHash.IsRunning = $true
    $syncHash.StopRequested = $false
    $BtnExecute.Content = "⏹ 停止"
    $BtnExecute.Background = "#DC3545"  # 红色表示停止
    $StatusText.Text = "正在准备执行..."

    # 清空日志
    $LogBox.Document.Blocks.Clear()
    $ProgressBar.Value = 0
    $ProgressText.Text = "0%"

    # 创建后台 Runspace 执行任务
    $runspace = [RunspaceFactory]::CreateRunspace()
    $runspace.ApartmentState = "STA"
    $runspace.ThreadOptions = "ReuseThread"
    $runspace.Open()

    $powershell = [System.Management.Automation.PowerShell]::Create()
    $powershell.Runspace = $runspace
    $powershell.AddScript($ExecuteScript).AddArgument($syncHash).AddArgument($Tasks).AddArgument($CheckBoxTaskMap).AddArgument($DefaultHostsContent)

    # 异步执行
    $asyncResult = $powershell.BeginInvoke()

    # 轮询完成状态（通过另一个 timer）
    $pollTimer = New-Object Windows.Threading.DispatcherTimer
    $pollTimer.Interval = [TimeSpan]::FromMilliseconds(500)
    $pollTimer.Add_Tick({
        if ($asyncResult.IsCompleted) {
            $pollTimer.Stop()
            $pollTimer = $null

            try {
                $powershell.EndInvoke($asyncResult) | Out-Null
            }
            catch {
                $syncHash.LogEntries.Add(@{Level="ERROR"; Message="执行引擎错误: $_"; Time=Get-Date})
            }
            finally {
                $powershell.Dispose()
                $runspace.Dispose()
            }

            # 恢复按钮状态
            $BtnExecute.Content = "▶ 一键修复"
            $BtnExecute.Background = "#1A73E8"
            $syncHash.IsRunning = $false
            $syncHash.StopRequested = $false
        }
    })
    $pollTimer.Start()
})

# ============================================================
# 窗口关闭事件
# ============================================================
$Window.Add_Closing({
    if ($syncHash.IsRunning) {
        $syncHash.StopRequested = $true
        Start-Sleep -Milliseconds 500
    }
    $logTimer.Stop()
})

# ============================================================
# 显示窗口
# ============================================================
# 设置初始信息
$FooterText.Text = "⚠ 提示：执行完成后，如网络仍未恢复，建议重启计算机。Winsock/TCP-IP 重置后必须重启生效。  |  计算机: $HostName  |  用户: $CurrentUser"

# 初始写入欢迎日志
Write-LogToUI -Level "INFO" -Message "Windows 网络一键重置工具已就绪" -Time (Get-Date)
Write-LogToUI -Level "INFO" -Message "请勾选需要执行的修复项目，然后点击'一键修复'" -Time (Get-Date)
Write-LogToUI -Level "INFO" -Message "计算机: $HostName | 用户: $CurrentUser" -Time (Get-Date)

$Window.ShowDialog() | Out-Null
