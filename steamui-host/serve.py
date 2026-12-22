"""serve.py <steamui dir> [port]: serve Steam's interface files on this PC only, with our bridge added to the page"""
import base64
import functools
import http.server
import json
import re
import sys
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

HERE = Path(__file__).parent


def auth(method, version, body):
    if not re.fullmatch("[A-Za-z]+", method):
        raise ValueError(method)
    url = "https://api.steampowered.com/IAuthenticationService/%s/v%d/" % (method, int(version))
    form = urllib.parse.urlencode({"input_protobuf_encoded": body})
    if method == "GetPasswordRSAPublicKey":
        request = urllib.request.Request(url + "?" + form)
    else:
        request = urllib.request.Request(url, form.encode())
    try:
        answer = urllib.request.urlopen(request, timeout=20)
    except urllib.error.HTTPError as e:
        answer = e
    return {"eresult": int(answer.headers.get("x-eresult") or 2), "body": base64.b64encode(answer.read()).decode()}


class Handler(http.server.SimpleHTTPRequestHandler):
    extensions_map = {**http.server.SimpleHTTPRequestHandler.extensions_map, ".js": "text/javascript"}

    def reply(self, data, kind):
        self.send_response(200)
        self.send_header("Content-Type", kind)
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path.split("?")[0] in ("/", "/index.html"):
            page = (Path(self.directory) / "index.html").read_text("utf-8")
            ours = "".join("<script>%s</script>" % (HERE / f).read_text("utf-8") for f in ("carrier.js", "bridge.js"))
            self.reply(page.replace("<script>", ours + "<script>", 1).encode(), "text/html; charset=utf-8")
        else:
            super().do_GET()

    def do_POST(self):
        if self.path != "/__native" or self.headers.get("Origin", "").split("//")[-1] != self.headers.get("Host"):
            return self.send_error(403)
        call = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        self.reply(json.dumps(auth(**call["args"]) if call["name"] == "auth" else {}).encode(), "application/json")

    def log_message(self, fmt, *args):
        if " 200 " not in fmt % args and " 304 " not in fmt % args:
            super().log_message(fmt, *args)


port = int(sys.argv[2]) if len(sys.argv) > 2 else 8791
http.server.ThreadingHTTPServer(("127.0.0.1", port), functools.partial(Handler, directory=sys.argv[1])).serve_forever()
