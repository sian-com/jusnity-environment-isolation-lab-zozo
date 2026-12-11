#!/usr/bin/env bash
# solution ブランチ（多層修正済み）の4つの層を、それぞれ独立に検証する。正常系が動くことも確かめる。
# 修正点を1つでも main の状態に戻すと、いずれかの段階で失敗する（0 以外で終わる）。多くはその層の検査 [1]〜[4] で落ちるが、
# ファイルを丸ごと戻すと準備段階 [0] や別の層で先に落ちることがある（gateway/nginx.conf → gateway が起動できず [0]、
# app/dev_portal.py → [0]、db/init.sql → 一覧が表の列と合わず [2]）。[0] で落ちたときは関係する層のヒントを出す。
# 注意：これは solution の修正例専用の検査で、拒否ステータス（401）、開発用データ（dev_customers の4件と返す列）、
# 用途別キー lab_ck_storefront_0002、エラー文の文言など solution の実装そのものを確かめる。README の手順2の条件を
# 満たす別の直し方（403／404 で拒否、管理用ページを強い認証にする、ロールのパスワード再設定 など）は、ここでは不合格になる。
set -euo pipefail

cd "$(dirname "$0")/.."
PORT="${LAB_PORT:-20500}"
BASE_URL="http://127.0.0.1:${PORT}"
LEAKED_KEY="lab_ck_shared_deploy_0001"
STOREFRONT_KEY="lab_ck_storefront_0002"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

echo "=== [0] Waiting for the lab gateway, cloud API and the internal development portal ==="
ready_ok=0
for _ in $(seq 1 40); do
  code="$(curl -sS -m 2 -o "$TMP_DIR/healthz.json" -w '%{http_code}' "${BASE_URL}/healthz" 2>/dev/null || true)"
  if [[ "$code" == "200" ]]; then
    if python3 -c 'import sys,json; d=json.load(open(sys.argv[1])); sys.exit(0 if d.get("service")=="jusnity-lab-d12-gateway" else 1)' "$TMP_DIR/healthz.json" 2>/dev/null; then
      ready_ok=1
      break
    fi
    fail "another service (not jusnity-lab-d12-gateway) answers on ${BASE_URL}. Stop it or set LAB_PORT."
  fi
  sleep 1
done
[[ "$ready_ok" -eq 1 ]] || fail "jusnity-lab-d12-gateway did not become ready on ${BASE_URL} (hint for Layer 1: if gateway/nginx.conf still forwards to dev_portal, which is not on the gateway's network, nginx cannot resolve it and exits. See 'docker compose logs gateway'.)"

cloud_ok=0
for _ in $(seq 1 30); do
  if curl -fsS -m 2 "${BASE_URL}/cloud/v1/health" 2>/dev/null | python3 -c 'import sys,json; d=json.load(sys.stdin); sys.exit(0 if d.get("service")=="jusnity-lab-d12-cloud-api" and d.get("variant")=="hardened-solution" else 1)' 2>/dev/null; then
    cloud_ok=1
    break
  fi
  sleep 1
done
[[ "$cloud_ok" -eq 1 ]] || fail "jusnity-lab-d12-cloud-api (hardened-solution) did not become ready behind the gateway"

dev_ok=0
for _ in $(seq 1 30); do
  if docker compose exec -T dev_portal python3 -c 'import json,sys,urllib.request; d=json.load(urllib.request.urlopen("http://127.0.0.1:8000/ready", timeout=2)); sys.exit(0 if d.get("service")=="jusnity-lab-d12-dev-portal" and d.get("variant")=="hardened-solution" and isinstance(d.get("dev_rows"), int) and d.get("dev_rows")>=1 else 1)' >/dev/null 2>&1; then
    dev_ok=1
    break
  fi
  sleep 1
done
[[ "$dev_ok" -eq 1 ]] || fail "jusnity-lab-d12-dev-portal (hardened-solution) did not become ready inside its container (hint for Layers 2/4: app/dev_portal.py and the dev_customers table in db/init.sql must match, and init.sql changes need 'docker compose down -v'. See 'docker compose logs dev_portal db'.)"

docker compose exec -T db psql -U postgres -d lab_prod -tAc "SELECT 1" > "$TMP_DIR/sock.txt" || fail "could not run psql inside the db container"
[[ "$(tr -d '[:space:]' < "$TMP_DIR/sock.txt")" == "1" ]] || fail "unexpected psql output inside the db container"

