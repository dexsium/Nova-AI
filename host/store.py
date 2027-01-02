import sqlite3,json,secrets,hashlib,time,uuid
from contextlib import contextmanager

def now(): return time.time()
def digest(token): return hashlib.sha256(token.encode()).hexdigest()
def pack(value): return json.dumps(value,ensure_ascii=False,separators=(",",":"))

class Store:
    def __init__(self,path):
        self.path=str(path)
        with self.db() as db:
            db.executescript("""
            PRAGMA journal_mode=WAL;
            CREATE TABLE IF NOT EXISTS invites(hash TEXT PRIMARY KEY, expires REAL);
            CREATE TABLE IF NOT EXISTS relay_invites(id TEXT PRIMARY KEY, hash TEXT NOT NULL, expires REAL);
            CREATE TABLE IF NOT EXISTS relay_seen(credential TEXT NOT NULL, request_id TEXT NOT NULL, expires REAL, PRIMARY KEY(credential,request_id));
            CREATE TABLE IF NOT EXISTS devices(id TEXT PRIMARY KEY,name TEXT,hash TEXT UNIQUE,created REAL,revoked INTEGER DEFAULT 0);
            CREATE TABLE IF NOT EXISTS chats(id TEXT PRIMARY KEY,title TEXT,model TEXT,created REAL,updated REAL,archived INTEGER DEFAULT 0,pinned INTEGER DEFAULT 0);
            CREATE TABLE IF NOT EXISTS messages(id INTEGER PRIMARY KEY AUTOINCREMENT,chat TEXT,role TEXT,content TEXT,created REAL);
            CREATE TABLE IF NOT EXISTS jobs(id TEXT PRIMARY KEY,request_id TEXT UNIQUE,chat TEXT,project TEXT,mode TEXT,model TEXT,prompt TEXT,status TEXT,created REAL,updated REAL,result TEXT,options TEXT);
            CREATE TABLE IF NOT EXISTS events(seq INTEGER PRIMARY KEY AUTOINCREMENT,job TEXT,kind TEXT,payload TEXT,created REAL);
            CREATE INDEX IF NOT EXISTS events_job ON events(job,seq);
            CREATE TABLE IF NOT EXISTS push_tokens(device TEXT PRIMARY KEY,token TEXT);
            CREATE TABLE IF NOT EXISTS approvals(id TEXT PRIMARY KEY,job TEXT,action TEXT,status TEXT,created REAL);
            """)
    @contextmanager
    def db(self):
        con=sqlite3.connect(self.path,timeout=15)
        con.row_factory=sqlite3.Row
        try:
            with con: yield con
        finally: con.close()
    def query(self,sql,args=()):
        with self.db() as db: return [dict(r) for r in db.execute(sql,args)]
    def execute(self,sql,args=()):
        with self.db() as db: return db.execute(sql,args).rowcount
    def delete_chat(self,chat):
        # Serialize with create_job so a chat cannot be deleted while a job starts.
        with self.db() as db:
            db.execute("BEGIN IMMEDIATE")
            if db.execute("SELECT id FROM jobs WHERE chat=? AND status IN ('queued','running','waiting')",(chat,)).fetchone():
                raise ValueError("Stop the active job before deleting the chat")
            db.execute("DELETE FROM approvals WHERE job IN (SELECT id FROM jobs WHERE chat=?)",(chat,))
            db.execute("DELETE FROM events WHERE job IN (SELECT id FROM jobs WHERE chat=?)",(chat,))
            db.execute("DELETE FROM jobs WHERE chat=?",(chat,))
            db.execute("DELETE FROM messages WHERE chat=?",(chat,))
            return bool(db.execute("DELETE FROM chats WHERE id=?",(chat,)).rowcount)
    def invite(self,ttl=300):
        token=secrets.token_urlsafe(32)
        self.execute("INSERT INTO invites VALUES (?,?)",(digest(token),now()+ttl))
        return token
    def pair(self,invitation,name):
        with self.db() as db:
            db.execute("BEGIN IMMEDIATE")
            row=db.execute("DELETE FROM invites WHERE hash=? AND expires>? RETURNING hash",(digest(invitation),now())).fetchone()
            if not row: raise PermissionError("Invitation invalid or expired")
            token,did=secrets.token_urlsafe(48),str(uuid.uuid4())
            db.execute("INSERT INTO devices(id,name,hash,created) VALUES(?,?,?,?)",(did,name[:80],digest(token),now()))
        return {"device_id":did,"token":token}
    def authenticate(self,token):
        if not token or len(token)>200: return None
        rows=self.query("SELECT id,name FROM devices WHERE hash=? AND revoked=0",(digest(token),))
        return rows[0] if rows else None
    def create_job(self,req):
        with self.db() as db:
            db.execute("BEGIN IMMEDIATE")
            existing=db.execute("SELECT * FROM jobs WHERE request_id=?",(req["request_id"],)).fetchone()
            if existing: return dict(existing),False
            chat=req.get("chat") or str(uuid.uuid4()); t=now()
            if req.get("chat") and not db.execute("SELECT id FROM chats WHERE id=?",(chat,)).fetchone(): raise ValueError("Unknown chat")
            if db.execute("SELECT id FROM jobs WHERE chat=? AND status IN ('queued','running','waiting')",(chat,)).fetchone(): raise ValueError("Chat already has active job")
            db.execute("INSERT OR IGNORE INTO chats(id,title,model,created,updated) VALUES(?,?,?,?,?)",(chat,req["prompt"][:70],req["model"],t,t))
            db.execute("UPDATE chats SET updated=?,model=? WHERE id=?",(t,req["model"],chat))
            job=str(uuid.uuid4())
            db.execute("INSERT INTO jobs VALUES (?,?,?,?,?,?,?,?,?,?,?,?)",(job,req["request_id"],chat,req.get("project"),req["mode"],req["model"],req["prompt"],"queued",t,t,None,pack(req.get("options",{}))))
            db.execute("INSERT INTO messages(chat,role,content,created) VALUES(?,?,?,?)",(chat,"user",req["prompt"],t))
            return dict(db.execute("SELECT * FROM jobs WHERE id=?",(job,)).fetchone()),True
    def event(self,job,kind,payload):
        self.execute("INSERT INTO events(job,kind,payload,created) SELECT ?,?,?,? WHERE EXISTS (SELECT 1 FROM jobs WHERE id=?)",(job,kind,pack(payload),now(),job))
    def events(self,job,after=0,limit=200):
        rows=self.query("SELECT seq,job,kind,payload,created FROM events WHERE job=? AND seq>? ORDER BY seq LIMIT ?",(job,after,limit))
        for row in rows: row["payload"]=json.loads(row["payload"])
        return rows
    def finish(self,job,status,result):
        with self.db() as db:
            db.execute("UPDATE jobs SET status=?,result=?,updated=? WHERE id=?",(status,result,now(),job))
            if result: db.execute("INSERT INTO messages(chat,role,content,created) SELECT chat,'assistant',?,? FROM jobs WHERE id=?",(result,now(),job))
            db.execute("INSERT INTO events(job,kind,payload,created) VALUES(?,?,?,?)",(job,"status",pack({"status":status}),now()))
    def recover(self):
        with self.db() as db:
            db.execute("UPDATE jobs SET status='interrupted',updated=? WHERE status IN ('queued','running','waiting')",(now(),))
            db.execute("UPDATE approvals SET status='cancelled' WHERE status='pending'")
