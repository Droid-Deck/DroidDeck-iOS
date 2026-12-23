"""The app on the phone that the tools work with: its id, with what the signing tool added, is in the file .phone-app."""
from pathlib import Path

APP = (Path(__file__).resolve().parent.parent / ".phone-app").read_text().strip()
