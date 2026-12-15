"""
title: Mandy Ubuntu Discovery & Guardrail Filter
author: aaronbronow
author_url: https://github.com/aaronbronow/mandy
version: 0.4.0
description: Optional Open WebUI Filter Function that runs Mandy preflight on user prompts and validates proposed shell commands via `mandy check --json --enrich` without touching admin system prompts. Zero-overhead pass-through when disabled or when Mandy is unreachable.
"""

from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
from typing import Any, Dict, List, Optional

try:
    from pydantic import BaseModel, Field
except ImportError:  # pragma: no cover - lightweight fallback outside Open WebUI

    def Field(default: Any = None, **kwargs: Any) -> Any:
        return default

    class BaseModel:
        def __init__(self, **data: Any) -> None:
            annotations = getattr(self.__class__, "__annotations__", {})
            for attr in annotations:
                if attr in data:
                    setattr(self, attr, data[attr])
                elif hasattr(self.__class__, attr):
                    setattr(self, attr, getattr(self.__class__, attr))
                else:
                    setattr(self, attr, None)


_PREFLIGHT_TAG = "[mandy-preflight]"
_WARNING_HEADER = "> **Mandy Guardrail Warning**"
_FENCED_SHELL_RE = re.compile(
    r"```(?:bash|sh|shell|zsh)\s*\n(.*?)```", re.IGNORECASE | re.DOTALL
)


