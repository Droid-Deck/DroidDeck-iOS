#!/usr/bin/env bash
# press.sh <label>: presses the button with this text on Steam's page, from within the page. Never taps the phone.
cd "$(dirname "$0")/.." || exit 1
printf '(()=>{const b=[...document.querySelectorAll("button,[role=button],.Focusable")].filter(x=>x.offsetWidth&&x.innerText.trim()=="%s").pop();if(b)b.click();return b?"pressed":"no such button"})()' "$1" > .press.js
./venv/Scripts/python.exe tools/cdp.py "Big Picture" .press.js; echo
