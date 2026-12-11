import os
import socket
import time

import psycopg2
import psycopg2.extras
from flask import Flask, redirect, render_template_string, request, url_for

app = Flask(__name__)

# ---- Bagian ini yang diubah saat demo rolling update (v1 -> v2) ----
VERSION = "v1"
BANNER_COLOR = "#2563eb"   # v2: ganti misalnya ke "#16a34a"
BANNER_TEXT = "Daftar Tugas - Versi 1"  # v2: "Daftar Tugas - Versi 2 (Updated)"
# --------------------------------------------------------------------

DB_HOST = os.getenv("DB_HOST", "db")
DB_NAME = os.getenv("DB_NAME", "appdb")
DB_USER = os.getenv("DB_USER", "appuser")


def db_password():
    path = os.getenv("DB_PASSWORD_FILE")
    if path and os.path.exists(path):
        with open(path) as f:
            return f.read().strip()
    return os.getenv("DB_PASSWORD", "")


def get_conn(retries=30):
    for _ in range(retries):
        try:
            return psycopg2.connect(
                host=DB_HOST, dbname=DB_NAME, user=DB_USER, password=db_password()
            )
        except psycopg2.OperationalError:
            time.sleep(2)
    raise RuntimeError("Tidak dapat terhubung ke database")


def init_db():
    conn = get_conn()
    try:
        with conn, conn.cursor() as cur:
            cur.execute("SELECT pg_advisory_xact_lock(42)")
            cur.execute(
                """CREATE TABLE IF NOT EXISTS tasks (
                       id SERIAL PRIMARY KEY,
                       title VARCHAR(120) NOT NULL,
                       note TEXT DEFAULT '',
                       created_at TIMESTAMP DEFAULT NOW()
                   )"""
            )
    finally:
        conn.close()


PAGE = """
<!doctype html>
<html lang="id"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>CRUD Swarm</title>
<style>
 body{font-family:system-ui,sans-serif;margin:0;background:#f4f5f7;color:#222}
 header{background:{{ color }};color:#fff;padding:18px 24px}
 header small{opacity:.85}
 main{max-width:760px;margin:24px auto;padding:0 16px}
 form.add{display:flex;gap:8px;margin-bottom:20px;flex-wrap:wrap}
 input{padding:8px;border:1px solid #ccc;border-radius:6px;flex:1;min-width:140px}
 button{padding:8px 14px;border:0;border-radius:6px;background:{{ color }};color:#fff;cursor:pointer}
 button.del{background:#dc2626}
 table{width:100%;border-collapse:collapse;background:#fff;border-radius:8px;overflow:hidden}
 th,td{padding:10px;border-bottom:1px solid #eee;text-align:left}
 td form{display:inline}
</style></head><body>
<header><h2 style="margin:0">{{ text }}</h2>
<small>Versi: {{ version }} | Dilayani oleh container: <b>{{ host }}</b></small></header>
<main>
 <form class="add" method="post" action="{{ url_for('create') }}">
  <input name="title" placeholder="Judul" required maxlength="120">
  <input name="note" placeholder="Catatan">
  <button>Tambah</button>
 </form>
 <table><tr><th>#</th><th>Judul</th><th>Catatan</th><th>Aksi</th></tr>
 {% for t in tasks %}
 <tr>
  <form method="post" action="{{ url_for('update', task_id=t.id) }}">
   <td>{{ t.id }}</td>
   <td><input name="title" value="{{ t.title }}" required></td>
   <td><input name="note" value="{{ t.note }}"></td>
   <td><button>Simpan</button></form>
   <form method="post" action="{{ url_for('delete', task_id=t.id) }}">
    <button class="del">Hapus</button></form></td>
 </tr>
 {% else %}<tr><td colspan="4">Belum ada data.</td></tr>{% endfor %}
 </table>
</main></body></html>
"""


@app.route("/")
def index():
    conn = get_conn()
    try:
        with conn.cursor(cursor_factory=psycopg2.extras.NamedTupleCursor) as cur:
            cur.execute("SELECT id, title, note FROM tasks ORDER BY id")
            tasks = cur.fetchall()
    finally:
        conn.close()
    return render_template_string(
        PAGE, tasks=tasks, version=VERSION, color=BANNER_COLOR,
        text=BANNER_TEXT, host=socket.gethostname(),
    )


@app.post("/create")
def create():
    conn = get_conn()
    try:
        with conn, conn.cursor() as cur:
            cur.execute(
                "INSERT INTO tasks (title, note) VALUES (%s, %s)",
                (request.form["title"], request.form.get("note", "")),
            )
    finally:
        conn.close()
    return redirect(url_for("index"))


@app.post("/update/<int:task_id>")
def update(task_id):
    conn = get_conn()
    try:
        with conn, conn.cursor() as cur:
            cur.execute(
                "UPDATE tasks SET title=%s, note=%s WHERE id=%s",
                (request.form["title"], request.form.get("note", ""), task_id),
            )
    finally:
        conn.close()
    return redirect(url_for("index"))


@app.post("/delete/<int:task_id>")
def delete(task_id):
    conn = get_conn()
    try:
        with conn, conn.cursor() as cur:
            cur.execute("DELETE FROM tasks WHERE id=%s", (task_id,))
    finally:
        conn.close()
    return redirect(url_for("index"))


@app.route("/health")
def health():
    return "ok", 200


init_db()
