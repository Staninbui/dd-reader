#!/usr/bin/env python3
"""A stand-in for a local model, to try DD助手 without a model, a key or any cost.

    python3 Scripts/fake_ai_server.py            # http://127.0.0.1:11999/v1, model name: fake
    python3 Scripts/fake_ai_server.py --port 11434            # stands in for Ollama; add --empty for one without models

In 「AI 设置」 set the local address to http://127.0.0.1:11999/v1 and the model "fake". With
http://127.0.0.1:11999/v1/responses it speaks like OpenAI's Responses, with …/v1/messages like Claude; both send a
sealed thought along with a tool call and refuse the next request unless it comes back unchanged.
It answers by keywords in the question: 搜, 笔记, 高亮, 改, 删, 导出, 慢, and in the library 读, 找. `--no-tools` refuses
requests with tools, like a small model that has none.
"""
import base64
import binascii
import json
import re
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

NO_TOOLS = "--no-tools" in sys.argv
NO_VISION = "--no-vision" in sys.argv
PORT = int(sys.argv[sys.argv.index("--port") + 1]) if "--port" in sys.argv else 11999
MODELS = [] if "--empty" in sys.argv else ["fake", "fake-text", "fake-small", "far-away:cloud"]
SEAL = "sealed-thought"


def decode_base64_bytes(b64):
    need(isinstance(b64, str) and len(b64) > 0, "empty image data")
    try:
        raw = base64.b64decode(b64, validate=True)
    except (binascii.Error, ValueError):
        raise Broken("invalid base64 image")
    need(len(raw) > 0, "empty image bytes")
    return len(raw)


def decode_data_uri(uri):
    need(isinstance(uri, str) and uri.startswith("data:image/") and ";base64," in uri, "invalid image_url data URI")
    _, b64 = uri.split(";base64,", 1)
    return decode_base64_bytes(b64)


def plan(messages):
    """What to say or which tool to call, from the question and the tool results so far."""
    asked = messages[-1]
    results = []
    while asked["role"] == "tool":
        results.insert(0, asked["content"])
        messages = messages[:-1]
        asked = messages[-1]
        if asked["role"] == "assistant":
            messages = messages[:-1]
            asked = messages[-1]
    question = asked["content"].split("用户的问题：")[-1]
    page = re.search(r'<page n="(\d+)">(.*?)</page>', asked["content"], re.S)
    number = int(page.group(1)) if page else 1
    words = (page.group(2) if page else "").split()
    quote = " ".join(words[:12])
    notes = re.findall(r'<note id="(\w+)"', "\n".join(results))
    if "<library>" in asked["content"] and "<book>" not in asked["content"]:
        items = re.findall(r'<item id="(\w+)">([^；<]+)', "\n".join(results))
        if "笔记" in question:
            if results:
                return (f"最近记的一条在这里 [[n:{notes[0]}]]。" if notes else "还没有笔记。"), None
            return "", ("search_notes", {"query": ""})
        if len(results) == 1 and items:
            return "", ("suggest_books", {"books": [identifier for identifier, _ in items[:2]]})
        if results:
            return ("**可以从下面挑一本**，按钮点了才会打开。" if len(results) > 1 else "书库里没有找到。"), None
        if "读" in question or "找" in question:
            return "", ("search_library", {"query": question.split("讲")[-1].strip() if "讲" in question else ""})
        return "你在书库里，可以让我挑书、找书或翻笔记。", None
    if "导出" in question:
        target = "anki" if "anki" in question.lower() else "pdf" if "pdf" in question.lower() else "obsidian"
        return ("卡片放好了，点「导出」才会写文件。", None) if results else ("", ("export_notes", {"to": target}))
    if "删" in question or "改" in question:
        if not results:
            return "", ("search_notes", {"query": ""})
        if notes and len(results) == 1:
            if "删" in question:
                return "", ("delete_notes", {"notes": notes[:1]})
            return "", ("change_note", {"note": notes[0], "text": "改过的想法：先慢后快"})
        return "看一下卡片，点头后才动。", None
    if "笔记" in question:
        items = [{"page": number, "quote": quote, "text": "这一页的开头先交代了要解决的问题。"},
                 {"page": number, "quote": "a sentence that is not in the book", "text": "这一条的原文是编的，应该有提醒。"}]
        return ("两条笔记放在卡片上了。", None) if results else ("", ("propose_notes", {"notes": items}))
    if "高亮" in question or "标" in question:
        return ("标好了。", None) if results else ("", ("highlight_selection", {"color": "green"}))
    if "搜" in question:
        if results:
            found = re.search(r'<page n="(\d+)">', results[0])
            return (f"找到了，在这里 [[p{found.group(1)}]]。" if found else "书里没有找到。"), None
        return "", ("search_book", {"query": question.split("搜")[-1].strip(" ：:")})
    images = asked.get("images") or []
    if images:
        kb = max(1, round(sum(images) / 1024))
        return f"我看到了你框选的图（共 {len(images)} 张，{kb} KB）[[p{number}]]。", None
    return (f"**先说结论：** 这一页在讲它的开头。\n- 原文是“{quote}” [[p{number}]]\n- 这一句是编的“this sentence is nowhere in the book” [[p{number}]]\n\n"
            "网址只显示文字：https://example.com"), None


