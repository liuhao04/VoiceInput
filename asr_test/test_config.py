"""Credential discovery must work in both VM and native macOS sessions."""
import importlib.util
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch


class CredentialDiscoveryTests(unittest.TestCase):
    def load_config(self, home, system, env):
        spec = importlib.util.spec_from_file_location("test_voiceinput_config", Path(__file__).with_name("config.py"))
        module = importlib.util.module_from_spec(spec)
        with patch.dict(os.environ, env, clear=True), patch("pathlib.Path.home", return_value=home), patch("platform.system", return_value=system):
            spec.loader.exec_module(module)
            return module, module._credential_candidates()

    def test_native_defaults_to_distribution_only(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            _, paths = self.load_config(home, "Darwin", {})
            self.assertEqual(paths, [home / "Library/Application Support/VoiceInput/credentials.json"])

    def test_vm_uses_host_home_not_linux_home(self):
        with tempfile.TemporaryDirectory() as tmp:
            _, paths = self.load_config(Path(tmp), "Linux", {"USER": "voiceinput-test"})
            self.assertEqual(paths, [Path("/Users/voiceinput-test/Library/Application Support/VoiceInput/credentials.json")])

    def test_explicit_credentials_and_environment_override(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            creds = home / "custom.json"
            creds.write_text('{"volcAppId":"file-app","volcAccessToken":"test-token"}')
            module, paths = self.load_config(home, "Darwin", {"VOICEINPUT_CREDENTIALS_FILE": str(creds), "VOLC_APP_ID": "env-app"})
            self.assertEqual(paths[0], creds)
            self.assertEqual(module.VOLC_APP_ID, "env-app")
            self.assertEqual(module.VOLC_ACCESS_TOKEN, "test-token")


if __name__ == "__main__":
    unittest.main()
