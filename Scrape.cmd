@echo off
setlocal EnableExtensions DisableDelayedExpansion
title PageGrab - Single page scraper
set "envdir=%USERPROFILE%\ScrapyProject\.page-venv"
set "runner=%envdir%\Scripts\python.exe"
if exist "%runner%" goto install
echo Setting up a private Python environment...
py -3 -I -c "import sys; sys.exit(sys.version_info[:2] < (3,11))" >nul 2>&1
if not errorlevel 1 goto launcher
python -I -c "import sys; sys.exit(sys.version_info[:2] < (3,11))" >nul 2>&1
if errorlevel 1 goto missing
python -I -m venv "%envdir%"
if errorlevel 1 goto failed
goto install
:launcher
py -3 -I -m venv "%envdir%"
if errorlevel 1 goto failed
:install
"%runner%" -I -c "import scrapy, playwright.async_api" >nul 2>&1
if not errorlevel 1 goto ready
echo Installing Scrapy and Playwright. The first run needs an internet connection.
"%runner%" -I -m pip install --disable-pip-version-check "Scrapy>=2.13,<3" "playwright>=1.50,<2"
if errorlevel 1 goto failed
:ready
echo.
echo PageGrab   /   Scrapy + browser rendering
echo Results go to "%USERPROFILE%\ScrapyProject\Results"
:again
echo.
"%runner%" -I -c "import sys,pathlib; exec(pathlib.Path(sys.argv[1]).read_text(encoding='utf-8').rsplit('### PYTHON ###',1)[1])" "%~f0"
if "%errorlevel%"=="10" goto again
if errorlevel 1 goto failed
exit /b 0
:missing
echo Install Python 3.11 or later from https://www.python.org/downloads/windows/ and reopen this file.
pause
exit /b 1
:failed
echo Something went wrong. Check the error above.
pause
exit /b 1
### PYTHON ###
import re
import sys
from datetime import datetime
from pathlib import Path
from urllib.parse import urlsplit

try:
    url = input("Paste a URL (Enter to quit): ").strip().strip('"')
except (EOFError, KeyboardInterrupt):
    sys.exit(0)
if not url or url.lower() in {"exit", "q", "quit"}:
    sys.exit(0)
if "://" not in url:
    url = "https://" + url.lstrip("/")
try:
    parts = urlsplit(url)
    _ = parts.port
    if (parts.scheme not in {"http", "https"} or not parts.hostname
            or parts.username is not None or any(c.isspace() for c in parts.netloc)):
        raise ValueError
except ValueError:
    print("Enter a valid HTTP or HTTPS page URL.")
    sys.exit(10)

print("Fetching page...", flush=True)
import scrapy
from scrapy.crawler import CrawlerProcess
from scrapy.http import TextResponse
from scrapy.utils.response import get_base_url
from urllib.parse import urljoin

result = {}

class SinglePage(scrapy.Spider):
    name = "single_page"
    async def start(self):
        yield scrapy.Request(url, callback=self.parse, errback=self.failed)

    def failed(self, failure):
        response = getattr(failure.value, "response", None)
        if response is not None:
            print("Could not fetch the page. HTTP", response.status)
        else:
            print("Could not fetch the page.", failure.getErrorMessage())

    def parse(self, response):
        if not isinstance(response, TextResponse):
            print("This URL returned a binary file. Try an HTML page.")
            return
        title = " ".join(response.xpath("string(//title)").get(default="").split())
        nodes = response.xpath("//body//text()[normalize-space() and not(ancestor::script or ancestor::style or ancestor::template or ancestor::noscript or ancestor::*[@hidden])]").getall()
        text = "\n".join(" ".join(s.split()) for s in nodes if s.strip())
        if not text and not response.xpath("//body"):
            text = response.text.strip()
        base = get_base_url(response)
        links = {}
        for raw in response.css("a::attr(href)").getall():
            raw = raw.strip()
            if not raw or raw.startswith("#"):
                continue
            try:
                link = urljoin(base, raw)
                parsed = urlsplit(link)
                if parsed.scheme in {"http", "https"} and parsed.hostname:
                    links[link] = None
            except ValueError:
                continue
        scripts = bool(response.css('script[src],script[type="module"],script:not([type]),link[as="fetch"]'))
        loading = bool(response.css('#boot,[aria-busy="true"],[role="progressbar"]'))
        retry = scripts and (len(text) < 200 or (not links and len(text) < 550) or loading)
        result.update(title=title, url=response.url, text=text, links=links, retry=retry, loading=loading)

process = CrawlerProcess({"LOG_LEVEL":"ERROR", "ROBOTSTXT_OBEY":True,
                          "DOWNLOAD_TIMEOUT":25, "RETRY_TIMES":1,
                          "COOKIES_ENABLED":False, "TELNETCONSOLE_ENABLED":False})
