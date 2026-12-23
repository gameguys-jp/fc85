# SPDX-License-Identifier: MIT
# Build fc85pci.sys, fc85pci_test.exe, fc85pci_view.exe, and fc85emu.dll (the FPGA behind the emulator's C interface) with the VS 2022 compiler and the WDK NuGet package. Nothing is signed or installed.
# -wdk: the folder "c" of the unpacked package Microsoft.Windows.WDK.x64 (or the environment variable FC85_WDK).
param([string]$wdk = $env:FC85_WDK)
if (-not $wdk -or -not (Test-Path "$wdk\Include")) { 'give -wdk or set FC85_WDK'; exit 1 }
$d = Split-Path -Parent $MyInvocation.MyCommand.Path
$w = $wdk
$sdk = "${env:ProgramFiles(x86)}\Windows Kits\10"
$v = '10.0.26100.0'
$vc = Get-ChildItem "$env:ProgramFiles\Microsoft Visual Studio\2022\*\VC\Tools\MSVC\*" | Sort-Object Name | Select-Object -Last 1 | ForEach-Object FullName
$bin = "$vc\bin\Hostx64\x64"
if (-not (Test-Path "$bin\cl.exe")) { 'Visual Studio 2022 C++ tools not found'; exit 1 }
$o = "$d\build"
New-Item -ItemType Directory -Force $o, "$o\pkg" | Out-Null
Set-Location $d
"compiler $($vc.Split('\')[-1])"
& "$bin\cl.exe" /nologo /c /W4 /WX /wd4324 /O2 /Zi /GS /guard:cf /kernel /Zp8 /Gz /D_AMD64_ /D_WIN64 /DNTDDI_VERSION=0x0A000006 /D_WIN32_WINNT=0x0A00 /DKMDF_VERSION_MAJOR=1 /DKMDF_VERSION_MINOR=31 /DPOOL_NX_OPTIN=1 `
    "/I$w\Include\$v\km" "/I$w\Include\$v\shared" "/I$sdk\Include\$v\shared" "/I$w\Include\wdf\kmdf\1.31" "/I$w\Include\$v\km\crt" "/I$vc\include" "/Fo$o\fc85pci.obj" "/Fd$o\fc85pci.pdb" fc85pci.c
if ($LASTEXITCODE) { 'driver compile failed'; exit 1 }
& "$bin\link.exe" /nologo /DRIVER /SUBSYSTEM:NATIVE,10.00 /ENTRY:FxDriverEntry /NODEFAULTLIB /DEBUG /OPT:REF /OPT:ICF /RELEASE /MERGE:_TEXT=.text /MERGE:_PAGE=PAGE /guard:cf /NXCOMPAT /DYNAMICBASE `
    "/LIBPATH:$w\Lib\$v\km\x64" "/LIBPATH:$w\Lib\wdf\kmdf\x64\1.31" "/OUT:$o\pkg\fc85pci.sys" "/PDB:$o\fc85pci_link.pdb" "$o\fc85pci.obj" ntoskrnl.lib hal.lib wmilib.lib wdmsec.lib BufferOverflowFastFailK.lib WdfDriverEntry.lib WdfLdr.lib
if ($LASTEXITCODE) { 'driver link failed'; exit 1 }
& "$bin\cl.exe" /nologo /W4 /WX /O2 /MT /DUNICODE "/I$sdk\Include\$v\um" "/I$sdk\Include\$v\shared" "/I$sdk\Include\$v\ucrt" "/I$vc\include" "/Fo$o\test.obj" "/Fe$o\pkg\fc85pci_test.exe" fc85pci_test.c /link "/LIBPATH:$sdk\Lib\$v\um\x64" "/LIBPATH:$sdk\Lib\$v\ucrt\x64" "/LIBPATH:$vc\lib\x64" cfgmgr32.lib
if ($LASTEXITCODE) { 'test program failed'; exit 1 }
& "$bin\cl.exe" /nologo /W4 /WX /O2 /MT /DUNICODE "/I$sdk\Include\$v\um" "/I$sdk\Include\$v\shared" "/I$sdk\Include\$v\ucrt" "/I$vc\include" "/Fo$o\\" "/Fe$o\pkg\fc85pci_view.exe" fc85pci_view.c fc85pci_unit.c /link "/LIBPATH:$sdk\Lib\$v\um\x64" "/LIBPATH:$sdk\Lib\$v\ucrt\x64" "/LIBPATH:$vc\lib\x64" cfgmgr32.lib user32.lib gdi32.lib winmm.lib
if ($LASTEXITCODE) { 'view program failed'; exit 1 }
$capi = Resolve-Path "$d\..\..\..\emulator\crates\capi\include"
& "$bin\cl.exe" /nologo /utf-8 /W4 /WX /O2 /MT /LD /DUNICODE "/I$capi" "/I$sdk\Include\$v\um" "/I$sdk\Include\$v\shared" "/I$sdk\Include\$v\ucrt" "/I$vc\include" "/Fo$o\\" "/Fe$o\pkg\fc85emu.dll" fc85hw.c fc85pci_unit.c /link /DEF:fc85hw.def "/IMPLIB:$o\fc85emu.lib" "/LIBPATH:$sdk\Lib\$v\um\x64" "/LIBPATH:$sdk\Lib\$v\ucrt\x64" "/LIBPATH:$vc\lib\x64" cfgmgr32.lib
if ($LASTEXITCODE) { 'the library failed'; exit 1 }
& "$bin\cl.exe" /nologo /utf-8 /W4 /WX /O2 /MT /DUNICODE "/I$capi" "/I$sdk\Include\$v\um" "/I$sdk\Include\$v\shared" "/I$sdk\Include\$v\ucrt" "/I$vc\include" "/Fo$o\\" "/Fe$o\fc85hw_test.exe" fc85hw.c fc85hw_test.c /link "/LIBPATH:$sdk\Lib\$v\um\x64" "/LIBPATH:$sdk\Lib\$v\ucrt\x64" "/LIBPATH:$vc\lib\x64" winmm.lib
if ($LASTEXITCODE) { 'the test of the library failed'; exit 1 }
Copy-Item fc85pci.inf "$o\pkg\" -Force
"--- infverif"
$iv = Get-ChildItem "$w\tools" -Recurse -Filter infverif.exe | Where-Object { $_.FullName -match 'x64' } | Select-Object -First 1
& $iv.FullName /v /w "$o\pkg\fc85pci.inf"
"infverif $LASTEXITCODE"
Get-ChildItem "$o\pkg" | ForEach-Object { "$($_.Name) $($_.Length)" }
