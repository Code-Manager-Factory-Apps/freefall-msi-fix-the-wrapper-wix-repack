[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string]$UpstreamDir,

    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string]$OutDir,

    [Parameter(Mandatory = $false)]
    [ValidateNotNullOrEmpty()]
    [string]$Version = "0.6.0"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Write-Utf8NoBom {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Content
    )
    $parent = Split-Path -Parent $Path
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
    }
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $Content, $utf8NoBom)
}

function Get-FileSha256Lower {
    param([Parameter(Mandatory = $true)][string]$Path)
    return (Get-FileHash -Algorithm SHA256 -LiteralPath $Path).Hash.ToLowerInvariant()
}

function Find-SignTool {
    $cmd = Get-Command "signtool.exe" -ErrorAction SilentlyContinue
    if ($cmd) {
        return $cmd.Source
    }
    $kitsRoot = Join-Path ${env:ProgramFiles(x86)} "Windows Kits\10\bin"
    if (Test-Path -LiteralPath $kitsRoot) {
        $found = Get-ChildItem -Path $kitsRoot -Filter "signtool.exe" -File -Recurse -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -match '\\x64\\signtool\.exe$' } |
            Sort-Object FullName -Descending |
            Select-Object -First 1
        if ($found) {
            return $found.FullName
        }
    }
    throw "signtool.exe was not found on PATH or in Windows Kits 10."
}

function Invoke-SignToolWithTimestamp {
    param(
        [Parameter(Mandatory = $true)][string]$SignTool,
        [Parameter(Mandatory = $true)][string]$Thumbprint,
        [Parameter(Mandatory = $true)][string]$TargetPath,
        [Parameter(Mandatory = $true)][string]$Description
    )
    $tsaServers = @(
        "http://timestamp.digicert.com",
        "http://timestamp.sectigo.com",
        "http://tsa.starfieldtech.com"
    )
    $lastError = $null
    foreach ($tsa in $tsaServers) {
        Write-Host "Signing '$TargetPath' with TSA '$tsa'..."
        $output = & $SignTool sign /fd SHA256 /sha1 $Thumbprint /tr $tsa /td SHA256 /d $Description $TargetPath 2>&1
        $exitCode = $LASTEXITCODE
        if ($exitCode -eq 0) {
            Write-Host "Signed '$TargetPath' successfully."
            return $tsa
        }
        $lastError = "signtool failed (exit $exitCode) with TSA '$tsa': $($output -join "`n")"
        Write-Warning $lastError
    }
    throw "Failed to sign '$TargetPath' with all timestamp servers. Last error: $lastError"
}

function Ensure-Wix502 {
    $wixCmd = Get-Command "wix" -ErrorAction SilentlyContinue
    if ($wixCmd) {
        $verOut = (& $wixCmd.Source --version 2>&1) -join "`n"
        if ($LASTEXITCODE -eq 0 -and $verOut -match "5\.0\.2") {
            return $wixCmd.Source
        }
        Write-Host "Existing wix version ('$verOut') is not 5.0.2; installing wix 5.0.2..."
    } else {
        Write-Host "wix CLI not found; installing global dotnet tool wix 5.0.2..."
    }

    & dotnet tool install --global wix --version 5.0.2 2>&1 | Out-Host
    if ($LASTEXITCODE -ne 0) {
        & dotnet tool update --global wix --version 5.0.2 2>&1 | Out-Host
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to install WiX 5.0.2 via dotnet tool."
        }
    }

    $wixCmd = Get-Command "wix" -ErrorAction SilentlyContinue
    if (-not $wixCmd) {
        $dotnetTools = Join-Path $env:USERPROFILE ".dotnet\tools\wix.exe"
        if (Test-Path -LiteralPath $dotnetTools) {
            return $dotnetTools
        }
        throw "WiX 5.0.2 was installed but wix.exe could not be located."
    }
    return $wixCmd.Source
}

function Export-CertPem {
    param(
        [Parameter(Mandatory = $true)][System.Security.Cryptography.X509Certificates.X509Certificate2]$Cert,
        [Parameter(Mandatory = $true)][string]$PemPath
    )
    $b64 = [System.Convert]::ToBase64String($Cert.RawData, [System.Base64FormattingOptions]::InsertLineBreaks)
    $normalized = ($b64 -replace "`r`n", "`n").TrimEnd()
    $pemContent = "-----BEGIN CERTIFICATE-----`n$normalized`n-----END CERTIFICATE-----`n"
    Write-Utf8NoBom -Path $PemPath -Content $pemContent
}

if (-not (Test-Path -LiteralPath $UpstreamDir)) {
    throw "UpstreamDir does not exist: $UpstreamDir"
}
$UpstreamDirResolved = (Resolve-Path -LiteralPath $UpstreamDir).Path

