#!/usr/bin/env python3
"""Builds the public support and privacy pages from the texts inside the app.

Usage: python3 Tools/build_site.py OUTPUT_FOLDER
"""
import html
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
STYLE = """
:root{color-scheme:light dark;--bg:#fff;--fg:#1c1c1e;--muted:#5f6368;--link:#0b6e63;--line:#e3e3e6}
@media(prefers-color-scheme:dark){:root{--bg:#121214;--fg:#f2f2f4;--muted:#a5a5ab;--link:#4fd1c0;--line:#2c2c30}}
body{margin:0 auto;max-width:680px;padding:32px 20px 64px;background:var(--bg);color:var(--fg);
font:17px/1.55 -apple-system,system-ui,sans-serif;overflow-wrap:break-word}
h1{font-size:30px;line-height:1.2}h2{font-size:20px;margin-top:32px}a{color:var(--link)}li{margin:8px 0}
nav,footer{color:var(--muted);font-size:15px}footer{margin-top:48px;padding-top:16px;border-top:1px solid var(--line)}
"""

SUPPORT_EN = """# Pulse
Recovery, strain and sleep from your Google Health and Fitbit data, calculated on your iPhone. Free, open source, no ads, no tracking.
## Getting started
- **Just looking?** On the first screen tap "Let's go", then "Start with demo data first". You get 120 days of sample data without any account.
- **With your own data:** you need a Fitbit or another device that syncs to Google Health. Tap "Connect Google Health", read what Pulse uses, and sign in with Google.
- **With your own Google project:** the [setup guide](https://github.com/ghollbeck/pulse/blob/main/SETUP.md) explains it step by step.
## Common questions
- **No recovery score?** Recovery needs at least five nights with the watch.
- **Google asks me to sign in again:** open Settings (the gear on Today) and tap Reconnect.
- **How do I delete my data?** Settings → Delete all data. The [privacy policy](privacy.html) explains how to delete data at GitHub, OpenAI and Google.
- **Do I need the coach?** No. It is optional and uses your own ChatGPT plan or API key.
- **Route recording uses battery:** switch it off under Settings → Map.
## Not medical advice
Pulse is not a medical device. Its values are estimates and do not replace medical advice.
## Contact
Questions, problems and ideas: [GitHub issues](https://github.com/ghollbeck/pulse/issues). Issues are public, so please leave out health data.
"""


def inline(text: str) -> str:
    text = html.escape(text, quote=False)
    text = re.sub(r"\*\*(.+?)\*\*", r"<strong>\1</strong>", text)
    return re.sub(r"\[(.+?)\]\((.+?)\)", r'<a href="\2">\1</a>', text)


def body(text: str) -> str:
    out, in_list = [], False
    for line in filter(None, (l.strip() for l in text.splitlines())):
        item = line.startswith("- ")
        if item != in_list:
            out.append("<ul>" if item else "</ul>")
            in_list = item
        if item:
            out.append(f"<li>{inline(line[2:])}</li>")
        elif line.startswith("## "):
            out.append(f"<h2>{inline(line[3:])}</h2>")
        elif line.startswith("# "):
            out.append(f"<h1>{inline(line[2:])}</h1>")
        else:
            out.append(f"<p>{inline(line)}</p>")
    if in_list:
        out.append("</ul>")
    return "\n".join(out)


def page(title: str, lang: str, text: str) -> str:
    return f"""<!doctype html>
<html lang="{lang}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>{title}</title>
<style>{STYLE}</style>
</head>
<body>
<nav><a href="index.html">Pulse</a> · <a href="privacy.html">Privacy policy</a> · <a href="datenschutz.html">Datenschutz</a></nav>
{body(text)}
<footer>Pulse is an independent project based on <a href="https://github.com/Luraxx/pulse">Pulse by Luraxx</a> (Apache License 2.0). Not affiliated with Google, Fitbit or OpenAI.</footer>
</body>
</html>
"""


def main() -> None:
    target = Path(sys.argv[1])
    target.mkdir(parents=True, exist_ok=True)
    legal = ROOT / "App" / "Legal"
    pages = {
        "index.html": page("Pulse: support", "en", SUPPORT_EN),
        "privacy.html": page("Pulse: privacy policy", "en", (legal / "privacy-en.txt").read_text()),
        "datenschutz.html": page("Pulse: Datenschutz", "de", (legal / "privacy-de.txt").read_text()),
    }
    for name, content in pages.items():
        (target / name).write_text(content)
    (target / ".nojekyll").touch()


if __name__ == "__main__":
    main()
