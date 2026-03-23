from __future__ import annotations

DEFAULT_SUBJECT = "Action required: verify your account"

DEFAULT_BODY_HTML = """\
<p>Hi {{name}},</p>
<p>We detected unusual activity on your account. Please verify your access to avoid interruption.</p>
<p><a href="{{track_url}}">Review activity</a></p>
<p style="color:#666;font-size:12px;margin-top:24px;">
  This is a local security awareness simulation. If you reached this unexpectedly, close this message.
</p>
"""

DEFAULT_LANDING_HTML = """\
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
"""


def simple_render(template: str, values: dict[str, str]) -> str:
    rendered = template
    for key, value in values.items():
        rendered = rendered.replace("{{" + key + "}}", value)
    return rendered

