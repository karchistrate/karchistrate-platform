"""Offline tests: python3 -m unittest discover -s infrastructure/products/postgres/backup-check/tests"""
import datetime
import os
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
import database_backups as check  # noqa: E402

NOW = datetime.datetime(2027, 1, 20, 12, tzinfo=datetime.timezone.utc)
OLD = "2027-01-01T00:00:00Z"
STORE = {"metadata": {"namespace": "acme", "name": "orders"}, "status": {"serverRecoveryWindow": {"orders-g1": {"lastSuccessfulBackupTime": "2027-01-20T03:00:05Z"}}}}
SCHEDULE = {"metadata": {"namespace": "acme", "name": "orders-g1"}, "spec": {"cluster": {"name": "orders-g1"}}}


def cluster(created=OLD, archives=True, annotations=None, labels=None, archiving="True", message="no route to host", **parameters):
    plugins = [{"name": check.PLUGIN, "isWALArchiver": True, "parameters": {"barmanObjectName": "orders", **parameters}}] if archives else []
    return {"metadata": {"namespace": "acme", "name": "orders-g1", "creationTimestamp": created, "annotations": annotations, "labels": labels}, "spec": {"plugins": plugins},
            "status": {"conditions": [{"type": "ContinuousArchiving", "status": archiving, "message": message}]}}


def cron(created=OLD):
    return {"metadata": {"namespace": "acme", "name": "orders-drill", "creationTimestamp": created, "labels": {check.KEY + "restore-drill": "true"}}}


def workflow(finished, phase):
    return {"metadata": {"namespace": "acme", "name": f"orders-drill-{finished[8:10]}", "labels": {"workflows.argoproj.io/cron-workflow": "orders-drill"}}, "status": {"finishedAt": finished, "phase": phase}}


def wrong(*clusters, schedules=(SCHEDULE,), stores=(STORE,), backups=(), crons=(), workflows=()):
    return check.look({"clusters": clusters, "scheduledbackups": schedules, "objectstores": stores, "backups": backups, "cronworkflows": crons, "workflows": workflows}, NOW)[0]


class Databases(unittest.TestCase):
    def expect(self, lines, *parts):
        self.assertEqual(len(lines), len(parts), lines)
        for line, part in zip(lines, parts):
            self.assertIn(part, line)

    def test_works(self):
        self.expect(wrong(cluster()))

    def test_without_an_archive(self):
        self.expect(wrong(cluster(archives=False)), "acme/orders-g1 has no backup")

    def test_archiving_turned_off(self):
        paused = cluster()
        paused["spec"]["plugins"][0]["enabled"] = False
        self.expect(wrong(paused), "has no backup")

    def test_none_on_purpose(self):
        self.expect(wrong(cluster(archives=False, annotations={check.KEY + "no-backup": "only a cache"})))

    def test_archiving_fails_also_when_new(self):
        self.expect(wrong(cluster(created="2027-01-20T11:50:00Z", archiving="False"), schedules=(), stores=()), "can't archive: no route to host")
        refused = "unexpected failure invoking barman-cloud-wal-archive: exit status 1"  # what CloudNativePG 1.30 says
        self.expect(wrong(cluster(created="2027-01-20T11:50:00Z", archiving="False", message=refused), schedules=(), stores=()), "another database had this name before")

    def test_new_one_has_time(self):
        self.expect(wrong(cluster(created="2027-01-20T11:00:00Z"), schedules=(), stores=()))

    def test_no_schedule_and_no_backup(self):
        self.expect(wrong(cluster(), schedules=(), stores=()), "has no ScheduledBackup", "has no base backup")

    def test_suspended_schedule(self):
        self.expect(wrong(cluster(), schedules=({**SCHEDULE, "spec": {**SCHEDULE["spec"], "suspend": True}},)), "has no ScheduledBackup")

    def test_old_backup(self):
        store = {**STORE, "status": {"serverRecoveryWindow": {"orders-g1": {"lastSuccessfulBackupTime": "2027-01-17T03:00:00Z"}}}}
        self.expect(wrong(cluster(), stores=(store,)), "since 2027-01-17 03:00")
        newer = {"metadata": {"namespace": "acme"}, "spec": {"cluster": {"name": "orders-g1"}}, "status": {"phase": "completed", "stoppedAt": "2027-01-20T01:00:00Z"}}
        self.expect(wrong(cluster(), stores=(store,), backups=(newer,)))

    def test_folder_of_its_own(self):
        self.expect(wrong(cluster(serverName="orders-20270101")), "has no base backup")

    def test_stopped(self):
        self.expect(wrong(cluster(annotations={"cnpg.io/hibernation": "on"}, archiving="False"), schedules=()))
        self.expect(wrong(cluster(annotations={"cnpg.io/fencedInstances": '["*"]'}, archiving="False"), schedules=()))

    def test_drill_left_over(self):
        self.expect(wrong(cluster(archives=False, labels={check.KEY + "restore-drill": "true"})), "still there after a day")
        self.expect(wrong(cluster(created="2027-01-20T11:00:00Z", archives=False, labels={check.KEY + "restore-drill": "true"})))

    def test_drills(self):
        good, bad = workflow("2027-01-17T04:02:00Z", "Succeeded"), workflow("2027-01-10T04:02:00Z", "Failed")
        self.expect(wrong(crons=(cron(),), workflows=(bad, good)))
        self.expect(wrong(crons=(cron(),), workflows=(bad,)), "orders-drill-10, ended as Failed")
        self.expect(wrong(crons=(cron(),), workflows=(workflow("2027-01-03T04:02:00Z", "Succeeded"),)), "the last restore drill is from 2027-01-03")
        self.expect(wrong(crons=(cron(),)), "has no result of a restore drill")
        self.expect(wrong(crons=(cron("2027-01-19T00:00:00Z"),)))


if __name__ == "__main__":
    unittest.main()
