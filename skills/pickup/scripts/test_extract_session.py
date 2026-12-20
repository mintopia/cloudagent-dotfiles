import json
import os
import tempfile
import time
import unittest
from pathlib import Path

from extract_session import extract_session, find_previous_session


class ExtractSessionTests(unittest.TestCase):
    def test_claude_format(self):
        lines = [
            {
                "type": "user",
                "timestamp": "2026-12-17T00:00:00Z",
                "message": {"content": [{"type": "text", "text": "Fix the bug"}]},
            },
            {
                "type": "assistant",
                "timestamp": "2026-12-17T00:10:00Z",
                "attributionSkill": "tdd",
                "message": {
                    "model": "claude-opus-4-6",
                    "content": [
                        {"type": "text", "text": "Fixed it."},
                        {"type": "tool_use", "name": "Edit"},
                    ],
                },
            },
            {"type": "last-prompt", "lastPrompt": "Fix the bug"},
        ]
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp) / "sess.jsonl"
            p.write_text("\n".join(json.dumps(x) for x in lines))
            out = extract_session(str(p))

        self.assertEqual(out["model"], "claude-opus-4-6")
        self.assertEqual(out["duration"], "10 minutes")
        self.assertEqual(out["user_messages"], ["Fix the bug"])
        self.assertEqual(out["assistant_messages"], ["Fixed it."])
        self.assertEqual(out["tool_usage"], {"Edit": 1})
        self.assertEqual(out["skills_used"], ["tdd"])
        self.assertEqual(out["last_prompt"], "Fix the bug")

    def test_antigravity_format(self):
        lines = [
            {
                "step_index": 0,
                "type": "USER_INPUT",
                "created_at": "2026-12-17T01:00:00Z",
                "content": "<USER_REQUEST>\nAdapt dotfiles for Antigravity\n</USER_REQUEST>\n<ADDITIONAL_METADATA>\nnow\n</ADDITIONAL_METADATA>",
            },
            {
                "step_index": 1,
                "type": "PLANNER_RESPONSE",
                "created_at": "2026-12-17T01:05:00Z",
                "model": "gemini-4-neon-high",
                "thinking": "internal thought",
                "tool_calls": [
                    {"name": "read_file", "args": {"Path": '"/Users/x/.agents/skills/tdd/SKILL.md"'}},
                    {"name": "run_command", "args": {"CommandLine": '"git status"'}},
                ],
                "response": "Checking the repo.",
            },
            {
                "step_index": 2,
                "type": "USER_INPUT",
                "created_at": "2026-12-17T01:15:00Z",
                "content": "<USER_REQUEST>\nShip it\n</USER_REQUEST>",
            },
        ]
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp) / "transcript.jsonl"
            p.write_text("\n".join(json.dumps(x) for x in lines))
            out = extract_session(str(p))

        self.assertEqual(out["model"], "gemini-4-neon-high")
        self.assertEqual(out["duration"], "15 minutes")
        self.assertEqual(out["user_messages"], ["Adapt dotfiles for Antigravity", "Ship it"])
        self.assertEqual(out["assistant_messages"], ["Checking the repo."])
        self.assertEqual(out["tool_usage"], {"read_file": 1, "run_command": 1})
        self.assertEqual(out["skills_used"], ["tdd"])
        self.assertEqual(out["last_prompt"], "Ship it")

    def test_find_previous_antigravity_brain_dir(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            old = root / "conv-old" / ".system_generated" / "logs" / "transcript.jsonl"
            cur = root / "conv-cur" / ".system_generated" / "logs" / "transcript.jsonl"
            old.parent.mkdir(parents=True)
            cur.parent.mkdir(parents=True)
            old.write_text('{"type":"USER_INPUT","content":"old"}\n')
            cur.write_text('{"type":"USER_INPUT","content":"cur"}\n')
            now = time.time()
            os.utime(old, (now - 60, now - 60))
            os.utime(cur, (now, now))

            found = find_previous_session(str(root), "conv-cur")
            self.assertEqual(found, str(old))


if __name__ == "__main__":
    unittest.main()
