@echo off
setlocal EnableExtensions DisableDelayedExpansion
title Scrapy - Single page scraper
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
"%runner%" -I -c "import scrapy" >nul 2>&1
if not errorlevel 1 goto ready
echo Installing Scrapy. The first run needs an internet connection.
"%runner%" -I -m pip install --disable-pip-version-check "Scrapy>=2.13,<3"
if errorlevel 1 goto failed
:ready
echo.
echo Scrapy   /   One page per URL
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
        dest = Path.home() / "ScrapyProject" / "Results"
        dest.mkdir(parents=True, exist_ok=True)
        host = re.sub(r"[^a-zA-Z0-9.-]", "_", parts.hostname)[:65]
        path = dest / (datetime.now().strftime("%Y%m%d_%H%M%S_%f_") + host + ".txt")
        with path.open("x", encoding="utf-8") as f:
            f.write(f"{title or '(Untitled)'}\n{response.url}\n\nPAGE TEXT\n{text}\n\nLINKS ({len(links)})\n")
            f.write("\n".join(links) + "\n")
        print(f"Saved {len(text)} characters and {len(links)} links.\n{path}")
        if not text:
            print("No page text found. This site may require JavaScript.")

process = CrawlerProcess({"LOG_LEVEL":"ERROR", "ROBOTSTXT_OBEY":True,
                          "DOWNLOAD_TIMEOUT":25, "RETRY_TIMES":1,
                          "COOKIES_ENABLED":False, "TELNETCONSOLE_ENABLED":False})
process.crawl(SinglePage)
process.start()
sys.exit(10)
