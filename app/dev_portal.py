"""開発環境の業務ポータル（教材用・意図的に脆弱な main 版）。

開発環境のデータベース lab_dev には「過去時点の本番データを複製し、氏名や連絡先を伏せ字にしたもの」を置いている想定。
このファイルには教材用の脆弱性が3つある（どれも架空の実装で、実在システムの推定ではない）。
  - /api/records/export : 夜間バッチ用に作った書き出し API に認証チェックが付いていない
  - /admin/config       : 共有の固定 Basic 認証だけで守られた管理用ページが、本番クラウドの認証情報を表示する
  - 返す列             : 本番と突き合わせできる会員コード・ログイン名・郵便番号をそのまま返す
"""
import base64
import hmac
import json
import os
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit

import psycopg
from psycopg.rows import dict_row

SERVICE = "jusnity-lab-d12-dev-portal"
VARIANT = "vulnerable-main"
DATABASE_URL = os.environ["DATABASE_URL"]
DEV_ADMIN_USER = os.environ.get("DEV_ADMIN_USER", "")
DEV_ADMIN_PASS = os.environ.get("DEV_ADMIN_PASS", "")
# 教材用の設定ミス：開発環境のコンテナが本番クラウドの認証情報を持っている
PROD_CLOUD_ACCESS_KEY = os.environ.get("PROD_CLOUD_ACCESS_KEY", "")
PROD_CLOUD_ENDPOINT = os.environ.get("PROD_CLOUD_ENDPOINT", "")


def db():
    return psycopg.connect(DATABASE_URL, row_factory=dict_row, autocommit=True, connect_timeout=3)


class Handler(BaseHTTPRequestHandler):
    server_version = "lab-dev-portal"
    sys_version = ""

    def log_message(self, fmt, *args):
        print(f"[dev_portal] {self.address_string()} {fmt % args}", flush=True)

    def send_json(self, status, obj, headers=None):
        body = json.dumps(obj, ensure_ascii=False, default=str).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        for k, v in (headers or {}).items():
            self.send_header(k, v)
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

    def basic_admin_ok(self):
        auth = self.headers.get("Authorization", "")
        if not auth.startswith("Basic "):
            return False
        try:
            user, _, pw = base64.b64decode(auth[len("Basic "):]).decode("utf-8").partition(":")
        except Exception:
            return False
        return (bool(DEV_ADMIN_USER) and hmac.compare_digest(user.encode(), DEV_ADMIN_USER.encode())
                and hmac.compare_digest(pw.encode(), DEV_ADMIN_PASS.encode()))

    def do_GET(self):
        path = urlsplit(self.path).path
        try:
            if path == "/ready":
                with db() as conn:
                    n = conn.execute("SELECT count(*) AS n FROM dev_customers").fetchone()["n"]
                return self.send_json(200, {"service": SERVICE, "variant": VARIANT, "dev_rows": n})

            if path == "/api/records":
                dev = self.developer()
                if not dev:
                    return self.send_json(401, {"detail": "authentication_required"})
                with db() as conn:
                    rows = conn.execute(
                        "SELECT dev_id, masked_name, masked_email, member_status, registered_year, favorite_category "
                        "FROM dev_customers ORDER BY dev_id"
                    ).fetchall()
                return self.send_json(200, {"count": len(rows), "items": rows})

            if path == "/api/records/export":
                # 脆弱性（教材用）：夜間バッチ用の書き出し API にだけ認証チェックを付け忘れている。
                # しかも本番と突き合わせできる列（会員コード・ログイン名・郵便番号）を全件そのまま返す。
                with db() as conn:
                    rows = conn.execute("SELECT * FROM dev_customers ORDER BY dev_id").fetchall()
                return self.send_json(200, {"count": len(rows), "items": rows})

            if path.startswith("/admin"):
                # 侵入口（教材用）：共有の固定 Basic 認証だけで守られた管理用ページ
                if not self.basic_admin_ok():
                    return self.send_json(401, {"detail": "authentication_required"},
                                          {"WWW-Authenticate": 'Basic realm="lab-dev-admin"'})
                if path in ("/admin", "/admin/", "/admin/config"):
                    # 本番クラウドの認証情報を、設定確認のためにそのまま画面へ出している
                    return self.send_json(200, {
                        "environment": "development",
                        "prod_cloud_endpoint": PROD_CLOUD_ENDPOINT,
                        "prod_cloud_access_key": PROD_CLOUD_ACCESS_KEY,
                        "note": "deploy 用の共有キー（開発・本番共通）",
                    })
                return self.send_json(404, {"detail": "not_found"})

            return self.send_json(404, {"detail": "not_found"})
        except psycopg.Error as exc:
            print(f"[dev_portal] db error: {type(exc).__name__}", flush=True)
            return self.send_json(503, {"detail": "database_unavailable"})


if __name__ == "__main__":
    ThreadingHTTPServer(("0.0.0.0", 8000), Handler).serve_forever()
