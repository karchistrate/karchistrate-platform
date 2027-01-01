"""Create the organizations that Grafana's org_mapping names (../Chart.yaml). Only the standard library.

  WHEN=before  Grafana may not be there yet, or not work. That is no failure: it must never hold up the deployment that
               makes or repairs it, and the run after it does the same again
  WHEN=after   it has to work
"""
import base64
import json
import os
import socket
import sys
import time
import urllib.error
import urllib.parse
import urllib.request


def call(url, auth, method, path, body=None):
    """(status, answer)"""
    request = urllib.request.Request(url + path, method=method, headers={"Authorization": auth, "Content-Type": "application/json"},
                                     data=json.dumps(body).encode() if body is not None else None)
    try:
        with urllib.request.urlopen(request, timeout=20) as answer:
            return answer.status, answer.read().decode()
    except urllib.error.HTTPError as error:
        return error.code, error.read().decode(errors="replace")
    except OSError as error:
        return 0, str(error)


def create(url, auth, names):
    """What went wrong, or nothing."""
    for name in names:
        status, text = call(url, auth, "GET", f"/api/orgs/name/{urllib.parse.quote(name, safe='')}")
        if status == 404:
            status, text = call(url, auth, "POST", "/api/orgs", {"name": name})
            if status == 200:
                print(f"+ the organization {name}", flush=True)
        if status not in (200, 409):
            return f"{name}: {status} {text[:300]}"
    return None


def main():
    env = os.environ
    before, url, names = env["WHEN"] == "before", env["GRAFANA_URL"].rstrip("/"), json.loads(env["ORGANIZATIONS"])
    if before:
        try:
            socket.getaddrinfo(urllib.parse.urlsplit(url).hostname, None)
        except OSError:
            print("There is no Grafana yet. grafana-orgs-after makes its organizations.")
            return 0
    auth = "Basic " + base64.b64encode(f"{env.get('GRAFANA_USER', '')}:{env.get('GRAFANA_PASSWORD', '')}".encode()).decode()
    deadline = time.monotonic() + int(env.get("WAIT_SECONDS", "90" if before else "300"))
    while problem := create(url, auth, names):
        if time.monotonic() > deadline:
            print(f"{'WARNING' if before else 'FAILED'}: {problem}")
            return 0 if before else 1
        print(f"waiting for Grafana: {problem}", flush=True)
        time.sleep(5)
    print(f"There are: {', '.join(names)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
