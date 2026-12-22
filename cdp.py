"""cdp.py <page title part> <js file or -e code> : evaluates JavaScript in a Steam page on the phone (port 9230 forwarded over USB)."""
import asyncio, json, sys, urllib.request
import websockets
async def main():
    pages = json.load(urllib.request.urlopen("http://127.0.0.1:9230/json", timeout=8))
    page = next(p for p in pages if sys.argv[1].lower() in p["title"].lower())
    js = sys.argv[3] if sys.argv[2] == "-e" else open(sys.argv[2], encoding="utf-8").read()
    async with websockets.connect(page["webSocketDebuggerUrl"].replace("localhost", "127.0.0.1"), max_size=None) as ws:
        await ws.send(json.dumps({"id": 1, "method": "Runtime.evaluate", "params": {"expression": js, "awaitPromise": True, "returnByValue": True}}))
        while True:
            m = json.loads(await asyncio.wait_for(ws.recv(), 45))
            if m.get("id") == 1:
                r = m["result"]
                print(json.dumps(r["result"].get("value", r), indent=1, ensure_ascii=True)[:6000])
                return
asyncio.run(main())