# Idempotent OutDir creation
if (-not (Test-Path -LiteralPath $OutDir)) {
    New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
}
$OutDirResolved = (Resolve-Path -LiteralPath $OutDir).Path

# Locate upstream build-msi.ps1 without modifying it
$buildMsiCandidates = @(
    (Join-Path $UpstreamDirResolved "packaging\windows\build-msi.ps1"),
    (Join-Path $UpstreamDirResolved "build-msi.ps1")
)
$buildMsiPath = $buildMsiCandidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $buildMsiPath) {
    $foundBuild = Get-ChildItem -Path $UpstreamDirResolved -Filter "build-msi.ps1" -File -Recurse | Select-Object -First 1
    if ($foundBuild) {
        $buildMsiPath = $foundBuild.FullName
    }
}
if (-not $buildMsiPath) {
    throw "Could not locate upstream build-msi.ps1 inside '$UpstreamDirResolved'."
}

Write-Host "Running upstream build-msi.ps1 unmodified: $buildMsiPath"
Push-Location $UpstreamDirResolved
try {
    $cmdInfo = Get-Command $buildMsiPath
    $global:LASTEXITCODE = 0
    if ($cmdInfo.Parameters.ContainsKey("Version")) {
        & $buildMsiPath -Version $Version
    } else {
        & $buildMsiPath
    }
    if ($LASTEXITCODE -and $LASTEXITCODE -ne 0) {
        throw "Upstream build-msi.ps1 exited with code $LASTEXITCODE."
    }
} finally {
    Pop-Location
}

# Locate staged freefall-windows.exe
$exeCandidates = @(
    (Join-Path $UpstreamDirResolved "packaging\windows\stage\bin\freefall-windows.exe"),
    (Join-Path $UpstreamDirResolved "stage\bin\freefall-windows.exe")
)
$clientExePath = $exeCandidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $clientExePath) {
    $foundExe = Get-ChildItem -Path $UpstreamDirResolved -Filter "freefall-windows.exe" -File -Recurse |
        Where-Object { $_.FullName -match '[\\/]stage[\\/]bin[\\/]' } |
        Select-Object -First 1
    if ($foundExe) {
        $clientExePath = $foundExe.FullName
    }
}
if (-not $clientExePath) {
    throw "Could not locate staged bin/freefall-windows.exe under '$UpstreamDirResolved'."
}

$binDir = Split-Path -Parent $clientExePath
$stageDir = Split-Path -Parent $binDir

