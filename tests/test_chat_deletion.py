import tempfile
import unittest
from pathlib import Path
from host.store import Store

class ChatDeletionTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.store = Store(Path(self.temp.name) / "test.sqlite")
    def create(self, key):
        job, _ = self.store.create_job(dict(request_id=key, prompt="hello", model="test", mode="chat"))
        return job
    def test_delete_is_atomic_and_preserves_other_chats(self):
        a, b = self.create("a"), self.create("b")
        self.store.finish(a["id"], "completed", "response")
        self.store.execute("INSERT INTO approvals VALUES(?,?,?,?,?)", ("a", a["id"], "{}", "approved", 0))
        self.assertTrue(self.store.delete_chat(a["chat"]))
        for table in ("chats", "messages", "jobs", "events", "approvals"):
            field = "id" if table == "chats" else "job" if table in ("events", "approvals") else "chat"
            value = a["id"] if field == "job" else a["chat"]
            self.assertEqual(self.store.query(f"SELECT * FROM {table} WHERE {field}=?", (value,)), [])
        self.assertFalse(self.store.delete_chat(a["chat"]))
        self.assertTrue(self.store.query("SELECT * FROM chats WHERE id=?", (b["chat"],)))
        self.store.event(a["id"], "push", {})
        self.assertFalse(self.store.events(a["id"]))
    def test_active_chat_cannot_be_deleted(self):
        job = self.create("active")
        with self.assertRaises(ValueError):
            self.store.delete_chat(job["chat"])
        self.assertTrue(self.store.query("SELECT * FROM chats WHERE id=?", (job["chat"],)))
