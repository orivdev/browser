#!/usr/bin/env python3
"""Scan password scripts for specific API names, message patterns and private-tab capture guards.
This source check does not run WebKit or verify frame origins.
"""
from pathlib import Path
import re

source = (Path(__file__).resolve().parent.parent /
          "Packages/BrowserKit/Sources/BrowserEngine/PasswordFieldFocus.swift").read_text()
forbidden = {
    "field contents": r"\b(?:value(?:AsDate|AsNumber)?|defaultValue|FormData|setRangeText|textContent|innerText|innerHTML|outerHTML)\b",
    "clipboard": r"(?i:clipboard|pasteboard|execCommand|\bpaste\b)",
    "network": (r"\b(?:fetch|XMLHttpRequest|WebSocket(?:Stream)?|EventSource|WebTransport|RTCPeerConnection|"
                r"sendBeacon|Request|open|submit|requestSubmit|importScripts|Worker|SharedWorker|Image|"
                r"createElement(?:NS)?|src|srcset|href|assign|replace|reload)\b"),
}
for purpose, pattern in forbidden.items():
    if match := re.search(pattern, source):
        raise SystemExit(f"Password field classifier touches {purpose}: {match.group()}")
posts = re.findall(r"\.postMessage\s*\((.*)\)", source)
if posts != ["{kind, frame}"]:
    raise SystemExit("Password field classifier must only post kind and frame")
print("Password field classifier scope passed")

# Oriv Passwords' form script reads what's typed so it can offer to save it, so it may touch
# field values. It must still never reach the network or the clipboard, never send a form
# itself, and only post the documented messages.
forms = (Path(__file__).resolve().parent.parent /
         "Packages/BrowserKit/Sources/BrowserEngine/PasswordForms.swift").read_text()
script = forms.split('static let script = #"""', 1)[1].split('"""#', 1)[0]
forms_forbidden = {
    "clipboard": r"(?i:clipboard|pasteboard|execCommand|\bpaste\b)",
    "network": (r"\b(?:fetch|XMLHttpRequest|WebSocket(?:Stream)?|EventSource|WebTransport|RTCPeerConnection|"
                r"sendBeacon|Request|importScripts|Worker|SharedWorker|Image|createElement(?:NS)?|src|srcset|href|"
                r"assign|reload|open)\b|\.submit\s*\(|requestSubmit|\.replace\s*\("),
    "storage": r"\b(?:localStorage|sessionStorage|indexedDB|cookie|caches)\b",
    "page reach": r"\b(?:eval|Function|postMessage\s*\(\s*[^{]|wrappedJSObject|top\.postMessage|parent\.postMessage)\b",
}
for purpose, pattern in forms_forbidden.items():
    if match := re.search(pattern, script):
        raise SystemExit(f"Oriv Passwords form script touches {purpose}: {match.group()}")
handlers = set(re.findall(r"handlers\.(\w+)\.postMessage", script))
if handlers != {"passwordFormFocus", "passwordFormSubmit", "passwordFormKey", "passwordFormTyping"}:
    raise SystemExit(f"Oriv Passwords form script posts to unexpected handlers: {sorted(handlers)}")
if "if (!capture) return;" not in script or 'source(capturing: !isPrivate)' not in forms:
    raise SystemExit("Oriv Passwords form script must never report what private tabs send")
print("Oriv Passwords form script scope passed")
