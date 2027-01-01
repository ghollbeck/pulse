#!/usr/bin/env python3
"""Builds the public Pulse pages (served under /pulse on the Hub site) from the texts inside the app.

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

HOME_EN = """# Pulse Gabor
Pulse Gabor (Pulse for short) is a free iPhone app that turns your Google Health and Fitbit data into recovery, strain and sleep scores. Everything is calculated on your iPhone. No ads, no tracking, no Pulse account.
## What Pulse does
- **Today:** how recovered you are, how hard your day was and how much sleep you need.
- **Trends:** heart rate, heart rate variability, sleep and more, over days, weeks and months.
- **Map, training, food and journal:** optional, and only with what you enter or switch on.
- **Coach:** optional, through your own ChatGPT plan or API key.
## Why Pulse asks for Google Health data
With your permission and read-only, Pulse reads these from Google Health:
- **Health metrics** (heart rate, heart rate variability, breathing, oxygen saturation, skin temperature): to calculate recovery, strain and stress.
- **Sleep:** to show your sleep and calculate how much you need.
- **Activity and fitness** (workouts, steps, VO₂max): to calculate strain and show training progress.
- **Profile** (name, sex, birthday): to show your name in settings and choose the right reference values.
The data goes from Google directly to your iPhone. The [privacy policy](/pulse/privacy) explains when data leaves it again, and how to delete it.
## Not medical advice
Pulse is not a medical device. Its values are estimates and do not replace medical advice.
"""

SUPPORT_EN = """# Pulse support
## Getting started
- **Just looking?** On the first screen tap "Let's go", then "Start with demo data first". You get 120 days of sample data without any account.
- **With your own data:** you need a Fitbit or another device that syncs to Google Health. Tap "Connect Google Health", read what Pulse uses, and sign in with Google.
- **With your own Google project:** the [setup guide](https://github.com/ghollbeck/pulse/blob/main/SETUP.md) explains it step by step.
## Common questions
- **No recovery score?** Recovery needs at least five nights with the watch.
- **Google asks me to sign in again:** open Settings (the gear on Today) and tap Reconnect.
- **How do I delete my data?** Settings → Delete all data. The [privacy policy](/pulse/privacy) explains how to delete data at GitHub, OpenAI and Google.
- **Do I need the coach?** No. It is optional and uses your own ChatGPT plan or API key.
- **Route recording uses battery:** switch it off under Settings → Map.
## Not medical advice
Pulse is not a medical device. Its values are estimates and do not replace medical advice.
## Contact
Questions, problems and ideas: [hub@gaborhollbeck.com](mailto:hub@gaborhollbeck.com). Pulse is made by Gabor Hollbeck. Please do not send health data.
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
<nav><a href="/pulse">Pulse</a> · <a href="/pulse/support">Support</a> · <a href="/pulse/privacy">Privacy policy</a> · <a href="/pulse/datenschutz">Datenschutz</a></nav>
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
        "index.html": page("Pulse Gabor", "en", HOME_EN),
        "support.html": page("Pulse: support", "en", SUPPORT_EN),
        "privacy.html": page("Pulse: privacy policy", "en", (legal / "privacy-en.txt").read_text()),
        "datenschutz.html": page("Pulse: Datenschutz", "de", (legal / "privacy-de.txt").read_text()),
    }
    for name, content in pages.items():
        (target / name).write_text(content)


if __name__ == "__main__":
    main()
