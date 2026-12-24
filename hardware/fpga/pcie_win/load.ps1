# SPDX-License-Identifier: MIT
# Load the FPGA image into the board's SRAM and bring the PCI Express link up through a USB4 enclosure (LOG-140).
# Default: wait until the enclosure has been powered off and on again, then do it. -Now: do it at once.
# What linked: one load while the slot's reference clock runs, a second load after the clock has stopped (about 38 s after the last
# scan for devices), then one scan. A single load, with the clock or without it, mostly did not. Never loads over a live link.
#   -Image       the .fs file                -Programmer  the folder of Gowin's programmer_cli.exe
#   -Sha256      check the image first       -Pairs       how often to try (default 4; about 2 minutes each)
#   -Since       an enclosure that came after this time counts as new (default: now)      -Log  also write the lines to this file
# Exit: 0 linked, 3 the image is damaged or missing, 5 not linked. Run as administrator.
param([Parameter(Mandatory)][string]$Image, [Parameter(Mandatory)][string]$Programmer, [string]$Sha256, [int]$Pairs = 4,
      [datetime]$Since = (Get-Date), [switch]$Now, [string]$Log)
$ErrorActionPreference = 'SilentlyContinue'
$ProgressPreference = 'SilentlyContinue'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
Remove-Item Env:PYTHONIOENCODING, Env:PYTHONUTF8           # they break Gowin's tools
$box = '^USB4\\VID_174C&PID_2463'; $writer = '^USB\\VID_0403&PID_6010\\'; $board = 'VEN_22C2&DEV_1100'
$out = [IO.Path]::GetTempFileName(); $bad = [IO.Path]::GetTempFileName()
function Say($t) { $l = "$(Get-Date -Format 'HH:mm:ss') $t"; $l; if ($Log) { Add-Content $Log $l -Encoding UTF8 } }
function Present($rx) { @(Get-PnpDevice -PresentOnly | Where-Object { $_.Status -eq 'OK' -and $_.InstanceId -match $rx }) }
function Linked { @(Present $board).Count -gt 0 }
function Load {
    $p = Start-Process "$Programmer\programmer_cli.exe" -ArgumentList '--device', 'GW5AST-138C', '--operation_index', '2', '--cable-index', '1', '--fsFile', "`"$Image`"" -WorkingDirectory $Programmer -NoNewWindow -PassThru -RedirectStandardOutput $out -RedirectStandardError $bad
    $null = $p.Handle; $p.WaitForExit()                    # never stopped half way
    (Get-Content $out -Raw) -match 'Finished'
}
function Finish($code) { Remove-Item $out, $bad; exit $code }
if (-not (Test-Path $Image) -or -not (Test-Path "$Programmer\programmer_cli.exe")) { Say 'the image or the programmer is not there'; Finish 3 }
if ($Sha256 -and (Get-FileHash $Image).Hash -ne $Sha256) { Say 'the image is damaged'; Finish 3 }
while ($true) {
    if (-not $Now) {
        Say "waiting for the enclosure to come back (after $($Since.ToString('HH:mm:ss')))"
        while ($true) {
            $d = @(Present $box)[0]
            $b = if ($d) { (Get-PnpDeviceProperty -InstanceId $d.InstanceId -KeyName 'DEVPKEY_Device_LastArrivalDate').Data }
            if ($b -and $b -gt $Since) { break }
            Start-Sleep -Seconds 2
        }
        Say "enclosure came $($b.ToString('HH:mm:ss'))"
    }
    for ($t = 1; $t -le $Pairs; $t++) {
        while (-not @(Present $writer).Count) { Start-Sleep -Seconds 1 }
        Start-Sleep -Seconds 3                             # the cable may still be on its way in
        if (Linked) { Say 'the board is linked'; Finish 0 }
        pnputil /scan-devices | Out-Null                   # the clock runs
        $first = Load
        Start-Sleep -Seconds 3
        pnputil /scan-devices | Out-Null
        Start-Sleep -Seconds 50                            # the clock stops
        if (Linked) { Say "linked after the first load of pair $t"; Finish 0 }
        $second = Load
        Start-Sleep -Seconds 4
        pnputil /scan-devices | Out-Null
        for ($i = 0; $i -lt 12 -and -not (Linked); $i++) { Start-Sleep -Seconds 1 }
        $ok = Linked
        Say "pair $($t): loads $first $second, linked $ok"
        if ($ok) { Finish 0 }
        Start-Sleep -Seconds 40
    }
    if ($Now) { Finish 5 }
    $Since = Get-Date
}
