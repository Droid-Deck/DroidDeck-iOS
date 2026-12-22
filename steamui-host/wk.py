"""wk.py <url> <shot.png>: load the page in Playwright's WebKit at the iPhone's size and report"""
import sys
from playwright.sync_api import sync_playwright
with sync_playwright() as p:
    b = p.webkit.launch()
    c = b.new_context(viewport={"width": 980, "height": 492})
    g = c.new_page()
    seen = []
    g.on("pageerror", lambda e: seen.append("pageerror " + str(e)[:400]))
    g.on("requestfailed", lambda r: seen.append("failed " + r.url[-80:] + " " + str(r.failure)))
    g.goto(sys.argv[1])
    g.wait_for_timeout(9000)
    print(g.evaluate("""() => ({version: navigator.userAgent, calls: Object.keys(__calls).length, carried: __carried,
      errors: __errors.slice(0, 6).map(e => e.slice(0, 300)), text: (__windows[0]?.w.document.body.innerText || '').slice(0, 120)})"""))
    print(*seen[:8], sep=chr(10))
    g.screenshot(path=sys.argv[2])
