# Guest-side follow-up for VM 103 (win11-hdmi).
# Run elevated once after hide-vm103-from-software.sh so Windows
# Hyper-V / VBS does not keep HypervisorPresent=True.
$ErrorActionPreference = 'Continue'
$log = 'C:\Users\Public\hide-vm103-guest.log'
function L($m) { ("{0} {1}" -f (Get-Date -Format o), $m) | Tee-Object $log -Append }

L 'begin'
bcdedit /set hypervisorlaunchtype off | Out-Null
bcdedit /set vsmlaunchtype off | Out-Null

$features = @(
  'Microsoft-Hyper-V-All',
  'Microsoft-Hyper-V',
  'Microsoft-Hyper-V-Tools-All',
  'Microsoft-Hyper-V-Management-PowerShell',
  'Microsoft-Hyper-V-Hypervisor',
  'Microsoft-Hyper-V-Services',
  'Microsoft-Hyper-V-Management-Clients',
  'VirtualMachinePlatform',
  'HypervisorPlatform',
  'Containers-DisposableClientVM',
  'Microsoft-Windows-Subsystem-Linux'
)
foreach ($f in $features) {
  L "disable $f"
  dism.exe /Online /Disable-Feature /FeatureName:$f /NoRestart | Out-Null
}

reg add 'HKLM\SYSTEM\CurrentControlSet\Control\DeviceGuard' /v EnableVirtualizationBasedSecurity /t REG_DWORD /d 0 /f | Out-Null
reg add 'HKLM\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity' /v Enabled /t REG_DWORD /d 0 /f | Out-Null

# Keep .188 on the Intel-OUI NIC after MAC spoof
netsh interface ip set address name='Ethernet 2' static 192.168.8.188 255.255.255.0 192.168.8.1 | Out-Null
netsh interface ip set dns name='Ethernet 2' static 192.168.8.1 | Out-Null

$cs = Get-CimInstance Win32_ComputerSystem
L ("Manufacturer=$($cs.Manufacturer) Model=$($cs.Model) HypervisorPresent=$($cs.HypervisorPresent)")
L 'DONE - reboot required for HypervisorPresent to clear'