process.crawl(SinglePage)
process.start()
if not result:
    sys.exit(10)

import asyncio
import subprocess
from playwright.async_api import async_playwright, Error as BrowserError

async def open_browser(pw):
    if sys.platform == "win32":
        for channel in ("msedge", "chrome"):
            try:
                return await pw.chromium.launch(channel=channel, headless=True, chromium_sandbox=True)
            except BrowserError:
                pass
    try:
        return await pw.chromium.launch(headless=True, chromium_sandbox=True)
    except BrowserError as exc:
        if "doesn't exist" not in str(exc):
            raise
        print("No compatible browser found. Installing Playwright Chromium once...", flush=True)
        subprocess.run([sys.executable, "-I", "-m", "playwright", "install",
                        "chromium", "--only-shell"], check=True)
        return await pw.chromium.launch(headless=True, chromium_sandbox=True)

async def rendered():
    async with async_playwright() as pw:
        browser = await open_browser(pw)
        try:
            page = await browser.new_page(accept_downloads=False)
            response = await page.goto(result["url"], wait_until="commit", timeout=45000)
            if response is None or not response.ok:
                raise RuntimeError(f"Browser request failed (HTTP {response.status if response else 'unknown'})")
            deadline = asyncio.get_running_loop().time() + 35
            previous = None
            unchanged = 0
            snapshot = None
            while asyncio.get_running_loop().time() < deadline:
                await page.wait_for_timeout(600)
                try:
                    snapshot = await page.evaluate("""() => {
                        const body = document.body;
                        if (!body) return null;
                        const text = body.innerText.trim();
                        const links = Array.from(new Set(Array.from(
                            document.querySelectorAll('a[href]'))
                            .filter(a => a.getAttribute('href').trim() &&
                               !a.getAttribute('href').trim().startsWith('#') &&
                               /^https?:/.test(a.href))
                            .map(a => a.href)));
                        const boot = document.querySelector('#boot');
                        return [document.title, location.href, text, links,
                            !!(boot && boot.getClientRects().length),
                            document.readyState !== 'loading'];
                    }""")
                except BrowserError as exc:
                    if "context was destroyed" in str(exc).lower():
                        continue
                    raise
                if not snapshot:
                    continue
                _, _, current, found, loading, ready = snapshot
                signature = (current, found)
                unchanged = unchanged + 1 if signature == previous else 0
                previous = signature
                if (ready and not loading and unchanged >= 3 and
                    (len(current) >= 150 or len(found) > len(result["links"]) or
                     (current and (found or current != result["text"]) and unchanged >= 7))):
                    break
            if not snapshot or (snapshot[4] and len(snapshot[2]) < 100):
                raise RuntimeError("The loading screen did not clear within 35 seconds.")
            return snapshot[:4]
        finally:
            await browser.close()

title, page_url, text, links = (result[k] for k in ("title","url","text","links"))
mode = "HTML"
if result["retry"]:
    print(f"Initial HTML: {len(text)} characters, {len(links)} links. Waiting for browser rendering...", flush=True)
    try:
        # Twisted uses a selector loop. Windows Playwright needs a proactor for subprocesses.
        factory = asyncio.ProactorEventLoop if sys.platform == "win32" else asyncio.new_event_loop
        with asyncio.Runner(loop_factory=factory) as runner:
            new_title, new_url, new_text, new_links = runner.run(rendered())
        if new_text and (len(new_text) >= len(text) or result["loading"] or len(new_links) > len(links)):
            title, page_url, text, links = new_title or title, new_url, new_text, new_links
            mode = "Rendered page"
    except Exception as exc:
        print("Browser rendering failed:", str(exc).splitlines()[0][:240])
    if mode == "HTML" or (len(text) < 70 and not links):
        print("Warning: this result may be incomplete. Check the page in a browser.")
        mode += " (possibly incomplete)"
if not text and not links:
    print("No text or links were found. No file was written.")
    sys.exit(10)
print(mode)

dest = Path.home() / "ScrapyProject" / "Results"
dest.mkdir(parents=True, exist_ok=True)
host = re.sub(r"[^a-zA-Z0-9.-]", "_", parts.hostname)[:65]
path = dest / (datetime.now().strftime("%Y%m%d_%H%M%S_%f_") + host + ".txt")
with path.open("x", encoding="utf-8") as f:
    f.write(f"{title or '(Untitled)'}\n{page_url}\n\nSource: {mode}\n\nPAGE TEXT\n{text}\n\nLINKS ({len(links)})\n")
    f.write("\n".join(links) + "\n")
noun = "link" if len(links) == 1 else "links"
print(f"Saved {len(text)} characters and {len(links)} {noun}.\n{path}")
sys.exit(10)
