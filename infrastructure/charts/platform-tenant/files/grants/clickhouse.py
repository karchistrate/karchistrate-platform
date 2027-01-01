"""The grant `clickhouse` of one tenant: its databases and its SQL users, and what its Grafana reads (docs/adr/0017).

  database              <name>, with the comment "Tenant <tenant>", by which this finds it again
  SQL user              <namespace>_<name>, with _ for -. Each password is a file in /passwords
  tenant_<t>_grafana    reads all databases and catalogs of the tenant. Everybody in its Grafana asks as this user
  database <catalog>_lake  the tables of one of its catalogs in Polaris, for Grafana. It stores nothing
  role tenant_<t>       has no rights. It is on each of its users, by which this finds those that lost their grant

A user's rights are one GRANT with REPLACE OPTION, so what the document doesn't have any more is gone in the same moment.
No dictionaries: ClickHouse would connect to what their source says, from its own place in the network.
"""
import os
import pathlib
import re
import ssl
import time
import urllib.parse
import urllib.request

from common import Failed, Refused, log, request, run, wait

OWN = ("SELECT, INSERT, ALTER TABLE, ALTER VIEW, CREATE TABLE, CREATE VIEW, DROP TABLE, DROP VIEW, TRUNCATE, OPTIMIZE")
# Unknown database, settings profile, user or role; a role that isn't granted. Each connection may reach another server, which
# learns from Keeper a moment later what the first one did.
NOT_THERE_YET = re.compile(r"Code: (81|180|192|511|512)\.")
DEFINER = "Code: 630."


def text(value):
    """A literal."""
    return "'" + value.replace("\\", "\\\\").replace("'", "\\'") + "'"


def name_of(tenant):
    return f"tenant_{tenant.replace('-', '_')}"


class ClickHouse:
    def __init__(self, url, user, password, ca=None, send=request, pause=0.5):
        # Without wait_end_of_query, a statement that fails on another server still gets the answer 200.
        self.url = f"{url.rstrip('/')}/?" + urllib.parse.urlencode({"wait_end_of_query": 1, "distributed_ddl_task_timeout": 120, "distributed_ddl_output_mode": "throw"})
        self.headers = {"X-ClickHouse-User": user, "X-ClickHouse-Key": password, "Content-Type": "text/plain; charset=utf-8"}
        self.send, self.pause, self.more = send, pause, {}
        if ca:
            context = ssl.create_default_context(cafile=ca)
            self.more = {"opener": urllib.request.build_opener(urllib.request.HTTPSHandler(context=context)).open}

    def run(self, statement, secrets=()):
        """Its lines. What goes wrong is said without the secrets."""
        for attempt in range(21):
            try:
                return [line for line in self.send("POST", self.url, self.headers, statement.encode(), timeout=180, **self.more).split("\n") if line]
            except Refused as error:
                if attempt < 20 and NOT_THERE_YET.search(error.text):
                    time.sleep(self.pause)
                    continue
                said = error.text
                for secret in secrets:
                    for form in (text(secret)[1:-1], secret):
                        said = said.replace(form, "***")
                raise Refused(error.status, said) from None
        return []


def owned(server, tenant):
    """(its databases, its catalogs' databases, its users): all that are there, also without a grant."""
    databases = [line.split("\t") for line in server.run(
        f"SELECT name, engine FROM system.databases WHERE comment = {text(f'Tenant {tenant}')} ORDER BY name SETTINGS show_data_lake_catalogs_in_system_tables = 1 FORMAT TabSeparatedRaw")]
    users = server.run(f"SELECT user_name FROM system.role_grants WHERE granted_role_name = {text(name_of(tenant))} AND user_name IS NOT NULL ORDER BY user_name FORMAT TabSeparatedRaw")
    return [name for name, engine in databases if engine != "DataLakeCatalog"], [name for name, engine in databases if engine == "DataLakeCatalog"], users