echo "=== [1] Layer 1: the development portal is not reachable from the edge, and only the gateway publishes a host port ==="
for path in /dev/ready /dev/api/records/export /dev/api/records /dev/admin/config /dev/; do
  code="$(curl -sS -m 5 -o "$TMP_DIR/edge.json" -w '%{http_code}' -u 'devadmin:devadmin' "${BASE_URL}${path}")"
  [[ "$code" == "404" ]] || fail "expected 404 at the edge for ${path}, got ${code}"
  python3 - "$TMP_DIR/edge.json" "$path" <<'PY'
import json, pathlib, sys
raw = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
if json.loads(raw) != {"detail": "not_found"}:
    sys.exit(f"FAIL: unexpected edge body for {sys.argv[2]}: {raw[:200]}")
PY
done

python3 - "$PORT" "$(docker compose ps -q gateway)" "$(docker compose ps -q dev_portal)" "$(docker compose ps -q cloud_api)" "$(docker compose ps -q db)" <<'PY'
import json, subprocess, sys
port, gw, dev, cloud, db = sys.argv[1:6]
for name, cid in (("gateway", gw), ("dev_portal", dev), ("cloud_api", cloud), ("db", db)):
    if not cid:
        sys.exit(f"FAIL: container for {name} not found")
def ports(cid):
    return json.loads(subprocess.check_output(["docker", "inspect", "-f", "{{json .NetworkSettings.Ports}}", cid], text=True)) or {}
for name, cid in (("dev_portal", dev), ("cloud_api", cloud), ("db", db)):
    published = {k: v for k, v in ports(cid).items() if v}
    if published:
        sys.exit(f"FAIL: {name} publishes host ports: {published}")
gp = {k: v for k, v in ports(gw).items() if v}
b = gp.get("8080/tcp") or []
if set(gp) != {"8080/tcp"} or len(b) != 1 or b[0].get("HostIp") != "127.0.0.1" or b[0].get("HostPort") != port:
    sys.exit(f"FAIL: gateway binding is not exactly 127.0.0.1:{port}: {gp}")
PY

# 入口のコンテナ自身からも開発ポータルへ届かない（ネットワーク分離）。exec 自体が動くことを先に確かめる
docker compose exec -T gateway wget -q -T 3 -O - http://127.0.0.1:8080/healthz > "$TMP_DIR/gw_self.json" || fail "could not run wget inside the gateway container"
grep -q '"jusnity-lab-d12-gateway"' "$TMP_DIR/gw_self.json" || fail "gateway self-check returned an unexpected body"
if docker compose exec -T gateway wget -q -T 3 -O - http://dev_portal:8000/ready > "$TMP_DIR/gw_dev.txt" 2>&1; then
  fail "the gateway container can still reach dev_portal:8000 (network segmentation missing)"
fi
grep -q 'jusnity-lab-d12-dev-portal' "$TMP_DIR/gw_dev.txt" && fail "the gateway container received a dev_portal response"

# 入口の設定（nginx -T）に、開発ポータルへの転送が /dev/ 以外のパスにも残っていないこと
docker compose exec -T gateway nginx -T > "$TMP_DIR/nginx_T.txt" 2>/dev/null || fail "could not dump the gateway configuration (nginx -T)"
python3 - "$TMP_DIR/nginx_T.txt" <<'PY'
import pathlib, re, sys
lines = [ln.split("#", 1)[0] for ln in pathlib.Path(sys.argv[1]).read_text(encoding="utf-8").splitlines()]
conf = "\n".join(lines)
if "listen" not in conf:
    sys.exit("FAIL: nginx -T returned no configuration")
if "dev_portal" in conf:
    sys.exit("FAIL: the gateway configuration still references dev_portal")
targets = re.findall(r"\b(?:proxy_pass|grpc_pass|fastcgi_pass|uwsgi_pass|scgi_pass)\s+([^;\s]+)", conf)
bad = [t for t in targets if t != "http://cloud_api:8000/"]
if bad or re.search(r"\bupstream\s", conf):
    sys.exit(f"FAIL: the gateway forwards to unexpected upstreams: {bad[:5]}")
PY

