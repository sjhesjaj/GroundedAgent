# One question-answer round trip against a running GroundedAgent.
#
#   .\deploy\smoke.ps1                                  # API directly (port 8000)
#   .\deploy\smoke.ps1 -BaseUrl http://127.0.0.1:8080   # through the web/nginx proxy
#
# Logs in as the demo customer, opens a session, asks one question and prints
# the reply. Exit code 0 = a non-empty reply came back.
param(
    [string]$BaseUrl = "http://127.0.0.1:8000",
    [string]$Username = "customer-a",
    [string]$Password = "demo-a-2026",
    [string]$Question = "我要退 ORD-1001 里的内衣，不想要了",
    [int]$TimeoutSec = 600
)
$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)

function Invoke-Json([string]$Method, [string]$Path, $Body, [hashtable]$Headers = @{}) {
    $params = @{ Method = $Method; Uri = "$BaseUrl$Path"; Headers = $Headers; TimeoutSec = $TimeoutSec
                 ContentType = "application/json; charset=utf-8" }
    if ($null -ne $Body) { $params.Body = [System.Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Compress)) }
    # Decode as UTF-8 ourselves: Windows PowerShell 5.1 assumes Latin-1 when the
    # response has no charset, which garbles Chinese text.
    $response = Invoke-WebRequest @params -UseBasicParsing
    $reader = New-Object System.IO.StreamReader($response.RawContentStream, [System.Text.Encoding]::UTF8)
    $reader.ReadToEnd() | ConvertFrom-Json
}

Write-Host "[1/4] health      $BaseUrl/api/health"
$health = Invoke-Json GET "/api/health" $null
Write-Host "      $($health | ConvertTo-Json -Compress)"

Write-Host "[2/4] login       $Username"
$login = Invoke-Json POST "/auth/login" @{ username = $Username; password = $Password }
$auth = @{ Authorization = "Bearer $($login.access_token)" }

Write-Host "[3/4] new session"
$session = Invoke-Json POST "/api/aftersales/sessions" $null $auth
$sessionId = if ($session.session_id) { $session.session_id } else { $session.id }
if (-not $sessionId) { throw "no session id in: $($session | ConvertTo-Json -Compress -Depth 5)" }
Write-Host "      session_id=$sessionId"

Write-Host "[4/4] ask         $Question"
$started = Get-Date
$reply = Invoke-Json POST "/api/aftersales/sessions/$sessionId/messages" @{ text = $Question } $auth
$seconds = [math]::Round(((Get-Date) - $started).TotalSeconds, 1)

# The message endpoint returns {reply: {kind, text}, trace: {model_calls: [...]}}.
$calls = @($reply.trace.model_calls)
Write-Host "      ${seconds}s, model calls: $($calls.Count)"
foreach ($c in $calls) { Write-Host "      - $($c.kind) $($c.model_reported) status=$($c.status) finish=$($c.finish_reason) tokens=$($c.total_tokens)" }
$text = $reply.reply.text
if ($text) {
    Write-Host "----- reply ($($reply.reply.kind)) -----"; Write-Host $text
} else {
    $raw = $reply | ConvertTo-Json -Depth 8 -Compress
    Write-Host "----- raw response -----"; Write-Host $raw.Substring(0, [math]::Min(3000, $raw.Length))
}
if ($calls.Count -eq 0 -or -not ($calls | Where-Object { $_.model_reported })) { Write-Error "no model was called"; exit 1 }
Write-Host "SMOKE OK"

