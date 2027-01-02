"""The grant `grafana` of one tenant: its organization tenant-<t>, with one data source (docs/adr/0017).

Grafana OSS can't limit a data source to a role: every member of an organization can query all of its data sources. So each
tenant has an organization of its own, and the data source in it signs in as an SQL user that reads only this tenant's data.

Who is in it is decided by the roles in the document: org_mapping of Grafana (environments/templates/_tenants.tpl). The
organization is there before Grafana gets that mapping (products/monitoring/grafana-orgs). This here does the rest.

Without the grant, the data source is gone, and everybody but the administrator is put out, also those who are signed in. Grafana
remembers a right for some seconds. clickhouse.py, which runs at the same time, takes the SQL user away, and then nothing is left
to read. Neither waits for the other, so that one product that doesn't work can't keep the grant in the other one. The
organization stays, because people's dashboards are in it.
"""
import base64
import json
import os
import pathlib
import urllib.parse

from common import Failed, Refused, log, request, run, wait

UID = "clickhouse"


class Grafana:
    def __init__(self, url, user, password, send=request):
        self.url, self.user, self.send, self.org = url.rstrip("/"), user, send, None
        self.auth = "Basic " + base64.b64encode(f"{user}:{password}".encode()).decode()

    def call(self, method, path, body=None, missing=()):
        """The answer, or None for a status in `missing`."""
        headers = {"Authorization": self.auth, **({"X-Grafana-Org-Id": str(self.org)} if self.org else {})}
        try:
            answer = self.send(method, self.url + path, headers, body)
        except Refused as error:
            if error.status in missing:
                return None
            raise
        return json.loads(answer) if answer else {}

    def find(self, name):
        found = self.call("GET", f"/api/orgs/name/{urllib.parse.quote(name)}", missing=(404,))
        return found["id"] if found else None


def connect():
    env = os.environ
    grafana = Grafana(env["GRAFANA_URL"], env["GRAFANA_USER"], env["GRAFANA_PASSWORD"])
    wait("signing in to Grafana", lambda: grafana.call("GET", "/api/org"))
    return grafana


def source(settings, user, password, ca):
    return {"uid": UID, "name": "ClickHouse", "type": "grafana-clickhouse-datasource", "access": "proxy", "isDefault": True,
            "jsonData": {"host": settings["host"], "port": 9440, "protocol": "native", "secure": True, "username": user, "tlsAuthWithCACert": True,
                         # The driver asks for 5 s more than this as max_execution_time, and the profile `reader` allows 60.
                         "dialTimeout": "10", "queryTimeout": "55"},
            "secureJsonData": {"password": password, "tlsCACert": ca}}


def check(grafana, user):
    """A query through the data source: when this job is done, it works."""
    answer = grafana.call("POST", "/api/ds/query", {"from": "now-1h", "to": "now", "queries": [
        {"refId": "A", "datasource": {"uid": UID}, "editorType": "sql", "format": 1, "rawSql": "SELECT currentUser() AS user"}]})
    try:
        found = answer["results"]["A"]["frames"][0]["data"]["values"][0][0]
    except (KeyError, IndexError):
        raise Failed(f"the test query failed: {json.dumps(answer)[:500]}") from None
    if found != user:
        raise Failed(f"the data source asks as {found}, not as {user}")


def apply(grants, grafana=None):
    grafana, name = grafana or connect(), f"tenant-{grants['tenant']}"
    org = grafana.find(name)
    if not grants["grafana"]:
        if not org:
            return
        for member in grafana.call("GET", f"/api/orgs/{org}/users"):
            if member["login"] != grafana.user:
                grafana.call("DELETE", f"/api/orgs/{org}/users/{member['userId']}", missing=(404,))
                log(f"- a member of {name}")
        grafana.org = org
        if grafana.call("DELETE", f"/api/datasources/uid/{UID}", missing=(404,)):
            log(f"- the data source of {name}. Its dashboards are still there, and nobody gets in")
        return
    if not org:
        org = grafana.call("POST", "/api/orgs", {"name": name})["orgId"]
        log(f"+ the organization {name}")
    else:
        # To work in an organization, the administrator has to be in it. 409: it is already.
        grafana.call("POST", f"/api/orgs/{org}/users", {"loginOrEmail": grafana.user, "role": "Admin"}, missing=(409,))
    grafana.org = org
    user = pathlib.Path(os.environ.get("USER_FILE", "/user/username")).read_text(encoding="utf-8").strip()
    password = pathlib.Path(os.environ.get("PASSWORD_FILE", "/user/password")).read_text(encoding="utf-8").strip()
    wanted = source(grants["clickhouse"], user, password, pathlib.Path(os.environ.get("CA_FILE", "/ca/ca.crt")).read_text(encoding="utf-8"))
    if grafana.call("GET", f"/api/datasources/uid/{UID}", missing=(404,)):
        grafana.call("PUT", f"/api/datasources/uid/{UID}", wanted)
    else:
        grafana.call("POST", "/api/datasources", wanted)
    wait("a query through the data source", lambda: check(grafana, user))
    log(f"  the data source of {name} asks as the SQL user {user}")


def show(grants, grafana=None):
    grafana, name = grafana or connect(), f"tenant-{grants['tenant']}"
    org = grafana.find(name)
    if org:
        grafana.call("POST", f"/api/orgs/{org}/users", {"loginOrEmail": grafana.user, "role": "Admin"}, missing=(409,))
        grafana.org = org
        boards = [item["title"] for item in grafana.call("GET", "/api/search?type=dash-db&limit=1000")]
        log(f"the organization {name} in Grafana, with {len(boards)} dashboards{': ' if boards else ''}{', '.join(boards[:20])}{', ...' if len(boards) > 20 else ''}")


def delete(grants, grafana=None):
    grafana, name = grafana or connect(), f"tenant-{grants['tenant']}"
    org = grafana.find(name)
    if org:
        # Nobody can delete the organization that they are in.
        grafana.call("POST", "/api/user/using/1")
        grafana.call("DELETE", f"/api/orgs/{org}")
        log(f"deleted the organization {name}")


if __name__ == "__main__":
    run({"apply": apply, "list": show, "delete": delete})
