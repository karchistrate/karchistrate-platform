"""What the jobs of a tenant's data grants share (docs/adr/0017). Only the standard library.

Each job compares one product with the tenant's document (/grants/grants.json) and makes it the same: it gives what the document
has, and takes away what it doesn't have any more. It never deletes data, and never touches what belongs to somebody else.

  ACTION=apply   the default
  ACTION=list    what the tenant has in the product, for scripts/bootstrap/clean-tenant.sh
  ACTION=delete  delete all of it, with its data. Only clean-tenant.sh does this, after a question
"""
import json
import os
import sys
import time
import urllib.error
import urllib.request


class Failed(Exception):
    """Something that somebody has to look at. Its text is what they read."""


class Refused(Failed):
    """The product answered, and not with yes."""

    def __init__(self, status, text):
        super().__init__(f"HTTP {status}: {text.strip()[:600]}")
        self.status, self.text = status, text


def log(text):
    print(text, flush=True)


def request(method, url, headers, body=None, timeout=60, opener=urllib.request.urlopen):
    """The answer as text. body: bytes, or something for JSON."""
    headers = dict(headers)
    if body is not None and not isinstance(body, bytes):
        body = json.dumps(body).encode()
        headers["Content-Type"] = "application/json"
    try:
        with opener(urllib.request.Request(url, body, headers, method=method), timeout=timeout) as answer:
            return answer.read().decode()
    except urllib.error.HTTPError as error:
        raise Refused(error.code, error.read().decode(errors="replace")) from None


def wait(what, attempt, seconds=300, pause=5):
    """Repeat attempt() until it works: at first a product, a user or a secret may still be missing."""
    deadline = time.monotonic() + seconds
    while True:
        try:
            return attempt()
        except (Failed, OSError) as error:
            if time.monotonic() >= deadline:
                raise Failed(f"{what} didn't work within {seconds} s: {error}") from None
            log(f"waiting for {what}: {str(error)[:300]}")
            time.sleep(pause)


def main(actions):
    """actions: {"apply": f, "list": f, "delete": f}, each called with the grants."""
    action = os.environ.get("ACTION", "apply")
    try:
        with open(os.environ.get("GRANTS", "/grants/grants.json"), encoding="utf-8") as file:
            actions[action](json.load(file))
    except (Failed, OSError) as error:
        log(f"FAILED: {error}")
        return 1
    log("done")
    return 0


def run(actions):
    sys.exit(main(actions))
