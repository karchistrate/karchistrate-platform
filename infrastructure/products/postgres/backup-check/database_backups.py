"""Find the databases of this cluster that have no working backup, and say why. Runs every hour (cronjob.yaml), only reads.

It looks at every CloudNativePG Cluster, the platform's and the tenants', because CloudNativePG itself says
`ContinuousArchiving: True` for a database that archives nothing (docs/adr/0016). It also looks at the last restore drill of
each database that has one. If something is wrong, the job fails, and the alert KubeJobFailed tells it.

A database that needs no backup says why: the annotation platform.karchistrate.dev/no-backup: "<reason>".
"""
import datetime
import json
import os
import ssl
import sys
import urllib.error
import urllib.request

KEY = "platform.karchistrate.dev/"
PLUGIN = "barman-cloud.cloudnative-pg.io"
NEW = datetime.timedelta(hours=float(os.environ.get("NEW_HOURS", "2")))  # until then it may have no backup yet
BACKUP_AGE = datetime.timedelta(hours=float(os.environ.get("BACKUP_AGE_HOURS", "50")))  # daily, and one may be missing
DRILL_AGE = datetime.timedelta(days=float(os.environ.get("DRILL_AGE_DAYS", "9")))  # weekly
# Barman says it only in its log. What CloudNativePG shows is the exit code: 1 is a refused check, 2 the network.
NAME_USED = (". If the log of its container plugin-barman-cloud says `Expected empty archive`, another database had this name before, and this one is empty"
             " (infrastructure/TENANTS.md)")


def when(text):
    return datetime.datetime.fromisoformat(text.replace("Z", "+00:00")) if text else None


def name(item):
    return f"{item['metadata']['namespace']}/{item['metadata']['name']}"


def stopped(cluster):
    """Somebody has stopped it on purpose: an old generation."""
    annotations = cluster["metadata"].get("annotations") or {}
    return annotations.get("cnpg.io/hibernation") == "on" or '"*"' in annotations.get("cnpg.io/fencedInstances", "")


def archive(cluster):
    """(ObjectStore or "", folder) where it archives, or None."""
    spec = cluster["spec"]
    for plugin in spec.get("plugins") or []:
        if plugin["name"] == PLUGIN and plugin.get("enabled", True) and plugin.get("isWALArchiver"):
            parameters = plugin.get("parameters") or {}
            return parameters.get("barmanObjectName", ""), parameters.get("serverName") or cluster["metadata"]["name"]
    if (spec.get("backup") or {}).get("barmanObjectStore"):
        return "", cluster["metadata"]["name"]
    return None


def last_backup(cluster, stores, backups):
    """When its last good base backup was made, or None."""
    where, namespace = archive(cluster), cluster["metadata"]["namespace"]
    window = ((stores.get((namespace, where[0])) or {}).get("status") or {}).get("serverRecoveryWindow") or {}
    times = [(window.get(where[1]) or {}).get("lastSuccessfulBackupTime"), (cluster.get("status") or {}).get("lastSuccessfulBackup")]
    times += [backup["status"].get("stoppedAt") for backup in backups if backup["metadata"]["namespace"] == namespace
              and backup["spec"]["cluster"]["name"] == cluster["metadata"]["name"] and (backup.get("status") or {}).get("phase") == "completed"]
    return max((when(time) for time in times if time), default=None)


def database(cluster, schedules, stores, backups, now):
    """[what is wrong with its backups]"""
    meta = cluster["metadata"]
    age = now - when(meta["creationTimestamp"])
    if KEY + "restore-drill" in (meta.get("labels") or {}):
        return ["is from a restore drill and is still there after a day. Delete it"] if age > datetime.timedelta(days=1) else []
    if (meta.get("annotations") or {}).get(KEY + "no-backup") or stopped(cluster):
        return []
    if archive(cluster) is None:
        return [f"has no backup. If it needs none, say why with the annotation {KEY}no-backup"]
    wrong = [f"can't archive: {condition.get('message', '')}{NAME_USED if condition.get('message', '').endswith('exit status 1') else ''}" for condition in (cluster.get("status") or {}).get("conditions") or []
             if condition["type"] == "ContinuousArchiving" and condition["status"] == "False"]
    if age < NEW:
        return wrong
    if not any(item["metadata"]["namespace"] == meta["namespace"] and item["spec"]["cluster"]["name"] == meta["name"] and not item["spec"].get("suspend") for item in schedules):
        wrong.append("has no ScheduledBackup")
    last = last_backup(cluster, stores, backups)
    if last is None:
        wrong.append("has no base backup, so it can't be restored")
    elif now - last > BACKUP_AGE:
        wrong.append(f"has no new base backup since {last:%Y-%m-%d %H:%M} UTC")
    return wrong


