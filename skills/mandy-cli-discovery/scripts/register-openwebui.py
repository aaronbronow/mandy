#!/usr/bin/env python3
"""Register mandy-mcp as a Streamable HTTP MCP server in Open WebUI."""
import argparse
import json
import os
import sys
import urllib.error
import urllib.request


def owui_req(base_url: str, api_key: str, path: str, method: str = "GET", payload=None):
    url = f"{base_url.rstrip('/')}/api/v1/{path.lstrip('/')}"
    headers = {
        "Authorization": f"Bearer {api_key}",
        "User-Agent": "mandy-register-openwebui/1.0",
    }
    data = None
    if payload is not None:
        data = json.dumps(payload).encode("utf-8")
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=20) as resp:
            body = resp.read().decode("utf-8")
            return resp.status, (json.loads(body) if body else None)
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode("utf-8", errors="replace")


def main():
    ap = argparse.ArgumentParser(description="Register mandy-mcp in Open WebUI External Tools")
    ap.add_argument("--url", default=os.environ.get("OPENWEBUI_URL", "http://localhost:3000"))
    ap.add_argument("--api-key", default=os.environ.get("OPENWEBUI_API_KEY", ""))
    ap.add_argument("--mcp-url", default="http://mandy-mcp:8001/mcp", help="Streamable HTTP MCP endpoint URL")
    ap.add_argument("--mcp-id", default="mandy", help="Open WebUI MCP server ID")
    ap.add_argument("--mcp-token", default=os.environ.get("MCP_PROXY_AUTH_TOKEN", ""), help="Optional bearer token")
    args = ap.parse_args()

    if not args.api_key:
        sys.exit("ERROR: Provide --api-key or set OPENWEBUI_API_KEY.")

    code, cfg = owui_req(args.url, args.api_key, "configs/tool_servers")
    if code != 200 or not isinstance(cfg, dict):
        sys.exit(f"ERROR reading tool_servers config: HTTP {code} {str(cfg)[:300]}")

    conns = list(cfg.get("TOOL_SERVER_CONNECTIONS") or [])
    entry = {
        "type": "mcp",
        "url": args.mcp_url,
        "auth_type": "bearer" if args.mcp_token else "none",
        "key": args.mcp_token,
        "config": {"enable": True},
        "info": {
            "id": args.mcp_id,
            "name": "Mandy MCP",
            "description": "POSIX CLI discovery and pre-execution safety guardrail",
        },
    }

    replaced = False
    for i, c in enumerate(conns):
        cid = (c.get("info") or {}).get("id")
        if cid == args.mcp_id or c.get("url") == args.mcp_url:
            conns[i] = entry
            replaced = True
            break
    if not replaced:
        conns.append(entry)

    cfg["TOOL_SERVER_CONNECTIONS"] = conns
    code2, res2 = owui_req(args.url, args.api_key, "configs/tool_servers", method="POST", payload=cfg)
    if code2 != 200:
        sys.exit(f"ERROR saving tool_servers config: HTTP {code2} {str(res2)[:300]}")

    action = "Updated" if replaced else "Registered"
    print(f"{action} MCP server '{args.mcp_id}' -> {args.mcp_url} in {args.url}")


if __name__ == "__main__":
    main()