class Filter:
    class Valves(BaseModel):
        enabled: bool = Field(
            default=True,
            description="Master toggle for Mandy preflight and command validation.",
        )
        mandy_bin: str = Field(
            default="mandy",
            description="Path or binary name for the Mandy CLI.",
        )
        enable_preflight: bool = Field(
            default=True,
            description="Inject transient Lean YAML hints before user prompts referencing absent or specialized CLIs.",
        )
        enable_command_check: bool = Field(
            default=True,
            description="Validate shell tool_calls and fenced shell blocks with `mandy check --json --enrich`.",
        )
        strict_preview: bool = Field(
            default=True,
            description="Require --dry-run preview before `rsync --delete`.",
        )
        block_package_installs: bool = Field(
            default=True,
            description="Flag package manager install commands (apt, dpkg, pip, npm).",
        )
        block_on_violation: bool = Field(
            default=False,
            description="If true, raise ValueError on blocked commands; if false, append a concise guardrail warning.",
        )
        timeout_seconds: float = Field(
            default=2.0,
            description="Subprocess timeout in seconds for Mandy CLI invocations.",
        )
        shell_tool_names: str = Field(
            default="run_command,bash,run_shell_command,execute_command,terminal",
            description="Comma-separated tool names inspected for shell commands.",
        )

    def __init__(self) -> None:
        self.valves = self.Valves()

    def _resolve_mandy_bin(self) -> Optional[str]:
        candidate = (self.valves.mandy_bin or "").strip()
        if not candidate:
            return None
        if os.path.sep in candidate:
            return candidate if (os.path.isfile(candidate) and os.access(candidate, os.X_OK)) else None
        return shutil.which(candidate)

    def _shell_tool_set(self) -> set[str]:
        return {
            name.strip().lower()
            for name in (self.valves.shell_tool_names or "").split(",")
            if name.strip()
        }

    def preflight_prompt(self, prompt: str) -> str:
        """Run `mandy preflight` on prompt text; returns empty string on no-op or error."""
        if not prompt or not prompt.strip():
            return ""
        mandy_bin = self._resolve_mandy_bin()
        if not mandy_bin:
            return ""
        try:
            proc = subprocess.run(
                [mandy_bin, "preflight", prompt],
                stdin=subprocess.DEVNULL,
                capture_output=True,
                text=True,
                timeout=float(self.valves.timeout_seconds),
                check=False,
            )
            if proc.returncode != 0:
                return ""
            return (proc.stdout or "").strip()
        except Exception:
            return ""

    def check_command(self, command: str) -> Dict[str, Any]:
        """Run `mandy check --json --enrich` on a command; passes through on failure."""
        if not command or not command.strip():
            return {"status": "allow", "findings": [], "passthrough": True}
        mandy_bin = self._resolve_mandy_bin()
        if not mandy_bin:
            return {"status": "allow", "findings": [], "passthrough": True}

        cmd = [mandy_bin, "check", "--json", "--enrich"]
        if not self.valves.strict_preview:
            cmd.append("--no-strict-preview")
        if not self.valves.block_package_installs:
            cmd.append("--allow-pkg-installs")
        cmd.append(command)

        try:
            proc = subprocess.run(
                cmd,
                stdin=subprocess.DEVNULL,
                capture_output=True,
                text=True,
                timeout=float(self.valves.timeout_seconds),
                check=False,
            )
            if proc.returncode not in (0, 2):
                return {"status": "allow", "findings": [], "passthrough": True}
            raw = (proc.stdout or "").strip()
            if not raw:
                return {"status": "allow", "findings": [], "passthrough": True}
            parsed = json.loads(raw)
            if isinstance(parsed, dict) and "status" in parsed:
                return parsed
        except Exception:
            pass
        return {"status": "allow", "findings": [], "passthrough": True}

    def _extract_tool_commands(self, message: Dict[str, Any]) -> List[str]:
        commands: List[str] = []
        allowed_names = self._shell_tool_set()
        tool_calls = message.get("tool_calls")
        if not isinstance(tool_calls, list):
            return commands

        for tc in tool_calls:
            if not isinstance(tc, dict):
                continue
            fn = tc.get("function") if isinstance(tc.get("function"), dict) else tc
            name = str(fn.get("name") or "").strip().lower()
            if name and name not in allowed_names:
                continue
            raw_args = fn.get("arguments")
            args: Dict[str, Any] = {}
            if isinstance(raw_args, dict):
                args = raw_args
            elif isinstance(raw_args, str) and raw_args.strip():
                try:
                    loaded = json.loads(raw_args)
                    if isinstance(loaded, dict):
                        args = loaded
                except Exception:
                    continue
            cmd = args.get("command") or args.get("cmd")
            if isinstance(cmd, str) and cmd.strip():
                commands.append(cmd.strip())
        return commands

    def _extract_fenced_shell_commands(self, content: Any) -> List[str]:
        if not isinstance(content, str) or "```" not in content:
            return []
        commands: List[str] = []
        for match in _FENCED_SHELL_RE.finditer(content):
            block = match.group(1).strip()
            if block:
                commands.append(block)
        return commands

    @staticmethod
    def _extract_text(content: Any) -> str:
        if isinstance(content, str):
            return content
        if isinstance(content, list):
            parts: List[str] = []
            for item in content:
                if isinstance(item, dict) and item.get("type") == "text":
                    txt = item.get("text")
                    if isinstance(txt, str):
                        parts.append(txt)
            return "\n".join(parts)
        return ""

    @staticmethod
    def _format_warning(blocked_results: List[Dict[str, Any]]) -> str:
        lines = [_WARNING_HEADER]
        for res in blocked_results:
            for f in res.get("findings") or []:
                code = f.get("code", "BLOCKED")
                cmd = f.get("command", "")
                msg = f.get("message", "")
                lines.append(f"> - `[{code}]` `{cmd}`: {msg}")
        return "\n".join(lines)

    def inlet(self, body: dict, __user__: Optional[dict] = None) -> dict:
        if not self.valves.enabled or not isinstance(body, dict):
            return body
        if not self._resolve_mandy_bin():
            return body

        messages = body.get("messages")
        if not isinstance(messages, list) or not messages:
            return body

        if self.valves.enable_preflight:
            last_user_idx: Optional[int] = None
            for idx in range(len(messages) - 1, -1, -1):
                msg = messages[idx]
                if isinstance(msg, dict) and msg.get("role") == "user":
                    last_user_idx = idx
                    break

            if last_user_idx is not None:
                prev_is_preflight = (
                    last_user_idx > 0
                    and isinstance(messages[last_user_idx - 1], dict)
                    and messages[last_user_idx - 1].get("role") == "system"
                    and _PREFLIGHT_TAG in str(messages[last_user_idx - 1].get("content") or "")
                )
                if not prev_is_preflight:
                    user_text = self._extract_text(messages[last_user_idx].get("content"))
                    hint = self.preflight_prompt(user_text)
                    if hint:
                        new_messages = list(messages)
                        new_messages.insert(
                            last_user_idx,
                            {"role": "system", "content": f"{_PREFLIGHT_TAG}\n{hint}"},
                        )
                        body["messages"] = new_messages
                        messages = new_messages

        if self.valves.enable_command_check:
            for msg in messages:
                if not isinstance(msg, dict) or msg.get("role") != "assistant":
                    continue
                for cmd in self._extract_tool_commands(msg):
                    res = self.check_command(cmd)
                    if res.get("status") == "block" and self.valves.block_on_violation:
                        raise ValueError(self._format_warning([res]))

        return body

    def outlet(self, body: dict, __user__: Optional[dict] = None) -> dict:
        if (
            not self.valves.enabled
            or not self.valves.enable_command_check
            or not isinstance(body, dict)
        ):
            return body
        if not self._resolve_mandy_bin():
            return body

        messages = body.get("messages")
        if not isinstance(messages, list) or not messages:
            return body

        last_assistant: Optional[Dict[str, Any]] = None
        for idx in range(len(messages) - 1, -1, -1):
            msg = messages[idx]
            if isinstance(msg, dict) and msg.get("role") == "assistant":
                last_assistant = msg
                break

        if last_assistant is None:
            return body

        commands: List[str] = []
        commands.extend(self._extract_tool_commands(last_assistant))
        commands.extend(self._extract_fenced_shell_commands(last_assistant.get("content")))
        if not commands:
            return body

        blocked_results: List[Dict[str, Any]] = []
        seen_cmds: set[str] = set()
        for cmd in commands:
            if cmd in seen_cmds:
                continue
            seen_cmds.add(cmd)
            res = self.check_command(cmd)
            if res.get("status") == "block":
                blocked_results.append(res)

        if not blocked_results:
            return body

        warning = self._format_warning(blocked_results)
        if self.valves.block_on_violation:
            raise ValueError(warning)

        content = last_assistant.get("content")
        if isinstance(content, str):
            if _WARNING_HEADER not in content:
                last_assistant["content"] = f"{content.rstrip()}\n\n{warning}"
        elif content is None:
            last_assistant["content"] = warning

        return body
