"""Who may change the recipients list. The mcp package is replaced by a stand-in, so no install is needed."""
import importlib.util
import os
import sys
import tempfile
import types
import unittest
from pathlib import Path
from unittest import mock


def load_server():
    fastmcp = types.ModuleType("mcp.server.fastmcp")

    class FastMCP:
        def __init__(self, name):
            pass

        def tool(self):
            return lambda f: f

    fastmcp.FastMCP = FastMCP
    stubs = {"mcp": types.ModuleType("mcp"), "mcp.server": types.ModuleType("mcp.server"), "mcp.server.fastmcp": fastmcp}
    with mock.patch.dict(sys.modules, stubs):
        spec = importlib.util.spec_from_file_location("network_server", Path(__file__).parents[1] / "server.py")
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
    return module


class Recipients(unittest.TestCase):
    def setUp(self):
        self.server = load_server()
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        root = Path(self.tmp.name)
        self.bot = root / "claude-code-telegram7"
        self.bot.mkdir()
        self.server.RECIPIENTS_FILE = root / "config" / "recipients.txt"
        self.server.RECIPIENTS_LOG = root / "config" / "recipients.log"
        self.server.RECIPIENTS_FILE.parent.mkdir()
        self.server.RECIPIENTS_FILE.write_text("111\n")
        self.addCleanup(os.chdir, os.getcwd())
        os.chdir(self.bot)
        patch = mock.patch.dict(os.environ)
        patch.start()
        self.addCleanup(patch.stop)
        os.environ.pop("ALLOWED_USERS", None)
        os.environ.pop("RECIPIENT_ADMIN_BOTS", None)

    def env(self, text):
        (self.bot / ".env").write_text(text)

    def test_open_bot_cannot_add_or_remove(self):
        self.env("ALLOWED_USERS=\nRECIPIENT_ADMIN_BOTS=claude-code-telegram7\n")
        self.assertIn("no ALLOWED_USERS", self.server.add_recipient("222"))
        self.assertIn("no ALLOWED_USERS", self.server.remove_recipient("111"))
        self.assertEqual(self.server.RECIPIENTS_FILE.read_text(), "111\n")
        self.assertFalse(self.server.RECIPIENTS_LOG.exists())

    def test_restricted_bot_that_is_not_an_admin_cannot_edit(self):
        self.env("ALLOWED_USERS=42\n")
        self.assertIn("not in RECIPIENT_ADMIN_BOTS", self.server.add_recipient("222"))
        self.env("ALLOWED_USERS=42\nRECIPIENT_ADMIN_BOTS=some-other-bot\n")
        self.assertIn("not in RECIPIENT_ADMIN_BOTS", self.server.remove_recipient("111"))
        self.assertEqual(self.server.RECIPIENTS_FILE.read_text(), "111\n")

    def test_admin_bot_edits_and_each_change_is_recorded(self):
        self.env("ALLOWED_USERS=42\nRECIPIENT_ADMIN_BOTS=other, claude-code-telegram7\n")
        self.assertEqual(self.server.add_recipient("222"), "added 222")
        self.assertEqual(self.server.remove_recipient("111"), "removed 111")
        self.assertEqual(self.server.RECIPIENTS_FILE.read_text(), "222\n")
        log = self.server.RECIPIENTS_LOG.read_text().splitlines()
        self.assertTrue(log[0].endswith("add 222 by claude-code-telegram7"))
        self.assertTrue(log[1].endswith("remove 111 by claude-code-telegram7"))

    def test_settings_from_the_process_environment_count_too(self):
        os.environ["ALLOWED_USERS"] = "42"
        os.environ["RECIPIENT_ADMIN_BOTS"] = "claude-code-telegram7"
        self.assertEqual(self.server.add_recipient("222"), "added 222")

    def test_listing_still_works_for_any_bot(self):
        self.assertEqual(self.server.list_recipients(), "111")


if __name__ == "__main__":
    unittest.main()
