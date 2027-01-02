"""Keys, tokens and certificates for the stand-ins of Keycloak and Substrate's issuer: keys.py <folder> <domain>. Needs openssl."""
import base64
import json
import os
import subprocess
import sys
import time

FOLDER, DOMAIN = sys.argv[1:]
KEYCLOAK, SUBSTRATE = f"https://iam.{DOMAIN}/realms/platform", "https://idp.ate-system.svc"


def openssl(*args, stdin=None):
    return subprocess.run(["openssl", *args], input=stdin, capture_output=True, check=True).stdout


def text(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def issuer(name):
    """Its key as JWKS, and a function that signs."""
    key = f"{FOLDER}/{name}.key"
    openssl("genrsa", "-out", key, "2048")
    modulus = bytes.fromhex(openssl("rsa", "-in", key, "-noout", "-modulus").decode().strip().split("=")[1])
    with open(f"{FOLDER}/{name}.json", "w", encoding="utf-8") as file:
        json.dump({"keys": [{"kty": "RSA", "use": "sig", "alg": "RS256", "kid": name, "n": text(modulus), "e": "AQAB"}]}, file)

    def sign(**claims):
        head, now = {"alg": "RS256", "typ": "JWT", "kid": name}, int(time.time())
        body = ".".join(text(json.dumps(part).encode()) for part in (head, {"iat": now, "exp": now + 7200, **claims}))
        return f"{body}.{text(openssl('dgst', '-sha256', '-sign', key, stdin=body.encode()))}"
    return sign


keycloak, substrate, strange = issuer("keycloak"), issuer("substrate"), issuer("strange")
reader = {"iss": KEYCLOAK, "sub": "1234", "preferred_username": "ada", "aud": ["acme-shop"], "groups": ["acme-reader"]}
agent = {"iss": SUBSTRATE, "sub": "actor/acme-bot/helper-1", "aud": ["acme-notes", "acme-docs"]}
tokens = {
    "reader": keycloak(**reader),
    "other-role": keycloak(**{**reader, "groups": ["globex-reader"]}),
    "other-audience": keycloak(**{**reader, "aud": ["globex-shop"]}),
    "expired": keycloak(**{**reader, "exp": int(time.time()) - 3600}),
    "strange-key": strange(**reader),
    "agent": substrate(**agent),
    "agent-other-tools": substrate(**{**agent, "sub": "actor/acme-bot-2/helper-1"}),
    "agent-other-namespace": substrate(**{**agent, "sub": "actor/acme-bot-3/helper-1"}),
    "agent-other-audience": substrate(**{**agent, "aud": ["acme-docs"]}),
    "agent-expired": substrate(**{**agent, "exp": int(time.time()) - 3600}),
    "agent-strange-key": strange(**agent),
}
os.makedirs(f"{FOLDER}/tokens", exist_ok=True)
for name, token in tokens.items():
    with open(f"{FOLDER}/tokens/{name}", "w", encoding="utf-8") as file:
        file.write(token)

openssl("req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "7", "-subj", "/CN=test CA", "-addext", "basicConstraints=critical,CA:TRUE", "-addext", "keyUsage=critical,keyCertSign", "-keyout", f"{FOLDER}/ca.key", "-out", f"{FOLDER}/ca.crt")
for name, host in {"idp": "idp.ate-system.svc", "gateway": f"*.{DOMAIN}"}.items():
    openssl("req", "-new", "-newkey", "rsa:2048", "-nodes", "-subj", f"/CN={name}", "-keyout", f"{FOLDER}/{name}-tls.key", "-out", f"{FOLDER}/{name}.csr")
    with open(f"{FOLDER}/{name}.ext", "w", encoding="utf-8") as file:
        file.write(f"subjectAltName=DNS:{host}\nextendedKeyUsage=serverAuth\nauthorityKeyIdentifier=keyid\n")
    openssl("x509", "-req", "-in", f"{FOLDER}/{name}.csr", "-CA", f"{FOLDER}/ca.crt", "-CAkey", f"{FOLDER}/ca.key", "-CAcreateserial", "-days", "7", "-extfile", f"{FOLDER}/{name}.ext", "-out", f"{FOLDER}/{name}-tls.crt")
