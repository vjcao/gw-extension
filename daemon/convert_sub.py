#!/usr/bin/env python3
"""
Convert a Shadowrocket subscription (base64 text, file, or URL) and optional
Shadowrocket .module DNS file into a mihomo (Clash Meta) config.yaml.

Zero external Python dependencies (uses only the Python 3 standard library).
Supports:
  - vless:// (TCP + XTLS-Reality + xtls-rprx-vision + uTLS, and raw TCP)
  - vmess:// (Shadowrocket compact format & standard V2RayN JSON format)
  - ssr://   (ShadowsocksR)
  - ss://    (Shadowsocks, SIP002 & legacy)
  - trojan://
"""

import argparse
import base64
import json
import os
import secrets
import ssl
import sys
import urllib.parse
import urllib.request
from typing import Any, Dict, List, Optional, Tuple


# Default DoH servers from gw树洞.module (used when no .module file is supplied)
DEFAULT_CHINA_DNS = [
    "https://dns.alidns.com/dns-query",
    "https://doh.pub/dns-query",
    "223.5.5.5",
    "119.29.29.29",
]

DEFAULT_PROXY_DNS = [
    "https://1.1.1.1/dns-query",
    "https://8.8.8.8/dns-query",
]

# Common China domains for fast, zero-external-download split routing in Rule mode.
# mihomo will also use GEOIP,CN,DIRECT when geoip/mmdb is available.
CHINA_BYPASS_DOMAINS = [
    "cn",
    "baidu.com",
    "bdstatic.com",
    "qq.com",
    "weixin.qq.com",
    "wechat.com",
    "taobao.com",
    "tmall.com",
    "alipay.com",
    "alicdn.com",
    "aliyun.com",
    "jd.com",
    "360buyimg.com",
    "bilibili.com",
    "hdslb.com",
    "douyin.com",
    "bytedance.com",
    "zhihu.com",
    "weibo.com",
    "sina.com.cn",
    "163.com",
    "126.com",
    "netease.com",
    "xiaohongshu.com",
    "meituan.com",
    "dianping.com",
    "pinduoduo.com",
    "amap.com",
    "ctrip.com",
    "12306.cn",
    "icbc.com.cn",
    "cmbchina.com",
    "ccb.com",
    "boc.cn",
    "abchina.com",
    "mi.com",
    "xiaomi.com",
    "huawei.com",
    "douban.com",
    "iqiyi.com",
    "youku.com",
    "csdn.net",
    "jianshu.com",
    "feishu.cn",
    "dingtalk.com",
    "wps.cn",
    "apple.com.cn",
    "icloud.com.cn",
]

INFO_PREFIXES = ("Expire:", "Traffic:", "Sync:", "官网", "剩余流量", "距离下次重置", "套餐到期")


def b64_decode_str(data: str) -> str:
    s = data.strip().replace("-", "+").replace("_", "/")
    s += "=" * (-len(s) % 4)
    return base64.b64decode(s).decode("utf-8", errors="replace")


def is_info_node(name: str) -> bool:
    stripped = name.strip()
    for prefix in INFO_PREFIXES:
        if stripped.startswith(prefix):
            return True
    # Also catch emoji-prefixed info lines like "🇺🇸 官网 helloshudong.com"
    if "官网" in stripped and ("http" in stripped or ".com" in stripped or ".io" in stripped):
        return True
    return False


def parse_vless(uri: str) -> Optional[Dict[str, Any]]:
    parsed = urllib.parse.urlparse(uri)
    if not parsed.hostname or not parsed.port or not parsed.username:
        return None
    qs = urllib.parse.parse_qs(parsed.query)
    name = urllib.parse.unquote(parsed.fragment) if parsed.fragment else f"{parsed.hostname}:{parsed.port}"
    network = qs.get("type", ["tcp"])[0]
    security = qs.get("security", ["none"])[0]
    flow = qs.get("flow", [""])[0]
    fp = qs.get("fp", [""])[0]
    sni = qs.get("sni", [""])[0]
    pbk = qs.get("pbk", [""])[0]
    sid = qs.get("sid", [""])[0]

    proxy: Dict[str, Any] = {
        "name": name.strip(),
        "type": "vless",
        "server": parsed.hostname,
        "port": int(parsed.port),
        "uuid": parsed.username,
        "network": network,
        "udp": True,
    }

    if security == "reality":
        proxy["tls"] = True
        if flow:
            proxy["flow"] = flow
        if sni:
            proxy["servername"] = sni
        proxy["client-fingerprint"] = fp or "chrome"
        reality_opts: Dict[str, Any] = {
            "public-key": pbk,
            "support-x25519mlkem768": True,
        }
        if sid:
            reality_opts["short-id"] = sid
        proxy["reality-opts"] = reality_opts
    elif security == "tls":
        proxy["tls"] = True
        if sni:
            proxy["servername"] = sni
        if fp:
            proxy["client-fingerprint"] = fp
        if flow:
            proxy["flow"] = flow
    else:
        proxy["tls"] = False

    if network == "ws":
        ws_opts: Dict[str, Any] = {}
        if qs.get("path"):
            ws_opts["path"] = qs["path"][0]
        if qs.get("host"):
            ws_opts["headers"] = {"Host": qs["host"][0]}
        if ws_opts:
            proxy["ws-opts"] = ws_opts

    return proxy