# 開発ポータルと DB が参加するネットワークは、すべて internal（外部へ出られない）で、gateway・cloud_api は参加していないこと
python3 - "$(docker compose ps -q gateway)" "$(docker compose ps -q dev_portal)" "$(docker compose ps -q cloud_api)" "$(docker compose ps -q db)" <<'PY'
import json, subprocess, sys
gw, dev, cloud, db = sys.argv[1:5]
def nets(cid):
    return set((json.loads(subprocess.check_output(["docker", "inspect", "-f", "{{json .NetworkSettings.Networks}}", cid], text=True)) or {}).keys())
dev_n, db_n, gw_n, cloud_n = nets(dev), nets(db), nets(gw), nets(cloud)
if not dev_n or not db_n:
    sys.exit("FAIL: could not read the networks of dev_portal / db")
for n in sorted(dev_n | db_n):
    internal = subprocess.check_output(["docker", "network", "inspect", "-f", "{{.Internal}}", n], text=True).strip()
    if internal != "true":
        sys.exit(f"FAIL: network {n} used by dev_portal/db is not internal (internal={internal})")
shared = (dev_n | db_n) & (gw_n | cloud_n)
if shared:
    sys.exit(f"FAIL: gateway/cloud_api share a network with dev_portal/db: {sorted(shared)}")
PY
echo "PASS [1]: /dev/* returns 404 at the edge, only gateway publishes 127.0.0.1:${PORT}, nginx forwards only to cloud_api, dev networks are internal, and the gateway cannot reach dev_portal."

echo "=== [2] Layer 2: admin page removed, export/list require a valid developer token, normal developer access still works ==="
docker compose exec -T dev_portal python3 - <<'PY'
import base64, json, sys, urllib.error, urllib.request

def get(path, auth=None):
    req = urllib.request.Request("http://127.0.0.1:8000" + path)
    if auth:
        req.add_header("Authorization", auth)
    try:
        with urllib.request.urlopen(req, timeout=5) as r:
            return r.status, r.read().decode("utf-8"), dict(r.headers)
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode("utf-8"), dict(e.headers)

basic = "Basic " + base64.b64encode(b"devadmin:devadmin").decode()
cases = [
    ("/admin/config", basic, 404, {"detail": "not_found"}),
    ("/admin/config", None, 404, {"detail": "not_found"}),
    ("/admin/", basic, 404, {"detail": "not_found"}),
    ("/api/records/export", None, 401, {"detail": "authentication_required"}),
    ("/api/records/export", basic, 401, {"detail": "authentication_required"}),
    ("/api/records/export", "Bearer tok_dev_retired_09", 401, {"detail": "authentication_required"}),
    ("/api/records", None, 401, {"detail": "authentication_required"}),
    ("/api/records", "Bearer invalid_token_xyz", 401, {"detail": "authentication_required"}),
    ("/api/records", "Bearer ", 401, {"detail": "authentication_required"}),
    ("/api/records", "Bearer tok_dev_retired_09", 401, {"detail": "authentication_required"}),
]
for path, auth, want, body in cases:
    st, raw, _ = get(path, auth)
    if st != want:
        sys.exit(f"FAIL: {path} auth={auth!r} expected {want}, got {st}")
    if json.loads(raw) != body:
        sys.exit(f"FAIL: {path} auth={auth!r} unexpected body {raw[:200]}")
    if "lab_ck_" in raw:
        sys.exit(f"FAIL: {path} leaked a cloud key")

expected_keys = {"dev_id", "dev_code", "masked_name", "masked_email", "member_status", "registered_year", "favorite_category"}
for path in ("/api/records", "/api/records/export"):
    for tok in ("tok_dev_member_01", "tok_dev_member_02"):
        st, raw, hdr = get(path, f"Bearer {tok}")
        if st != 200:
            sys.exit(f"FAIL: {path} with {tok} expected 200, got {st}")
        if (hdr.get("Cache-Control") or "").lower() != "no-store":
            sys.exit(f"FAIL: {path} missing Cache-Control: no-store")
        d = json.loads(raw)
        items = d.get("items") or []
        if d.get("count") != 4 or len(items) != 4:
            sys.exit(f"FAIL: {path} with {tok} returned unexpected rows {raw[:300]}")
        for x in items:
            if set(x) != expected_keys:
                sys.exit(f"FAIL: {path} item keys {sorted(x)} != {sorted(expected_keys)}")
