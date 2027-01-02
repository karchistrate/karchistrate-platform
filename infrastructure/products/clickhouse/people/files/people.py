"""The SQL users of people (../Chart.yaml). Only the standard library.

PEOPLE is the list from the settings: [{"name": "ann", "admin": true}]. The password of each is a file in /passwords.

Each of these users has the role platform_people, which has no rights (10-platform.sql of the access job). By it this job finds
those that left the list, and drops them. It never changes a user without that role.

Everyone signs in as a reader. Who has `admin` can switch that on for a session: SET ROLE clickhouse_admin.
"""
import json
import os
import pathlib
import re
import ssl
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

MARK = "platform_people"
# Unknown settings profile, user or role; a role that isn't granted. Each connection may reach another server, which learns from
# Keeper a moment later what the first one did.
NOT_THERE_YET = re.compile(r"^Code: (180|192|511|512)\.")
DEFINER = "Code: 630."


class Failed(Exception):
    pass


def log(text):
    print(text, flush=True)


def literal(value):
    return "'" + value.replace("\\", "\\\\").replace("'", "\\'") + "'"


class ClickHouse:
    def __init__(self, url, user, password, ca):
        self.url = f"{url.rstrip('/')}/?wait_end_of_query=1"
        self.headers = {"X-ClickHouse-User": user, "X-ClickHouse-Key": password, "Content-Type": "text/plain; charset=utf-8"}
        self.open = urllib.request.build_opener(urllib.request.HTTPSHandler(context=ssl.create_default_context(cafile=ca))).open

    def run(self, statement, secret=None):
        """Its lines. What goes wrong is said without the secret."""
        for attempt in range(21):
            try:
                with self.open(urllib.request.Request(self.url, statement.encode(), self.headers, method="POST"), timeout=60) as answer:
                    return answer.read().decode().split("\n")[:-1]
            except urllib.error.HTTPError as error:
                said = error.read().decode(errors="replace").strip()[:2000]
            if attempt == 20 or not NOT_THERE_YET.match(said):
                raise Failed(said.replace(literal(secret)[1:-1], "***").replace(secret, "***") if secret else said)
            time.sleep(0.5)

    def wait(self, seconds):
        deadline = time.monotonic() + seconds
        while True:
            try:
                return self.run("SELECT 1")
            except (Failed, OSError) as error:
                if time.monotonic() > deadline:
                    raise Failed(f"no sign-in within {seconds} s: {error}") from None
                log(f"waiting for ClickHouse: {str(error)[:200]}")
                time.sleep(5)


def ensure(server, name, admin, password):
    # With DEFAULT ROLE, CREATE also grants the role. So there is never a user without it, whenever this stops.
    server.run(f"CREATE USER IF NOT EXISTS {name} IDENTIFIED WITH sha256_password BY {literal(password)} DEFAULT ROLE {MARK}", password)
    server.run(f"GRANT {MARK}, clickhouse_reader{', clickhouse_admin' if admin else ''} TO {name} WITH REPLACE OPTION")
    # The setting lists the tables of `lakehouse` in the navigator of DBeaver. ClickHouse hides them by default.
    server.run(f"ALTER USER {name} IDENTIFIED WITH sha256_password BY {literal(password)} HOST ANY DEFAULT ROLE clickhouse_reader "
               "SETTINGS show_data_lake_catalogs_in_system_tables = 1", password)
    log(f"{name}: reader{', and may switch to clickhouse_admin' if admin else ''}")


def remove(server, name):
    """First its rights, so that they are gone in any case, also those that somebody granted by hand."""
    server.run(f"GRANT {MARK} TO {name} WITH REPLACE OPTION")
    server.run(f"REVOKE ALL ON *.* FROM {name}")
    server.run(f"ALTER USER {name} HOST NONE")
    try:
        server.run(f"DROP USER IF EXISTS {name}")
        log(f"- {name}")
    except Failed as error:
        if DEFINER not in str(error):
            raise
        log(f"- {name}: no rights and no sign-in any more. WARNING: these views ran with its rights, so they don't work now. Make them "
            f"again as somebody else, and the next run drops the user: {error}")


def main():
    env = os.environ
    people = {person["name"]: bool(person.get("admin")) for person in json.loads(env["PEOPLE"])}
    try:
        passwords = {name: pathlib.Path("/passwords", name).read_text(encoding="utf-8").strip() for name in people}
        if empty := [name for name, password in passwords.items() if not password]:
            raise Failed(f"no password for {', '.join(empty)}")
        server = ClickHouse(env["CLICKHOUSE_URL"], env["CLICKHOUSE_USER"], env["CLICKHOUSE_PASSWORD"], env.get("CA_FILE", "/ca/ca.crt"))
        server.wait(int(env.get("WAIT_SECONDS", "300")))
        ours = set(server.run(f"SELECT user_name FROM system.role_grants WHERE granted_role_name = '{MARK}' AND user_name IS NOT NULL FORMAT TabSeparatedRaw"))
        others = (set(server.run("SELECT name FROM system.users FORMAT TabSeparatedRaw")) & set(people)) - ours
        for name in sorted(ours - set(people)):
            remove(server, name)
        for name in sorted(set(people) - others):
            ensure(server, name, people[name], passwords[name])
        if others: # last, so that nobody who left the list keeps the access because of this
            raise Failed(f"there is an SQL user {', '.join(sorted(others))} already that this job didn't make. It is as it was, and everybody else is "
                         "done. Choose another name in the settings. Or, if it is the same person's from before, drop it: platforms/clickhouse/README.md §14")
    except (Failed, OSError) as error:
        log(f"FAILED: {error}")
        return 1
    log(f"done: {len(people)} people")
    return 0


if __name__ == "__main__":
    sys.exit(main())