def parse_vmess(uri: str) -> Optional[Dict[str, Any]]:
    raw = uri[len("vmess://"):]
    body, _, query = raw.partition("?")
    decoded = b64_decode_str(body)

    # Case 1: Standard V2RayN JSON format
    if decoded.lstrip().startswith("{"):
        obj = json.loads(decoded)
        name = str(obj.get("ps") or f"{obj.get('add')}:{obj.get('port')}").strip()
        proxy: Dict[str, Any] = {
            "name": name,
            "type": "vmess",
            "server": obj["add"],
            "port": int(obj["port"]),
            "uuid": obj["id"],
            "alterId": int(obj.get("aid", 0)),
            "cipher": obj.get("scy", "auto"),
            "udp": True,
        }
        net = obj.get("net", "tcp")
        if net and net != "tcp":
            proxy["network"] = net
        if obj.get("tls") == "tls":
            proxy["tls"] = True
            if obj.get("sni"):
                proxy["servername"] = obj["sni"]
        if net == "ws":
            ws_opts: Dict[str, Any] = {}
            if obj.get("path"):
                ws_opts["path"] = obj["path"]
            if obj.get("host"):
                ws_opts["headers"] = {"Host": obj["host"]}
            if ws_opts:
                proxy["ws-opts"] = ws_opts
        return proxy

    # Case 2: Shadowrocket compact format: cipher:uuid@host:port?remarks=...&obfs=...&alterId=0
    if "@" not in decoded:
        return None
    userinfo, hostport = decoded.rsplit("@", 1)
    if ":" not in userinfo or ":" not in hostport:
        return None
    cipher, uuid = userinfo.split(":", 1)
    host, port_str = hostport.rsplit(":", 1)

    qs = urllib.parse.parse_qs(query)
    remarks = qs.get("remarks", [f"{host}:{port_str}"])[0]
    name = urllib.parse.unquote(remarks).strip()
    alter_id = int(qs.get("alterId", ["0"])[0])
    obfs = qs.get("obfs", ["none"])[0]
    tls_flag = qs.get("tls", ["0"])[0] in ("1", "true", "tls")

    proxy = {
        "name": name,
        "type": "vmess",
        "server": host,
        "port": int(port_str),
        "uuid": uuid,
        "alterId": alter_id,
        "cipher": cipher or "auto",
        "udp": True,
    }
    if tls_flag:
        proxy["tls"] = True
        if qs.get("peer"):
            proxy["servername"] = qs["peer"][0]
    if obfs == "websocket":
        proxy["network"] = "ws"
        ws_opts = {}
        if qs.get("path"):
            ws_opts["path"] = qs["path"][0]
        if qs.get("obfsParam"):
            ws_opts["headers"] = {"Host": qs["obfsParam"][0]}
        if ws_opts:
            proxy["ws-opts"] = ws_opts

    return proxy


