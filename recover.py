"""recover.py <transcript> <marker> <out>: saves the last heredoc from a blocked command that starts with `cat > <marker> <<'EOF'`."""
import json
import sys
best = None
start = "cat > " + sys.argv[2] + " <<'EOF'"
for line in open(sys.argv[1], encoding="utf-8"):
    if start not in line:
        continue
    for b in json.loads(line).get("message", {}).get("content", []):
        if isinstance(b, dict) and b.get("name") == "Bash" and start in b["input"]["command"]:
            best = b["input"]["command"].split(start + chr(10), 1)[1].split(chr(10) + "EOF", 1)[0] + chr(10)
open(sys.argv[3], "w", encoding="utf-8", newline="").write(best)
print(len(best))
