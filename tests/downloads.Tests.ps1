# Download safety regression test. Nothing is fetched from the internet: the only
# server is one this test starts on 127.0.0.1 with a certificate nobody trusts.
# No downloaded tool is started. Runs under Windows PowerShell 5.1 and PowerShell 7.
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
. (Join-Path $repo 'SystemTester.ps1') -AutoRun

$script:Assertions = 0
function Assert-Test {
    param([bool]$Condition, [string]$Because)
    if (-not $Condition) { throw "FAIL: $Because" }
    $script:Assertions++
}

# --- Every download checks the server's certificate -------------------------------
# Case-sensitive: curl's -k is not -K.
$bypassPatterns = @(
    'Server(Custom)?Certificate(Custom)?ValidationCallback', 'DangerousAcceptAny', 'ICertificatePolicy', '::CertificatePolicy'
    '(?i)SkipCertificateCheck', '(?i)CertBypass', '(?i)TrustAll', '(?i)SetSecurityFlags'
    '--(proxy-)?insecure\b', '--ssl-no-revoke\b', '--no-check-certificate\b'
    '(?<![\w-])-k(?![\w-])', '(?i:curl).*\s-[A-Za-z]{0,3}k[A-Za-z]{0,3}(?![\w-])'
)
function Find-CertificateBypass {
    param([string[]]$Lines)
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        foreach ($p in $bypassPatterns) {
            if ($Lines[$i] -cmatch $p) { "line $($i + 1): $($Lines[$i].Trim())"; break }
        }
    }
}
foreach ($sample in @(
        '[Net.ServicePointManager]::ServerCertificateValidationCallback = { $true }'
        '$handler.ServerCertificateCustomValidationCallback = $x'
        '$p.SkipCertificateCheck = $true'
        '& curl.exe --silent --insecure $url'
        'curl.exe --ssl-no-revoke -o x %URL%'
        'curl -sLk -o x %URL%'
        "`$curlArgs += '-k'"
        '    -k "%URL%" ^'
    )) {
    Assert-Test (@(Find-CertificateBypass -Lines @($sample)).Count -eq 1) "The scan must recognize: $sample"
}
foreach ($sample in @('Get-Command curl.exe -ErrorAction SilentlyContinue', '& curl.exe --max-time 60 --retry 0 $url')) {
    Assert-Test (@(Find-CertificateBypass -Lines @($sample)).Count -eq 0) "The scan must accept: $sample"
}
$scripts = @(Get-ChildItem -LiteralPath $repo -Recurse -File |
        Where-Object { $_.Extension -in '.ps1', '.psm1', '.bat', '.cmd' -and $_.FullName -ne $PSCommandPath })
foreach ($name in 'SystemTester.ps1', 'SystemTester.bat', 'SystemTester-Offline.psm1') {
    Assert-Test ($name -in $scripts.Name) "The scan must include $name."
}
$found = @(foreach ($f in $scripts) {
        Find-CertificateBypass -Lines ([System.IO.File]::ReadAllLines($f.FullName)) | ForEach-Object { "$($f.Name) $_" }
    })
Assert-Test ($found.Count -eq 0) ("Certificate checks must stay on:`n" + ($found -join "`n"))

$fixtureParent = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Temp'
$root = Join-Path $fixtureParent ("systemtester-downloads-" + [guid]::NewGuid().ToString('N'))
[void][System.IO.Directory]::CreateDirectory($root)

# BITS is left out of this test; curl.exe (where present) and Invoke-WebRequest run for real.
function Start-BitsTransfer { throw 'BITS is not used in this test.' }
$script:Said = New-Object 'System.Collections.Generic.List[string]'
function Write-Host {
    param([Parameter(Position = 0)]$Object, $ForegroundColor, [switch]$NoNewline)
    $script:Said.Add("$Object")
}