def parse_ssr(uri: str) -> Optional[Dict[str, Any]]:
    raw = uri[len("ssr://"):]
    decoded = b64_decode_str(raw)
    if "/?" in decoded:
        left, right = decoded.split("/?", 1)
    else:
        left, right = decoded, ""

    parts = left.split(":")
    if len(parts) < 6:
        return None
    server = ":".join(parts[:-5])
    port = int(parts[-5])
    protocol = parts[-4]
    cipher = parts[-3]
    obfs = parts[-2]
    password = b64_decode_str(parts[-1])

    qs = urllib.parse.parse_qs(right)
    remarks = b64_decode_str(qs["remarks"][0]) if "remarks" in qs else f"{server}:{port}"
    obfs_param = b64_decode_str(qs["obfsparam"][0]) if "obfsparam" in qs else ""
    proto_param = b64_decode_str(qs["protoparam"][0]) if "protoparam" in qs else ""

    proxy: Dict[str, Any] = {
        "name": remarks.strip(),
        "type": "ssr",
        "server": server,
        "port": port,
        "cipher": cipher,
        "password": password,
        "obfs": obfs,
        "protocol": protocol,
        "udp": True,
    }
    if obfs_param:
        proxy["obfs-param"] = obfs_param
    if proto_param:
        proxy["protocol-param"] = proto_param
    return proxy


def parse_ss(uri: str) -> Optional[Dict[str, Any]]:
    parsed = urllib.parse.urlparse(uri)
    name = urllib.parse.unquote(parsed.fragment).strip() if parsed.fragment else ""
    if parsed.hostname and parsed.port and parsed.username:
        userinfo = b64_decode_str(parsed.username) if ":" not in parsed.username else urllib.parse.unquote(parsed.username)
        if ":" not in userinfo:
            return None
        cipher, password = userinfo.split(":", 1)
        server, port = parsed.hostname, int(parsed.port)
    else:
        raw = uri[len("ss://"):].split("#", 1)[0]
        decoded = b64_decode_str(raw)
        if "@" not in decoded:
            return None
        userinfo, hostport = decoded.rsplit("@", 1)
        cipher, password = userinfo.split(":", 1)
        server, port_s = hostport.rsplit(":", 1)
        port = int(port_s)

    return {
        "name": name or f"{server}:{port}",
        "type": "ss",
        "server": server,
        "port": port,
        "cipher": cipher,
        "password": password,
        "udp": True,
    }


def parse_trojan(uri: str) -> Optional[Dict[str, Any]]:
    parsed = urllib.parse.urlparse(uri)
    if not parsed.hostname or not parsed.port or not parsed.username:
        return None
    qs = urllib.parse.parse_qs(parsed.query)
    name = urllib.parse.unquote(parsed.fragment).strip() if parsed.fragment else f"{parsed.hostname}:{parsed.port}"
    proxy: Dict[str, Any] = {
        "name": name,
        "type": "trojan",
        "server": parsed.hostname,
        "port": int(parsed.port),
        "password": urllib.parse.unquote(parsed.username),
        "udp": True,
    }
    if qs.get("sni"):
        proxy["sni"] = qs["sni"][0]
    if qs.get("allowInsecure", ["0"])[0] in ("1", "true"):
        proxy["skip-cert-verify"] = True
    return proxy


def parse_subscription_text(raw_text: str, include_info: bool = False) -> Tuple[List[Dict[str, Any]], Dict[str, str]]:
    text = raw_text.strip()
    # Decode base64 if it doesn't already look like URI lines
    if "://" not in text.splitlines()[0]:
        text = b64_decode_str(text)

    proxies: List[Dict[str, Any]] = []
    meta: Dict[str, str] = {}
    seen_names: Dict[str, int] = {}

    for line in text.splitlines():
        line = line.strip()
        if not line:
            continue
        if "://" not in line:
            if "=" in line:
                k, v = line.split("=", 1)
                meta[k.strip()] = v.strip()
            continue

        scheme = line.split("://", 1)[0].lower()
        proxy: Optional[Dict[str, Any]] = None
        try:
            if scheme == "vless":
                proxy = parse_vless(line)
            elif scheme == "vmess":
                proxy = parse_vmess(line)
            elif scheme == "ssr":
                proxy = parse_ssr(line)
            elif scheme == "ss":
                proxy = parse_ss(line)
            elif scheme == "trojan":
                proxy = parse_trojan(line)
        except Exception as exc:
            print(f"[warn] Skipping malformed {scheme} URI: {exc}", file=sys.stderr)
            continue

        if not proxy:
            continue

        if not include_info and is_info_node(proxy["name"]):
            continue

        # Deduplicate proxy names (mihomo requires unique names)
        base_name = proxy["name"]
        count = seen_names.get(base_name, 0) + 1
        seen_names[base_name] = count
        if count > 1:
            proxy["name"] = f"{base_name} ({count})"

        proxies.append(proxy)

    return proxies, meta


