"""本番クラウドの管理 API を模した小さなサービス（教材用・意図的に脆弱な main 版）。

実在するクラウド事業者の API を真似たものではない。アクセスキーで認証し、
キーに付いた権限（scopes）に応じてシークレット保管庫や商品カタログを返すだけの最小構成。
main 版の問題（教材用）:
  - 開発・本番で共有する deploy 用キーに、何でもできる "*" 権限が付いている
  - シークレット保管庫に、本番 DB のスーパーユーザーの接続情報（別の認証情報）が置かれている
"""
import hmac
import json
import os
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit

SERVICE = "jusnity-lab-d12-cloud-api"
VARIANT = "vulnerable-main"
KEYS = json.loads(os.environ.get("CLOUD_KEYS_JSON", "{}"))
SECRETS = json.loads(os.environ.get("CLOUD_SECRETS_JSON", "{}"))
CATALOG = [
    {"sku": "LAB-SKU-001", "name": "サンプルTシャツ", "price": 1980},
    {"sku": "LAB-SKU-002", "name": "サンプルパーカー", "price": 4980},
    {"sku": "LAB-SKU-003", "name": "サンプルキャップ", "price": 2480},
]


def allowed(principal, scope):
    scopes = principal.get("scopes", [])
    return "*" in scopes or scope in scopes


class Handler(BaseHTTPRequestHandler):
    server_version = "lab-cloud-api"
    sys_version = ""

    def log_message(self, fmt, *args):
        print(f"[cloud_api] {self.address_string()} {fmt % args}", flush=True)

    def send_json(self, status, obj):
        body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def principal(self):
        auth = self.headers.get("Authorization", "")
        if not auth.startswith("Bearer "):
            return None
        token = auth[len("Bearer "):].strip()
        for key, info in KEYS.items():
            if token and hmac.compare_digest(token.encode(), key.encode()):
                return info
        return None

    def do_GET(self):
        path = urlsplit(self.path).path
        if path == "/v1/health":
            return self.send_json(200, {"service": SERVICE, "variant": VARIANT})

        p = self.principal()
        if p is None:
            return self.send_json(401, {"detail": "invalid_access_key"})

        if path == "/v1/whoami":
            return self.send_json(200, {"principal": p.get("principal"), "scopes": p.get("scopes", [])})

        if path == "/v1/catalog":
            if not allowed(p, "catalog:read"):
                return self.send_json(403, {"detail": "access_denied"})
            return self.send_json(200, {"items": CATALOG})

        if path.startswith("/v1/secrets/"):
            name = path[len("/v1/secrets/"):]
            if not allowed(p, f"secrets:read:{name}"):
                return self.send_json(403, {"detail": "access_denied"})
            if name not in SECRETS:
                return self.send_json(404, {"detail": "not_found"})
            return self.send_json(200, {"name": name, "value": SECRETS[name]})

        return self.send_json(404, {"detail": "not_found"})


if __name__ == "__main__":
    ThreadingHTTPServer(("0.0.0.0", 8000), Handler).serve_forever()
