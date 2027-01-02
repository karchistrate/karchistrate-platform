#!/usr/bin/env python3
"""Test the jobs that give a tenant its data grants, and take them away again (docs/adr/0017), against the real products.

  test-grants.py [buckets] [opensearch] [polaris] [clickhouse] [grafana]
      Without a name: all of them, at the same time. About two minutes, once the images are there

Each test starts its product in a container, renders the chart platform-tenant for two dummy tenants, and runs the jobs as the chart
has them: the same script, command, user, read-only file system and addresses. Then it asks the product as the tenants would: each
grant works for its own tenant, is refused for the other one, and is gone after it was taken out of the document. OpenSearch,
ClickHouse and Grafana run with the configuration that the root Application renders for kind: roles, limits, sign-in.

What needs Kubernetes isn't here: the copies of the secrets, the network and Argo CD (scripts/staging/tenancy-test.sh).
Needs docker, helm, yq, openssl and the AWS CLI. It touches only its own containers and networks, grants-test-*, and removes them.
"""
import base64
import concurrent.futures
import hashlib
import json
import os
import re
import shutil
import ssl
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from http.client import HTTPConnection

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "../.."))
REGISTRY = "registry.example.test/platform"
DOMAIN = "kind.example.test"
IMAGES = {
    "python": "docker.io/library/python:3.13-slim", "rc": "docker.io/rustfs/rc:v0.1.38", "rustfs": "docker.io/rustfs/rustfs:1.0.7",
    "polaris": "docker.io/apache/polaris:1.8.0", "clickhouse": "docker.io/clickhouse/clickhouse-server:26.8",
    "grafana": "docker.io/grafana/grafana:13.3.1", "opensearch": "docker.io/opensearchproject/opensearch:3.9.0",
}
IMAGES = {name: os.environ.get(f"{name.upper()}_IMAGE", image) for name, image in IMAGES.items()}
A, B = "tenancy-test-a", "tenancy-test-b"


def run(*args, stdin=None, check=True, timeout=120, env=None):
    out = subprocess.run(args, input=stdin, capture_output=True, text=True, check=False, timeout=timeout, env=env)
    if check and out.returncode:
        raise RuntimeError(f"{' '.join(args[:6])}...: {(out.stderr.strip() or out.stdout.strip())[-1500:]}")
    return out


def documents(text):
    lines = run("yq", "-o", "json", "-I", "0", ".", stdin=text).stdout.splitlines()
    return [json.loads(line) for line in lines if line.strip() not in ("", "null")]


def document(tenant, prefix, **grants):
    return {"apiVersion": "config.autonomous.karchistrate.dev/v1alpha1", "kind": "Tenant", "metadata": {"name": tenant}, "spec": {
        "description": "A dummy of test-grants.py", "environment": "kind",
        "sources": [{"repoURL": "https://example.test/x.git", "revision": "main", "units": ["apps/*"]}],
        "grants": {"autonomy": "A0", "keycloak": {"clients": [prefix], "roles": [{"name": f"{prefix}reader", "description": "x"}],
                                                  "groups": [{"name": f"{prefix}readers", "roles": [f"{prefix}reader"]}]},
                   "opensearch": {"indexPatterns": [f"{prefix}*"]},
                   "namespaces": {"prefixes": [prefix], "names": [{"name": f"{prefix}ok"}, {"name": f"{prefix}other"}],
                                  "quota": {"pods": 1, "cpu": "1", "memory": "1Gi", "storage": "0"}}, **grants}}}


class Test:
    """One product: its containers, its jobs and what came of it."""

    def __init__(self, name):
        self.name, self.lines, self.failed, self.passed = name, [], 0, 0
        self.network = f"grants-test-{name}-{os.getpid()}"
        self.folder = tempfile.mkdtemp(prefix="grants-test-")
        os.chmod(self.folder, 0o755)
        self.containers, self.secrets, self.mounts = [], {}, {}
        run("docker", "network", "create", self.network)

    def __enter__(self):
        return self

    def __exit__(self, *_):
        if self.containers:
            run("docker", "rm", "-f", "-v", *self.containers, check=False)
        run("docker", "network", "rm", self.network, check=False)
        shutil.rmtree(self.folder, ignore_errors=True)

    def check(self, what, good, got=""):
        self.passed, self.failed = self.passed + bool(good), self.failed + (not good)
        self.lines.append(f"  {'ok   ' if good else 'FAIL '} {what}{'' if good else f': {str(got)[:400]}'}")

    def write(self, path, content, mode=0o644):
        path = f"{self.folder}/{path}"
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8") as file:
            file.write(content)
        os.chmod(path, mode)
        return path

    def certificate(self, *names):
        """A CA, and one certificate for these names. Both only for this run."""
        where = f"{self.folder}/tls"
        os.makedirs(where, exist_ok=True)
        run("openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2", "-subj", "/CN=grants-test", "-keyout", f"{where}/ca.key", "-out", f"{where}/ca.crt",
            "-addext", "basicConstraints=critical,CA:TRUE", "-addext", "keyUsage=critical,keyCertSign")
        run("openssl", "req", "-newkey", "rsa:2048", "-nodes", "-subj", f"/CN={names[0]}", "-keyout", f"{where}/tls.key", "-out", f"{where}/tls.csr")
        extensions = self.write("tls/ext", "authorityKeyIdentifier=keyid\nsubjectAltName=IP:127.0.0.1," + ",".join(f"DNS:{name}" for name in names))
        run("openssl", "x509", "-req", "-days", "2", "-in", f"{where}/tls.csr", "-CA", f"{where}/ca.crt", "-CAkey", f"{where}/ca.key", "-CAcreateserial", "-extfile", extensions, "-out", f"{where}/tls.crt")
        os.chmod(f"{where}/tls.key", 0o644)
        self.mounts["ca"] = where
        return where

    def start(self, name, image, *args, alias=(), port=None, command=()):
        """A container in the background. Returns the port on this machine."""
        container = f"{self.network}-{name}"
        self.containers.append(container)
        run("docker", "run", "-d", "--name", container, "--network", self.network, *[part for item in alias for part in ("--network-alias", item)],
            *(["-p", f"127.0.0.1::{port}"] if port else []), *args, image, *command, timeout=600)
        return int(run("docker", "port", container, str(port)).stdout.split(":")[-1]) if port else None

    def render(self, tenant, products):
        """What Argo CD would apply: {(kind, name): object}"""
        values = self.write(f"values-{time.monotonic_ns()}.json", json.dumps({"part": "delivery", "environment": "kind", "domain": DOMAIN, "registry": REGISTRY,
                                                                           "snapshots": "gs://x/", "products": products, "tenant": tenant}))
        return self.template("t", "infrastructure/charts/platform-tenant", values)

    def template(self, release, chart, values):
        text = run("helm", "template", release, f"{ROOT}/{chart}", "-f", values).stdout
        return {(item["kind"], item["metadata"]["name"]): item for item in documents(text)}

    def applications(self, *tenants, settings=None):
        """What the root Application has for the products: {name of the Application: its Helm values}"""
        settings = self.write(f"root-{time.monotonic_ns()}.json", json.dumps({"global": {"settings": {"domain": DOMAIN, "registry": REGISTRY, **(settings or {})}},
                              "applicationSets": {"products": ["clickhouse", "monitoring", "opensearch", "polaris"], "tenants": tenants}}))
        env = {key: value for key, value in os.environ.items() if key != "SETTINGS_FILE"}
        sets = documents(run(f"{ROOT}/scripts/staging/render-apps.sh", "sets", "kind", settings, env=env).stdout)
        return {element["name"]: element["sources"][0]["helm"].get("valuesObject", {}) for item in sets if item["kind"] == "ApplicationSet"
                for generator in item["spec"]["generators"] for element in generator["list"]["elements"] if "helm" in element["sources"][0]}

    def job(self, tenant, grant, products, action="apply", env=(), expected=0):
        """Run one job as the chart has it. Returns what it said."""
        return self.run_job(self.render(tenant, products), f"tenant-{tenant['metadata']['name']}-{grant}", [f"ACTION={action}", *env], expected)

    def run_job(self, objects, name, env=(), expected=0):
        pod = objects["Job", name]["spec"]["template"]["spec"]
        container, security = pod["containers"][0], pod["securityContext"]
        folder = tempfile.mkdtemp(dir=self.folder)
        os.chmod(folder, 0o755)
        mounts, places = [], {mount["name"]: mount["mountPath"] for mount in container["volumeMounts"]}
        for volume in pod["volumes"]:
            if "emptyDir" in volume:
                continue
            if "configMap" in volume and ("ConfigMap", volume["configMap"]["name"]) in objects:
                source = f"{folder}/{volume['name']}"
                for key, text in objects["ConfigMap", volume["configMap"]["name"]]["data"].items():
                    self.write(f"{os.path.relpath(source, self.folder)}/{key}", text)
            else:
                source = self.mounts[volume["name"]]
            mounts += ["-v", f"{source}:{places[volume['name']]}:ro"]
        variables = []
        for item in container["env"]:
            value = item.get("value")
            if value is None:
                reference = item["valueFrom"]["secretKeyRef"]
                value = self.secrets[f"{reference['name']}/{reference['key']}"]
            variables += ["-e", f"{item['name']}={value}"]
        image = IMAGES[re.sub(r":.*", "", container["image"].removeprefix(f"{REGISTRY}/"))]
        out = run("docker", "run", "--quiet", "--rm", "--network", self.network, "--read-only", "--tmpfs", "/tmp", "--cap-drop", "ALL", "--security-opt", "no-new-privileges",
                  "-u", f"{security['runAsUser']}:{security['runAsGroup']}", *mounts, *variables,
                  *[part for item in env for part in ("-e", item)], "--entrypoint", container["command"][0], image, *container["command"][1:], check=False, timeout=400)
        said = (out.stdout + out.stderr).strip()
        if out.returncode != expected:
            raise RuntimeError(f"the job {name} ({', '.join(env)}) ended with {out.returncode}, not {expected}:\n{said[-2000:]}")
        for secret in self.secrets.values():
            if len(secret) > 8 and secret in said:
                raise RuntimeError(f"the job {name} ({', '.join(env)}) shows a secret")
        return said


def http(method, url, headers=None, body=None, form=None, raw=None, ca=None, timeout=30):
    """(status, text)"""
    data = raw if raw is not None else urllib.parse.urlencode(form).encode() if form is not None else json.dumps(body).encode() if body is not None else None
    headers = {**({"Content-Type": "application/x-www-form-urlencoded" if form is not None else "application/json"} if data else {}), **(headers or {})}
    # ca=False: a certificate that the image brings, for other names.
    context = ssl._create_unverified_context() if ca is False else ssl.create_default_context(cafile=ca) if ca else None
    try:
        with urllib.request.urlopen(urllib.request.Request(url, data, headers, method=method), timeout=timeout, context=context) as answer:
            return answer.status, answer.read().decode(errors="replace")
    except urllib.error.HTTPError as error:
        return error.code, error.read().decode(errors="replace")
    except OSError as error:
        return 0, str(error)


def until(what, attempt, seconds=90):
    deadline = time.monotonic() + seconds
    while not (got := attempt()):
        if time.monotonic() > deadline:
            raise RuntimeError(f"{what}: not within {seconds} s")
        time.sleep(0.5)
    return got


