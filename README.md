# Phishing Simulation Tool (local-only)

This is a **local-only** security awareness simulation tool for creating mock phishing campaigns and tracking *simulated* clicks/submissions on your own machine.

## What it does
- Creates a campaign (email subject/body + landing page template)
- Generates per-recipient `.eml` files with unique tracking links
- Runs a local web server (`127.0.0.1`) to record events when links are clicked / forms are submitted

## Safety notes
- By default, the server binds to `127.0.0.1` and the tracking links default to `http://localhost:8080/...`.
- The tool **does not send email**. It only generates `.eml` files you can inspect or use with a test mail client/server.

## Quick start (PowerShell)
From this folder:

```powershell
.\pstool.ps1 init
.\pstool.ps1 new -Name "Password Reset"
.\pstool.ps1 build -Campaign password-reset -Recipients .\sample_recipients.csv
.\pstool.ps1 serve
```

Then open `http://localhost:8080/` and click a generated link from the `.eml` output to see tracking events.

## Commands
- `.\pstool.ps1 init` creates `config.json`, `data\`, `campaigns\`, `out\`
- `.\pstool.ps1 new -Name "<Campaign Name>" [-Slug "<slug>"]` creates a campaign template
- `.\pstool.ps1 build -Campaign <slug> -Recipients <csv> [-From "training@example.test"]` writes `.eml` files + token mappings
- `.\pstool.ps1 serve [-BindHost 127.0.0.1] [-Port 8080]` runs the local tracking server
- `.\pstool.ps1 report [-Detailed]` prints a small summary from `data\events.jsonl`