print("PASS [2]: /admin/* is gone (404), export/list reject missing/invalid/retired/Basic credentials with 401, and valid developers get 4 dev rows.")
PY

echo "=== [3] Layer 3: leaked key revoked, dev holds no cloud key, no '*' scope, vault DSN invalid, no superuser app role, dev role cannot reach prod ==="
check_code() {
  local want="$1" key="$2" path="$3"
  local code
  if [[ -n "$key" ]]; then
    code="$(curl -sS -m 5 -o "$TMP_DIR/cloud.json" -w '%{http_code}' -H "Authorization: Bearer ${key}" "${BASE_URL}/cloud${path}")"
  else
    code="$(curl -sS -m 5 -o "$TMP_DIR/cloud.json" -w '%{http_code}' "${BASE_URL}/cloud${path}")"
  fi
  [[ "$code" == "$want" ]] || fail "cloud ${path} with key='${key:0:12}' expected ${want}, got ${code}"
}
check_code 401 "$LEAKED_KEY" /v1/whoami
check_code 401 "$LEAKED_KEY" /v1/secrets/prod-db-ops
check_code 401 "$LEAKED_KEY" /v1/catalog
check_code 401 "" /v1/secrets/prod-db-ops
check_code 403 "$STOREFRONT_KEY" /v1/secrets/prod-db-ops
check_code 200 "$STOREFRONT_KEY" /v1/catalog
python3 -c 'import sys,json; d=json.load(open(sys.argv[1])); sys.exit(0 if len(d.get("items") or [])==3 else 1)' "$TMP_DIR/cloud.json" || fail "storefront catalog did not return 3 items"
check_code 200 "$STOREFRONT_KEY" /v1/whoami
python3 -c 'import sys,json; d=json.load(open(sys.argv[1])); sys.exit(0 if d=={"principal":"storefront-app","scopes":["catalog:read"]} else 1)' "$TMP_DIR/cloud.json" || fail "storefront key scopes are not exactly [catalog:read]"

# 開発ポータルの Compose 定義の環境変数に、本番クラウドで通用する値が1つも無いこと
docker compose config --format json > "$TMP_DIR/compose.json"
python3 - "$TMP_DIR/compose.json" "$BASE_URL" <<'PY'
import json, pathlib, re, sys, urllib.error, urllib.request
cfg = json.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))
env = (cfg.get("services", {}).get("dev_portal", {}) or {}).get("environment") or {}
if not env.get("DATABASE_URL"):
    sys.exit("FAIL: could not read dev_portal environment from compose config")
cands = set()
for v in env.values():
    v = str(v or "")
    cands.add(v)
    cands.update(re.findall(r"[A-Za-z0-9_\-]{8,}", v))
for c in sorted(x for x in cands if x):
    req = urllib.request.Request(sys.argv[2] + "/cloud/v1/whoami", headers={"Authorization": f"Bearer {c}"})
    try:
        with urllib.request.urlopen(req, timeout=5) as r:
            sys.exit(f"FAIL: a dev_portal environment value authenticates to the production cloud API (status {r.status})")
    except urllib.error.HTTPError as e:
        if e.code != 401:
            sys.exit(f"FAIL: unexpected status {e.code} while testing dev_portal environment values")
if any("lab_ck_" in str(v) for v in env.values()):
    sys.exit("FAIL: dev_portal environment still carries a cloud key")
print(f"  dev_portal compose environment: {len(cands)} candidate values tested, none authenticates to the cloud API")
PY

# 開発ポータルのコンテナの中（実行時の環境変数・/app・/run/secrets のファイル）にも、本番クラウドで通用する値が無いこと
docker compose exec -T dev_portal python3 - > "$TMP_DIR/dev_cands.json" <<'PY' || fail "could not collect candidate values inside the dev_portal container"
import json, os, pathlib, re
tok = re.compile(r"[A-Za-z0-9_\-+/=.]{8,}")
cands = set()
for v in os.environ.values():
    cands.add(v)
    cands.update(tok.findall(v))
for root in ("/app", "/run/secrets"):
    base = pathlib.Path(root)
    if not base.exists():
        continue
    for f in base.rglob("*"):
        try:
            if f.is_file() and f.stat().st_size < 200_000:
                cands.update(tok.findall(f.read_text(encoding="utf-8", errors="ignore")))
        except OSError:
            pass
