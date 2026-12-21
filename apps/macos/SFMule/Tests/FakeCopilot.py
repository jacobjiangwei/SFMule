#!/usr/bin/python3
import json
import pathlib
import sys
import time

args = sys.argv[1:]
cwd = pathlib.Path(args[args.index("-C") + 1])
trace = cwd / "invocations.jsonl"
previous = trace.read_text().splitlines() if trace.exists() else []
with trace.open("a") as output:
    output.write(json.dumps(args) + "\n")
mode = cwd.name
session = "e4502415-94a2-42de-9b41-8fed1dd47d59"

if "--acp" in args:
    for line in sys.stdin:
        message = json.loads(line)
        with (cwd / "rpc.jsonl").open("a") as output:
            output.write(json.dumps(message) + "\n")
        method = message.get("method")
        response = {"jsonrpc": "2.0", "id": message["id"], "result": {}}
        if method in ("session/new", "session/load"):
            response["result"] = {"sessionId": session}
        if method == "session/set_model" and mode == "acp-early":
            response = {"id": message["id"], "error": {"message": "invalid model"}}
        if method == "session/prompt":
            if not previous and not mode.startswith("acp-reply-"):
                response = {"id": message["id"], "error": {"message": "unexpected EOF"}}
            else:
                if mode.startswith("acp-reply-"):
                    thread_id = 38 if mode == "acp-reply-cross-thread" else 6
                    ok = mode != "acp-reply-failed"
                    tool_result = json.dumps({"ok": ok, "threadId": thread_id})
                    for event, extra in (
                        ("tool_call", {"name": "sfmule_chat_reply_thread", "toolCallId": "reply-1",
                                       "rawInput": {"threadId": thread_id}}),
                        ("tool_call_update", {"status": "completed", "toolCallId": "reply-1",
                                              "rawOutput": {"content": [{"type": "text", "text": tool_result}]}}),
                    ):
                        print(json.dumps({"jsonrpc": "2.0", "method": "session/update",
                                          "params": {"sessionId": session, "update": {
                                              "sessionUpdate": event, **extra}}}), flush=True)
                response["result"] = {"stopReason": "end_turn"}
        print(json.dumps(response), flush=True)
    sys.exit(0)


def emit(kind, data, newline=True):
    print(json.dumps({"type": kind, "data": data}), end="\n" if newline else "", flush=True)


if mode == "before-session" and not previous:
    print("operation timed out [ETIMEDOUT]", file=sys.stderr)
    sys.exit(1)
if mode == "permanent":
    print("authentication required", file=sys.stderr)
    sys.exit(1)
emit("session.start", {"sessionId": session})
if mode in ("retry", "exhausted", "cancel") and (len(previous) < 2 or mode != "retry"):
    emit("session.error", {"message": "unexpected EOF"})
    sys.exit(1)
if mode == "partial-failure":
    emit("assistant.message", {"content": "partial output"})
    print("permission denied", file=sys.stderr)
    sys.exit(1)
if mode == "bulk":
    sys.stderr.write("x" * 150000)
    sys.stderr.flush()
    for index in range(500):
        emit("assistant.reasoning", {"content": f"{index}:" + "中文" * 300})
if mode == "running":
    time.sleep(20)
if mode in ("reply-cross-thread", "reply-current-thread", "reply-failed"):
    thread_id = 38 if mode == "reply-cross-thread" else 6
    result_thread_id = thread_id if mode != "reply-failed" else 0
    emit("tool.execution_start", {
        "toolCallId": "reply-1", "mcpToolName": "sfmule_chat_reply_thread",
        "arguments": {"threadId": thread_id},
    })
    emit("tool.execution_complete", {
        "toolCallId": "reply-1", "success": True,
        "result": {"content": json.dumps({"ok": mode != "reply-failed", "threadId": result_thread_id})},
    })
emit("assistant.message", {"content": "fixture reply"}, newline=False)
