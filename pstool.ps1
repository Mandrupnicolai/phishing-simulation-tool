param(
  [Parameter(Position = 0)]
  [ValidateSet('init', 'new', 'build', 'serve', 'report')]
  [string]$Command,

  [string]$Name,
  [string]$Slug,
  [string]$Campaign,
  [string]$Recipients,
  [string]$From = 'training@example.test',
  [string]$BindHost,
  [int]$Port,
  [switch]$Detailed
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-Root {
  $PSScriptRoot
}

function Get-Paths {
  $root = Get-Root
  [pscustomobject]@{
    Root        = $root
    Config      = Join-Path $root 'config.json'
    DataDir     = Join-Path $root 'data'
    Campaigns   = Join-Path $root 'campaigns'
    OutDir      = Join-Path $root 'out'
    TokensJson  = Join-Path $root 'data\tokens.json'
    EventsJsonl = Join-Path $root 'data\events.jsonl'
  }
}

function Ensure-Dirs($paths) {
  foreach ($d in @($paths.DataDir, $paths.Campaigns, $paths.OutDir)) {
    if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d | Out-Null }
  }
}

function Read-Json($path, $default) {
  if (-not (Test-Path $path)) { return $default }
  Get-Content -Raw -Path $path -Encoding UTF8 | ConvertFrom-Json
}

function Write-Json($path, $obj) {
  $dir = Split-Path -Parent $path
  if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir | Out-Null }
  ($obj | ConvertTo-Json -Depth 20) + "`n" | Set-Content -Path $path -Encoding UTF8
}

function Append-Jsonl($path, $obj) {
  $dir = Split-Path -Parent $path
  if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir | Out-Null }
  ($obj | ConvertTo-Json -Compress -Depth 20) | Add-Content -Path $path -Encoding UTF8
}

function Now-Iso {
  (Get-Date).ToString('yyyy-MM-ddTHH:mm:ssK')
}

function Slugify([string]$s) {
  $x = $s.Trim().ToLowerInvariant()
  $x = [regex]::Replace($x, '[^a-z0-9]+', '-')
  $x = [regex]::Replace($x, '-+', '-').Trim('-')
  if ([string]::IsNullOrWhiteSpace($x)) { 'campaign' } else { $x }
}

function Simple-Render([string]$template, [hashtable]$values) {
  $out = $template
  foreach ($k in $values.Keys) {
    $out = $out.Replace("{{${k}}}", [string]$values[$k])
  }
  $out
}

$DEFAULT_SUBJECT = 'Action required: verify your account'
$DEFAULT_BODY_HTML = @"
<p>Hi {{name}},</p>
<p>We detected unusual activity on your account. Please verify your access to avoid interruption.</p>
<p><a href="{{track_url}}">Review activity</a></p>
<p style="color:#666;font-size:12px;margin-top:24px;">
  This is a local security awareness simulation. If you reached this unexpectedly, close this message.
</p>
"@

