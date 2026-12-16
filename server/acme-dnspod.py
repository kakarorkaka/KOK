#!/usr/bin/env python3
#
# Certbot manual DNS-01 hooks for DNSPod.
#
# 部署：
#   install -m 755 acme-dnspod.py /usr/local/sbin/kok-acme-dnspod
#   ln -sf /usr/local/sbin/kok-acme-dnspod /usr/local/sbin/kok-acme-auth
#   ln -sf /usr/local/sbin/kok-acme-dnspod /usr/local/sbin/kok-acme-cleanup
#
# 凭证读取 /etc/kok-dnspod.env（root 600）：
#   DNSPOD_TOKEN_ID=...
#   DNSPOD_TOKEN=...
#   KOK_DNS_ZONE=openvoice.top
#
# 不写日志、不打印 token。仅用 Python 标准库，服务器需要 dig（dnsutils）。
#

import json
import os
import subprocess
import sys
import time
import urllib.parse
import urllib.request

CREDENTIALS_PATH = os.environ.get("KOK_DNSPOD_ENV", "/etc/kok-dnspod.env")
API_BASE = "https://dnsapi.cn/"
USER_AGENT = "KoK relay ACME DNS"


def load_credentials():
    values = {}
    with open(CREDENTIALS_PATH, encoding="utf-8") as profile:
        for rawLine in profile:
            line = rawLine.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            key, value = line.split("=", 1)
            values[key.strip()] = value.strip()
    if not values.get("DNSPOD_TOKEN_ID") or not values.get("DNSPOD_TOKEN"):
        raise RuntimeError(f"DNSPod credentials are incomplete in {CREDENTIALS_PATH}")
    return values


def api_call(creds, action, **params):
    payload = {
        "login_token": f"{creds['DNSPOD_TOKEN_ID']},{creds['DNSPOD_TOKEN']}",
        "format": "json",
        "lang": "en",
        **params,
    }
    request = urllib.request.Request(
        API_BASE + action,
        data=urllib.parse.urlencode(payload).encode("utf-8"),
        headers={"User-Agent": USER_AGENT},
    )
    with urllib.request.urlopen(request, timeout=20) as response:
        result = json.loads(response.read().decode("utf-8"))
    status = result.get("status", {})
    if str(status.get("code")) != "1":
        message = status.get("message") or "unknown error"
        raise RuntimeError(f"DNSPod {action} failed: {message}")
    return result


def record_target(creds, domain):
    zone = creds.get("KOK_DNS_ZONE", "").strip() or "openvoice.top"
    if domain == zone:
        return zone, "_acme-challenge"
    suffix = "." + zone
    if not domain.endswith(suffix):
        raise RuntimeError(f"CERTBOT_DOMAIN {domain} is outside {zone}")
    prefix = domain[:-len(suffix)]
    return zone, "_acme-challenge." + prefix


def clean_value(value):
    return (value or "").strip().strip('"')


def list_txt_records(creds, zone, subdomain):
    try:
        result = api_call(
            creds,
            "Record.List",
            domain=zone,
            sub_domain=subdomain,
            record_type="TXT",
        )
    except RuntimeError as error:
        # DNSPod 把「没有记录」当作非 1 状态码返回；这在首次签发/清理后是正常情况。
        if "No records on the list" in str(error):
            return []
        raise
    records = result.get("records") or []
    if isinstance(records, dict):
        records = records.get("record") or []
    return records


def remove_matching_records(creds, zone, subdomain, value):
    removed = 0
    for record in list_txt_records(creds, zone, subdomain):
        if record.get("type") != "TXT":
            continue
        if clean_value(record.get("value")) != value:
            continue
        api_call(
            creds,
            "Record.Remove",
            domain=zone,
            record_id=record.get("id"),
        )
        removed += 1
    return removed


def nameservers_for(zone):
    try:
        completed = subprocess.run(
            ["dig", "+short", "NS", zone],
            capture_output=True,
            text=True,
            timeout=10,
        )
        names = [
            line.strip().rstrip(".")
            for line in completed.stdout.splitlines()
            if line.strip()
        ]
        return names[:4] or ["hogan.dnspod.net", "daphne.dnspod.net"]
    except Exception:
        return ["hogan.dnspod.net", "daphne.dnspod.net"]


def wait_for_txt(zone, fqdn, value):
    nameservers = list(dict.fromkeys(nameservers_for(zone)))
    initialWait = int(os.environ.get("KOK_ACME_DNS_INITIAL_WAIT", "8"))
    maxWait = int(os.environ.get("KOK_ACME_DNS_MAX_WAIT", "180"))
    time.sleep(initialWait)

    deadline = time.time() + maxWait
    while time.time() < deadline:
        pending = []
        for nameserver in nameservers:
            try:
                completed = subprocess.run(
                    ["dig", "+short", f"@{nameserver}", fqdn, "TXT"],
                    capture_output=True,
                    text=True,
                    timeout=8,
                )
                if value not in (completed.stdout or ""):
                    pending.append(nameserver)
            except Exception:
                pending.append(nameserver)
        # 必须所有权威 NS 都返回同一条 TXT 才放行；只看到一台就返回时，
        # ACME 验证器可能恰好问到还没同步的那一台，从而拿到 NXDOMAIN。
        if not pending:
            return
        time.sleep(5)

    raise RuntimeError(f"TXT record did not propagate for {fqdn}")


def auth():
    domain = os.environ["CERTBOT_DOMAIN"]
    validation = os.environ["CERTBOT_VALIDATION"]
    creds = load_credentials()
    zone, subdomain = record_target(creds, domain)

    # 上一次失败留下的同值记录先清掉，避免同一时刻出现重复 TXT。
    remove_matching_records(creds, zone, subdomain, validation)

    result = api_call(
        creds,
        "Record.Create",
        domain=zone,
        sub_domain=subdomain,
        record_type="TXT",
        record_line="默认",
        value=validation,
        ttl="600",
    )
    record_id = (result.get("record") or {}).get("id")
    if not record_id:
        raise RuntimeError("DNSPod Record.Create returned no record id")

    wait_for_txt(zone, f"{subdomain}.{zone}", validation)
    print(f"DNSPod TXT ready for {domain}")


def cleanup():
    domain = os.environ["CERTBOT_DOMAIN"]
    validation = os.environ.get("CERTBOT_VALIDATION", "")
    creds = load_credentials()
    zone, subdomain = record_target(creds, domain)
    removed = remove_matching_records(creds, zone, subdomain, validation)
    print(f"DNSPod TXT cleanup removed {removed} record(s) for {domain}")


def main():
    name = os.path.basename(sys.argv[0])
    action = sys.argv[1] if len(sys.argv) > 1 else (
        "cleanup" if "cleanup" in name else "auth"
    )
    if action == "auth":
        auth()
    elif action == "cleanup":
        cleanup()
    else:
        raise RuntimeError(f"unknown ACME action: {action}")


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        print(f"kok-acme-dnspod: {error}", file=sys.stderr)
        sys.exit(1)