def check_owner(server, tenant, databases, users):
    """Nothing of somebody else's is changed."""
    for line in server.run("SELECT name, comment FROM system.databases SETTINGS show_data_lake_catalogs_in_system_tables = 1 FORMAT TabSeparatedRaw"):
        name, comment = line.split("\t")
        if name in databases and comment != f"Tenant {tenant}":
            raise Failed(f"there is a database {name} already, and it isn't of the tenant {tenant}. Nothing was changed")
    for line in server.run("SELECT user_name, granted_role_name FROM system.role_grants WHERE user_name IS NOT NULL FORMAT TabSeparatedRaw"):
        name, role = line.split("\t")
        if name in users and role.startswith("tenant_") and role != name_of(tenant):
            raise Failed(f"there is an SQL user {name} already, of {role}. Nothing was changed")


def ensure_user(server, tenant, user, password, profile, rights):
    role = name_of(tenant)
    # Without the constant, somebody could make a table a copy of another tenant's, if they knew its path in Keeper.
    settings = f"SETTINGS PROFILE {text(profile)}, database_replicated_allow_replicated_engine_arguments = 0 CONST"
    server.run(f"CREATE USER IF NOT EXISTS {user} IDENTIFIED WITH sha256_password BY {text(password)}", [password])
    server.run(f"GRANT {role}{', table_engines' if profile == 'application' else ''} TO {user} WITH REPLACE OPTION")
    server.run(f"ALTER USER {user} IDENTIFIED WITH sha256_password BY {text(password)} HOST ANY DEFAULT ROLE ALL {settings}", [password])
    server.run(f"GRANT {', '.join(rights)} TO {user} WITH REPLACE OPTION")


def remove_user(server, user):
    """It can't sign in and has no rights. If views run with its rights, it has to stay, without any."""
    server.run(f"REVOKE ALL ON *.* FROM {user}")
    try:
        server.run(f"DROP USER IF EXISTS {user}")
        log(f"- the SQL user {user}")
    except Refused as error:
        if DEFINER not in error.text:
            raise
        server.run(f"ALTER USER {user} HOST NONE")
        found = re.search(r"definer of \[(.*?)\]", error.text)
        log(f"- the rights of the SQL user {user}. WARNING: these views run with its rights, so they don't work any more: {found[1] if found else error.text}")


def users_of(grants):
    """{SQL user: (its profile, its rights)}"""
    found = {}
    for database in grants["databases"]:
        for user in database.get("readWrite", []):
            found.setdefault(user, [])
            found[user].append(f"{OWN} ON {database['name']}.*")
        for user in database.get("read", []):
            found.setdefault(user, [])
            found[user].append(f"SELECT ON {database['name']}.*")
    return {user: ("application" if any("INSERT" in right for right in rights) else "reader", rights) for user, rights in found.items()}


def ensure_lake(server, tenant, lake, settings, secret):
    """On each server by itself: ON CLUSTER would leave the secret in Keeper, where others can read it."""
    credential = text(f"{settings['client']}:{secret}")
    server.run(f"CREATE DATABASE IF NOT EXISTS {lake['database']} ENGINE = DataLakeCatalog({text(settings['url'])}) SETTINGS catalog_type = 'rest', "
               f"warehouse = {text(lake['catalog'])}, vended_credentials = 1, oauth_server_uri = {text(settings['tokens'])}, auth_scope = 'microprofile-jwt', "
               f"catalog_credential = {credential} COMMENT {text(f'Tenant {tenant}')}", [secret])
    server.run(f"ALTER DATABASE {lake['database']} MODIFY SETTING catalog_credential = {credential}", [secret])


def connect(url):
    env = os.environ
    server = ClickHouse(url, env["CLICKHOUSE_USER"], env["CLICKHOUSE_PASSWORD"], env.get("CA_FILE"))
    wait(f"signing in to {url}", lambda: server.run("SELECT 1"))
    return server


def each(server):
    """Every server of the cluster by itself."""
    address = urllib.parse.urlsplit(os.environ["CLICKHOUSE_URL"])
    return [connect(f"{address.scheme}://{host}:{address.port}") for host in
            server.run("SELECT DISTINCT host_name FROM system.clusters WHERE cluster = 'default' ORDER BY host_name FORMAT TabSeparatedRaw")]


def password_of(user):
    path = pathlib.Path(os.environ.get("PASSWORDS", "/passwords")) / user
    return wait(f"the password of {user}", lambda: path.read_text(encoding="utf-8").strip() or _no(path))


def _no(path):
    raise Failed(f"{path} is empty")


