"""Make the indices of a program in OpenSearch, and add new fields to those that are there. Nothing is deleted. Only the standard library."""
import json
import os
import ssl
import sys
import time
import urllib.error
import urllib.request


def ask(method, path, body=None):
    """(status, text). The token is read every time, because it changes."""
    with open(os.environ["OPENSEARCH_TOKEN_FILE"], encoding="utf-8") as file:
        headers = {"Authorization": f"Bearer {file.read().strip()}", "Content-Type": "application/json"}
    request = urllib.request.Request(f"{os.environ['OPENSEARCH_URL']}/{path}", None if body is None else json.dumps(body).encode(), headers, method=method)
    context = ssl.create_default_context(cafile=os.environ["OPENSEARCH_CA_FILE"])
    try:
        with urllib.request.urlopen(request, context=context, timeout=30) as answer:
            return answer.status, answer.read().decode(errors="replace")
    except urllib.error.HTTPError as error:
        return error.code, error.read().decode(errors="replace")


def make(index):
    name = index["name"]
    status, text = ask("PUT", name, {key: index[key] for key in ("settings", "mappings") if index.get(key)})
    if status == 200:
        return f"{name}: made"
    if "resource_already_exists_exception" not in text:
        raise RuntimeError(f"{name}: {status} {text[:500]}")
    if index.get("mappings"):
        status, text = ask("PUT", f"{name}/_mapping", index["mappings"])
        if status != 200:
            raise RuntimeError(f"{name}: it is there, and its mappings can't be changed to these: {status} {text[:500]}")
    return f"{name}: was there. Its mappings are as they should be, its settings weren't touched"


def main():
    with open("/files/indices.json", encoding="utf-8") as file:
        indices = json.load(file)
    for index in indices:
        for attempt in range(30):
            try:
                print(make(index), flush=True)
                break
            except (OSError, RuntimeError) as error:  # OpenSearch isn't there yet, or the grant is on its way
                print(f"{error}", file=sys.stderr, flush=True)
                # What is wrong in the request stays wrong.
                if attempt == 29 or " 400 " in str(error):
                    sys.exit(1)
                time.sleep(10)


main()