def drill(cron, workflows, now):
    """[what is wrong with the last drill of this CronWorkflow]"""
    done = [item for item in workflows if item["metadata"]["namespace"] == cron["metadata"]["namespace"]
            and (item["metadata"].get("labels") or {}).get("workflows.argoproj.io/cron-workflow") == cron["metadata"]["name"] and (item.get("status") or {}).get("finishedAt")]
    if not done:
        return ["has no result of a restore drill"] if now - when(cron["metadata"]["creationTimestamp"]) > DRILL_AGE else []
    last = max(done, key=lambda item: item["status"]["finishedAt"])
    if last["status"].get("phase") != "Succeeded":
        return [f"the last restore drill, {last['metadata']['name']}, ended as {last['status'].get('phase')}: {last['status'].get('message', '')}"]
    return [f"the last restore drill is from {last['status']['finishedAt']}"] if now - when(last["status"]["finishedAt"]) > DRILL_AGE else []


def look(items, now):
    """(lines of what is wrong, lines of what is left out on purpose). items: {plural: [objects]}"""
    stores = {(item["metadata"]["namespace"], item["metadata"]["name"]): item for item in items["objectstores"]}
    wrong, left_out = [], []
    for cluster in sorted(items["clusters"], key=name):
        wrong += [f"{name(cluster)} {text}" for text in database(cluster, items["scheduledbackups"], stores, items["backups"], now)]
        reason = (cluster["metadata"].get("annotations") or {}).get(KEY + "no-backup")
        if reason:
            left_out.append(f"{name(cluster)} has no backup on purpose: {reason}")
        elif stopped(cluster):
            left_out.append(f"{name(cluster)} is stopped")
    for cron in sorted(items["cronworkflows"], key=name):
        if KEY + "restore-drill" in (cron["metadata"].get("labels") or {}):
            wrong += [f"{name(cron)}: {text}" for text in drill(cron, items["workflows"], now)]
    return wrong, left_out


def read(group, plural):
    account = "/var/run/secrets/kubernetes.io/serviceaccount"
    with open(f"{account}/token", encoding="utf-8") as file:
        token = file.read()
    request = urllib.request.Request(f"https://kubernetes.default.svc/apis/{group}/{plural}", headers={"Authorization": f"Bearer {token}"})
    try:
        with urllib.request.urlopen(request, timeout=30, context=ssl.create_default_context(cafile=f"{account}/ca.crt")) as answer:
            return json.load(answer)["items"]
    except urllib.error.HTTPError as error:
        if error.code == 404:  # this cluster doesn't have the kind
            return []
        raise


def main():
    groups = {"clusters": "postgresql.cnpg.io/v1", "scheduledbackups": "postgresql.cnpg.io/v1", "backups": "postgresql.cnpg.io/v1", "objectstores": "barmancloud.cnpg.io/v1",
              "cronworkflows": "argoproj.io/v1alpha1", "workflows": "argoproj.io/v1alpha1"}
    items = {plural: read(group, plural) for plural, group in groups.items()}
    wrong, left_out = look(items, datetime.datetime.now(datetime.timezone.utc))
    for line in left_out:
        print(f"      {line}")
    for line in wrong:
        print(f"WRONG {line}")
    print(f"{len(items['clusters'])} databases, {len(wrong)} problems. What to do: docs/OPERATORS-MANUAL.md, \"Backups of databases\"")
    return bool(wrong)


if __name__ == "__main__":
    sys.exit(main())