class Broken(Exception):
    """What the real service would answer 400 to."""


def need(condition, problem):
    if not condition:
        raise Broken(problem)


def from_chat(body):
    messages = []
    for message in body["messages"]:
        content = message["content"]
        if isinstance(content, str) or content is None:
            messages.append({"role": message["role"], "content": content or "", "images": []})
            continue
        need(isinstance(content, list) and len(content) > 0, "empty content")
        texts = []
        images = []
        for part in content:
            kind = part.get("type")
            if kind == "text":
                texts.append(part.get("text", ""))
            elif kind == "image_url":
                url = (part.get("image_url") or {}).get("url")
                images.append(decode_data_uri(url))
        messages.append({"role": message["role"], "content": "\n".join(texts), "images": images})
    return messages


def from_responses(body):
    """OpenAI's Responses request as plain chat messages."""
    need(body.get("store") is False, "store must be off")
    need("temperature" not in body and "messages" not in body, "a field of the older address")
    need(all("function" not in tool and tool["name"] for tool in body.get("tools", [])), "tools are flat here")
    messages = [{"role": "system", "content": body.get("instructions", ""), "images": []}]
    sealed = False
    for item in body["input"]:
        kind = item.get("type", "message")
        if kind == "reasoning":
            sealed = item.get("encrypted_content") == SEAL
        elif kind == "function_call":
            need(sealed, "the thought before a call is missing")
            messages.append({"role": "assistant", "content": "", "images": []})
        elif kind == "function_call_output":
            messages.append({"role": "tool", "content": item["output"], "images": []})
        else:
            content = item["content"]
            if isinstance(content, str):
                messages.append({"role": item["role"], "content": content, "images": []})
            else:
                need(isinstance(content, list) and len(content) > 0, "empty content")
                texts = []
                images = []
                for part in content:
                    pk = part.get("type")
                    if pk == "input_text":
                        texts.append(part.get("text", ""))
                    elif pk == "input_image":
                        images.append(decode_data_uri(part.get("image_url")))
                messages.append({"role": item["role"], "content": "\n".join(texts), "images": images})
    return messages


def from_messages(body):
    """Claude's request as plain chat messages."""
    need(body.get("max_tokens"), "max_tokens is missing")
    need("temperature" not in body, "temperature is not taken")
    need(all(message["role"] in ("user", "assistant") for message in body["messages"]), "system goes on top")
    need(body["messages"][0]["role"] == "user", "the reader speaks first")
    need(all("input_schema" in tool for tool in body.get("tools", [])), "tools need input_schema")
    messages = [{"role": "system", "content": body.get("system", ""), "images": []}]
    for message in body["messages"]:
        content = message["content"]
        need(content, "empty content")
        if isinstance(content, str):
            messages.append({"role": message["role"], "content": content, "images": []})
            continue
        if message["role"] == "assistant":
            need(content[0]["type"] == "thinking" and content[0]["signature"] == SEAL, "the thought before a call is missing")
            messages.append({"role": "assistant", "content": "", "images": []})
            continue
        texts = []
        images = []
        for block in content:
            bk = block.get("type")
            if bk == "tool_result":
                messages.append({"role": "tool", "content": block["content"], "images": []})
            elif bk == "text":
                texts.append(block.get("text", ""))
            elif bk == "image":
                source = block.get("source") or {}
                need(source.get("type") == "base64" and bool(source.get("media_type")), "invalid image block")
                images.append(decode_base64_bytes(source.get("data")))
        if texts or images:
            messages.append({"role": message["role"], "content": "\n".join(texts), "images": images})
    return messages


def responses_events(text, call):
    yield {"type": "response.created", "response": {"status": "in_progress"}}
    at = 0
    if call:
        thought = {"type": "reasoning", "id": "rs_1", "summary": [], "encrypted_content": SEAL}
        yield {"type": "response.output_item.done", "output_index": 0, "item": thought}
        item = {"type": "function_call", "id": "fc_1", "call_id": f"call_{time.time_ns()}", "name": call[0], "arguments": ""}
        yield {"type": "response.output_item.added", "output_index": 1, "item": item}
        raw = json.dumps(call[1], ensure_ascii=False)
        yield {"type": "response.function_call_arguments.delta", "output_index": 1, "item_id": "fc_1", "delta": raw}
        yield {"type": "response.output_item.done", "output_index": 1, "item": {**item, "arguments": raw}}
        at = 2
    if text:
        item = {"type": "message", "id": "msg_1", "role": "assistant", "content": []}
        yield {"type": "response.output_item.added", "output_index": at, "item": item}
        for start in range(0, len(text), 4):
            yield {"type": "response.output_text.delta", "output_index": at, "delta": text[start:start + 4]}
        done = {**item, "content": [{"type": "output_text", "text": text}]}
        yield {"type": "response.output_item.done", "output_index": at, "item": done}
    yield {"type": "response.completed", "response": {"status": "completed"}}