$server = $null
try {
    # A TLS server with a self-signed certificate. It would answer 200 with 4 KB.
    $rsa = if ($PSVersionTable.PSEdition -eq 'Core') { [System.Security.Cryptography.RSA]::Create(2048) }
           else { New-Object System.Security.Cryptography.RSACng 2048 }
    $request = New-Object System.Security.Cryptography.X509Certificates.CertificateRequest('CN=127.0.0.1', $rsa,
        [System.Security.Cryptography.HashAlgorithmName]::SHA256, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
    $selfSigned = $request.CreateSelfSigned([DateTimeOffset]::UtcNow.AddDays(-1), [DateTimeOffset]::UtcNow.AddDays(1))
    $pfx = $selfSigned.Export([System.Security.Cryptography.X509Certificates.X509ContentType]::Pfx, 'fixture')
    $certificate = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2($pfx, 'fixture')
    $listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
    $listener.Start()
    $state = [hashtable]::Synchronized(@{ Stop = $false; Connections = 0 })
    $server = [powershell]::Create()
    [void]$server.AddScript({
            param($listener, $certificate, $state)
            while (-not $state.Stop) {
                if (-not $listener.Pending()) { Start-Sleep -Milliseconds 20; continue }
                $client = $listener.AcceptTcpClient()
                $state.Connections++
                try {
                    $client.ReceiveTimeout = 5000
                    $tls = New-Object System.Net.Security.SslStream($client.GetStream(), $false)
                    $tls.AuthenticateAsServer($certificate, $false, [System.Security.Authentication.SslProtocols]::Tls12, $false)
                    [void]$tls.Read((New-Object byte[] 4096), 0, 4096)
                    $answer = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 200 OK`r`nContent-Length: 4096`r`nConnection: close`r`n`r`n" + ('x' * 4096))
                    $tls.Write($answer, 0, $answer.Length)
                    $tls.Flush()
                } catch { Write-Verbose "$_" } finally { $client.Close() }
            }
        }).AddArgument($listener).AddArgument($certificate).AddArgument($state)
    $running = $server.BeginInvoke()

    $out = Join-Path $root 'tool.bin'
    $url = "https://127.0.0.1:$($listener.LocalEndpoint.Port)/tool.bin"
    $dl = Invoke-FileDownload -Url $url -OutFile $out -MinBytes 1KB -TimeoutSec 20
    Assert-Test ($state.Connections -gt 0) 'The test server must have been reached.'
    Assert-Test (-not $dl.Success) 'A download from a server with an untrusted certificate must fail.'
    Assert-Test (-not (Test-Path -LiteralPath $out)) 'A refused download must leave no file.'
    Assert-Test $dl.CertificateProblem 'The certificate must be named as the reason.'

    $script:Said.Clear()
    Write-DownloadHelp -Download $dl -Page 'https://vendor.example/tool'
    $text = $script:Said -join "`n"
    Assert-Test ($text -match 'certificate could not be verified') 'The message must name the certificate.'
    Assert-Test ($text -match 'inspects web traffic' -and $text -match 'by hand' -and $text -match 'https://vendor\.example/tool') 'The message must say what to do next.'

    # The GPU tool download reports failure and names the vendor page.
    function Invoke-FileDownload {
        param([string]$Url, [string]$OutFile, [long]$MinBytes, [int]$TimeoutSec)
        [pscustomobject]@{ Success = $false; Method = ''; Bytes = 0; Error = 'fixture'; CertificateProblem = $true }
    }
    foreach ($case in @(@('FurMark', 'geeks3d\.com/furmark'), @('MSIAfterburner', 'msi\.com/Landing/afterburner'))) {
        $script:Said.Clear()
        $result = Invoke-GPUToolDownload -Tool $case[0] -TargetDir $root
        Assert-Test ($result -is [bool] -and -not $result) "$($case[0]): a failed download returns false."
        Assert-Test (($script:Said -join "`n") -match $case[1]) "$($case[0]): the vendor page must be shown."
    }

    Microsoft.PowerShell.Utility\Write-Host "Download regression passed: $script:Assertions assertions" -ForegroundColor Green
} finally {
    if ($server) {
        $state.Stop = $true
        [void]$running.AsyncWaitHandle.WaitOne(10000)
        $listener.Stop()
        $server.Dispose()
    }
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