$DEFAULT_LANDING_HTML = @"
<!doctype html>
<html lang="en">
  <head>
    <meta charset="utf-8" />
    <meta name="viewport" content="width=device-width, initial-scale=1" />
    <title>Account Verification</title>
    <style>
      body { font-family: system-ui, -apple-system, Segoe UI, Roboto, Arial, sans-serif; margin: 40px; max-width: 720px; }
      .card { border: 1px solid #ddd; border-radius: 12px; padding: 20px; }
      label { display:block; margin-top: 12px; font-weight: 600; }
      input { width: 100%; padding: 10px; margin-top: 6px; border-radius: 8px; border: 1px solid #ccc; }
      button { margin-top: 16px; padding: 10px 14px; border: 0; border-radius: 10px; background: #0b5fff; color: white; font-weight: 700; cursor: pointer; }
      .note { margin-top: 18px; color: #666; font-size: 12px; }
      .banner { background: #fff7d6; border: 1px solid #f3d36a; padding: 10px 12px; border-radius: 10px; margin-bottom: 14px; }
    </style>
  </head>
  <body>
    <div class="card">
      <div class="banner"><strong>Simulation notice:</strong> This page is part of a local security awareness simulation.</div>
      <h1>Verify your account</h1>
      <p>To continue, confirm your email address.</p>
      <form method="post" action="/submit/{{token}}">
        <label>Email</label>
        <input name="email" type="email" value="{{email}}" required />
        <label>Full name</label>
        <input name="name" type="text" value="{{name}}" />
        <button type="submit">Confirm</button>
      </form>
      <div class="note">If this were real, you should check the sender, hover links, and report suspicious messages.</div>
    </div>
  </body>
</html>
"@

function Cmd-Init {
  $paths = Get-Paths
  Ensure-Dirs $paths
  if (-not (Test-Path $paths.Config)) {
    Write-Json $paths.Config ([pscustomobject]@{
      base_url = 'http://localhost:8080'
      host     = '127.0.0.1'
      port     = 8080
    })
  }
  "Initialized: $($paths.Root)"
}

function Cmd-New {
  if ([string]::IsNullOrWhiteSpace($Name)) { throw "Missing -Name" }
  $paths = Get-Paths
  Ensure-Dirs $paths
  $slug = if ($Slug) { $Slug } else { Slugify $Name }
  $dir = Join-Path $paths.Campaigns $slug
  if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir | Out-Null }

  Write-Json (Join-Path $dir 'meta.json') ([pscustomobject]@{
    name       = $Name
    slug       = $slug
    created_at = (Now-Iso)
  })

  $subjectPath = Join-Path $dir 'email_subject.txt'
  $bodyPath = Join-Path $dir 'email_body.html'
  $landingPath = Join-Path $dir 'landing.html'
  if (-not (Test-Path $subjectPath)) { ($DEFAULT_SUBJECT + "`n") | Set-Content -Path $subjectPath -Encoding UTF8 }
  if (-not (Test-Path $bodyPath)) { $DEFAULT_BODY_HTML | Set-Content -Path $bodyPath -Encoding UTF8 }
  if (-not (Test-Path $landingPath)) { $DEFAULT_LANDING_HTML | Set-Content -Path $landingPath -Encoding UTF8 }

  "Created/updated campaign: $slug"
}

function Load-Recipients([string]$path) {
  if (-not (Test-Path $path)) { throw "Recipients CSV not found: $path" }
  $rows = Import-Csv -Path $path
  $out = @()
  foreach ($r in $rows) {
    $email = ($r.email | ForEach-Object { "$_".Trim() })
    if ([string]::IsNullOrWhiteSpace($email)) { continue }
    $out += [pscustomobject]@{ email = $email; name = ("" + $r.name).Trim() }
  }
  $out
}

function New-EmoEmail([string]$to, [string]$from, [string]$subject, [string]$htmlBody) {
  $boundary = "boundary_$([guid]::NewGuid().ToString('N'))"
  @"
From: $from
To: $to
Subject: $subject
MIME-Version: 1.0
Content-Type: multipart/alternative; boundary="$boundary"

--$boundary
Content-Type: text/plain; charset="utf-8"
Content-Transfer-Encoding: 7bit

This message contains an HTML part.

--$boundary
Content-Type: text/html; charset="utf-8"
Content-Transfer-Encoding: 7bit

$htmlBody

--$boundary--
"@
}

function Cmd-Build {
  if ([string]::IsNullOrWhiteSpace($Campaign)) { throw "Missing -Campaign" }
  if ([string]::IsNullOrWhiteSpace($Recipients)) { throw "Missing -Recipients" }

  $paths = Get-Paths
  Ensure-Dirs $paths
  $config = Read-Json $paths.Config ([pscustomobject]@{ base_url = 'http://localhost:8080' })
  $baseUrl = ("" + $config.base_url).Trim().TrimEnd('/')

  $campaignDir = Join-Path $paths.Campaigns $Campaign
  if (-not (Test-Path $campaignDir)) { throw "Campaign not found: $Campaign" }
  $subject = (Get-Content -Raw -Path (Join-Path $campaignDir 'email_subject.txt') -Encoding UTF8).Trim()
  $bodyTemplate = Get-Content -Raw -Path (Join-Path $campaignDir 'email_body.html') -Encoding UTF8

  $recips = Load-Recipients $Recipients
  if ($recips.Count -eq 0) { throw "No recipients found in CSV (expected headers: email,name)" }

  $tokens = @{}
  if (Test-Path $paths.TokensJson) {
    $existing = Get-Content -Raw -Path $paths.TokensJson -Encoding UTF8 | ConvertFrom-Json
    foreach ($p in $existing.PSObject.Properties) { $tokens[$p.Name] = $p.Value }
  }

  $outDir = Join-Path $paths.OutDir $Campaign
  if (-not (Test-Path $outDir)) { New-Item -ItemType Directory -Path $outDir | Out-Null }

  $created = 0
  foreach ($r in $recips) {
    $token = [guid]::NewGuid().ToString('N')
    $tokens[$token] = [pscustomobject]@{
      campaign   = $Campaign
      email      = $r.email
      name       = $r.name
      created_at = (Now-Iso)
    }

    $trackUrl = "$baseUrl/t/$token"
    $displayName = if ([string]::IsNullOrWhiteSpace($r.name)) { $r.email } else { $r.name }
    $bodyHtml = Simple-Render $bodyTemplate @{ name = $displayName; track_url = $trackUrl }
    $eml = New-EmoEmail -to $r.email -from $From -subject $subject -htmlBody $bodyHtml

    $safe = [regex]::Replace($r.email, '[^a-zA-Z0-9._-]+', '_')
    $path = Join-Path $outDir ($safe + '.eml')
    $eml | Set-Content -Path $path -Encoding UTF8
    $created++
  }

  Write-Json $paths.TokensJson ([pscustomobject]$tokens)
  "Wrote $created .eml files to: $outDir"
  "Tokens stored in: $($paths.TokensJson)"
}

function Cmd-Serve {
  $paths = Get-Paths
  Ensure-Dirs $paths
  $config = Read-Json $paths.Config ([pscustomobject]@{})

  $h = if ($BindHost) { $BindHost } elseif ($config.host) { "" + $config.host } else { '127.0.0.1' }
  $p = if ($Port) { $Port } elseif ($config.port) { [int]$config.port } else { 8080 }

  $listener = [System.Net.HttpListener]::new()
  $prefix = "http://$h`:$p/"
  $listener.Prefixes.Add($prefix)

  "Serving on $prefix"
  "Open http://localhost:$p/ in a browser."
  "Press Ctrl+C to stop."
  $listener.Start()

  try {
    while ($listener.IsListening) {
      $ctx = $listener.GetContext()
      $req = $ctx.Request
      $res = $ctx.Response
      $path = $req.Url.AbsolutePath.TrimEnd('/')
      if ($path -eq '') { $path = '/' }

      function Write-Response([int]$status, [string]$contentType, [string]$body) {
        $bytes = [Text.Encoding]::UTF8.GetBytes($body)
        $res.StatusCode = $status
        $res.ContentType = $contentType
        $res.ContentLength64 = $bytes.Length
        $res.OutputStream.Write($bytes, 0, $bytes.Length)
        $res.OutputStream.Close()
      }

      function Redirect([string]$location) {
        $res.StatusCode = 302
        $res.RedirectLocation = $location
        $res.OutputStream.Close()
      }

      function Read-Tokens {
        if (-not (Test-Path $paths.TokensJson)) { return @{} }
        $obj = Get-Content -Raw -Path $paths.TokensJson -Encoding UTF8 | ConvertFrom-Json
        $map = @{}
        foreach ($p in $obj.PSObject.Properties) { $map[$p.Name] = $p.Value }
        $map
      }

      function Record-Event($evt) {
        Append-Jsonl $paths.EventsJsonl $evt
      }

      $tokens = Read-Tokens

      if ($path -eq '/') {
        $campaigns = @()
        if (Test-Path $paths.Campaigns) {
          $campaigns = Get-ChildItem -Directory -Path $paths.Campaigns | Select-Object -ExpandProperty Name | Sort-Object
        }
        $eventCount = 0
        if (Test-Path $paths.EventsJsonl) { $eventCount = (Get-Content -Path $paths.EventsJsonl | Measure-Object -Line).Lines }
        $html = @()
        $html += "<!doctype html><html><head><meta charset='utf-8'/>"
        $html += "<meta name='viewport' content='width=device-width, initial-scale=1'/>"
        $html += "<title>Phishing Simulation Tool</title>"
        $html += "<style>body{font-family:system-ui,Segoe UI,Arial;margin:40px;max-width:920px}code{background:#f3f3f3;padding:2px 6px;border-radius:6px}.card{border:1px solid #ddd;border-radius:12px;padding:16px;margin:12px 0}</style>"
        $html += "</head><body>"
        $html += "<h1>Phishing Simulation Tool (local-only)</h1>"
        $html += "<div class='card'><div><strong>Tokens:</strong> $($tokens.Count)</div><div><strong>Events:</strong> $eventCount (<a href='/events'>view</a>)</div></div>"
        $html += "<div class='card'><h2>Campaigns</h2>"
        if ($campaigns.Count -gt 0) {
          $html += "<ul>"
          foreach ($c in $campaigns) { $html += "<li><code>$c</code></li>" }
          $html += "</ul>"
        } else {
          $html += "<p>No campaigns yet. Create one with <code>.\pstool.ps1 new -Name ""...""</code>.</p>"
        }
        $html += "</div></body></html>"
        Write-Response 200 'text/html; charset=utf-8' ($html -join '')
        continue
      }

      if ($path.StartsWith('/t/')) {
        $token = $path.Substring(3)
        if (-not $tokens.ContainsKey($token)) { Write-Response 404 'text/plain; charset=utf-8' 'Unknown token'; continue }
        $info = $tokens[$token]
        Record-Event ([pscustomobject]@{
          ts       = (Now-Iso)
          type     = 'click'
          token    = $token
          campaign = $info.campaign
          email    = $info.email
          name     = $info.name
          ip       = $req.RemoteEndPoint.Address.ToString()
          ua       = $req.UserAgent
        })
        Redirect "/landing/$token"
        continue
      }

      if ($path.StartsWith('/landing/')) {
        $token = $path.Substring(9)
        if (-not $tokens.ContainsKey($token)) { Write-Response 404 'text/plain; charset=utf-8' 'Unknown token'; continue }
        $info = $tokens[$token]
        $landingPath = Join-Path (Join-Path $paths.Campaigns $info.campaign) 'landing.html'
        if (-not (Test-Path $landingPath)) { Write-Response 404 'text/plain; charset=utf-8' 'Missing landing.html for campaign'; continue }
        $tpl = Get-Content -Raw -Path $landingPath -Encoding UTF8
        $html = Simple-Render $tpl @{ token = $token; email = ("" + $info.email); name = ("" + $info.name) }
        Write-Response 200 'text/html; charset=utf-8' $html
        continue
      }

      if ($path.StartsWith('/submit/')) {
        $token = $path.Substring(8)
        if (-not $tokens.ContainsKey($token)) { Write-Response 404 'text/plain; charset=utf-8' 'Unknown token'; continue }
        $info = $tokens[$token]
        $reader = New-Object IO.StreamReader($req.InputStream, $req.ContentEncoding)
        $raw = $reader.ReadToEnd()
        $reader.Close()
        $form = @{}
        foreach ($pair in $raw -split '&') {
          if ($pair -notmatch '=') { continue }
          $k, $v = $pair -split '=', 2
          $form[[uri]::UnescapeDataString($k)] = [uri]::UnescapeDataString($v -replace '\+',' ')
        }
        Record-Event ([pscustomobject]@{
          ts       = (Now-Iso)
          type     = 'submit'
          token    = $token
          campaign = $info.campaign
          email    = $info.email
          name     = $info.name
          ip       = $req.RemoteEndPoint.Address.ToString()
          ua       = $req.UserAgent
          form     = $form
        })
        $done = @"
<!doctype html><html><head><meta charset="utf-8"/>
<meta name="viewport" content="width=device-width, initial-scale=1"/>
<title>Simulation Complete</title>
<style>body{font-family:system-ui,Segoe UI,Arial;margin:40px;max-width:760px}.card{border:1px solid #ddd;border-radius:12px;padding:18px}code{background:#f3f3f3;padding:2px 6px;border-radius:6px}</style></head><body>
<div class="card">
<h1>Simulation complete</h1>
<p>This was a local security awareness simulation.</p>
<p>View results at <a href="/">/</a> or via <code>.\pstool.ps1 report</code>.</p>
</div></body></html>
"@
        Write-Response 200 'text/html; charset=utf-8' $done
        continue
      }

      if ($path -eq '/events') {
        $events = @()
        if (Test-Path $paths.EventsJsonl) {
          foreach ($line in Get-Content -Path $paths.EventsJsonl -Encoding UTF8) {
            if ([string]::IsNullOrWhiteSpace($line)) { continue }
            try { $events += ($line | ConvertFrom-Json) } catch { }
          }
        }
        if ($events.Count -gt 500) {
          $events = $events[($events.Count - 500)..($events.Count - 1)]
        }
        $payload = [pscustomobject]@{ events = $events }
        Write-Response 200 'application/json; charset=utf-8' (($payload | ConvertTo-Json -Depth 20) + "`n")
        continue
      }

      Write-Response 404 'text/plain; charset=utf-8' 'Not found'
    }
  } finally {
    $listener.Stop()
    $listener.Close()
  }
}

function Cmd-Report {
  $paths = Get-Paths
  Ensure-Dirs $paths
  if (-not (Test-Path $paths.EventsJsonl)) { "No events recorded yet."; return }

  $clicks = @{}
  $submits = @{}
  $total = 0

  foreach ($line in Get-Content -Path $paths.EventsJsonl -Encoding UTF8) {
    if ([string]::IsNullOrWhiteSpace($line)) { continue }
    $total++
    try { $evt = $line | ConvertFrom-Json } catch { continue }
    $key = "$($evt.campaign)::$($evt.email)"
    if ($evt.type -eq 'click') {
      if ($clicks.ContainsKey($key)) { $clicks[$key] = [int]$clicks[$key] + 1 } else { $clicks[$key] = 1 }
    }
    if ($evt.type -eq 'submit') { if ($submits.ContainsKey($key)) { $submits[$key]++ } else { $submits[$key] = 1 } }
  }

  "Events: $total"
  "Unique clickers: $($clicks.Count)"
  "Unique submitters: $($submits.Count)"

  if ($Detailed) {
    ""
    "Top clickers:"
    foreach ($kv in ($clicks.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 25)) {
      ("  {0,3}  {1}" -f $kv.Value, $kv.Key)
    }
    ""
    "Top submitters:"
    foreach ($kv in ($submits.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 25)) {
      ("  {0,3}  {1}" -f $kv.Value, $kv.Key)
    }
  }
}

switch ($Command) {
  'init' { Cmd-Init }
  'new' { Cmd-New }
  'build' { Cmd-Build }
  'serve' { Cmd-Serve }
  'report' { Cmd-Report }
  default { throw "Unknown command. Use: init | new | build | serve | report" }
}