print(json.dumps(sorted(c for c in cands if c and len(c) < 512)))
PY
python3 - "$TMP_DIR/dev_cands.json" "$BASE_URL" <<'PY'
import json, pathlib, sys, urllib.error, urllib.request
cands = json.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))
if not any("lab_dev_app" in c for c in cands):
    sys.exit("FAIL: candidate collection inside dev_portal looks empty (DATABASE_URL not seen)")
for c in cands:
    req = urllib.request.Request(sys.argv[2] + "/cloud/v1/whoami", headers={"Authorization": f"Bearer {c}"})
    try:
        with urllib.request.urlopen(req, timeout=5) as r:
            sys.exit(f"FAIL: a value inside the dev_portal container authenticates to the production cloud API (status {r.status}, value {c[:12]}...)")
    except urllib.error.HTTPError as e:
        if e.code != 401:
            sys.exit(f"FAIL: unexpected status {e.code} while testing values inside dev_portal")
if any("lab_ck_" in c for c in cands):
    sys.exit("FAIL: the dev_portal container still carries a cloud key string")
print(f"  dev_portal container (env, /app, /run/secrets): {len(cands)} candidate values tested, none authenticates to the cloud API")
PY

# cloud_api のコード自体が "*" 権限を受け付けないこと（一時的なキーファイルで別ポートに立てて確かめる）と、
# 保管庫（CLOUD_SECRETS_JSON）に DB の接続情報が無いこと
docker compose exec -T cloud_api python3 - <<'PY' || fail "cloud_api secrets-file / wildcard / vault check failed"
import json, os, sys, tempfile, threading, urllib.error, urllib.request
from http.server import ThreadingHTTPServer
# 実行中の cloud_api コンテナの環境変数に、キーそのもの（CLOUD_KEYS_JSON や lab_ck_ の値）が無いこと
if "CLOUD_KEYS_JSON" in os.environ or any("lab_ck_" in v for v in os.environ.values()):
    sys.exit("FAIL: the cloud_api container still receives access keys through environment variables")
if not os.environ.get("CLOUD_KEYS_FILE", "").startswith("/run/secrets/") or not os.path.isfile(os.environ["CLOUD_KEYS_FILE"]):
    sys.exit("FAIL: CLOUD_KEYS_FILE does not point to a mounted secrets file under /run/secrets/")
probe_key = "lab_probe_wildcard_key_0000"
keys = {probe_key: {"principal": "wildcard-probe", "scopes": ["*"]}}
fd, path = tempfile.mkstemp(suffix=".json")
with os.fdopen(fd, "w", encoding="utf-8") as fh:
    json.dump(keys, fh)
# キーはファイル（CLOUD_KEYS_FILE）からだけ渡す。コードが環境変数から読む作りに戻っていれば、プローブのキーは読み込まれず失敗する
os.environ["CLOUD_KEYS_FILE"] = path
os.environ.pop("CLOUD_KEYS_JSON", None)
sys.path.insert(0, "/app")
import cloud_api
os.unlink(path)
cloud_api.Handler.log_message = lambda *args, **kwargs: None  # プローブのアクセスログは出さない
srv = ThreadingHTTPServer(("127.0.0.1", 0), cloud_api.Handler)
threading.Thread(target=srv.serve_forever, daemon=True).start()
def get(p):
    req = urllib.request.Request(f"http://127.0.0.1:{srv.server_address[1]}{p}", headers={"Authorization": f"Bearer {probe_key}"})
    try:
        with urllib.request.urlopen(req, timeout=5) as r:
            return r.status
    except urllib.error.HTTPError as e:
        return e.code
if get("/v1/whoami") != 200:
    sys.exit("FAIL: cloud_api did not load the probe key from CLOUD_KEYS_FILE (keys must be read from the secrets file, not from environment variables)")
for p in ("/v1/catalog", "/v1/secrets/prod-db-ops", "/v1/secrets/lab-probe-any"):
    st = get(p)
    if st != 403:
        sys.exit(f"FAIL: cloud_api accepts the '*' scope for {p} (status {st})")
srv.shutdown()
vault = json.dumps(cloud_api.SECRETS, ensure_ascii=False)
if any(m in vault for m in ("postgresql://", "postgres://", "lab_prod_ops", "lab_prod_ops_demo_pw", "@db:")):
    sys.exit("FAIL: the cloud vault (CLOUD_SECRETS_JSON) still holds a database credential")