def apply(grants, server=None, replicas=None):
    server = server or connect(os.environ["CLICKHOUSE_URL"])
    tenant, role = grants["tenant"], name_of(grants["tenant"])
    grafana, lakes = f"{role}_grafana", grants["lakes"] if grants["grafana"] else []
    users = users_of(grants)
    if grants["grafana"]:
        users[grafana] = ("reader", [f"SELECT ON {name}.*" for name in [item["name"] for item in grants["databases"]] + [lake["database"] for lake in lakes]])
    check_owner(server, tenant, [item["name"] for item in grants["databases"]] + [lake["database"] for lake in lakes], users)
    databases, old_lakes, old_users = owned(server, tenant)

    for user in old_users:  # first what goes, so that a mistake further down can't keep it
        if user not in users:
            remove_user(server, user)
    for name in databases:
        if name not in [item["name"] for item in grants["databases"]]:
            log(f"  the database {name} isn't in the document. It is still there, and nobody can use it")

    for item in grants["databases"]:
        if item["name"] not in databases:
            server.run(f"CREATE DATABASE IF NOT EXISTS {item['name']} ON CLUSTER default ENGINE = Replicated COMMENT {text(f'Tenant {tenant}')}")
            log(f"+ the database {item['name']}")
    if users:
        server.run(f"CREATE ROLE IF NOT EXISTS {role}")
    for user, (profile, rights) in users.items():
        ensure_user(server, tenant, user, password_of(user), profile, rights)
        log(f"  the SQL user {user}: {', '.join(right.split()[-1] + (' (read and write)' if 'INSERT' in right else ' (read)') for right in rights)}")
    if grants["grafana"]:
        # As for the platform's own readers: all of a tenant's people ask as one user.
        server.run(f"CREATE QUOTA IF NOT EXISTS {grafana}")
        server.run(f"ALTER QUOTA {grafana} FOR INTERVAL 1 hour MAX queries = 10000, execution_time = 1800 TO {grafana}")

    gone = [name for name in old_lakes if name not in [lake["database"] for lake in lakes]]
    if not lakes and not gone:
        return
    for replica in replicas or each(server):
        for name in gone:
            replica.run(f"DROP DATABASE IF EXISTS {name}")
            log(f"- the database {name}, which showed a catalog of Polaris. The catalog is still there")
        for lake in lakes:
            ensure_lake(replica, tenant, lake, grants["polaris"], pathlib.Path(os.environ.get("LAKE_SECRET", "/lake/oidc-client-secret")).read_text(encoding="utf-8").strip())
            log(f"  the database {lake['database']}: the catalog {lake['catalog']} of Polaris")


def show(grants, server=None):
    server = server or connect(os.environ["CLICKHOUSE_URL"])
    databases, _, users = owned(server, grants["tenant"])
    for name in databases:
        tables = server.run(f"SELECT name, ifNull(total_rows, 0) FROM system.tables WHERE database = {text(name)} AND NOT startsWith(name, '.inner') ORDER BY name FORMAT TabSeparatedRaw")
        log(f"the database {name} in ClickHouse, with {len(tables)} tables{': ' if tables else ''}"
            + ", ".join("{} ({} rows)".format(*line.split("\t")) for line in tables[:20]) + (", ..." if len(tables) > 20 else ""))
    if users:
        log(f"its SQL users: {', '.join(users)}")


def delete(grants, server=None, replicas=None):
    server, tenant = server or connect(os.environ["CLICKHOUSE_URL"]), grants["tenant"]
    databases, lakes, users = owned(server, tenant)
    for replica in (replicas or each(server)) if lakes else []:
        for name in lakes:
            replica.run(f"DROP DATABASE IF EXISTS {name}")
    for name in databases:
        server.run(f"DROP DATABASE IF EXISTS {name} ON CLUSTER default SYNC")
        log(f"deleted the database {name}")
    for user in users:
        server.run(f"DROP USER IF EXISTS {user}")
        log(f"deleted the SQL user {user}")
    server.run(f"DROP QUOTA IF EXISTS {name_of(tenant)}_grafana")
    server.run(f"DROP ROLE IF EXISTS {name_of(tenant)}")


if __name__ == "__main__":
    run({"apply": apply, "list": show, "delete": delete})