# --- buckets --------------------------------------------------------------------
# The issuer of the cluster's ServiceAccount tokens, with its keys.
ISSUER = '''
import http.server, ssl, sys
class Handler(http.server.SimpleHTTPRequestHandler):
    extensions_map = {"": "application/json"}
    def log_message(self, *_): pass
import os; os.chdir("/www")
server = http.server.ThreadingHTTPServer(("", 443), Handler)
context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); context.load_cert_chain("/tls/tls.crt", "/tls/tls.key")
server.socket = context.wrap_socket(server.socket, server_side=True); server.serve_forever()
'''


def b64(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def service_accounts(test, tls, name):
    """The cluster's issuer at https://<name>. Returns what makes a token for a ServiceAccount, as kubelet puts it into a pod."""
    issuer = "https://kubernetes.default.svc.cluster.local"
    numbers = run("openssl", "rsa", "-in", f"{tls}/tls.key", "-noout", "-modulus").stdout.strip().split("=")[1]
    keys = json.dumps({"keys": [{"kty": "RSA", "alg": "RS256", "use": "sig", "kid": "k", "e": "AQAB", "n": b64(bytes.fromhex(numbers))}]})
    test.write("www/.well-known/openid-configuration", json.dumps({"issuer": issuer, "jwks_uri": f"{issuer}/openid/v1/jwks", "authorization_endpoint": f"{issuer}/a", "token_endpoint": f"{issuer}/t",
               "response_types_supported": ["id_token"], "subject_types_supported": ["public"], "id_token_signing_alg_values_supported": ["RS256"]}))
    test.write("www/openid/v1/jwks", keys)
    test.start("issuer", IMAGES["python"], "-v", f"{test.folder}/www:/www:ro", "-v", f"{tls}:/tls:ro", alias=[name], command=["python3", "-c", ISSUER])

    def token(namespace, account, audience):
        head, now = b64(json.dumps({"alg": "RS256", "kid": "k", "typ": "JWT"}).encode()), int(time.time())
        body = b64(json.dumps({"iss": issuer, "aud": [audience], "sub": f"system:serviceaccount:{namespace}:{account}", "iat": now, "nbf": now, "exp": now + 3600}).encode())
        signature = subprocess.run(["openssl", "dgst", "-sha256", "-sign", f"{tls}/tls.key"], input=f"{head}.{body}".encode(), capture_output=True, check=True).stdout
        return f"{head}.{body}.{b64(signature)}"
    return issuer, token


def buckets(test):
    tls = test.certificate("rustfs-svc.rustfs.svc.cluster.local", "kubernetes.default.svc.cluster.local")
    shutil.copy(f"{tls}/tls.crt", test.write("rustfs/rustfs_cert.pem", ""))
    shutil.copy(f"{tls}/tls.key", test.write("rustfs/rustfs_key.pem", ""))
    shutil.copy(f"{tls}/ca.crt", test.write("rustfs/public.crt", ""))
    issuer, token = service_accounts(test, tls, "kubernetes.default.svc.cluster.local")
    test.secrets = {"rustfs-root-credentials/RUSTFS_ACCESS_KEY": "root-access-key", "rustfs-root-credentials/RUSTFS_SECRET_KEY": "root-secret-key"}
    provider = {"ENABLE": "on", "CONFIG_URL": issuer, "CLIENT_ID": "rustfs-sts", "HIDE_FROM_UI": "on", "CLAIM_NAME": "sub"}  # as in rustfs-values.yaml
    port = test.start("rustfs", IMAGES["rustfs"], "-v", f"{test.folder}/rustfs:/opt/tls:ro", "-e", "RUSTFS_TLS_PATH=/opt/tls", "-e", f"RUSTFS_OUTBOUND_ALLOW_ORIGINS={issuer}",
                      *[part for key, value in provider.items() for part in ("-e", f"RUSTFS_IDENTITY_OPENID_{key}_k8s={value}")],
                      "-e", "RUSTFS_ACCESS_KEY=root-access-key", "-e", "RUSTFS_SECRET_KEY=root-secret-key", alias=["rustfs-svc.rustfs.svc.cluster.local"], port=9000)
    url, ca = f"https://127.0.0.1:{port}", f"{tls}/ca.crt"

    def sign_in(namespace, account):
        """What the AWS SDK of a pod does with the token of its ServiceAccount."""
        status, text = http("POST", url, form={"Action": "AssumeRoleWithWebIdentity", "Version": "2011-06-15", "RoleArn": "arn:aws:iam::000000000000:role/x", "RoleSessionName": "x",
                                               "WebIdentityToken": token(namespace, account, "rustfs-sts")}, ca=ca)
        found = {key: re.search(f"<{key}>(.*?)</{key}>", text) for key in ("AccessKeyId", "SecretAccessKey", "SessionToken")}
        return {key: match[1] for key, match in found.items()} if status == 200 and all(found.values()) else None

    def s3(who, *args):
        """ok, denied or what else S3 said"""
        if not who:
            return "no sign-in"
        env = {**os.environ, "AWS_ACCESS_KEY_ID": who["AccessKeyId"], "AWS_SECRET_ACCESS_KEY": who["SecretAccessKey"], "AWS_SESSION_TOKEN": who.get("SessionToken", ""), "AWS_REGION": "us-east-1",
               "AWS_MAX_ATTEMPTS": "1", "AWS_CONFIG_FILE": "/dev/null", "AWS_SHARED_CREDENTIALS_FILE": "/dev/null"}
        if not env["AWS_SESSION_TOKEN"]:
            del env["AWS_SESSION_TOKEN"]
        out = run("aws", "--endpoint-url", url, "--ca-bundle", ca, "s3api", *args, check=False, env=env)
        return "ok" if not out.returncode else "denied" if "AccessDenied" in out.stderr or "Forbidden" in out.stderr else out.stderr.strip()

    products, nothing = ["rustfs", "keycloak"], ("denied", "no sign-in")
    doc_a = document(A, "tt-a-", buckets=[{"name": "tt-a-files", "readWrite": ["tt-a-ok/writer"], "read": ["tt-a-ok/reader"]}, {"name": "tt-a-more", "readWrite": ["tt-a-ok/writer"]}])
    doc_b = document(B, "tt-b-", buckets=[{"name": "tt-b-files", "readWrite": ["tt-b-ok/writer"]}])
    test.job(doc_a, "buckets", products)
    test.job(doc_b, "buckets", products)
    file = test.write("file", "hello")
    writer, reader, other = sign_in("tt-a-ok", "writer"), sign_in("tt-a-ok", "reader"), sign_in("tt-b-ok", "writer")
    test.check("its ServiceAccount signs in", writer and reader and other)
    test.check("and writes into its buckets", {s3(writer, "put-object", "--bucket", name, "--key", "x", "--body", file) for name in ("tt-a-files", "tt-a-more")} == {"ok"})
    test.check("the one that reads reads", s3(reader, "head-object", "--bucket", "tt-a-files", "--key", "x") == "ok")
    test.check("and writes nothing", s3(reader, "put-object", "--bucket", "tt-a-files", "--key", "y", "--body", file) == "denied")
    test.check("nor reads the bucket that it doesn't have", s3(reader, "head-object", "--bucket", "tt-a-more", "--key", "x") in ("denied", "ok") and s3(reader, "list-objects-v2", "--bucket", "tt-a-more") == "denied")
    test.check("the other tenant's account gets nothing", {s3(other, "list-objects-v2", "--bucket", "tt-a-files"), s3(other, "get-object", "--bucket", "tt-a-files", "--key", "x", f"{test.folder}/out"),
                                                          s3(other, "put-object", "--bucket", "tt-a-files", "--key", "z", "--body", file), s3(other, "delete-object", "--bucket", "tt-a-files", "--key", "x")} == {"denied"})
    test.check("a ServiceAccount that isn't in the document gets nothing", s3(sign_in("tt-a-ok", "default"), "list-objects-v2", "--bucket", "tt-a-files") in nothing)
    test.check("nobody makes a bucket", s3(writer, "create-bucket", "--bucket", "tt-a-extra") == "denied")

    # The account of a database (docs/adr/0016), and the folders of its generations.
    doc_db = document(A, "tt-a-", buckets=[*doc_a["spec"]["grants"]["buckets"], {"name": "tt-a-db", "databases": ["tt-a-ok/orders"]}])
    test.job(doc_db, "buckets", products)
    orders = sign_in("tt-a-ok", "orders")
    keys = ("orders-g1/base/20270101T000000/backup.info", "orders-g1/wals/0000000100000000/000000010000000000000001.gz", "orders-g10/base/20270102T000000/backup.info", "orders-g2/wals/x")
    test.check("the account of a database writes its backups, and deletes old ones", {s3(orders, "put-object", "--bucket", "tt-a-db", "--key", key, "--body", file) for key in (*keys, "x")}
               == {s3(orders, "delete-object", "--bucket", "tt-a-db", "--key", "x")} == {"ok"})
    test.check("and gets nothing else", s3(orders, "list-objects-v2", "--bucket", "tt-a-files") == "denied" and s3(writer, "list-objects-v2", "--bucket", "tt-a-db") == "denied")
    said = test.job(doc_db, "buckets", products, "folder", ["FOLDER=tt-a-db/orders-g1/"])
    test.check("a folder: what is in it, and not in its neighbour", "has 2 objects, 1 MiB" in said and "a base backup: 20270101T000000" in said and "20270102" not in said, said)
    for folder in ("tt-a-db/", "tt-a-db", "tt-b-files/x/", "tt-a-db/../tt-b-files/", "tt-a-db//", "/tt-a-db/orders-g1/", "lakehouse/tenants/"):
        said = test.job(doc_db, "buckets", products, "delete-folder", [f"FOLDER={folder}"], expected=1)
        test.check(f"delete-folder refuses {folder}", "FAILED: " in said, said)
    said = test.job(doc_db, "buckets", products, "delete-folder", ["FOLDER=tt-a-db/orders-g1/"])
    got = [s3(orders, "head-object", "--bucket", "tt-a-db", "--key", key) == "ok" for key in keys]
    test.check("delete-folder deletes this one, and no other", got == [False, False, True, True] and "deleted the folder tt-a-db/orders-g1/" in said, (got, said))
    used = lambda folder: run("bash", "-c", f"source {ROOT}/scripts/lib/tenants.sh; _folder_used dev s3://tt-a-db/ {folder}; _folder_used dev s3://tt-a-nothing/deep {folder}", env={**os.environ,
                              "AWS_ENDPOINT_URL": url, "AWS_CA_BUNDLE": ca, "AWS_ACCESS_KEY_ID": "root-access-key", "AWS_SECRET_ACCESS_KEY": "root-secret-key", "AWS_REGION": "us-east-1"}).stdout.split()
    test.check("the check for names that were used before sees it over S3, too", [used("orders-g1"), used("orders-g2")] == [["no", "no"], ["yes", "no"]], (used("orders-g1"), used("orders-g2")))
    test.check("then it is empty", "is empty" in test.job(doc_db, "buckets", products, "folder", ["FOLDER=tt-a-db/orders-g1/"]))
    s3({"AccessKeyId": "root-access-key", "SecretAccessKey": "root-secret-key"}, "delete-objects", "--bucket", "tt-a-db", "--delete", json.dumps({"Objects": [{"Key": key} for key in keys]}))
    s3({"AccessKeyId": "root-access-key", "SecretAccessKey": "root-secret-key"}, "delete-bucket", "--bucket", "tt-a-db")

    doc_a["spec"]["grants"]["buckets"] = [{"name": "tt-a-files", "readWrite": ["tt-a-ok/reader"]}]
    said = test.job(doc_a, "buckets", products)
    test.check("out of the document: what it signed in with before is worth nothing", s3(writer, "list-objects-v2", "--bucket", "tt-a-files") == "denied", s3(writer, "list-objects-v2", "--bucket", "tt-a-files"))
    test.check("and it can't get in again", s3(sign_in("tt-a-ok", "writer"), "list-objects-v2", "--bucket", "tt-a-files") in nothing)
    test.check("the other one may write now", s3(sign_in("tt-a-ok", "reader"), "put-object", "--bucket", "tt-a-files", "--key", "y", "--body", file) == "ok")
    test.check("the bucket that went is still there, and the job says so", "the bucket tt-a-more isn't in the document" in said, said)
    test.check("the other tenant's account goes on working", s3(other, "put-object", "--bucket", "tt-b-files", "--key", "x", "--body", file) == "ok")
    said = test.job(doc_a, "buckets", products, "list")
    test.check("list names both buckets", "tt-a-files in RustFS, with 2 objects" in said and "tt-a-more in RustFS, with 1 objects" in said and "tt-b" not in said, said)
    del doc_a["spec"]["grants"]["buckets"]
    test.job(doc_a, "buckets", products)
    test.check("without the grant, nobody gets in", s3(sign_in("tt-a-ok", "reader"), "list-objects-v2", "--bucket", "tt-a-files") in nothing)
    root = {"AccessKeyId": "root-access-key", "SecretAccessKey": "root-secret-key"}
    s3(root, "create-bucket", "--bucket", "lakehouse")
    for key in ("tenants/tt-a-lake/x", "tenants/tt-a-lake/sales/y", "tenants/tt-a-more/x", "tenants/tt-b-lake/x", "warehouse/tt-a-lake/x"):
        s3(root, "put-object", "--bucket", "lakehouse", "--key", key, "--body", file)
    said = test.job(doc_a, "buckets", products, "delete")
    got = [s3(root, "head-bucket", "--bucket", "tt-a-files"), *[s3(root, "head-object", "--bucket", "lakehouse", "--key", f"tenants/{key}") for key in ("tt-a-lake/x", "tt-a-lake/sales/y", "tt-a-more/x")]]
    test.check("delete takes its buckets and the files of its catalogs", "ok" not in got, (got, said))
    got = [s3(root, "head-object", "--bucket", "tt-b-files", "--key", "x"), *[s3(root, "head-object", "--bucket", "lakehouse", "--key", key) for key in ("tenants/tt-b-lake/x", "warehouse/tt-a-lake/x")]]
    test.check("and nothing else", got == ["ok"] * 3, (got, said))


# --- polaris ----------------------------------------------------------------------
SCHEMA = {"type": "struct", "schema-id": 0, "fields": [{"id": 1, "name": "x", "required": False, "type": "long"}]}


def lakehouse(test):
    """Polaris with its storage. Returns its address, the port of the storage, what asks Polaris, and what signs a client in."""
    test.secrets.update({"polaris-root-credentials/client-id": "root", "polaris-root-credentials/client-secret": "root-client-secret"})
    storage_port = test.start("rustfs", IMAGES["rustfs"], "-e", "RUSTFS_ACCESS_KEY=root-access-key", "-e", "RUSTFS_SECRET_KEY=root-secret-key", alias=["storage"], port=9000)
    port = test.start("polaris", IMAGES["polaris"], "-e", "POLARIS_BOOTSTRAP_CREDENTIALS=POLARIS,root,root-client-secret", "-e", "polaris.realm-context.realms=POLARIS",
                      "-e", "AWS_ACCESS_KEY_ID=polaris", "-e", "AWS_SECRET_ACCESS_KEY=polaris-secret-key", "-e", "AWS_REGION=us-east-1",
                      "-e", 'polaris.features."SUPPORTED_CATALOG_STORAGE_TYPES"=["S3"]', alias=["polaris.polaris.svc.cluster.local"], port=8181)
    url = f"http://127.0.0.1:{port}"
    setup = '''set -eu; export HOME=/tmp
until rc alias set root http://storage:9000 root-access-key root-secret-key >/dev/null 2>&1 && rc admin info cluster root >/dev/null 2>&1; do sleep 1; done
rc bucket create -p root/lakehouse
echo '{"Version": "2012-10-17", "Statement": [{"Effect": "Allow", "Action": ["s3:*"], "Resource": ["arn:aws:s3:::lakehouse", "arn:aws:s3:::lakehouse/*"]}]}' >/tmp/p.json
rc admin policy create root polaris-rw /tmp/p.json; rc admin user add root polaris polaris-secret-key; rc admin policy attach root polaris-rw --user polaris'''
    run("docker", "run", "--quiet", "--rm", "--network", test.network, "--entrypoint", "/bin/sh", IMAGES["rc"], "-c", setup)

    def sign_in(name, secret, scope):
        status, text = http("POST", f"{url}/api/catalog/v1/oauth/tokens", form={"grant_type": "client_credentials", "client_id": name, "client_secret": secret, "scope": scope})
        return json.loads(text)["access_token"] if status == 200 else None
    root = until("Polaris", lambda: sign_in("root", "root-client-secret", "PRINCIPAL_ROLE:ALL"))

    def ask(token, method, path, body=None, vended=False):
        status, text = http(method, f"{url}/api/{path}", {"Authorization": f"Bearer {token}", **({"X-Iceberg-Access-Delegation": "vended-credentials"} if vended else {})}, body)
        try:
            return status, json.loads(text) if text else {}
        except ValueError:
            return status, text

    def credentials(name):
        return ask(root, "POST", f"management/v1/principals/service-account-{name}/reset", {})[1]["credentials"]

    def client(name):
        """A token as Keycloak would give it to this client: with its own role, and no other one."""
        made = credentials(name)
        return sign_in(made["clientId"], made["clientSecret"], f"PRINCIPAL_ROLE:{name}")

    # What the platform's own job makes (products/polaris/config-job).
    ask(root, "POST", "management/v1/catalogs", {"catalog": {"type": "INTERNAL", "name": "lakehouse", "properties": {"default-base-location": "s3://lakehouse/warehouse"},
        "storageConfigInfo": {"storageType": "S3", "roleArn": "arn:aws:iam::000000000000:role/x", "region": "us-east-1", "endpoint": "http://storage:9000/", "stsEndpoint": "http://storage:9000",
                              "pathStyleAccess": True, "kmsUnavailable": True, "allowedLocations": ["s3://lakehouse/warehouse/"]}}})
    ask(root, "POST", "management/v1/principal-roles", {"principalRole": {"name": "lakehouse-admin"}})
    return root, storage_port, ask, client, credentials


def clickhouse_in_polaris(ask, root):
    ask(root, "POST", "management/v1/principal-roles", {"principalRole": {"name": "clickhouse"}})
    ask(root, "POST", "management/v1/principals", {"principal": {"name": "service-account-clickhouse"}})
    ask(root, "PUT", "management/v1/principals/service-account-clickhouse/principal-roles", {"principalRole": {"name": "clickhouse"}})


def polaris(test):
    root, storage_port, ask, client, _ = lakehouse(test)
    products = ["polaris", "keycloak", "clickhouse", "monitoring"]
    doc_a = document(A, "tt-a-", polaris={"catalogs": [{"name": "tt-a-lake", "readWrite": ["tt-a-sink"], "read": ["tt-a-report"]}, {"name": "tt-a-more", "readWrite": ["tt-a-sink"]}]}, grafana={"roles": ["tt-a-reader"]})
    doc_b = document(B, "tt-b-", polaris={"catalogs": [{"name": "tt-b-lake", "readWrite": ["tt-b-sink"]}]})
    said = test.job(document(A, "tt-a-"), "polaris", products)
    test.check("without the grant the job has nothing to do", said == "done", said)
    try:
        test.job(doc_a, "polaris", products)
        test.check("without ClickHouse's role it says what is missing", False)
    except RuntimeError as error:
        test.check("without ClickHouse's role it says what is missing", "Polaris has no principal role clickhouse yet" in str(error), error)
    clickhouse_in_polaris(ask, root)
    test.job(doc_a, "polaris", products)
    test.job(doc_b, "polaris", products)
    sink, report, other, clickhouse = client("tt-a-sink"), client("tt-a-report"), client("tt-b-sink"), client("clickhouse")

    def table(token, catalog, name, location=None):
        return ask(token, "POST", f"catalog/v1/{catalog}/namespaces/sales/tables", {"name": name, "schema": SCHEMA, "properties": {}, **({"location": location} if location else {})}, True)[0]

    def load(token, catalog, name="t"):
        return ask(token, "GET", f"catalog/v1/{catalog}/namespaces/sales/tables/{name}", vended=True)
    made = [ask(token, "POST", f"catalog/v1/{catalog}/namespaces", {"namespace": ["sales"], "properties": {}})[0] for token, catalog in ((sink, "tt-a-lake"), (sink, "tt-a-more"), (other, "tt-b-lake"))]
    made += [table(sink, "tt-a-lake", "t"), table(sink, "tt-a-more", "t"), table(other, "tt-b-lake", "t")]
    test.check("its client makes namespaces and tables in its catalogs", set(made) == {200}, made)
    status, loaded = load(sink, "tt-a-lake")
    place = loaded["metadata"]["location"] if status == 200 else loaded
    test.check("they are in the folder of the catalog", str(place).startswith("s3://lakehouse/tenants/tt-a-lake/"), place)
    commit = ask(sink, "POST", "catalog/v1/tt-a-lake/namespaces/sales/tables/t", {"requirements": [], "updates": [{"action": "set-properties", "updates": {"a": "b"}}]})
    test.check("it writes into a table", commit[0] == 200, commit)
    test.check("the client that reads reads, and writes nothing", (load(report, "tt-a-lake")[0], table(report, "tt-a-lake", "no"), load(report, "tt-a-more")[0]) == (200, 403, 403))
    test.check("the other tenant's client reads, lists and makes nothing", (load(other, "tt-a-lake")[0], ask(other, "GET", "catalog/v1/tt-a-lake/namespaces")[0], table(other, "tt-a-lake", "no")) == (403, 403, 403))
    test.check("ClickHouse reads for the tenant that has Grafana, and not for the other one", (load(clickhouse, "tt-a-lake")[0], table(clickhouse, "tt-a-lake", "no"), load(clickhouse, "tt-b-lake")[0]) == (200, 403, 403))
    places = [table(sink, "tt-a-lake", "no", f"s3://lakehouse/{place}") for place in ("tenants/tt-b-lake/sales/no", "tenants/tt-a-lake2/no", "warehouse/no", "tenants/tt-a-more/no")]
    test.check("it makes no table outside of its catalog's folder", all(status in (400, 403) for status in places), places)

    def widen(change):
        _, catalog = ask(root, "GET", "management/v1/catalogs/tt-a-lake")
        return ask(sink, "PUT", "management/v1/catalogs/tt-a-lake", {"currentEntityVersion": catalog["entityVersion"], **change(catalog)})[0]
    tries = [widen(lambda catalog: {"storageConfigInfo": {**catalog["storageConfigInfo"], "allowedLocations": ["s3://lakehouse/"]}}),
             widen(lambda catalog: {"properties": {**catalog["properties"], "polaris.config.allow.unstructured.table.location": "true"}}),
             ask(sink, "PUT", "management/v1/principal-roles/tt-a-report/catalog-roles/tt-a-lake", {"catalogRole": {"name": "tenant-writer"}})[0],
             ask(sink, "PUT", "management/v1/catalogs/tt-a-lake/catalog-roles/tenant-reader/grants", {"grant": {"type": "catalog", "privilege": "CATALOG_MANAGE_CONTENT"}})[0],
             ask(sink, "DELETE", "management/v1/catalogs/tt-a-lake")[0]]
    test.check("it doesn't change its catalog, nor who may use it", set(tries) == {403}, tries)

    def files(config, *args):
        """What the keys can do that Polaris gives out with a table."""
        env = {**os.environ, "AWS_ACCESS_KEY_ID": config["s3.access-key-id"], "AWS_SECRET_ACCESS_KEY": config["s3.secret-access-key"], "AWS_SESSION_TOKEN": config["s3.session-token"], "AWS_REGION": "us-east-1",
               "AWS_MAX_ATTEMPTS": "1", "AWS_CONFIG_FILE": "/dev/null", "AWS_SHARED_CREDENTIALS_FILE": "/dev/null"}
        out = run("aws", "--endpoint-url", f"http://127.0.0.1:{storage_port}", "s3api", *args, check=False, env=env)
        return "ok" if not out.returncode else "denied" if "AccessDenied" in out.stderr or "Forbidden" in out.stderr else out.stderr.strip()
    file, mine, theirs = test.write("file", "x"), load(sink, "tt-a-lake")[1]["config"], "tenants/tt-b-lake/sales/t/data/x"
    got = [files(mine, "put-object", "--bucket", "lakehouse", "--key", key, "--body", file) for key in (f"{place.removeprefix('s3://lakehouse/')}/data/x", theirs)]
    got.append(files(load(report, "tt-a-lake")[1]["config"], "put-object", "--bucket", "lakehouse", "--key", f"{place.removeprefix('s3://lakehouse/')}/data/y", "--body", file))
    test.check("the keys to a table's files open that table only, and a reader's keys write nothing", got == ["ok", "denied", "denied"], got)

    test.check("a second run changes nothing", test.job(doc_a, "polaris", products) == "done", test.job(doc_a, "polaris", products))
    catalogs = doc_a["spec"]["grants"]["polaris"]["catalogs"]
    doc_a["spec"]["grants"]["polaris"]["catalogs"] = [{"name": "tt-a-more", "readWrite": ["tt-a-sink"]}]
    said = test.job(doc_a, "polaris", products)
    test.check("a catalog out of the document: the same token gets nothing there", (load(sink, "tt-a-lake")[0], load(report, "tt-a-lake")[0], load(clickhouse, "tt-a-lake")[0]) == (403, 403, 403))
    test.check("in its other catalog it goes on working, also after a new sign-in", (load(sink, "tt-a-more")[0], load(client("tt-a-sink"), "tt-a-more")[0]) == (200, 200))
    test.check("the catalog is still there, and the job says so", "the catalog tt-a-lake isn't in the document" in said, said)
    test.check("the other tenant goes on working", load(other, "tt-b-lake")[0] == 200)
    doc_a["spec"]["grants"]["polaris"]["catalogs"] = catalogs
    del doc_a["spec"]["grants"]["grafana"]
    test.job(doc_a, "polaris", products)
    test.check("back in the document, its table is there again, and without Grafana ClickHouse reads nothing", (load(client("tt-a-sink"), "tt-a-lake")[0], load(clickhouse, "tt-a-lake")[0]) == (200, 403))
    stolen = document(B, "tt-b-", polaris={"catalogs": [{"name": "tt-a-lake", "readWrite": ["tt-b-sink"]}]})
    said = test.job(stolen, "polaris", products, expected=1)
    test.check("a catalog of somebody else is refused", "it isn't of the tenant tenancy-test-b" in said and load(other, "tt-a-lake")[0] == 403, said)
    said = test.job(document(B, "tt-b-", polaris={"catalogs": [{"name": "tt-b-lake", "readWrite": ["lakehouse-admin"]}]}), "polaris", products, expected=1)
    test.check("and so is a role of the platform", "there is a principal role lakehouse-admin already" in said, said)
    said = test.job(doc_a, "polaris", products, "list")
    test.check("list names its catalogs and tables", "the catalog tt-a-lake in Polaris, with 1 tables and views: sales.t" in said and "tt-b" not in said, said)
    nothing = document(A, "tt-a-")
    test.job(nothing, "polaris", products)
    said = test.job(nothing, "polaris", products, "list")
    test.check("and its clients, also when the document has none any more", {"the client tt-a-sink in Polaris", "the client tt-a-report in Polaris"} <= set(said.splitlines()), said)
    said = test.job(doc_a, "polaris", products, "delete")
    left = [item["name"] for path, key in (("catalogs", "catalogs"), ("principals", "principals"), ("principal-roles", "roles")) for item in ask(root, "GET", f"management/v1/{path}")[1][key]]
    test.check("delete leaves nothing of it, and says where the files are", not [name for name in left if "tt-a" in name] and "still in s3://lakehouse/tenants/tt-a-lake/" in said, (left, said))
    test.check("and everything of the others", {"lakehouse", "tt-b-lake", "service-account-clickhouse", "lakehouse-admin", "clickhouse"} <= set(left), left)


# --- opensearch -------------------------------------------------------------------
# OpenSearch's image has a certificate for other names: this is its address in the cluster, with one that the chart's job can check.
FRONT = '''
import socket, ssl, threading
inside, outside = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER), ssl._create_unverified_context()
inside.load_cert_chain("/tls/tls.crt", "/tls/tls.key")
def copy(a, b):
    try:
        while data := a.recv(65536): b.sendall(data)
    except OSError: pass
    finally:
        for end in (a, b): end.close()
def serve(client):
    try: client, server = inside.wrap_socket(client, server_side=True), outside.wrap_socket(socket.create_connection(("opensearch", 9200)))
    except OSError: return
    threading.Thread(target=copy, args=(client, server), daemon=True).start(); copy(server, client)
listener = socket.create_server(("", 9200))
while True: threading.Thread(target=serve, args=(listener.accept()[0],), daemon=True).start()
'''


def opensearch(test):
    tls = test.certificate("kubernetes.default.svc", "opensearch.opensearch.svc.cluster.local")
    _, token = service_accounts(test, tls, "kubernetes.default.svc")
    # Which indices a document makes by itself, as on kind.
    with open("infrastructure/environments/kind/opensearch/cluster-values.yaml", encoding="utf-8") as file:
        automatic = re.search(r'^ *action\.auto_create_index: "(.+)"$', file.read(), re.M)[1]
    port = test.start("opensearch", IMAGES["opensearch"], "-e", "discovery.type=single-node", "-e", f"action.auto_create_index={automatic}", "-e", "OPENSEARCH_JAVA_OPTS=-Xms768m -Xmx768m", "-e", "OPENSEARCH_INITIAL_ADMIN_PASSWORD=Grants-test-1!",
                      "-e", "DISABLE_PERFORMANCE_ANALYZER_AGENT_CLI=true", "-v", f"{tls}/ca.crt:/usr/share/opensearch/config/kube-root-ca/ca.crt:ro", port=9200, alias=["opensearch"])
    database = test.containers[-1]
    test.start("front", IMAGES["python"], "-v", f"{tls}:/tls:ro", alias=["opensearch.opensearch.svc.cluster.local"], command=["python3", "-c", FRONT])
    url = f"https://127.0.0.1:{port}"
    until("OpenSearch", lambda: http("GET", url, ca=False, timeout=3)[0] == 401, 120)

    def deploy(*tenants):
        """What the operator does with the Secret of the Application opensearch-security."""
        values = test.write(f"opensearch-{time.monotonic_ns()}.json", json.dumps(test.applications(*tenants)["kind-opensearch-security"]))
        files = test.template("t", "infrastructure/environments", values)["Secret", "opensearch-securityconfig"]["stringData"]
        folder = f"security-{time.monotonic_ns()}"
        for name in ("config.yml", "roles.yml", "roles_mapping.yml"):
            test.write(f"{folder}/{name}", files[name])
        container = database
        run("docker", "cp", f"{test.folder}/{folder}", f"{container}:/tmp/{folder}")
        where = "/usr/share/opensearch/config"
        out = run("docker", "exec", container, "bash", "-c", f"set -e; cp -r {where}/opensearch-security /tmp/{folder}-all; cp /tmp/{folder}/* /tmp/{folder}-all/; cd /usr/share/opensearch/plugins/opensearch-security/tools; "
                  f"bash securityadmin.sh -cd /tmp/{folder}-all -icl -nhnv -cacert {where}/root-ca.pem -cert {where}/kirk.pem -key {where}/kirk-key.pem", check=False)
        if out.returncode:
            raise RuntimeError(f"securityadmin: {(out.stdout + out.stderr)[-1500:]}")

    def ask(who, method, path, body=None):
        """The status. who: <namespace>/<ServiceAccount>"""
        return http(method, f"{url}/{path}", {"Authorization": f"Bearer {token(*who.split('/'), 'opensearch')}"}, body, ca=False)[0]

    doc_a = document(A, "tt-a-", opensearch={"indexPatterns": ["tt-a-*"], "readWrite": ["tt-a-ok/writer"], "read": ["tt-a-ok/reader"]})
    doc_b = document(B, "tt-b-", opensearch={"indexPatterns": ["tt-b-*"], "readWrite": ["tt-b-ok/writer"]})
    deploy(doc_a, doc_b)
    writer, reader, other = "tt-a-ok/writer", "tt-a-ok/reader", "tt-b-ok/writer"
    got = [ask(writer, "PUT", "tt-a-notes", {"mappings": {"properties": {"x": {"type": "keyword"}}}}), ask(writer, "POST", "tt-a-notes/_doc/1?refresh=true", {"x": "y"}),
           ask(writer, "PUT", "tt-a-notes/_mapping", {"properties": {"y": {"type": "keyword"}}}), ask(writer, "POST", "tt-a-new/_doc?refresh=true", {"x": "y"}), ask(writer, "GET", "tt-a-notes/_search"),
           ask(writer, "POST", "tt-a-notes/_bulk", None), ask(writer, "PUT", "tt-a-notes/_settings", {"index": {"refresh_interval": "5s"}})]
    test.check("its ServiceAccount makes an index, writes and searches, and a document alone makes no index", got[:5] == [200, 201, 200, 404, 200] and got[5] == 400 and got[6] == 200, got)

    # The job of the chart platform-app, with the same grant.
    chart = run(f"{ROOT}/scripts/golden-path/package.sh", f"{test.folder}/packages", "platform-app").stdout.strip()
    test.mounts |= {"platform-ca": tls, "opensearch": os.path.dirname(test.write("writer/token", token("tt-a-ok", "writer", "opensearch")))}

    def indices(mappings, expected=0):
        values = test.write(f"app-{time.monotonic_ns()}.json", json.dumps({
            "global": {"platform": {"environment": "kind", "tenant": A, "domain": DOMAIN, "registry": REGISTRY}}, "name": "writer", "image": f"{REGISTRY}/x:1",
            "opensearch": {"enabled": True, "indices": [{"name": "tt-a-orders", "settings": {"number_of_replicas": 0}, "mappings": {"properties": mappings}}]}}))
        objects = {(item["kind"], item["metadata"]["name"]): item for item in documents(run("helm", "template", "x", chart, "-n", "tt-a-ok", "-f", values).stdout)}
        name = next(name for kind, name in objects if kind == "Job")
        return name, test.run_job(objects, name, expected=expected)

    first, made = indices({"at": {"type": "date"}})
    second, there = indices({"at": {"type": "date"}, "city": {"type": "keyword"}})
    fields = http("GET", f"{url}/tt-a-orders/_mapping", {"Authorization": f"Bearer {token('tt-a-ok', 'writer', 'opensearch')}"}, ca=False)[1]
    test.check("platform-app makes the index of a program, and adds a field later with another job", "tt-a-orders: made" in made and "tt-a-orders: was there" in there and first != second
               and json.loads(fields)["tt-a-orders"]["mappings"]["properties"] == {"at": {"type": "date"}, "city": {"type": "keyword"}}, (made, there, fields))
    _, refused = indices({"at": {"type": "keyword"}}, expected=1)
    test.check("and its job fails if a field can't change", "can't be changed to these" in refused, refused)
    got = [ask(reader, "GET", "tt-a-notes/_search"), ask(reader, "GET", "tt-a-notes/_doc/1"), ask(reader, "GET", "tt-a-notes/_mapping"), ask(reader, "GET", "tt-a-*/_count")]
    test.check("the one that reads reads", got == [200] * 4, got)
    got = [ask(reader, "POST", "tt-a-notes/_doc", {"x": "z"}), ask(reader, "PUT", "tt-a-more"), ask(reader, "DELETE", "tt-a-notes"), ask(reader, "DELETE", "tt-a-notes/_doc/1")]
    test.check("and writes nothing", got == [403] * 4, got)
    got = [ask(who, *what) for who in (other, "tt-a-ok/default", "tt-b-ok/reader") for what in (("GET", "tt-a-notes/_search"), ("GET", "tt-a-notes/_doc/1"), ("POST", "tt-a-notes/_doc", {"x": "z"}),
           ("DELETE", "tt-a-notes"), ("GET", "_all/_search"), ("GET", "tt-a-notes,tt-b-notes/_search"))]
    test.check("the other tenant's account, and one that isn't in the document, get nothing of it", set(got) == {403}, got)
    got = [ask(writer, "POST", "_aliases", {"actions": [{"add": {"index": "tt-a-notes", "alias": "tt-b-notes"}}]}), ask(writer, "PUT", "tt-a-alias", {"aliases": {"jaeger-span-x": {}}}),
           ask(writer, "PUT", "_index_template/tt-a-x", {"index_patterns": ["*"], "template": {}}), ask(writer, "PUT", "_template/tt-a-x", {"index_patterns": ["*"]}), ask(writer, "PUT", "rag-x"),
           ask(writer, "PUT", "_cluster/settings", {"transient": {"cluster.max_shards_per_node": "900"}}), ask(writer, "GET", "_plugins/_security/api/roles"), ask(writer, "GET", "security-auditlog-*/_search"),
           ask(writer, "POST", "_reindex", {"source": {"index": "tt-b-notes"}, "dest": {"index": "tt-a-copy"}})]
    test.check("no aliases, no templates, no index of the platform, no security, no copy of another one", set(got) == {403}, got)

    grant = doc_a["spec"]["grants"]["opensearch"]
    grant["readWrite"] = ["tt-a-other/new"]
    del grant["read"]
    deploy(doc_a, doc_b)
    got = [ask(writer, "GET", "tt-a-notes/_search"), ask(writer, "POST", "tt-a-notes/_doc", {"x": "z"}), ask(reader, "GET", "tt-a-notes/_search")]
    test.check("out of the document: they get nothing any more", got == [403] * 3, got)
    got = [ask("tt-a-other/new", "GET", "tt-a-notes/_doc/1"), ask(other, "PUT", "tt-b-notes"), ask(other, "POST", "tt-b-notes/_doc", {"x": "y"})]
    test.check("the index is still there for the next one, and the other tenant goes on working", got == [200, 200, 201], got)
    got = [ask("tt-a-other/new", "DELETE", "tt-a-notes"), ask("tt-a-other/new", "DELETE", "tt-a-*"), ask("tt-a-other/new", "DELETE", "*")]
    test.check("it deletes its own indices, and no others", got[0] == 200 and got[2] == 403 and ask(other, "GET", "tt-b-notes/_search") == 200, got)
    deploy(document(A, "tt-a-"), document(B, "tt-b-"))
    test.check("a document that names nobody, as with contract v1alpha1.3, gives nobody anything", {ask(who, "GET", "tt-a-x/_search") for who in ("tt-a-other/new", writer, other)} == {403})


# --- clickhouse -------------------------------------------------------------------
# Keycloak's address for tokens. It knows one client, and gives it a token of Polaris, as the platform's Polaris takes Keycloak's.
TOKENS = '''
import http.server, json, os, ssl, urllib.parse, urllib.request
class Handler(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        form = dict(urllib.parse.parse_qsl(self.rfile.read(int(self.headers["Content-Length"])).decode()))
        made = json.load(open("/tokens/credentials.json"))
        status, answer = 401, b"{}"
        if form.get("client_id") == "clickhouse" and form.get("client_secret") == made["secret"] and form.get("scope") == "microprofile-jwt":
            data = urllib.parse.urlencode({"grant_type": "client_credentials", "client_id": made["clientId"], "client_secret": made["clientSecret"], "scope": "PRINCIPAL_ROLE:clickhouse"}).encode()
            status, answer = 200, urllib.request.urlopen("http://polaris.polaris.svc.cluster.local:8181/api/catalog/v1/oauth/tokens", data).read()
        self.send_response(status); self.send_header("Content-Type", "application/json"); self.send_header("Content-Length", str(len(answer))); self.end_headers(); self.wfile.write(answer)
server = http.server.ThreadingHTTPServer(("", 443), Handler)
context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); context.load_cert_chain("/tls/tls.crt", "/tls/tls.key")
server.socket = context.wrap_socket(server.socket, server_side=True); server.serve_forever()
'''
SQL_HOST = "clickhouse.clickhouse.svc.cluster.local"


def clickhouse_server(test, tls):
    """One server with the settings and the access control that the platform has on kind. Returns what asks it: sql(user, password, statement)."""
    settings = find(test.applications()["kind-clickhouse-cluster"], "extraConfig")
    config = {**settings["extraConfig"], "listen_host": "0.0.0.0", "https_port": 8443, "tcp_port_secure": 9440, "macros": {"shard": "0", "replica": "0"},
              "keeper_server": {"tcp_port": 9181, "server_id": 1, "log_storage_path": "/var/lib/clickhouse/coordination/log", "snapshot_storage_path": "/var/lib/clickhouse/coordination/snapshots",
                                "raft_configuration": {"server": {"id": 1, "hostname": "localhost", "port": 9234}}},
              "zookeeper": {"node": {"host": "localhost", "port": 9181}}, "distributed_ddl": {"path": "/clickhouse/task_queue/ddl"},
              "remote_servers": {"default": {"@replace": "1", "shard": {"internal_replication": True, "replica": {"host": SQL_HOST, "port": 9000}}}},
              "user_directories": {"@replace": "1", "users_xml": {"path": "users.xml"}, "replicated": {"zookeeper_path": "/clickhouse/access"}},
              "default_replica_path": "/clickhouse/tables/{uuid}/{shard}", "default_replica_name": "{replica}"}
    config["openSSL"] = {"server": {**config["openSSL"]["server"], "certificateFile": "/tls/tls.crt", "privateKeyFile": "/tls/tls.key"}, "client": {**config["openSSL"]["client"], "caConfig": "/tls/ca.crt"}}
    config["remote_url_allow_hosts"]["host"].append("storage:9000")
    test.write("clickhouse/config.yaml", json.dumps(config))
    test.write("clickhouse/users.yaml", json.dumps(settings["extraUsersConfig"]))
    admin = "platform-admin-password"
    test.secrets.update({"clickhouse-platform-admin/username": "platform_admin", "clickhouse-platform-admin/password": admin})
    port = test.start("clickhouse", IMAGES["clickhouse"], "-e", "CLICKHOUSE_SKIP_USER_SETUP=1", "-e", f"PLATFORM_ADMIN_PASSWORD_SHA256={hashlib.sha256(admin.encode()).hexdigest()}", "-e", "SSL_CERT_FILE=/tls/ca.crt",
                      "-v", f"{test.folder}/clickhouse/config.yaml:/etc/clickhouse-server/config.d/platform.yaml:ro", "-v", f"{test.folder}/clickhouse/users.yaml:/etc/clickhouse-server/users.d/platform.yaml:ro",
                      "-v", f"{tls}:/tls:ro", alias=[SQL_HOST], port=8443)

    def sql(user, password, statement, role=""):
        """(whether it worked, its answer). With a role, as after SET ROLE."""
        status, text = http("POST", f"https://127.0.0.1:{port}/?wait_end_of_query=1&distributed_ddl_output_mode=throw&max_execution_time=20{role and f'&role={role}'}", {"X-ClickHouse-User": user, "X-ClickHouse-Key": password, "Content-Type": "text/plain"},
                            raw=statement.encode(), ca=f"{tls}/ca.crt", timeout=40)
        return status == 200, text.strip()
    until("ClickHouse", lambda: sql("platform_admin", admin, "SELECT 1")[0])

    def access():
        """The platform's own job with its own files (products/clickhouse/access-job)."""
        folder = f"{test.folder}/access"
        for file in ("10-platform.sql", "20-platform-smoke.sql", "30-ex11-markets.sql"):
            text = open(f"{ROOT}/infrastructure/environments/kind/clickhouse/manifests/access/files/{file}", encoding="utf-8").read()
            test.write(f"access/sql/{file}", text)
            for name in re.findall(r"\$\{secret:([\w.-]+)\}", text):
                test.write(f"access/secrets/{name}", f"password-of-{name}")
        return run("python3", f"{ROOT}/infrastructure/products/clickhouse/access-job/clickhouse_access.py", env={**os.environ, "PYTHONDONTWRITEBYTECODE": "1", "CLICKHOUSE_URL": f"https://127.0.0.1:{port}", "CLICKHOUSE_USER": "platform_admin",
                   "CLICKHOUSE_PASSWORD": admin, "CA_FILE": f"{tls}/ca.crt", "SQL_DIR": f"{folder}/sql", "SECRETS_DIR": f"{folder}/secrets"}).stdout
    access()
    return sql, access


def find(value, key):
    """The first mapping in it that has this key."""
    if isinstance(value, dict):
        if key in value:
            return value
        value = list(value.values())
    for item in value if isinstance(value, list) else []:
        if found := find(item, key):
            return found
    return None


def refused(answer, *codes):
    """Whether ClickHouse said no, for one of these reasons. 497 ACCESS_DENIED."""
    return not answer[0] and any(f"Code: {code}." in answer[1] for code in codes or (497,))


def passwords(test, **users):
    for user, password in users.items():
        test.write(f"passwords/{user}", password)
    test.mounts["passwords"] = f"{test.folder}/passwords"


def clickhouse(test):
    tls = test.certificate(SQL_HOST, f"iam.{DOMAIN}")
    with concurrent.futures.ThreadPoolExecutor() as pool:
        lake, server = pool.submit(lakehouse, test), pool.submit(clickhouse_server, test, tls)
        (root, _, ask, client, credentials), (sql, access) = lake.result(), server.result()
    clickhouse_in_polaris(ask, root)
    test.write("tokens/credentials.json", json.dumps({**credentials("clickhouse"), "secret": "client-secret-of-clickhouse"}))
    test.start("iam", IMAGES["python"], "-v", f"{test.folder}/tokens:/tokens:ro", "-v", f"{tls}:/tls:ro", alias=[f"iam.{DOMAIN}"], command=["python3", "-c", TOKENS])
    test.write("lake/oidc-client-secret", "client-secret-of-clickhouse")
    test.mounts["lake"] = f"{test.folder}/lake"
    passwords(test, tt_a_ok_app="password-of-app", tt_a_ok_report="password-of-report", tt_b_ok_app="password-of-other", tenant_tenancy_test_a_grafana="password-of-people", tenant_tenancy_test_b_grafana="password-of-people-b")
    app, report, other, people = (lambda text, who=who: sql(*who, text) for who in
        (("tt_a_ok_app", "password-of-app"), ("tt_a_ok_report", "password-of-report"), ("tt_b_ok_app", "password-of-other"), ("tenant_tenancy_test_a_grafana", "password-of-people")))
    admin = lambda text: sql("platform_admin", "platform-admin-password", text)
    smoke = lambda text: sql("platform_smoke", "password-of-platform-smoke", text)

    products = ["clickhouse", "polaris", "keycloak", "monitoring"]
    data = {"polaris": {"catalogs": [{"name": "tt-a-lake", "readWrite": ["tt-a-sink"]}]}, "grafana": {"roles": ["tt-a-reader"]}}
    doc_a = document(A, "tt-a-", clickhouse={"databases": [{"name": "tt_a_ledger", "readWrite": ["tt-a-ok/app"], "read": ["tt-a-ok/report"]}, {"name": "tt_a_more", "readWrite": ["tt-a-ok/app"]}]}, **data)
    doc_b = document(B, "tt-b-", clickhouse={"databases": [{"name": "tt_b_ledger", "readWrite": ["tt-b-ok/app"]}]}, polaris={"catalogs": [{"name": "tt-b-lake", "readWrite": ["tt-b-sink"]}]}, grafana={"roles": ["tt-b-reader"]})
    said = test.job(document(A, "tt-a-"), "clickhouse", products)
    test.check("without the grant the job has nothing to do", said == "done", said)
    for doc in (doc_a, doc_b):
        test.job(doc, "polaris", products)
        test.job(doc, "clickhouse", products)
    sink = client("tt-a-sink")
    ask(sink, "POST", "catalog/v1/tt-a-lake/namespaces", {"namespace": ["sales"], "properties": {}})
    ask(sink, "POST", "catalog/v1/tt-a-lake/namespaces/sales/tables", {"name": "t", "schema": SCHEMA, "properties": {}}, True)

    got = [app(text) for text in ("CREATE TABLE tt_a_ledger.t (x UInt64) ENGINE = ReplicatedMergeTree ORDER BY x", "INSERT INTO tt_a_ledger.t VALUES (1), (2)", "CREATE TABLE tt_a_more.t (x UInt64) ORDER BY x",
           "CREATE TABLE tt_a_ledger.sums (x UInt64) ENGINE = ReplicatedSummingMergeTree ORDER BY x", "CREATE MATERIALIZED VIEW tt_a_ledger.view TO tt_a_ledger.sums AS SELECT x FROM tt_a_ledger.t",
           "CREATE VIEW tt_a_ledger.plain AS SELECT x FROM tt_a_ledger.t", "INSERT INTO tt_a_ledger.t VALUES (3)", "ALTER TABLE tt_a_ledger.t ADD COLUMN y String", "SELECT count() FROM tt_a_ledger.t")]
    test.check("its SQL user makes tables and views, and writes and reads", all(good for good, _ in got) and got[-1][1] == "3", got)
    test.check("the one that reads reads", report("SELECT sum(x) FROM tt_a_ledger.plain") == (True, "6"), report("SELECT sum(x) FROM tt_a_ledger.plain"))
    got = [report(text) for text in ("INSERT INTO tt_a_ledger.t (x) VALUES (9)", "CREATE TABLE tt_a_ledger.no (x UInt64) ORDER BY x", "DROP TABLE tt_a_ledger.t", "SELECT * FROM tt_a_more.t")]
    test.check("and writes nothing, and nothing of the database that it doesn't have", all(map(refused, got)), [answer for answer in got if not refused(answer)])
    got = [other(text) for text in ("SELECT * FROM tt_a_ledger.t", "INSERT INTO tt_a_ledger.t (x) VALUES (9)", "CREATE TABLE tt_a_ledger.no (x UInt64) ORDER BY x", "DROP TABLE tt_a_ledger.t", "ALTER TABLE tt_a_ledger.t DELETE WHERE 1",
           "SELECT * FROM tt_a_lake_lake.`sales.t`", "CREATE VIEW tt_b_ledger.v AS SELECT * FROM tt_a_ledger.t", "SELECT * FROM merge('tt_a_ledger', '.*')", "SELECT * FROM platform_smoke.x")]
    test.check("the other tenant's user gets nothing of it", all(refused(answer, 497, 60, 636) for answer in got), [answer for answer in got if not refused(answer, 497, 60, 636)])
    test.check("and doesn't even see the database", other("SHOW DATABASES")[1].split() == ["tt_b_ledger"], other("SHOW DATABASES"))
    got = [app(f"CREATE TABLE tt_a_ledger.no (x UInt64) ENGINE = {engine}") for engine in ("KeeperMap('/x') PRIMARY KEY x", "Merge('tt_b_ledger', '.*')", "Buffer('tt_b_ledger', 't', 1, 1, 1, 1, 1, 1, 1)",
           "Distributed('default', 'tt_b_ledger', 't')", "URL('http://storage:9000/x', 'CSV')", "File('CSV')", "S3('http://storage:9000/lakehouse/x', 'CSV')", "Kafka('kafka-kafka-bootstrap.kafka.svc.cluster.local:9096', 't', 'g', 'CSV')")]
    test.check("no table with an engine that reaches out of its database", all(map(refused, got)), [answer for answer in got if not refused(answer)])
    got = [app(text) for text in ("CREATE DATABASE tt_a_own", "DROP DATABASE tt_a_ledger", "CREATE USER tt_a_x IDENTIFIED BY 'x'", "GRANT SELECT ON tt_a_ledger.* TO tt_b_ok_app", "SELECT * FROM system.query_log", "SELECT * FROM system.users",
           "SELECT * FROM url('http://storage:9000/x', 'CSV', 'x String')", "SELECT * FROM remote('127.0.0.1', 'tt_b_ledger', 't')", "SELECT * FROM file('x', 'CSV', 'x String')",
           "CREATE DICTIONARY tt_a_ledger.d (x UInt64) PRIMARY KEY x SOURCE(HTTP(URL 'http://storage:9000/x' FORMAT 'CSV')) LAYOUT(FLAT()) LIFETIME(0)")]
    # 491: not in the platform's list of addresses.
    test.check("no databases, no users, no rights for others, no connections, no dictionaries", all(refused(answer, 497, 491) for answer in got), [answer for answer in got if not refused(answer, 497, 491)])
    there = admin("SELECT zookeeper_path FROM system.replicas WHERE database = 'tt_b_ledger' OR database = 'tt_a_ledger' LIMIT 1 FORMAT TabSeparatedRaw")[1]
    answer = app(f"CREATE TABLE tt_a_ledger.twin (x UInt64) ENGINE = ReplicatedMergeTree('{there}', 'x') ORDER BY x")
    test.check("no table that is a replica of somebody else's", there.startswith("/clickhouse/") and not answer[0], answer)
    test.check("nor by changing that setting", not app("SET database_replicated_allow_replicated_engine_arguments = 1")[0] and not app("SET max_memory_usage = 0")[0], app("SET max_memory_usage = 0"))

    got = [people("SELECT count() FROM tt_a_ledger.t"), people("SELECT count() FROM tt_a_more.t"), people("SELECT count() FROM tt_a_lake_lake.`sales.t`"), people("SELECT currentUser()")]
    test.check("its people in Grafana read its databases, and its catalog in Polaris", got == [(True, "3"), (True, "0"), (True, "0"), (True, "tenant_tenancy_test_a_grafana")], got)
    got = [people(text) for text in ("SELECT * FROM tt_b_ledger.t", "SELECT * FROM tt_b_lake_lake.`sales.t`", "INSERT INTO tt_a_ledger.t (x) VALUES (9)", "DROP TABLE tt_a_ledger.t", "SELECT * FROM lakehouse.`sales.t`", "SELECT * FROM system.query_log")]
    test.check("nothing of the other tenant, and they change nothing", all(refused(answer, 497, 60, 81) for answer in got), got)
    got = admin("SHOW CREATE DATABASE tt_a_lake_lake")[1] + admin("SELECT engine_full FROM system.databases WHERE name = 'tt_a_lake_lake' SETTINGS show_data_lake_catalogs_in_system_tables = 1")[1]
    test.check("nobody sees the secret of the lake", "HIDDEN" in got and "client-secret-of" not in got, got)
    answer = smoke("CREATE TABLE platform_smoke.x (x UInt64) ENGINE = ReplicatedMergeTree ORDER BY x")
    test.check("the platform's own users make tables as before", answer[0] and refused(smoke("SELECT * FROM tt_a_ledger.t")) and sql("ex11_markets_connect", "password-of-ex11-markets-connect",
               "CREATE TABLE IF NOT EXISTS ex11_markets.connect_state (key String) ENGINE = KeeperMap('/ex11') PRIMARY KEY key")[0], answer)
    said = access()
    test.check("the platform's access job leaves tenants alone", "0 unmanaged users or roles" in said and app("SELECT count() FROM tt_a_ledger.t") == (True, "3"), said[-400:])

    before = admin("SELECT count() FROM system.grants")
    test.job(doc_a, "clickhouse", products)
    test.check("a second run changes nothing", admin("SELECT count() FROM system.grants") == before and app("SELECT count() FROM tt_a_ledger.t")[0], before)
    passwords(test, tt_a_ok_app="new-password-of-app")
    test.job(doc_a, "clickhouse", products)
    test.check("a new password: the old one is worth nothing", sql("tt_a_ok_app", "new-password-of-app", "SELECT 1")[0] and refused(app("SELECT 1"), 516), app("SELECT 1"))
    app = lambda text: sql("tt_a_ok_app", "new-password-of-app", text)

    doc_a["spec"]["grants"]["clickhouse"]["databases"] = [{"name": "tt_a_ledger", "readWrite": ["tt-a-other/next"], "read": ["tt-a-ok/app"]}]
    del doc_a["spec"]["grants"]["polaris"]
    passwords(test, tt_a_other_next="password-of-next")
    said = test.job(doc_a, "clickhouse", products)
    got = [app("SELECT count() FROM tt_a_ledger.t"), app("INSERT INTO tt_a_ledger.t (x) VALUES (9)"), app("SELECT * FROM tt_a_more.t"), report("SELECT 1"), people("SELECT * FROM tt_a_more.t"), people("SELECT * FROM tt_a_lake_lake.`sales.t`")]
    test.check("out of the document: no more writing, no more second database, no more user, no more catalog", got[0] == (True, "3") and refused(got[1]) and refused(got[2]) and refused(got[3], 516) and refused(got[4]) and refused(got[5], 497, 81), got)
    test.check("the database is still there, and the job says so", "the database tt_a_more isn't in the document" in said and admin("EXISTS DATABASE tt_a_more")[1] == "1", said)
    test.check("the next one writes, and the other tenant goes on working", sql("tt_a_other_next", "password-of-next", "INSERT INTO tt_a_ledger.t (x) VALUES (4)")[0] and other("CREATE TABLE tt_b_ledger.t (x UInt64) ORDER BY x")[0])
    doc_a["spec"]["grants"]["clickhouse"]["databases"] = [{"name": "tt_a_more", "readWrite": ["tt-a-ok/app"]}]
    said = test.job(doc_a, "clickhouse", products)
    test.check("back in the document, its data is there again", app("SELECT count() FROM tt_a_more.t") == (True, "0") and refused(app("SELECT count() FROM tt_a_ledger.t")), said)

    for what, stolen in (("a database of somebody else is refused", document(B, "tt-b-", clickhouse={"databases": [{"name": "tt_a_ledger", "readWrite": ["tt-b-ok/app"]}]})),
                         ("and so is one of the platform", document(B, "tt-b-", clickhouse={"databases": [{"name": "platform_smoke", "readWrite": ["tt-b-ok/app"]}]}))):
        said = test.job(stolen, "clickhouse", products, expected=1)
        test.check(what, "it isn't of the tenant tenancy-test-b" in said and other("SELECT 1")[0], said)
    sql("tt_a_ok_app", "new-password-of-app", "CREATE VIEW tt_a_more.as_definer DEFINER = CURRENT_USER SQL SECURITY DEFINER AS SELECT 1")
    del doc_a["spec"]["grants"]["clickhouse"], doc_a["spec"]["grants"]["grafana"]
    said = test.job(doc_a, "clickhouse", products)
    test.check("without the grant, none of its users gets in", not any(answer[0] for answer in (app("SELECT 1"), people("SELECT 1"), sql("tt_a_other_next", "password-of-next", "SELECT 1"))), said)
    said = test.job(doc_a, "clickhouse", products, "list")
    test.check("list names its databases and tables", "the database tt_a_ledger in ClickHouse, with 4 tables" in said and "t (4 rows)" in said and "tt_b" not in said, said)
    said = test.job(doc_a, "clickhouse", products, "delete")
    left = admin("SELECT name FROM system.databases SETTINGS show_data_lake_catalogs_in_system_tables = 1")[1] + admin("SELECT name FROM system.users")[1] + admin("SELECT name FROM system.roles")[1] + admin("SELECT name FROM system.quotas")[1]
    test.check("delete leaves nothing of it", "tt_a" not in left and "test_a" not in left, (left, said))
    test.check("and everything of the others", "tt_b_ledger" in left and "tt_b_lake" in left and "platform_smoke" in left and other("SELECT count() FROM tt_b_ledger.t") == (True, "0"), left)
    personal_users(test, sql, admin, access)


def personal_users(test, sql, admin, access):
    """products/clickhouse/people: the SQL users of people, from the settings of the installation."""
    values = test.applications(settings={"clickhouse": {"people": [{"name": "ann", "admin": True}, {"name": "bob"}]}})["kind-clickhouse-people"]

    def job(*people, expected=0):
        chart = "infrastructure/products/clickhouse/people"
        return test.run_job(test.template("clickhouse-people", chart, test.write("people.json", json.dumps({**values, "people": people}))), "clickhouse-people", expected=expected)
    passwords(test, ann="password-of-ann", bob="password-of-bob")
    test.secrets.update({"people/ann": "password-of-ann", "people/bob": "password-of-bob"})  # so that no job shows them
    ann, bob = (lambda text, who=who, **more: sql(who, f"password-of-{who}", text, **more) for who in ("ann", "bob"))
    there = lambda: admin("SELECT name FROM system.users WHERE name IN ('ann', 'bob', 'carl') ORDER BY name")[1].split()
    test.check("without people in the settings, the job has nothing to do", job() == "done: 0 people" and there() == [])
    said = job(*values["people"])
    got = [ann("SELECT currentUser()"), bob("SELECT currentUser()"), ann("SELECT arrayStringConcat(currentRoles())"), bob("SELECT count() FROM platform_smoke.x")]
    test.check("people of the settings sign in, as readers", got == [(True, "ann"), (True, "bob"), (True, "clickhouse_reader"), (True, "0")], (got, said))
    got = [who(text) for who in (ann, bob) for text in ("INSERT INTO platform_smoke.x VALUES (1)", "CREATE TABLE platform_smoke.p (x UInt64) ORDER BY x", "SELECT * FROM system.query_log", "CREATE USER x", "SELECT * FROM tt_b_ledger.t")]
    test.check("and change nothing, and see no tenant", all(map(refused, got)), [answer for answer in got if not refused(answer)])
    got = [ann(text, role="clickhouse_admin") for text in ("CREATE TABLE platform_smoke.p (x UInt64) ORDER BY x", "INSERT INTO platform_smoke.p VALUES (1)")]
    test.check("who is an admin may switch to it", all(good for good, _ in got), got)
    test.check("the other one may not", refused(bob("SELECT 1", role="clickhouse_admin"), 512), bob("SELECT 1", role="clickhouse_admin"))
    test.check("and the admin makes no users", refused(ann("CREATE USER x", role="clickhouse_admin")) and refused(ann("GRANT clickhouse_admin TO bob", role="clickhouse_admin")))
    said = access()
    test.check("the platform's access job leaves people alone", "0 unmanaged users or roles" in said and ann("SELECT 1", role="clickhouse_admin")[0], said[-400:])

    passwords(test, bob="new-password-of-bob")
    job({"name": "ann"}, {"name": "bob", "admin": True})
    test.check("admin moves from one to the other", refused(ann("SELECT 1", role="clickhouse_admin"), 512) and sql("bob", "new-password-of-bob", "SELECT 1", role="clickhouse_admin")[0])
    test.check("a new password: the old one is worth nothing", refused(bob("SELECT 1"), 516), bob("SELECT 1"))
    said = job({"name": "bob", "admin": True})
    test.check("out of the settings: the user is gone", refused(ann("SELECT 1"), 516) and there() == ["bob"] and "- ann" in said, said)
    sql("bob", "new-password-of-bob", "CREATE VIEW platform_smoke.as_bob DEFINER = CURRENT_USER SQL SECURITY DEFINER AS SELECT 1", role="clickhouse_admin")
    said = job({"name": "ann"})
    test.check("also with a view that runs with its rights, and the job names it", refused(sql("bob", "new-password-of-bob", "SELECT 1"), 516, 195) and "platform_smoke.as_bob" in said
               and admin("SHOW GRANTS FOR bob")[1] == "GRANT platform_people TO bob" and ann("SELECT 1")[0], (said, sql("bob", "new-password-of-bob", "SELECT 1"), admin("SHOW GRANTS FOR bob")))
    admin("DROP VIEW platform_smoke.as_bob")
    job({"name": "ann"})
    test.check("without the view, the next run drops it", there() == ["ann"], there())

    admin("CREATE USER carl IDENTIFIED WITH sha256_password BY 'password-of-carl'")
    passwords(test, carl="another", platform_smoke="another")
    said = job({"name": "bob"}, {"name": "carl"}, expected=1)
    test.check("somebody else's user with that name is refused, and stays as it is", "there is an SQL user carl already" in said and sql("carl", "password-of-carl", "SELECT 1")[0], said)
    test.check("everybody else is done all the same: who left is gone, who came is there", there() == ["bob", "carl"] and sql("bob", "new-password-of-bob", "SELECT 1")[0], (said, there()))
    said = job({"name": "platform_smoke"}, expected=1)
    test.check("one of the platform is refused, too", "there is an SQL user platform_smoke already" in said and sql("platform_smoke", "password-of-platform-smoke", "SELECT 1")[0], said)
    admin("DROP USER carl")
    said = job()
    test.check("without people again, nobody is left", there() == [] and "done: 0 people" in said, said)


# --- grafana ----------------------------------------------------------------------
# Keycloak for people: the code that it gives out says who signs in, and with which realm roles.
KEYCLOAK = '''
import base64, http.server, json, ssl, urllib.parse
def b64(data): return base64.urlsafe_b64encode(data).rstrip(b"=").decode()
class Handler(http.server.BaseHTTPRequestHandler):
    def answer(self, body):
        body = json.dumps(body).encode()
        self.send_response(200); self.send_header("Content-Type", "application/json"); self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
    def do_POST(self):
        code = urllib.parse.parse_qs(self.rfile.read(int(self.headers["Content-Length"])).decode())["code"][0]
        token = ".".join([b64(b'{"alg":"none"}'), code, "x"])
        self.answer({"access_token": token, "id_token": token, "token_type": "Bearer", "expires_in": 3600, "refresh_token": "x"})
    def do_GET(self):
        part = self.headers["Authorization"].split(".")[1]
        self.answer(json.loads(base64.urlsafe_b64decode(part + "=" * (-len(part) % 4))))
server = http.server.ThreadingHTTPServer(("", 443), Handler)
context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); context.load_cert_chain("/tls/tls.crt", "/tls/tls.key")
server.socket = context.wrap_socket(server.socket, server_side=True); server.serve_forever()
'''


def grafana(test):
    tls = test.certificate(SQL_HOST, f"iam.{DOMAIN}")
    doc_a, doc_b = (document(name, prefix, clickhouse={"databases": [{"name": f"{prefix.replace('-', '_')}ledger", "readWrite": [f"{prefix}ok/app"]}]}, grafana={"roles": [f"{prefix}reader"]}) for name, prefix in ((A, "tt-a-"), (B, "tt-b-")))
    plain, mapped = test.applications(), test.applications(doc_a, doc_b)
    admin = {"Authorization": "Basic " + base64.b64encode(b"admin:admin-password").decode()}
    test.secrets.update({"grafana-admin-credentials/admin-user": "admin", "grafana-admin-credentials/admin-password": "admin-password"})
    test.start("iam", IMAGES["python"], "-v", f"{tls}:/tls:ro", alias=[f"iam.{DOMAIN}"], command=["python3", "-c", KEYCLOAK])

    def configure(folder, applications):
        """Grafana's sign-in, as the chart has it."""
        ini = find(applications["kind-monitoring-kube-prometheus-stack"], "auth.generic_oauth")["auth.generic_oauth"]
        test.write(f"{folder}/grafana.ini", "[auth.generic_oauth]\nclient_secret = x\n" + "".join(f"{key} = {str(value).lower() if isinstance(value, bool) else value}\n" for key, value in ini.items()))

    def serve(name, *alias):
        test.start(name, IMAGES["grafana"], "-v", f"{test.folder}/{name}/grafana.ini:/etc/grafana/grafana.ini:ro", "-v", f"{tls}:/tls:ro", "-e", "GF_SERVER_HTTP_PORT=80", "-e", f"GF_SERVER_ROOT_URL=https://grafana.{DOMAIN}", "-e", "GF_SECURITY_ADMIN_PASSWORD=admin-password",
                   "-e", "SSL_CERT_FILE=/tls/ca.crt", "-e", "SSL_CERT_DIR=/etc/ssl/certs", "-e", "GF_PLUGINS_PREINSTALL_SYNC=grafana-clickhouse-datasource@4.26.0", "-e", "GF_ANALYTICS_REPORTING_ENABLED=false", alias=alias, port=80)
        return ready(name)

    def ready(name):
        url = "http://127.0.0.1:" + run("docker", "port", f"{test.network}-{name}", "80").stdout.split(":")[-1].strip()
        until("Grafana", lambda: http("GET", f"{url}/api/org", admin, timeout=3)[0] == 200, 120)
        return url

    def organizations(when, applications, *env):
        name = f"grafana-orgs-{when}"
        return test.run_job(test.template(name, "infrastructure/products/monitoring/grafana-orgs", test.write(f"{name}.json", json.dumps(applications[f"kind-monitoring-{name}"]))), name, env)

    def sign_in(url, name, *roles):
        """Once, as a browser does. Returns what asks Grafana as this person, or None."""
        cookies = {}

        def get(path):
            connection = HTTPConnection(urllib.parse.urlsplit(url).netloc, timeout=30)
            connection.request("GET", path, headers={"Cookie": "; ".join(f"{key}={value}" for key, value in cookies.items())})
            answer = connection.getresponse()
            for line in answer.headers.get_all("Set-Cookie") or []:
                key, value = line.split(";")[0].split("=", 1)
                cookies[key] = value
            return answer.headers.get("Location", "")
        state = urllib.parse.parse_qs(urllib.parse.urlsplit(get("/login/generic_oauth")).query)["state"][0]
        code = b64(json.dumps({"sub": name, "preferred_username": name, "name": name, "email": f"{name}@example.test", "groups": roles}).encode())
        get(f"/login/generic_oauth?code={code}&state={urllib.parse.quote(state)}")
        if "grafana_session" not in cookies:
            return None

        def ask(method, path, body=None, org=None):
            status, text = http(method, url + path, {"Cookie": f"grafana_session={cookies['grafana_session']}", **({"X-Grafana-Org-Id": str(org)} if org else {})}, body)
            return status, json.loads(text) if text[:1] in ("{", "[") else text
        return ask

    def member_of(ask):
        return sorted((org["name"], org["role"]) for org in ask("GET", "/api/user/orgs")[1]) if ask else None

    def query(ask, statement, org=None):
        status, answer = ask("POST", "/api/ds/query", {"from": "now-1h", "to": "now", "queries": [{"refId": "A", "datasource": {"uid": "clickhouse"}, "editorType": "sql", "format": 1, "rawSql": statement}]}, org)
        try:
            return answer["results"]["A"]["frames"][0]["data"]["values"][0][0]
        except (KeyError, IndexError, TypeError):
            return f"{status} {json.dumps(answer)[:200]}"

    said = organizations("before", mapped)
    test.check("without a Grafana, the job before it has nothing to do and holds up nothing", "There is no Grafana yet" in said, said)
    configure("new", mapped)
    configure("grafana", plain)
    with concurrent.futures.ThreadPoolExecutor() as pool:
        sql, new, url = pool.submit(clickhouse_server, test, tls), pool.submit(serve, "new", "new"), pool.submit(serve, "grafana", "kube-prometheus-stack-grafana.monitoring.svc.cluster.local")
        (sql, _), new, url = sql.result(), new.result(), url.result()
    # On a new cluster Grafana starts with the whole mapping, and the organizations come after it.
    organizations("after", mapped, "GRAFANA_URL=http://new")
    asked = time.monotonic()

    test.check("before there are tenants, a tenant's role opens nothing", sign_in(url, "ann", "tt-a-reader") is None)
    # A new tenant on a running cluster.
    said = organizations("before", mapped)
    test.check("its organization is there before Grafana gets the new mapping", "+ the organization tenant-tenancy-test-a" in said, said)
    configure("grafana", mapped)
    run("docker", "restart", "-t", "5", f"{test.network}-grafana")
    url = ready("grafana")
    ann, bob, both, viewer = sign_in(url, "ann", "tt-a-reader", "unknown"), sign_in(url, "bob", "tt-b-reader"), sign_in(url, "both", "tt-a-reader", "tt-b-reader"), sign_in(url, "viewer", "grafana-viewer")
    got = [member_of(person) for person in (ann, bob, both, viewer)]
    test.check("the first sign-in works, and everybody is only where their roles lead", got == [[(f"tenant-{A}", "Editor")], [(f"tenant-{B}", "Editor")], [(f"tenant-{A}", "Editor"), (f"tenant-{B}", "Editor")], [("Main Org.", "Viewer")]], got)
    test.check("without a role that the mapping has, nobody gets in", sign_in(url, "eve", "tt-a-writer") is None and sign_in(url, "mallory") is None)

    products = ["clickhouse", "monitoring", "keycloak"]
    passwords(test, tt_a_ok_app="password-of-app", tt_b_ok_app="password-of-other", tenant_tenancy_test_a_grafana="password-of-people", tenant_tenancy_test_b_grafana="password-of-people-b")
    for doc, user, password in ((doc_a, "tenant_tenancy_test_a_grafana", "password-of-people"), (doc_b, "tenant_tenancy_test_b_grafana", "password-of-people-b")):
        test.write("user/username", user)
        test.write("user/password", password)
        test.mounts["user"] = f"{test.folder}/user"
        test.job(doc, "clickhouse", products)
        said = test.job(doc, "grafana", products)
        test.check(f"the data source asks as {user}", f"asks as the SQL user {user}" in said, said)
    for statement in ("CREATE TABLE tt_a_ledger.t (x UInt64) ENGINE = ReplicatedMergeTree ORDER BY x", "INSERT INTO tt_a_ledger.t VALUES (42)"):
        sql("tt_a_ok_app", "password-of-app", statement)
    got = [query(ann, "SELECT x FROM tt_a_ledger.t"), query(bob, "SELECT x FROM tt_a_ledger.t"), query(bob, "SELECT currentUser()")]
    test.check("people see their tenant's data, and not the other one's", got[0] == 42 and "Not enough privileges" in str(got[1]) and got[2] == "tenant_tenancy_test_b_grafana", got)
    org = {name: json.loads(http("GET", f"{url}/api/orgs/name/tenant-{name}", admin)[1])["id"] for name in (A, B)}
    got = [query(bob, "SELECT x FROM tt_a_ledger.t", org[A]), bob("POST", f"/api/user/using/{org[A]}")[0], ann("POST", "/api/datasources", {"name": "x", "type": "grafana-clickhouse-datasource", "access": "proxy"})[0], ann("GET", "/api/orgs")[0],
           viewer("GET", "/api/datasources/uid/clickhouse")[0]]
    test.check("nobody changes over to another organization, or makes a data source", got[0] != 42 and got[1] in (401, 403) and got[2] == 403 and got[3] == 403 and got[4] in (403, 404), got)
    made = ann("POST", "/api/dashboards/db", {"dashboard": {"title": "The ledger", "panels": []}})
    test.check("they make dashboards", made[0] == 200, made)

    test.write("user/username", "tenant_tenancy_test_a_grafana")
    test.write("user/password", "new-password-of-people")
    passwords(test, tenant_tenancy_test_a_grafana="new-password-of-people")
    test.job(doc_a, "clickhouse", products)
    test.job(doc_a, "grafana", products)
    test.check("a new password goes into the data source", query(ann, "SELECT x FROM tt_a_ledger.t") == 42)
    said = test.job(doc_a, "grafana", products, "list")
    test.check("list names its dashboards", f"the organization tenant-{A} in Grafana, with 1 dashboards: The ledger" in said, said)

    # As the waves of Argo CD have it: first the SQL user goes. Grafana alone would still answer for some seconds.
    grant = doc_a["spec"]["grants"].pop("grafana")
    test.job(doc_a, "clickhouse", products)
    said = test.job(doc_a, "grafana", products)
    got = [query(ann, "SELECT x FROM tt_a_ledger.t"), query(ann, "SELECT x FROM tt_a_ledger.t", org[A]), [name for name, _ in member_of(both)], query(bob, "SELECT currentUser()")]
    test.check("out of the document: who is signed in sees nothing any more", got[0] != 42 and got[1] != 42 and got[2] == [f"tenant-{B}"] and got[3] == "tenant_tenancy_test_b_grafana", (got, said))
    configure("grafana", test.applications(doc_a, doc_b))
    run("docker", "restart", "-t", "5", f"{test.network}-grafana")
    url = ready("grafana")
    test.check("and doesn't get in again, as the only one", sign_in(url, "ann", "tt-a-reader") is None and member_of(sign_in(url, "bob", "tt-b-reader")) == [(f"tenant-{B}", "Editor")])
    doc_a["spec"]["grants"]["grafana"] = grant
    configure("grafana", mapped)
    run("docker", "restart", "-t", "5", f"{test.network}-grafana")
    url = ready("grafana")
    test.job(doc_a, "clickhouse", products)
    test.job(doc_a, "grafana", products)
    ann = sign_in(url, "ann", "tt-a-reader")
    test.check("back in the document, the dashboard is there again", ann and [board["title"] for board in ann("GET", "/api/search?type=dash-db")[1]] == ["The ledger"] and query(ann, "SELECT x FROM tt_a_ledger.t") == 42)
    test.job(doc_a, "grafana", products, "delete")
    left = [item["name"] for item in json.loads(http("GET", f"{url}/api/orgs", admin)[1])]
    test.check("delete takes its organization, and no other one", f"tenant-{A}" not in left and {f"tenant-{B}", "ClickHouse", "Main Org."} <= set(left), left)

    until("the mapping of a new Grafana", lambda: sign_in(new, "ann", "tt-a-reader"), 150)
    test.check(f"on a new cluster people get in, {time.monotonic() - asked:.0f} s after the organizations were made at the latest", member_of(sign_in(new, "ann", "tt-a-reader")) == [(f"tenant-{A}", "Editor")])


TESTS = {"buckets": buckets, "opensearch": opensearch, "polaris": polaris, "clickhouse": clickhouse, "grafana": grafana}


def one(name):
    started = time.monotonic()
    with Test(name) as test:
        try:
            TESTS[name](test)
        except Exception as error:  # pylint: disable=broad-except
            test.check("the test ran to its end", False, f"{type(error).__name__}: {str(error)[-1500:]}")
            test.lines.append(f"        {type(error).__name__}: {str(error)[-2500:]}")
            for container in test.containers:
                out = run("docker", "logs", "--tail", "8", container, check=False)
                test.lines.append(f"        --- {container}\n{(out.stdout + out.stderr)[-1500:]}")
        return "\n".join([f"--- {name} ({time.monotonic() - started:.0f} s)", *test.lines]), test.passed, test.failed


if __name__ == "__main__":
    names = sys.argv[1:] or list(TESTS)
    if set(names) - set(TESTS):
        sys.exit(__doc__)
    bad = total = 0
    with concurrent.futures.ThreadPoolExecutor(len(names)) as pool:
        for lines, good, wrong in pool.map(one, names):
            print(lines, flush=True)
            total, bad = total + good, bad + wrong
    print(f"\n{total} ok, {bad} failed")
    sys.exit(1 if bad else 0)