def parse_module_dns_text(text: str) -> Tuple[List[str], List[str]]:
    china_dns: List[str] = []
    proxy_dns: List[str] = []
    for line in text.splitlines():
        line = line.strip()
        if not line or line.startswith("#") or line.startswith("["):
            continue
        if "=" not in line:
            continue
        key, val = [x.strip() for x in line.split("=", 1)]
        entries = [e.strip() for e in val.split(",") if e.strip() and e.strip() != "system"]
        if key == "dns-server":
            china_dns = entries
        elif key == "proxy-dns-server":
            proxy_dns = entries
    return (china_dns or DEFAULT_CHINA_DNS, proxy_dns or DEFAULT_PROXY_DNS)


def parse_module_dns(module_path: str) -> Tuple[List[str], List[str]]:
    with open(module_path, "r", encoding="utf-8") as f:
        return parse_module_dns_text(f.read())


def fetch_url_text(url: str, insecure: bool = False) -> str:
    req = urllib.request.Request(
        url,
        headers={"User-Agent": "Shadowrocket/2168 CFNetwork/1496.0.7 Darwin/23.5.0"},
    )
    ctx = ssl._create_unverified_context() if insecure else None
    with urllib.request.urlopen(req, timeout=20, context=ctx) as resp:
        return resp.read().decode("utf-8", errors="replace")


def yaml_scalar(val: Any) -> str:
    if isinstance(val, bool):
        return "true" if val else "false"
    if isinstance(val, (int, float)):
        return str(val)
    if val is None:
        return "null"
    # Always JSON-quote strings for 100% YAML 1.2 safety (handles emoji, colons, #, etc.)
    return json.dumps(str(val), ensure_ascii=False)


def dump_yaml(obj: Any, indent: int = 0) -> str:
    pad = " " * indent
    if isinstance(obj, dict):
        lines: List[str] = []
        for k, v in obj.items():
            if isinstance(v, (dict, list)) and v:
                lines.append(f"{pad}{k}:")
                lines.append(dump_yaml(v, indent + 2))
            elif isinstance(v, list):
                lines.append(f"{pad}{k}: []")
            elif isinstance(v, dict):
                lines.append(f"{pad}{k}: {{}}")
            else:
                lines.append(f"{pad}{k}: {yaml_scalar(v)}")
        return "\n".join(lines)
    if isinstance(obj, list):
        lines = []
        for item in obj:
            if isinstance(item, dict):
                first = True
                for k, v in item.items():
                    prefix = f"{pad}- " if first else f"{pad}  "
                    first = False
                    if isinstance(v, (dict, list)) and v:
                        lines.append(f"{prefix}{k}:")
                        lines.append(dump_yaml(v, indent + 4))
                    else:
                        lines.append(f"{prefix}{k}: {yaml_scalar(v)}")
            else:
                lines.append(f"{pad}- {yaml_scalar(item)}")
        return "\n".join(lines)
    return f"{pad}{yaml_scalar(obj)}"


def build_mihomo_config(
    proxies: List[Dict[str, Any]],
    china_dns: List[str],
    proxy_dns: List[str],
    mixed_port: int,
    controller_port: int,
    secret: str,
) -> Dict[str, Any]:
    proxy_names = [p["name"] for p in proxies]

    rules: List[str] = [
        "DOMAIN,localhost,DIRECT",
        "IP-CIDR,127.0.0.0/8,DIRECT,no-resolve",
        "IP-CIDR,10.0.0.0/8,DIRECT,no-resolve",
        "IP-CIDR,172.16.0.0/12,DIRECT,no-resolve",
        "IP-CIDR,192.168.0.0/16,DIRECT,no-resolve",
        "IP-CIDR6,::1/128,DIRECT,no-resolve",
        "IP-CIDR6,fc00::/7,DIRECT,no-resolve",
    ]
    for domain in CHINA_BYPASS_DOMAINS:
        rules.append(f"DOMAIN-SUFFIX,{domain},DIRECT")
    rules.append("MATCH,PROXY")

    config: Dict[str, Any] = {
        "mixed-port": mixed_port,
        "allow-lan": False,
        "bind-address": "127.0.0.1",
        "mode": "rule",
        "log-level": "info",
        "ipv6": True,
        "external-controller": f"127.0.0.1:{controller_port}",
        "secret": secret,
        "external-controller-cors": {
            "allow-origins": ["*"],
            "allow-private-network": True,
        },
        "dns": {
            "enable": True,
            "ipv6": False,
            "enhanced-mode": "redir-host",
            "default-nameserver": ["223.5.5.5", "119.29.29.29"],
            "nameserver": china_dns,
            "proxy-server-nameserver": china_dns,
            "fallback": proxy_dns,
            "fallback-filter": {
                "geoip": False,
                "ipcidr": ["240.0.0.0/4", "0.0.0.0/32"],
            },
        },
        "proxies": proxies,
        "proxy-groups": [
            {
                "name": "PROXY",
                "type": "select",
                "proxies": ["AUTO-FASTEST"] + proxy_names + ["DIRECT"],
            },
            {
                "name": "AUTO-FASTEST",
                "type": "url-test",
                "proxies": proxy_names,
                "url": "https://www.gstatic.com/generate_204",
                "interval": 300,
                "tolerance": 50,
            },
        ],
        "rules": rules,
    }
    return config


