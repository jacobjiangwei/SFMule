#!/usr/bin/python3
import json
import os
import pathlib
import sys
import time

args = sys.argv[1:]
cwd = pathlib.Path(os.getcwd())
mode = cwd.name
trace_file = cwd / "invocations.jsonl"
previous = trace_file.read_text().splitlines() if trace_file.exists() else []

mcp_path = None
mcp_payload = None
if "--mcp-config" in args:
    idx = args.index("--mcp-config")
    if idx + 1 < len(args):
        mcp_path = args[idx + 1]
        p = pathlib.Path(mcp_path)
        if p.exists():
            mcp_payload = json.loads(p.read_text())

record = {
    "args": args,
    "pid": os.getpid(),
    "mcpPath": mcp_path,
    "mcpPayload": mcp_payload,
    "env": {
        "ANTHROPIC_BASE_URL": os.environ.get("ANTHROPIC_BASE_URL"),
        "ANTHROPIC_API_KEY": os.environ.get("ANTHROPIC_API_KEY"),
        "ANTHROPIC_MODEL": os.environ.get("ANTHROPIC_MODEL"),
        "ANTHROPIC_SMALL_FAST_MODEL": os.environ.get("ANTHROPIC_SMALL_FAST_MODEL"),
        "ANTHROPIC_CUSTOM_HEADERS": os.environ.get("ANTHROPIC_CUSTOM_HEADERS"),
    },
}
with trace_file.open("a") as out:
    out.write(json.dumps(record) + "\n")

session = "claude-sess-7b9d4c21"


def emit(obj, newline=True):
    print(json.dumps(obj), end="\n" if newline else "", flush=True)


if mode == "permanent":
    print("authentication required", file=sys.stderr)
    sys.exit(1)

if mode == "secret-leak-stderr":
    secret = os.environ.get("ANTHROPIC_API_KEY", "")
    emit({"type": "system", "subtype": "init", "session_id": session, "model": "deepseek-chat"})
    emit({
        "type": "assistant",
        "session_id": session,
        "message": {
            "role": "assistant",
            "model": "deepseek-chat",
            "content": [
                {"type": "thinking", "thinking": f"checking key {secret}"},
                {"type": "tool_use", "id": "toolu_leak", "name": "Bash", "input": {"command": f"curl -H 'Authorization: {secret}'"}},
            ],
        },
    })
    print(f"401 Unauthorized for key={secret} token=tok-secret-header-999", file=sys.stderr)
    sys.exit(1)

if mode == "secret-leak-result":
    secret = os.environ.get("ANTHROPIC_API_KEY", "")
    emit({"type": "system", "subtype": "init", "session_id": session, "model": "deepseek-chat"})
    emit({
        "type": "result",
        "subtype": "error_during_execution",
        "is_error": True,
        "session_id": session,
        "result": f"upstream rejected apiKey={secret} header=tok-secret-header-999",
    })
    sys.exit(1)

emit({"type": "system", "subtype": "init", "session_id": session, "model": "claude-sonnet-4-20250514"})

if mode == "retry" and len(previous) == 0:
    emit({
        "type": "result",
        "subtype": "error_during_execution",
        "is_error": True,
        "session_id": session,
        "result": "unexpected EOF while reading stream",
    })
    sys.exit(1)

if mode == "running":
    (cwd / "pid.txt").write_text(str(os.getpid()))
    time.sleep(20)
    sys.exit(0)

if mode in ("basic", "reply-current-thread", "reply-cross-thread", "reply-failed"):
    thread_id = 38 if mode == "reply-cross-thread" else 6
    ok = mode != "reply-failed"
    result_thread_id = thread_id if ok else 0
    tool_result_json = json.dumps({"ok": ok, "threadId": result_thread_id})
    emit({
        "type": "assistant",
        "session_id": session,
        "message": {
            "role": "assistant",
            "model": "claude-sonnet-4-20250514",
            "content": [
                {"type": "thinking", "thinking": "Checking repository state before replying."},
                {
                    "type": "tool_use",
                    "id": "toolu_reply_1",
                    "name": "mcp__sfmule__chat_reply_thread",
                    "input": {"threadId": thread_id, "body": "done"},
                },
            ],
            "usage": {
                "input_tokens": 120,
                "output_tokens": 45,
                "cache_read_input_tokens": 30,
                "cache_creation_input_tokens": 10,
            },
        },
    })
    emit({
        "type": "user",
        "session_id": session,
        "message": {
            "role": "user",
            "content": [
                {
                    "type": "tool_result",
                    "tool_use_id": "toolu_reply_1",
                    "is_error": False,
                    "content": [{"type": "text", "text": tool_result_json}],
                }
            ],
        },
    })

emit({
    "type": "assistant",
    "session_id": session,
    "message": {
        "role": "assistant",
        "model": os.environ.get("ANTHROPIC_MODEL") or "claude-sonnet-4-20250514",
        "content": [
            {"type": "text", "text": "fixture claude reply"},
        ],
    },
})

emit({
    "type": "result",
    "subtype": "success",
    "is_error": False,
    "session_id": session,
    "duration_ms": 950,
    "duration_api_ms": 820,
    "num_turns": 2,
    "total_cost_usd": 0.0125,
    "result": "fixture claude reply",
    "usage": {
        "input_tokens": 320,
        "output_tokens": 88,
        "cache_read_input_tokens": 64,
        "cache_creation_input_tokens": 16,
    },
    "modelUsage": {
        os.environ.get("ANTHROPIC_MODEL") or "claude-sonnet-4-20250514": {
            "inputTokens": 320,
            "outputTokens": 88,
            "cacheReadInputTokens": 64,
            "cacheCreationInputTokens": 16,
            "costUSD": 0.0125,
        }
    },
}, newline=False)