def messages_events(text, call):
    yield {"type": "message_start", "message": {"role": "assistant", "content": []}}
    yield {"type": "ping"}
    at = 0
    if call:
        yield {"type": "content_block_start", "index": 0, "content_block": {"type": "thinking", "thinking": "", "signature": ""}}
        yield {"type": "content_block_delta", "index": 0, "delta": {"type": "signature_delta", "signature": SEAL}}
        yield {"type": "content_block_stop", "index": 0}
        at = 1
    if text:
        yield {"type": "content_block_start", "index": at, "content_block": {"type": "text", "text": ""}}
        for start in range(0, len(text), 4):
            yield {"type": "content_block_delta", "index": at, "delta": {"type": "text_delta", "text": text[start:start + 4]}}
        yield {"type": "content_block_stop", "index": at}
        at += 1
    if call:
        block = {"type": "tool_use", "id": f"toolu_{time.time_ns()}", "name": call[0], "input": {}}
        yield {"type": "content_block_start", "index": at, "content_block": block}
        raw = json.dumps(call[1], ensure_ascii=False)
        for start in range(0, len(raw), 20):
            delta = {"type": "input_json_delta", "partial_json": raw[start:start + 20]}
            yield {"type": "content_block_delta", "index": at, "delta": delta}
        yield {"type": "content_block_stop", "index": at}
    yield {"type": "message_delta", "delta": {"stop_reason": "tool_use" if call else "end_turn"}}
    yield {"type": "message_stop"}


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def reply(self, status, body):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        self.reply(200, {"object": "list", "data": [{"id": name, "object": "model"} for name in MODELS]})

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
        if self.path.rstrip("/") == "/api/show":
            name = body.get("name", "")
            caps = ["completion", "tools"] if (NO_VISION or name == "fake-text") else ["completion", "vision", "tools"]
            self.reply(200, {"capabilities": caps})
            return
        if NO_TOOLS and body.get("tools"):
            self.reply(400, {"error": {"message": "does not support tools"}})
            return
        try:
            messages = {"/responses": from_responses, "/messages": from_messages}.get(self.way(), from_chat)(body)
        except Broken as problem:
            print("refused:", problem)
            self.reply(400, {"error": {"message": str(problem)}})
            return
        if any(m.get("images") for m in messages) and (NO_VISION or body.get("model") == "fake-text"):
            self.reply(400, {"error": {"message": "model does not support images"}})
            return
        text, call = plan(messages)
        if call and not body.get("tools"):
            text, call = "这个模型没有工具，只能聊天。", None
        if not body.get("stream"):
            answer = text or "好"
            self.reply(200, {
                "/responses": {"status": "completed", "output": [
                    {"type": "message", "content": [{"type": "output_text", "text": answer}]}]},
                "/messages": {"stop_reason": "end_turn", "content": [{"type": "text", "text": answer}]},
            }.get(self.way(), {"choices": [{"message": {"role": "assistant", "content": answer}, "finish_reason": "stop"}]}))
            return
        slow = "慢" in messages[-1]["content"].split("用户的问题：")[-1]
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Connection", "close")
        self.end_headers()
        self.close_connection = True

        def event(chunk):
            name = f"event: {chunk['type']}\n" if "type" in chunk else ""
            self.wfile.write(f"{name}data: {json.dumps(chunk, ensure_ascii=False)}\n\n".encode())
            self.wfile.flush()
            time.sleep(0.4 if slow else 0.03)

        def send(delta, finish=None):
            event({"choices": [{"index": 0, "delta": delta, "finish_reason": finish}]})

        try:
            if self.way() != "/chat/completions":
                for chunk in (responses_events if self.way() == "/responses" else messages_events)(text, call):
                    event(chunk)
                return
            if call:
                name, arguments = call
                send({"tool_calls": [{"index": 0, "id": f"call_{time.time_ns()}", "type": "function",
                                      "function": {"name": name, "arguments": ""}}]})
                raw = json.dumps(arguments, ensure_ascii=False)
                for start in range(0, len(raw), 20):
                    send({"tool_calls": [{"index": 0, "function": {"arguments": raw[start:start + 20]}}]})
                send({}, "tool_calls")
            else:
                for start in range(0, len(text), 4):
                    send({"content": text[start:start + 4]})
                send({}, "stop")
            self.wfile.write(b"data: [DONE]\n\n")
        except (BrokenPipeError, ConnectionResetError):
            print("stopped by the app")

    def way(self):
        return next((end for end in ("/responses", "/messages") if self.path.endswith(end)), "/chat/completions")

    def log_message(self, *arguments):
        pass


if __name__ == "__main__":
    flags = ("  (no tools)" if NO_TOOLS else "") + ("  (no vision)" if NO_VISION else "")
    print(f"http://127.0.0.1:{PORT}/v1  models: {MODELS}{flags}")
    ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