def main() -> int:
    parser = argparse.ArgumentParser(description="Convert Shadowrocket subscription into mihomo config.yaml")
    src = parser.add_mutually_exclusive_group(required=True)
    src.add_argument("--input", "-i", help="Path to file containing Shadowrocket base64 subscription or URI list")
    src.add_argument("--url", "-u", help="Subscription URL to fetch")
    parser.add_argument("--module", "-m", help="Optional Shadowrocket .module file for DNS servers")
    parser.add_argument("--module-url", help="Optional Shadowrocket .module URL for DNS servers")
    parser.add_argument("--insecure", "-k", action="store_true", help="Skip TLS certificate verification when fetching URLs")
    parser.add_argument("--output", "-o", required=True, help="Output path for mihomo config.yaml")
    parser.add_argument("--mixed-port", type=int, default=7890, help="Local mixed HTTP/SOCKS5 port (default: 7890)")
    parser.add_argument("--controller-port", type=int, default=9090, help="Local REST controller port (default: 9090)")
    parser.add_argument("--secret", default="", help="Controller API secret (auto-generated if omitted)")
    parser.add_argument("--secret-file", default="", help="Optional file to persist/reuse the API secret")
    args = parser.parse_args()

    if args.url:
        raw_text = fetch_url_text(args.url, insecure=args.insecure)
    else:
        with open(args.input, "r", encoding="utf-8") as f:
            raw_text = f.read()

    proxies, meta = parse_subscription_text(raw_text)
    if not proxies:
        print("[error] No valid proxy nodes parsed from subscription.", file=sys.stderr)
        return 1

    if args.module_url:
        china_dns, proxy_dns = parse_module_dns_text(fetch_url_text(args.module_url, insecure=args.insecure))
    elif args.module and os.path.exists(args.module):
        china_dns, proxy_dns = parse_module_dns(args.module)
    else:
        china_dns, proxy_dns = DEFAULT_CHINA_DNS, DEFAULT_PROXY_DNS

    secret = args.secret
    if not secret and args.secret_file and os.path.exists(args.secret_file):
        with open(args.secret_file, "r", encoding="utf-8") as f:
            secret = f.read().strip()
    if not secret:
        secret = secrets.token_urlsafe(24)
    if args.secret_file:
        os.makedirs(os.path.dirname(os.path.abspath(args.secret_file)), exist_ok=True)
        with open(args.secret_file, "w", encoding="utf-8") as f:
            f.write(secret + "\n")
        os.chmod(args.secret_file, 0o600)

    config = build_mihomo_config(
        proxies=proxies,
        china_dns=china_dns,
        proxy_dns=proxy_dns,
        mixed_port=args.mixed_port,
        controller_port=args.controller_port,
        secret=secret,
    )

    os.makedirs(os.path.dirname(os.path.abspath(args.output)), exist_ok=True)
    with open(args.output, "w", encoding="utf-8") as f:
        f.write("# Generated by chrome-gw-client/daemon/convert_sub.py\n")
        f.write(dump_yaml(config) + "\n")
    os.chmod(args.output, 0o600)

    by_type: Dict[str, int] = {}
    for p in proxies:
        t = p["type"]
        by_type[t] = by_type.get(t, 0) + 1

    print(f"Generated {args.output} with {len(proxies)} proxies: {by_type}")
    if meta:
        print(f"Subscription metadata: {meta}")
    print(f"Proxy port:      127.0.0.1:{args.mixed_port}")
    print(f"Controller URL:  http://127.0.0.1:{args.controller_port}")
    print(f"API Secret:      {secret}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