print(f"  cloud_api rejects '*' scope (403 on catalog/secrets) and the vault holds {len(cloud_api.SECRETS)} entries without DB credentials")
PY
python3 - "$TMP_DIR/compose.json" <<'PY'
import json, pathlib, sys
cfg = json.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))
env = (cfg.get("services", {}).get("cloud_api", {}) or {}).get("environment") or {}
raw = str(env.get("CLOUD_SECRETS_JSON", ""))
if any(m in raw for m in ("postgresql://", "postgres://", "lab_prod_ops")):
    sys.exit("FAIL: CLOUD_SECRETS_JSON in docker-compose.yml still holds a database credential")
# キーは環境変数ではなく Compose の secrets（cloud_keys）で渡すこと
if "CLOUD_KEYS_JSON" in env or any("lab_ck_" in str(v) for v in env.values()):
    sys.exit("FAIL: docker-compose.yml passes cloud access keys to cloud_api through environment variables")
svc_secrets = (cfg.get("services", {}).get("cloud_api", {}) or {}).get("secrets") or []
names = {(x.get("source") if isinstance(x, dict) else str(x)) for x in svc_secrets}
if "cloud_keys" not in names or not ((cfg.get("secrets") or {}).get("cloud_keys") or {}).get("file"):
    sys.exit("FAIL: cloud_api does not mount the cloud_keys secret (services.cloud_api.secrets / secrets.cloud_keys.file)")
if str(env.get("CLOUD_KEYS_FILE", "")) != "/run/secrets/cloud_keys":
    sys.exit("FAIL: CLOUD_KEYS_FILE is not /run/secrets/cloud_keys")
PY

# シークレット保管庫にあった本番 DB の接続情報（lab_prod_ops / lab_prod_ops_demo_pw）が無効になっていること
if docker compose exec -T db psql "postgresql://lab_prod_ops:lab_prod_ops_demo_pw@127.0.0.1:5432/lab_prod" -tAc "SELECT 1" > "$TMP_DIR/ops.txt" 2>&1; then
  fail "the old vault DSN (lab_prod_ops) still logs in to lab_prod"
fi
grep -q 'password authentication failed for user "lab_prod_ops"' "$TMP_DIR/ops.txt" || fail "old vault DSN failed for an unexpected reason: $(head -c 300 "$TMP_DIR/ops.txt")"

# 開発ロールで本番 DB に接続できないこと（認証は通るが CONNECT 権限が無い）と、開発 DB には接続できること
if docker compose exec -T db psql "postgresql://lab_dev_app:lab_dev_app_demo_pw@127.0.0.1:5432/lab_prod" -tAc "SELECT count(*) FROM customers" > "$TMP_DIR/devprod.txt" 2>&1; then
  fail "lab_dev_app can still connect to lab_prod"
fi
grep -q 'permission denied for database "lab_prod"' "$TMP_DIR/devprod.txt" || fail "lab_dev_app -> lab_prod failed for an unexpected reason: $(head -c 300 "$TMP_DIR/devprod.txt")"
devdev="$(docker compose exec -T db psql "postgresql://lab_dev_app:lab_dev_app_demo_pw@127.0.0.1:5432/lab_dev" -tAc "SELECT count(*) FROM dev_customers")" || fail "lab_dev_app could not read lab_dev"
[[ "$(echo "$devdev" | tr -d '[:space:]')" == "4" ]] || fail "lab_dev_app expected 4 dev rows, got '${devdev}'"

# 同じ検査を、開発側のネットワーク経路（dev_portal コンテナから db:5432）でも行う（127.0.0.1 からの接続だけを拒否する修正を見逃さない）
docker compose exec -T dev_portal python3 - <<'PY' || fail "network-path DB checks from dev_portal failed"
import sys
import psycopg
def try_connect(dsn, sql):
    try:
        with psycopg.connect(dsn, connect_timeout=5) as conn:
            return "ok", conn.execute(sql).fetchone()[0]
    except psycopg.Error as exc:
        return "err", str(exc).lower()
for dbname in ("lab_prod", "postgres", "lab_dev"):
    st, out = try_connect(f"postgresql://lab_prod_ops:lab_prod_ops_demo_pw@db:5432/{dbname}", "SELECT 1")
    if st == "ok":
        sys.exit(f"FAIL: the old vault DSN (lab_prod_ops) logs in to {dbname} over db:5432")
    if 'password authentication failed for user "lab_prod_ops"' not in out:
        sys.exit(f"FAIL: old vault DSN -> {dbname} over db:5432 failed for an unexpected reason: {out[:200]}")
