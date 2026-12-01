#!/usr/bin/env python3
"""Small GTK chat client for the local ArxOS AI daemon."""

import json
import socket
import threading
import uuid

import gi

gi.require_version("Gdk", "3.0")
gi.require_version("Gtk", "3.0")
from gi.repository import Gdk, GLib, Gtk, Pango

SOCKET_PATH = "/run/arxos/ai-daemon.sock"


def request_daemon(method, params=None):
    payload = {
        "id": str(uuid.uuid4()),
        "method": method,
        "params": params or {},
    }
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as connection:
        connection.settimeout(180)
        connection.connect(SOCKET_PATH)
        connection.sendall((json.dumps(payload) + "\n").encode("utf-8"))
        response = bytearray()
        while b"\n" not in response:
            chunk = connection.recv(4096)
            if not chunk:
                break
            response.extend(chunk)

    if not response:
        raise RuntimeError("The ArxOS AI service returned no response.")
    result = json.loads(response.split(b"\n", 1)[0].decode("utf-8"))
    if result.get("status") != "ok":
        message = result.get("error", {}).get("message", "Unknown AI service error")
        raise RuntimeError(message)
    return result.get("result", {})


class ArxOSAssistant(Gtk.Application):
    def __init__(self):
        super().__init__(application_id="org.arxos.AIAssistant")
        self.window = None

    def do_activate(self):
        if self.window is None:
            self.build_window()
        self.window.show_all()
        self.prompt_view.grab_focus()
        self.check_health()

    def build_window(self):
        self.history = []
        self.window = Gtk.ApplicationWindow(application=self, title="ArxOS AI Assistant")
        self.window.set_default_size(900, 680)
        self.window.set_border_width(12)

        header = Gtk.HeaderBar()
        header.set_show_close_button(True)
        header.set_title("ArxOS AI")
        header.set_subtitle("Local model · Qwen2.5 0.5B")
        self.window.set_titlebar(header)

        outer = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10)
        self.window.add(outer)

        status_row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
        self.status = Gtk.Label(label="Checking local model…", xalign=0)
        self.status.get_style_context().add_class("dim-label")
        status_row.pack_start(self.status, True, True, 0)
        outer.pack_start(status_row, False, False, 0)

        self.chat_buffer = Gtk.TextBuffer()
        self.chat_buffer.create_tag("user", foreground="#087e8b", weight=Pango.Weight.BOLD)
        self.chat_buffer.create_tag("assistant", foreground="#202a36", weight=Pango.Weight.BOLD)
        self.chat_view = Gtk.TextView(buffer=self.chat_buffer)
        self.chat_view.set_editable(False)
        self.chat_view.set_cursor_visible(False)
        self.chat_view.set_wrap_mode(Gtk.WrapMode.WORD_CHAR)
        self.chat_view.set_left_margin(14)
        self.chat_view.set_right_margin(14)
        self.chat_view.set_top_margin(12)
        self.chat_view.set_bottom_margin(12)

        conversation = Gtk.ScrolledWindow()
        conversation.set_policy(Gtk.PolicyType.AUTOMATIC, Gtk.PolicyType.AUTOMATIC)
        conversation.set_shadow_type(Gtk.ShadowType.IN)
        conversation.add(self.chat_view)
        outer.pack_start(conversation, True, True, 0)

        prompt_row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=10)
        self.prompt_view = Gtk.TextView()
        self.prompt_view.set_wrap_mode(Gtk.WrapMode.WORD_CHAR)
        self.prompt_view.set_size_request(-1, 90)
        self.prompt_view.set_left_margin(9)
        self.prompt_view.set_right_margin(9)
        self.prompt_view.set_top_margin(8)
        self.prompt_view.set_bottom_margin(8)
        self.prompt_view.set_tooltip_text("Type a message. Press Ctrl+Enter to send.")
        self.prompt_view.connect("key-press-event", self.on_prompt_key)

        prompt_scroll = Gtk.ScrolledWindow()
        prompt_scroll.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)
        prompt_scroll.add(self.prompt_view)
        prompt_row.pack_start(prompt_scroll, True, True, 0)

        actions = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=7)
        self.clear_button = Gtk.Button.new_with_label("Clear")
        self.clear_button.connect("clicked", self.clear_chat)
        actions.pack_start(self.clear_button, False, False, 0)

        self.send_button = Gtk.Button.new_with_label("Send")
        self.send_button.get_style_context().add_class("suggested-action")
        self.send_button.connect("clicked", self.send_prompt)
        actions.pack_start(self.send_button, False, False, 0)
        prompt_row.pack_start(actions, False, False, 0)
        outer.pack_start(prompt_row, False, False, 0)

        self.window.connect("destroy", lambda *_args: self.quit())
        self.append_message(
            "assistant",
            "Welcome to ArxOS AI. This assistant runs a small language model on this computer; the first reply can take a few seconds while it warms up.",
        )

    def append_message(self, role, message):
        end = self.chat_buffer.get_end_iter()
        label = "You" if role == "user" else "ArxOS AI"
        tag = "user" if role == "user" else "assistant"
        self.chat_buffer.insert_with_tags_by_name(end, label + "\n", tag)
        end = self.chat_buffer.get_end_iter()
        self.chat_buffer.insert(end, message.strip() + "\n\n")
        end = self.chat_buffer.get_end_iter()
        self.chat_view.scroll_to_iter(end, 0.0, False, 0.0, 1.0)

    def check_health(self):
        def check():
            try:
                result = request_daemon("health")
                detail = result.get("backend_status", {}).get("message", "Local model is ready")
                GLib.idle_add(self.status.set_text, "●  " + detail)
            except Exception as error:
                GLib.idle_add(self.status.set_text, "●  AI service unavailable: " + str(error))

        threading.Thread(target=check, daemon=True).start()

    def on_prompt_key(self, _widget, event):
        if event.keyval in (Gdk.KEY_Return, Gdk.KEY_KP_Enter) and event.state & Gdk.ModifierType.CONTROL_MASK:
            self.send_prompt()
            return True
        return False

    def send_prompt(self, *_args):
        start, end = self.prompt_view.get_buffer().get_bounds()
        prompt = self.prompt_view.get_buffer().get_text(start, end, True).strip()
        if not prompt:
            return

        self.prompt_view.get_buffer().set_text("")
        context = "\n".join(
            f"{role}: {message}" for role, message in self.history[-6:]
        )
        self.history.append(("User", prompt))
        self.append_message("user", prompt)
        self.append_message("assistant", "Thinking…")
        self.send_button.set_sensitive(False)
        self.status.set_text("Generating a local response…")

        def query():
            try:
                result = request_daemon(
                    "query",
                    {"prompt": prompt, "context": context, "max_tokens": 256},
                )
                answer = result.get("text", "").strip() or "The model returned an empty response."
                self.history.append(("ArxOS AI", answer))
                GLib.idle_add(self.finish_query, answer, None)
            except Exception as error:
                GLib.idle_add(self.finish_query, None, str(error))

        threading.Thread(target=query, daemon=True).start()

    def finish_query(self, answer, error):
        start = self.chat_buffer.get_start_iter()
        end = self.chat_buffer.get_end_iter()
        content = self.chat_buffer.get_text(start, end, True)
        marker = "ArxOS AI\nThinking…\n\n"
        position = content.rfind(marker)
        if position >= 0:
            first = self.chat_buffer.get_iter_at_offset(position)
            last = self.chat_buffer.get_iter_at_offset(position + len(marker))
            self.chat_buffer.delete(first, last)

        if error:
            self.append_message("assistant", "I couldn't get a response: " + error)
            self.status.set_text("AI request failed")
        else:
            self.append_message("assistant", answer)
            self.status.set_text("Local model ready")
        self.send_button.set_sensitive(True)
        return False

    def clear_chat(self, *_args):
        self.history.clear()
        self.chat_buffer.set_text("")
        self.append_message("assistant", "Conversation cleared. What would you like help with?")


if __name__ == "__main__":
    ArxOSAssistant().run(None)
