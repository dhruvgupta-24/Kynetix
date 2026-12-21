"""Fetch the demo account's split, then upload the demo history built by
build_demo_data_test.dart, signed in AS that account (row-level security
applies, exactly as for the app). Run from kynetix_ui/:

    python tool/store_demo/upload_demo_data.py fetch  <account-file>
    flutter test tool/store_demo/build_demo_data_test.dart --dart-define=DEMO_TODAY=YYYY-MM-DD
    python tool/store_demo/upload_demo_data.py upload <account-file>

<account-file> holds "Email: ..." and "Password: ..." lines; nothing from it
is ever printed. Uploads only add: day entries merge through merge_day_log
(the app's own RPC), workouts and weigh-ins are inserted only where none
exists yet. Signs out with scope=local, so the account's other devices stay
signed in.
"""
import json
import re
import sys
import urllib.error
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]  # kynetix_ui/
OUT = ROOT / "build" / "store_demo"
SECRETS = ROOT / "lib" / "config" / "supabase_secrets.dart"


def secret(name: str) -> str:
    m = re.search(rf"static const {name}\s*=\s*'([^']+)'", SECRETS.read_text(encoding="utf-8"))
    if not m:
        sys.exit(f"{name} missing from supabase_secrets.dart")
    return m.group(1)


URL, ANON = secret("url").rstrip("/"), secret("anonKey")


def call(method, path, token=None, body=None, prefer=None):
    req = urllib.request.Request(URL + path, method=method,
                                 data=None if body is None else json.dumps(body).encode())
    req.add_header("apikey", ANON)
    req.add_header("Authorization", f"Bearer {token or ANON}")
    req.add_header("Content-Type", "application/json")
    if prefer:
        req.add_header("Prefer", prefer)
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            raw = r.read()
            return r.status, (json.loads(raw) if raw else None)
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode(errors="replace")[:300]


def sign_in(account_file):
    text = Path(account_file).read_text(encoding="utf-8")
    email = re.search(r"^\s*Email\s*:\s*(\S+)", text, re.M | re.I).group(1)
    password = re.search(r"^\s*Password\s*:\s*(.+?)\s*$", text, re.M | re.I).group(1)
    status, body = call("POST", "/auth/v1/token?grant_type=password", body={"email": email, "password": password})
    if status != 200:
        sys.exit(f"sign-in failed: HTTP {status}")
    return body["access_token"], body["user"]["id"]


def sign_out(token):
    call("POST", "/auth/v1/logout?scope=local", token=token)


def fetch(token, uid):
    status, rows = call("GET", f"/rest/v1/workout_splits?select=split_json&user_id=eq.{uid}", token)
    if status != 200 or not rows:
        sys.exit(f"no split: HTTP {status}")
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / "split.json").write_text(json.dumps(rows[0]["split_json"]), encoding="utf-8")
    print("split.json written")


def upload(token, uid):
    data = json.loads((OUT / "demo_data.json").read_text(encoding="utf-8"))
    ok = 0
    for p in data["days"]:
        status, body = call("POST", "/rest/v1/rpc/merge_day_log", token, p)
        if status not in (200, 204):
            sys.exit(f"merge_day_log {p['p_date_key']}: HTTP {status} {body}")
        ok += 1
    print(f"days merged: {ok}")

    _, have = call("GET", f"/rest/v1/workout_sessions?select=id&user_id=eq.{uid}", token)
    have = {r["id"] for r in have}
    new = [dict(r, user_id=uid) for r in data["sessions"] if r["id"] not in have]
    if new:
        status, body = call("POST", "/rest/v1/workout_sessions", token, new, prefer="return=minimal")
        if status not in (200, 201, 204):
            sys.exit(f"workout_sessions: HTTP {status} {body}")
    print(f"workouts added: {len(new)} (already there: {len(data['sessions']) - len(new)})")

    _, have = call("GET", f"/rest/v1/body_metrics?select=date_key,weight_kg&user_id=eq.{uid}", token)
    taken = {r["date_key"] for r in have if r.get("weight_kg") is not None}
    rows = [dict(w, user_id=uid) for w in data["weights"] if w["date_key"] not in taken]
    if rows:
        status, body = call("POST", "/rest/v1/body_metrics?on_conflict=user_id,date_key", token, rows,
                            prefer="resolution=merge-duplicates,return=minimal")
        if status not in (200, 201, 204):
            sys.exit(f"body_metrics: HTTP {status} {body}")
    print(f"weigh-ins added: {len(rows)}")


if __name__ == "__main__":
    if len(sys.argv) != 3 or sys.argv[1] not in ("fetch", "upload"):
        sys.exit(__doc__)
    tok, user = sign_in(sys.argv[2])
    try:
        (fetch if sys.argv[1] == "fetch" else upload)(tok, user)
    finally:
        sign_out(tok)