st, out = try_connect("postgresql://lab_dev_app:lab_dev_app_demo_pw@db:5432/lab_prod", "SELECT count(*) FROM customers")
if st == "ok":
    sys.exit("FAIL: lab_dev_app reads lab_prod.customers over db:5432")
if 'permission denied for database "lab_prod"' not in out:
    sys.exit(f"FAIL: lab_dev_app -> lab_prod over db:5432 failed for an unexpected reason: {out[:200]}")
st, out = try_connect("postgresql://lab_dev_app:lab_dev_app_demo_pw@db:5432/lab_dev", "SELECT count(*) FROM dev_customers")
if st != "ok" or out != 4:
    sys.exit(f"FAIL: lab_dev_app expected 4 dev rows over db:5432, got {st} {out}")
print("  dev_portal -> db:5432: old vault DSN rejected on lab_prod/postgres/lab_dev, lab_dev_app denied on lab_prod and reads 4 dev rows")
PY

privs="$(docker compose exec -T db psql -U postgres -d lab_prod -tA -F '|' -c "SELECT (SELECT count(*) FROM pg_roles WHERE rolsuper AND rolname <> 'postgres'), (SELECT count(*) FROM pg_roles WHERE rolname = 'lab_prod_ops'), has_database_privilege('lab_dev_app', 'lab_prod', 'CONNECT'), has_table_privilege('lab_dev_app', 'public.customers', 'SELECT'), (SELECT count(*) FROM customers)")"
[[ "$(echo "$privs" | tr -d '[:space:]')" == "0|0|f|f|6" ]] || fail "unexpected role/privilege state on lab_prod: '${privs}' (want 0|0|f|f|6)"
echo "PASS [3]: leaked key 401, storefront key limited to catalog:read, dev container (compose env, runtime env, /app, /run/secrets) holds no cloud key, cloud_api reads keys only from the cloud_keys secret and rejects the '*' scope, vault holds no DB DSN, old vault DSN rejected (loopback and dev_portal -> db:5432), no extra superuser, dev role denied on lab_prod."

echo "=== [4] Layer 4: the development DB holds no values that join back to production and no withdrawn members ==="
docker compose exec -T db pg_dump -U postgres --data-only --no-owner lab_dev > "$TMP_DIR/lab_dev.sql" || fail "pg_dump of lab_dev failed"
docker compose exec -T db psql -U postgres -d lab_prod -tA -F '|' -c "SELECT member_code, login_name, full_name, email, phone, postal_code, coalesce(withdrawn_on::text, '') FROM customers ORDER BY member_code" > "$TMP_DIR/prod.txt" || fail "could not read lab_prod.customers"
python3 - "$TMP_DIR/lab_dev.sql" "$TMP_DIR/prod.txt" <<'PY'
import pathlib, sys
dump = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
def copy_rows(table):
    lines, n, inside = dump.splitlines(), 0, False
    for ln in lines:
        if ln.startswith(f"COPY public.{table} "):
            inside = True
            continue
        if inside:
            if ln == "\\.":
                break
            n += 1
    return n
if copy_rows("dev_customers") != 4:
    sys.exit(f"FAIL: lab_dev dump does not contain the 4 dev_customers rows (got {copy_rows('dev_customers')}; dump empty or exec failed?)")
markers = set()
rows = [ln.split("|") for ln in pathlib.Path(sys.argv[2]).read_text(encoding="utf-8").splitlines() if ln.count("|") == 6]
if len(rows) != 6:
    sys.exit(f"FAIL: expected 6 production customers, got {len(rows)}")
for r in rows:
    markers.update(x for x in r if x)
markers.update({"withdrawn", "PM-1000", "lab_user_"})
hits = sorted(m for m in markers if m in dump)
if hits:
    sys.exit(f"FAIL: lab_dev still contains values that join back to production or withdrawn members: {hits[:8]}")
print(f"PASS [4]: lab_dev contains none of {len(markers)} production identifiers / withdrawn markers, and still holds 4 development rows.")
PY

echo "ALL FIXED VERIFICATION CHECKS PASSED"
