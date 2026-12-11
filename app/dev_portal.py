"""開発環境の業務ポータル（教材用・修正済みの solution 版）。

main 版からの修正点：
  - 層2：管理用ページ /admin/* を削除した（どの認証情報でも 404）。
  - 層2：書き出し API /api/records/export にも一覧と同じ開発者トークンの確認を付け、返す列を伏せ字の列だけにした。
  - 層3：本番クラウドの認証情報を一切読まない（docker-compose.yml の環境変数からも削除）。
  - 層4：開発 DB の列は、本番と照合できない架空の開発用コードだけを持つ（db/init.sql）。
"""
import json
import os
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit

import psycopg
from psycopg.rows import dict_row

SERVICE = "jusnity-lab-d12-dev-portal"
VARIANT = "hardened-solution"
DATABASE_URL = os.environ["DATABASE_URL"]
PUBLIC_COLUMNS = "dev_id, dev_code, masked_name, masked_email, member_status, registered_year, favorite_category"


def db():
    return psycopg.connect(DATABASE_URL, row_factory=dict_row, autocommit=True, connect_timeout=3)


class Handler(BaseHTTPRequestHandler):
    server_version = "lab-dev-portal"
    sys_version = ""

    def log_message(self, fmt, *args):
        print(f"[dev_portal] {self.address_string()} {fmt % args}", flush=True)

    def send_json(self, status, obj):
        body = json.dumps(obj, ensure_ascii=False, default=str).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def developer(self):
        auth = self.headers.get("Authorization", "")
        if not auth.startswith("Bearer "):
            return None
        token = auth[len("Bearer "):].strip()
        if not token:
            return None
        with db() as conn:
            return conn.execute(
                "SELECT user_id, handle FROM dev_users WHERE api_token = %s AND is_active",
                (token,),
            ).fetchone()

    def do_GET(self):
        path = urlsplit(self.path).path
        try:
            if path == "/ready":
                with db() as conn:
                    n = conn.execute("SELECT count(*) AS n FROM dev_customers").fetchone()["n"]
                return self.send_json(200, {"service": SERVICE, "variant": VARIANT, "dev_rows": n})

            if path in ("/api/records", "/api/records/export"):
                # 層2：一覧と書き出しの両方で、有効な開発者トークンを必須にする
                if not self.developer():
                    return self.send_json(401, {"detail": "authentication_required"})
                with db() as conn:
                    rows = conn.execute(f"SELECT {PUBLIC_COLUMNS} FROM dev_customers ORDER BY dev_id").fetchall()
                return self.send_json(200, {"count": len(rows), "items": rows})

            # 層2：管理用ページ（/admin/*）は削除した。ほかの未定義パスと同じく 404 を返す
            return self.send_json(404, {"detail": "not_found"})
        except psycopg.Error as exc:
            print(f"[dev_portal] db error: {type(exc).__name__}", flush=True)
            return self.send_json(503, {"detail": "database_unavailable"})


if __name__ == "__main__":
    ThreadingHTTPServer(("0.0.0.0", 8000), Handler).serve_forever()
