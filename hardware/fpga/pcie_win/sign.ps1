# SPDX-License-Identifier: MIT
# Make (once) a self-signed test certificate in this user's store, build the catalog, and sign the driver package.
# The private key stays in the store (not exportable). -wdk: see build.ps1.
param([string]$wdk = $env:FC85_WDK)
if (-not $wdk -or -not (Test-Path "$wdk\bin")) { 'give -wdk or set FC85_WDK'; exit 1 }
$ErrorActionPreference = 'Stop'
$d = Split-Path -Parent $MyInvocation.MyCommand.Path
$w = $wdk
$sdk = "${env:ProgramFiles(x86)}\Windows Kits\10\bin\10.0.26100.0\x64"
$pkg = "$d\build\pkg"
if (Test-Path "$pkg\fc85pci_test.exe") { Move-Item "$pkg\fc85pci_test.exe" "$d\build\fc85pci_test.exe" -Force }
$c = Get-ChildItem Cert:\CurrentUser\My | Where-Object { $_.Subject -eq 'CN=fc85 test driver' } | Select-Object -First 1
if (-not $c) {
    $c = New-SelfSignedCertificate -Type CodeSigningCert -Subject 'CN=fc85 test driver' -CertStoreLocation Cert:\CurrentUser\My -KeyExportPolicy NonExportable -HashAlgorithm SHA256 -KeyLength 3072 -NotAfter (Get-Date).AddYears(2)
}
"certificate $($c.Thumbprint.Substring(0, 12))... until $($c.NotAfter.ToString('yyyy-MM-dd'))"
Export-Certificate -Cert $c -FilePath "$d\build\fc85_test.cer" | Out-Null
$ErrorActionPreference = 'Continue'
& "$sdk\signtool.exe" sign /q /fd SHA256 /s My /sha1 $c.Thumbprint "$pkg\fc85pci.sys"
"sign sys $LASTEXITCODE"
Remove-Item "$pkg\fc85pci.cat" -ErrorAction SilentlyContinue
& "$w\bin\10.0.26100.0\x86\Inf2Cat.exe" "/driver:$pkg" /os:10_X64 /uselocaltime | Select-Object -Last 4
"inf2cat $LASTEXITCODE"
& "$sdk\signtool.exe" sign /q /fd SHA256 /s My /sha1 $c.Thumbprint "$pkg\fc85pci.cat"
"sign cat $LASTEXITCODE"
Get-ChildItem $pkg | ForEach-Object { "$($_.Name) $($_.Length)" }
