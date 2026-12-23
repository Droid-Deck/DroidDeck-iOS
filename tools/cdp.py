"""cdp.py <page title part> <js file>: runs the file in a page of Steam and writes the answer, of an await too."""
import asyncio, json, sys, urllib.request
import websockets
async def main():
    pages = json.load(urllib.request.urlopen("http://127.0.0.1:9230/json", timeout=8))
    page = next(p for p in pages if sys.argv[1].lower() in p["title"].lower())
    async with websockets.connect(page["webSocketDebuggerUrl"].replace("localhost", "127.0.0.1"), max_size=None) as ws:
        await ws.send(json.dumps({"id": 1, "method": "Runtime.evaluate", "params": {"expression": open(sys.argv[2], encoding="utf-8").read(), "awaitPromise": True, "returnByValue": True}}))
        while True:
            m = json.loads(await asyncio.wait_for(ws.recv(), 60))
            if m.get("id") == 1:
                if "error" in m:  # such as "Promise was collected"
                    raise SystemExit(m["error"]["message"])
                r = m["result"]
                v = r["exceptionDetails"] if "exceptionDetails" in r else r["result"].get("value", r)
                sys.stdout.buffer.write((v if isinstance(v, str) else json.dumps(v, indent=1, ensure_ascii=False)).encode())
                return
asyncio.run(main())
