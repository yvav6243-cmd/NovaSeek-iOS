param(
    [Parameter(Mandatory=$true)]
    [string]$GitHubToken,

    [Parameter(Mandatory=$false)]
    [string]$Repository = "yvav6243-cmd/fdgfdg"
)

$ErrorActionPreference = "Stop"
$ProjectRoot = Split-Path -Parent $PSScriptRoot
$Headers = @{
    "Authorization" = "Bearer $GitHubToken"
    "Accept"        = "application/vnd.github+json"
    "User-Agent"    = "NovaSeek-IPA-Publisher"
}

Write-Host "==> 1. Проверка доступа к репозиторию $Repository..." -ForegroundColor Cyan

$BranchSha = $null
try {
    $RefResp = Invoke-RestMethod -Method Get -Uri "https://api.github.com/repos/$Repository/git/ref/heads/main" -Headers $Headers
    $BranchSha = $RefResp.object.sha
} catch {
    Write-Host "==> Инициализация пустого репозитория $Repository..." -ForegroundColor Yellow
    $ReadmeBase64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $ProjectRoot "README.md")))
    $InitBody = @{
        message = "Initialize NovaSeek v2.0"
        content = $ReadmeBase64
        branch  = "main"
    } | ConvertTo-Json
    $InitResp = Invoke-RestMethod -Method Put -Uri "https://api.github.com/repos/$Repository/contents/README.md" -Headers $Headers -Body $InitBody -ContentType "application/json"
    Start-Sleep -Seconds 2
    $RefResp = Invoke-RestMethod -Method Get -Uri "https://api.github.com/repos/$Repository/git/ref/heads/main" -Headers $Headers
    $BranchSha = $RefResp.object.sha
}

Write-Host "==> 2. Загрузка файлов NovaSeek v2.0 (13 модулей + Security + Workflow)..." -ForegroundColor Cyan
$TreeItems = @()
$Files = Get-ChildItem -Path $ProjectRoot -Recurse -File | Where-Object {
    $_.FullName -notmatch "\\\.git\\"
}

foreach ($File in $Files) {
    $RelPath = $File.FullName.Substring($ProjectRoot.Length + 1).Replace("\", "/")
    $B64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes($File.FullName))
    $BlobBody = @{ content = $B64; encoding = "base64" } | ConvertTo-Json -Compress
    $BlobResp = Invoke-RestMethod -Method Post -Uri "https://api.github.com/repos/$Repository/git/blobs" -Headers $Headers -Body $BlobBody -ContentType "application/json"
    $TreeItems += @{
        path = $RelPath
        mode = "100644"
        type = "blob"
        sha  = $BlobResp.sha
    }
    Write-Host "   + $RelPath"
}

$TreeBody = @{ tree = $TreeItems } | ConvertTo-Json -Depth 5 -Compress
$TreeResp = Invoke-RestMethod -Method Post -Uri "https://api.github.com/repos/$Repository/git/trees" -Headers $Headers -Body $TreeBody -ContentType "application/json"

$CommitBody = @{
    message = "NovaSeek v2.0: Maximum Security (AES-256-GCM, Keychain/SE, Face ID) & IPA Build"
    tree    = $TreeResp.sha
    parents = @($BranchSha)
} | ConvertTo-Json -Compress
$CommitResp = Invoke-RestMethod -Method Post -Uri "https://api.github.com/repos/$Repository/git/commits" -Headers $Headers -Body $CommitBody -ContentType "application/json"

$RefUpdateBody = @{ sha = $CommitResp.sha; force = $true } | ConvertTo-Json -Compress
Invoke-RestMethod -Method Patch -Uri "https://api.github.com/repos/$Repository/git/refs/heads/main" -Headers $Headers -Body $RefUpdateBody -ContentType "application/json" | Out-Null

Write-Host "`n==> ГОТОВО! Код отправлен в https://github.com/$Repository (commit $($CommitResp.sha.Substring(0,7)))" -ForegroundColor Green
Write-Host "==> Сборка NovaSeek-iPhone.ipa автоматически запущена в GitHub Actions:" -ForegroundColor Green
Write-Host "    https://github.com/$Repository/actions" -ForegroundColor Cyan
Write-Host "    Готовый IPA появится в Releases: https://github.com/$Repository/releases" -ForegroundColor Cyan
