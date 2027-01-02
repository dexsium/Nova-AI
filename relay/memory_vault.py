"""Relay memory stores opaque encrypted records, separately for each authenticated Host/device."""
import base64
import sqlite3
import time
from contextlib import contextmanager
from relay.wss_crypto import valid_id

class Vault:
    def __init__(self,path):
        self.path=str(path)
        with self.db() as db:
            db.executescript("""
            CREATE TABLE IF NOT EXISTS memory_settings(host TEXT,device TEXT,enabled INTEGER NOT NULL,PRIMARY KEY(host,device));
            CREATE TABLE IF NOT EXISTS memory_entries(host TEXT,device TEXT,id TEXT,box TEXT NOT NULL,created REAL NOT NULL,PRIMARY KEY(host,device,id));
            """)
    @contextmanager
    def db(self):
        db=sqlite3.connect(self.path,timeout=10)
        try:
            with db:yield db
        finally:db.close()
    def call(self,host,value):
        device=value.get("device"); action=value.get("action")
        if not valid_id(device) or action not in ("get","enable","add","delete","clear"):raise ValueError("Invalid memory request")
        with self.db() as db:
            db.execute("BEGIN IMMEDIATE")
            row=db.execute("SELECT enabled FROM memory_settings WHERE host=? AND device=?",(host,device)).fetchone()
            enabled=bool(row and row[0])
            if action=="enable":
                if type(value.get("enabled")) is not bool:raise ValueError("Invalid preference")
                enabled=value["enabled"]
                db.execute("INSERT INTO memory_settings VALUES(?,?,?) ON CONFLICT(host,device) DO UPDATE SET enabled=excluded.enabled",(host,device,enabled))
            elif action=="add":
                if not enabled:raise ValueError("Memory disabled")
                ident=value.get("id");box=value.get("box")
                if not valid_id(ident) or not isinstance(box,str) or len(box)>4000:raise ValueError("Invalid encrypted record")
                if not 29<=len(base64.b64decode(box,validate=True))<=2500:raise ValueError("Invalid encrypted record")
                count=db.execute("SELECT count(*) FROM memory_entries WHERE host=? AND device=?",(host,device)).fetchone()[0]
                if count>=100:raise ValueError("Memory full")
                db.execute("INSERT OR IGNORE INTO memory_entries VALUES(?,?,?,?,?)",(host,device,ident,box,time.time()))
            elif action=="delete":
                if not valid_id(value.get("id")):raise ValueError("Invalid record")
                db.execute("DELETE FROM memory_entries WHERE host=? AND device=? AND id=?",(host,device,value["id"]))
            elif action=="clear":db.execute("DELETE FROM memory_entries WHERE host=? AND device=?",(host,device))
            rows=db.execute("SELECT id,box,created FROM memory_entries WHERE host=? AND device=? ORDER BY created DESC",(host,device)).fetchall()
            return {"enabled":enabled,"entries":[dict(id=i,box=b,created=t) for i,b,t in rows]}