# Record pre-sign stage manifest
$presignFiles = @()
$stageItems = Get-ChildItem -Path $stageDir -File -Recurse | Sort-Object FullName
foreach ($item in $stageItems) {
    $rel = $item.FullName.Substring($stageDir.Length).TrimStart('\', '/').Replace('\', '/')
    $presignFiles += [ordered]@{
        path       = $rel
        size_bytes = [int64]$item.Length
        sha256     = (Get-FileSha256Lower -Path $item.FullName)
    }
}
$presignManifest = [ordered]@{
    generated_at_utc = (Get-Date).ToUniversalTime().ToString("o")
    stage_dir        = $stageDir
    file_count       = $presignFiles.Count
    files            = $presignFiles
}
$presignManifestPath = Join-Path $OutDirResolved "stage-manifest-presign.json"
Write-Utf8NoBom -Path $presignManifestPath -Content ($presignManifest | ConvertTo-Json -Depth 6)

$signTool = Find-SignTool

$wxsDir = Split-Path -Parent $buildMsiPath
$freefallWxs = Join-Path $wxsDir "Freefall.wxs"
if (-not (Test-Path -LiteralPath $freefallWxs)) {
    throw "Could not locate Freefall.wxs alongside upstream build-msi.ps1 at '$freefallWxs'."
}

$upstreamOutDir = Split-Path -Parent $stageDir
$licenseRtfPath = Join-Path $upstreamOutDir "license.rtf"
if (-not (Test-Path -LiteralPath $licenseRtfPath)) {
    $licenseRtfFallback = Join-Path $wxsDir "out\license.rtf"
    if (Test-Path -LiteralPath $licenseRtfFallback) {
        $licenseRtfPath = $licenseRtfFallback
    } else {
        throw "Could not locate license.rtf at '$licenseRtfPath' or '$licenseRtfFallback'."
    }
}

$upstreamWixExe = Join-Path $upstreamOutDir "tools\wix-5.0.2\wix.exe"
if (Test-Path -LiteralPath $upstreamWixExe) {
    $wixExe = $upstreamWixExe
} else {
    $wixExe = Ensure-Wix502
}
$wixVersionOut = ((& $wixExe --version 2>&1) -join " ").Trim()

$certSubject = "CN=Freefall v$Version Self-Signed"
$cert = $null
$certThumbprint = $null
$cngKeyName = $null
$cngUniqueName = $null
$cngProvider = $null
$cspContainerName = $null
$cspUniqueName = $null
$cspProviderName = $null
$privateKeyPurged = $false
$buildSucceeded = $false
$meta = $null
$outMsiPath = Join-Path $OutDirResolved "Freefall-windows-x64.msi"
$cerPath = Join-Path $OutDirResolved "Freefall-v$Version-SelfSigned.cer"
$pemPath = Join-Path $OutDirResolved "Freefall-v$Version-SelfSigned.pem"

try {
    Write-Host "Creating ephemeral self-signed code-signing certificate ($certSubject)..."
    $cert = New-SelfSignedCertificate `
        -Type CodeSigningCert `
        -Subject $certSubject `
        -FriendlyName "Freefall v$Version Self-Signed" `
        -CertStoreLocation "Cert:\CurrentUser\My" `
        -KeyExportPolicy NonExportable `
        -KeyAlgorithm RSA `
        -KeyLength 3072 `
        -HashAlgorithm SHA256 `
        -NotAfter (Get-Date).AddYears(2)

    $certThumbprint = $cert.Thumbprint

    # Capture underlying private key metadata so cleanup can explicitly delete and verify key removal
    $rsaKey = $null
    try {
        $rsaKey = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($cert)
        if ($rsaKey -is [System.Security.Cryptography.RSACng] -and $rsaKey.Key) {
            $cngKeyName = $rsaKey.Key.KeyName
            $cngUniqueName = $rsaKey.Key.UniqueName
            $cngProvider = $rsaKey.Key.Provider
        } elseif ($rsaKey -is [System.Security.Cryptography.RSACryptoServiceProvider] -and $rsaKey.CspKeyContainerInfo) {
            $cspContainerName = $rsaKey.CspKeyContainerInfo.KeyContainerName
            $cspUniqueName = $rsaKey.CspKeyContainerInfo.UniqueKeyContainerName
            $cspProviderName = $rsaKey.CspKeyContainerInfo.ProviderName
        }
    } finally {
        if ($rsaKey) {
            $rsaKey.Dispose()
        }
    }

    Export-Certificate -Cert $cert -FilePath $cerPath -Type CERT | Out-Null
    Export-CertPem -Cert $cert -PemPath $pemPath

    # Sign stage/bin/freefall-windows.exe before repacking MSI
    $exeTsa = Invoke-SignToolWithTimestamp `
        -SignTool $signTool `
        -Thumbprint $certThumbprint `
        -TargetPath $clientExePath `
        -Description "Freefall v$Version"

    # Repack MSI with WiX 5.0.2
    $uiExt = "WixToolset.UI.wixext/5.0.2"
    Write-Host "Repacking MSI with WiX 5.0.2 -> $outMsiPath"
    Push-Location -LiteralPath $upstreamOutDir
    try {
        & $wixExe extension add $uiExt 2>&1 | Out-Host
        if ($LASTEXITCODE -ne 0) {
            throw "WiX extension add '$uiExt' failed with exit code $LASTEXITCODE."
        }

        & $wixExe build $freefallWxs -arch x64 -ext $uiExt -d "Version=$Version" -d "StageDir=$stageDir" -d "LicenseRtf=$licenseRtfPath" -o $outMsiPath 2>&1 | Out-Host
        if ($LASTEXITCODE -ne 0) {
            throw "WiX build failed with exit code $LASTEXITCODE."
        }
    } finally {
        Pop-Location
    }
    if (-not (Test-Path -LiteralPath $outMsiPath)) {
        throw "WiX build completed but '$outMsiPath' was not created."
    }

    # Sign the repacked MSI
    $msiTsa = Invoke-SignToolWithTimestamp `
        -SignTool $signTool `
        -Thumbprint $certThumbprint `
        -TargetPath $outMsiPath `
        -Description "Freefall v$Version Installer"

    $meta = [ordered]@{
        built_at_utc       = (Get-Date).ToUniversalTime().ToString("o")
        version            = $Version
        upstream_dir       = $UpstreamDirResolved
        out_dir            = $OutDirResolved
        msi_path           = $outMsiPath
        msi_filename       = (Split-Path -Leaf $outMsiPath)
        msi_size_bytes     = [int64](Get-Item -LiteralPath $outMsiPath).Length
        msi_sha256         = (Get-FileSha256Lower -Path $outMsiPath)
        client_exe_path    = $clientExePath
        client_exe_sha256  = (Get-FileSha256Lower -Path $clientExePath)
        cert_thumbprint    = $certThumbprint
        cert_subject       = $certSubject
        cer_path           = $cerPath
        pem_path           = $pemPath
        wix_version        = $wixVersionOut
        timestamp_url_exe  = $exeTsa
        timestamp_url_msi  = $msiTsa
        private_key_purged = $false
    }
    $buildSucceeded = $true
} finally {
    if ($cert) {
        $cert.Dispose()
    }

    if ($certThumbprint) {
        $certStoreItem = "Cert:\CurrentUser\My\$certThumbprint"
        $deleteKeySucceeded = $false
        Write-Host "Purging ephemeral signing certificate and private key: $certThumbprint"

        if (Test-Path -LiteralPath $certStoreItem) {
            try {
                Remove-Item -LiteralPath $certStoreItem -DeleteKey -Force -ErrorAction Stop
                $deleteKeySucceeded = $true
            } catch {
                Write-Warning "Remove-Item -DeleteKey failed: $($_.Exception.Message); attempting explicit key and store deletion..."
                & certutil -delstore -user My $certThumbprint 2>&1 | Out-Null
            }
        }

        # Explicitly purge any residual CNG/CAPI private key material
        if ($cngKeyName -and $cngProvider) {
            if ([System.Security.Cryptography.CngKey]::Exists($cngKeyName, $cngProvider)) {
                try {
                    $residualKey = [System.Security.Cryptography.CngKey]::Open($cngKeyName, $cngProvider)
                    try {
                        $residualKey.Delete()
                    } finally {
                        $residualKey.Dispose()
                    }
                } catch {
                    & certutil -csp $cngProvider.Provider -delkey -user $cngKeyName 2>&1 | Out-Null
                }
            }
        } elseif ($cspContainerName -and $cspProviderName) {
            & certutil -csp $cspProviderName -delkey -user $cspContainerName 2>&1 | Out-Null
        }

        # Confirm certificate absence in store
        if (Test-Path -LiteralPath $certStoreItem) {
            throw "SECURITY FAILURE: Failed to purge ephemeral signing certificate '$certThumbprint' from Cert:\CurrentUser\My."
        }

        # Confirm private key deletion (never rely solely on certificate store absence)
        $keyDeletionConfirmed = $false
        if ($cngKeyName -and $cngProvider) {
            $cngExists = [System.Security.Cryptography.CngKey]::Exists($cngKeyName, $cngProvider)
            $cngFileExists = $false
            if ($cngUniqueName -and $env:APPDATA) {
                $cngKeyPath = Join-Path $env:APPDATA "Microsoft\Crypto\Keys\$cngUniqueName"
                $cngFileExists = Test-Path -LiteralPath $cngKeyPath
            }
            if ($cngExists -or $cngFileExists) {
                throw "SECURITY FAILURE: Ephemeral CNG private key '$cngKeyName' still exists after cleanup."
            }
            $keyDeletionConfirmed = $true
        } elseif ($cspContainerName -and $cspProviderName) {
            & certutil -user -key -csp $cspProviderName $cspContainerName 2>&1 | Out-Null
            $cspStillListed = ($LASTEXITCODE -eq 0)
            $cspFileExists = $false
            if ($cspUniqueName -and $env:APPDATA) {
                $rsaRoot = Join-Path $env:APPDATA "Microsoft\Crypto\RSA"
                if (Test-Path -LiteralPath $rsaRoot) {
                    $cspFileExists = [bool](Get-ChildItem -Path $rsaRoot -Filter $cspUniqueName -File -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1)
                }
            }
            if ($cspStillListed -or $cspFileExists) {
                throw "SECURITY FAILURE: Ephemeral CAPI private key container '$cspContainerName' still exists after cleanup."
            }
            $keyDeletionConfirmed = $true
        } elseif ($deleteKeySucceeded) {
            $keyDeletionConfirmed = $true
        }

        if (-not $keyDeletionConfirmed) {
            throw "SECURITY FAILURE: Unable to confirm deletion of ephemeral signing private key for certificate '$certThumbprint'."
        }
        $privateKeyPurged = $true
    }

    $leakedPrivateFiles = @(Get-ChildItem -Path $OutDirResolved -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Extension -in @(".pfx", ".p12", ".key", ".pvk") })
    if ($leakedPrivateFiles.Count -gt 0) {
        $names = ($leakedPrivateFiles | ForEach-Object { $_.Name }) -join ", "
        throw "SECURITY FAILURE: Private key material found in OutDir: $names"
    }
}

if ($buildSucceeded -and $meta) {
    if (-not $privateKeyPurged) {
        throw "SECURITY FAILURE: Refusing to record build metadata because private key purge was not confirmed."
    }
    $meta.private_key_purged = $true
    $metaPath = Join-Path $OutDirResolved "build-sign-meta.json"
    Write-Utf8NoBom -Path $metaPath -Content ($meta | ConvertTo-Json -Depth 6)
}

Write-Host "Build and sign completed cleanly. Private key purged: $privateKeyPurged"
