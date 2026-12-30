import json
from pathlib import Path
import shutil
import sys
import time
import unittest
from unittest.mock import Mock, patch

from worker.adapter import GoogleAdapter, load_upstream
from worker.browser import authenticate_browser, close_owned_browser
from worker.errors import WorkerError
from worker.tests.fixtures import bundle, OWNER, SECRET


class BrowserTests(unittest.TestCase):
    def test_explicit_helper_real_cookie_exchange_and_upstream_shared_key_parser(self):
        from selenium import webdriver
        import gpsoauth
        _, _, cache = load_upstream()
        request = {"command": "authenticate", "credential_bundle": {"username": "synthetic@example.invalid"},
                   "browser_helper": {"enabled": True, "chromedriver_path": sys.executable,
                                      "artifact_directory": "worker/browser-test-artifacts"}}
        adapter = GoogleAdapter(request, lambda *args, **kwargs: None, time.monotonic() + 10)
        driver = Mock()
        driver.service.process = None
        driver.capabilities = {}
        driver.get_cookie.return_value = {"value": SECRET}
        driver.current_url = "https://myaccount.google.com/security"
        keys = json.dumps({"finder_hw": [{"epoch": 1, "key": {str(i): byte for i, byte in enumerate(OWNER)}}]})
        driver.switch_to.alert.text = json.dumps({"method": "setVaultSharedKeys", "vaultKeys": keys})
        transport = Mock()
        transport.register.side_effect = lambda: cache.set_cached_value("fcm_credentials", bundle()["fcm_credentials"])
        try:
            with patch.object(webdriver, "Chrome", return_value=driver) as chrome, patch("worker.adapter.FCMTransport", return_value=transport), patch.object(gpsoauth, "exchange_token", return_value={"Token": SECRET}) as exchange:
                authenticate_browser(adapter)
            exchange.assert_called_once_with("synthetic@example.invalid", SECRET, "123456")
            self.assertEqual(cache.get_cached_value("shared_key"), OWNER.hex())
            self.assertEqual(cache.get_cached_value("aas_token"), SECRET)
            driver.quit.assert_called_once()
            self.assertTrue(all("--headless" not in option for option in chrome.call_args.kwargs["options"].arguments))
            # The session-bearing auth profile is kept on purpose; per-attempt
            # leftovers are the only thing removed.
            self.assertEqual([entry.name for entry in Path("worker/browser-test-artifacts").iterdir()],
                             ["auth-profile"])
        finally:
            adapter.close()
            shutil.rmtree("worker/browser-test-artifacts", ignore_errors=True)

    def test_browser_is_never_implicitly_launched(self):
        from selenium import webdriver
        request = {"command": "authenticate", "credential_bundle": {},
                   "browser_helper": {"enabled": False}}
        adapter = GoogleAdapter(request, lambda *args, **kwargs: None, time.monotonic() + 10)
        with patch.object(webdriver, "Chrome") as browser, self.assertRaises(WorkerError):
            authenticate_browser(adapter)
        browser.assert_not_called()

    def test_cleanup_does_not_terminate_reused_pid(self):
        import psutil
        driver = Mock()
        process = Mock()
        process.create_time.return_value = 999
        with patch.object(psutil, "Process", return_value=process), patch.object(psutil, "wait_procs", return_value=([], [])):
            close_owned_browser(driver, [(1234, 123)])
        process.terminate.assert_not_called()
        process.kill.assert_not_called()
        driver.quit.assert_called_once()

    def test_cleanup_terminates_only_owned_matching_process(self):
        import psutil
        driver = Mock()
        process = Mock(pid=1234)
        process.create_time.return_value = 123
        process.children.return_value = []
        with patch.object(psutil, "Process", return_value=process), patch.object(psutil, "wait_procs", side_effect=[([], [process]), ([process], [])]):
            close_owned_browser(driver, [(1234, 123)])
        process.terminate.assert_called_once()
        process.kill.assert_called_once()

    def test_mm_shim_script_guards_origin_and_top_window(self):
        from worker.browser import _MM_SHIM_SCRIPT
        self.assertIn("window === window.top", _MM_SHIM_SCRIPT)
        self.assertIn('location.origin === "https://accounts.google.com"', _MM_SHIM_SCRIPT)
        self.assertIn('location.origin === "https://myaccount.google.com"', _MM_SHIM_SCRIPT)

    def test_myaccount_prefix_requires_trailing_slash_and_non_matching_alert_dismissed(self):
        from selenium import webdriver
        from selenium.common.exceptions import NoAlertPresentException
        _, _, cache = load_upstream()
        request = {"command": "authenticate", "credential_bundle": {"username": "synthetic@example.invalid"},
                   "browser_helper": {"enabled": True, "chromedriver_path": sys.executable,
                                      "artifact_directory": "worker/browser-test-artifacts"}}
        adapter = GoogleAdapter(request, lambda *args, **kwargs: None, time.monotonic() + 10)
        driver = Mock()
        driver.service.process = None
        driver.capabilities = {}
        driver.get_cookie.return_value = {"value": SECRET}
        urls = iter([
            "https://accounts.google.com/EmbeddedSetup",  # _rejection_failure in cookie loop
            "https://myaccount.google.com.evil.example/security",  # myaccount prefix check (must not match)
            "https://myaccount.google.com.evil.example/security",  # _rejection_failure
            "https://myaccount.google.com/security",  # myaccount prefix check (matches)
            "https://evil.example/phish",  # _rejection_failure in alert loop
            "https://evil.example/phish",  # origin check in alert loop -> dismisses evil_alert
            "https://accounts.google.com/encryption/unlock/android",  # _rejection_failure in alert loop
            "https://accounts.google.com/encryption/unlock/android",  # origin check -> accepts good_alert
        ])
        def next_url():
            try:
                return next(urls)
            except StopIteration:
                return "https://accounts.google.com/encryption/unlock/android"
        type(driver).current_url = property(lambda self: next_url())
        evil_alert = Mock(text=json.dumps({"method": "setVaultSharedKeys", "vaultKeys": "{}"}))
        keys = json.dumps({"finder_hw": [{"epoch": 1, "key": {str(i): byte for i, byte in enumerate(OWNER)}}]})
        good_alert = Mock(text=json.dumps({"method": "setVaultSharedKeys", "vaultKeys": keys}))
        alerts = iter([evil_alert, good_alert])
        type(driver.switch_to).alert = property(lambda self: next(alerts))
        transport = Mock()
        transport.register.side_effect = lambda: cache.set_cached_value("fcm_credentials", bundle()["fcm_credentials"])
        try:
            with patch.object(webdriver, "Chrome", return_value=driver), \
                 patch("worker.adapter.FCMTransport", return_value=transport), \
                 patch("gpsoauth.exchange_token", return_value={"Token": SECRET}):
                authenticate_browser(adapter)
            evil_alert.dismiss.assert_called_once()
            evil_alert.accept.assert_not_called()
            good_alert.accept.assert_called_once()
            self.assertEqual(cache.get_cached_value("shared_key"), OWNER.hex())
        finally:
            adapter.close()
            shutil.rmtree("worker/browser-test-artifacts", ignore_errors=True)

    def test_malformed_alert_returns_decryption_error(self):
        from selenium import webdriver
        _, _, cache = load_upstream()
        for alert_text in (
            "not-json",
            json.dumps(["not-a-dict"]),
            json.dumps({"method": "setVaultSharedKeys"}),
            json.dumps({"method": "setVaultSharedKeys", "vaultKeys": "{bad"}),
        ):
            with self.subTest(alert_text=alert_text):
                request = {"command": "authenticate", "credential_bundle": {"username": "synthetic@example.invalid"},
                           "browser_helper": {"enabled": True, "chromedriver_path": sys.executable,
                                              "artifact_directory": "worker/browser-test-artifacts"}}
                adapter = GoogleAdapter(request, lambda *args, **kwargs: None, time.monotonic() + 10)
                driver = Mock()
                driver.service.process = None
                driver.capabilities = {}
                driver.get_cookie.return_value = {"value": SECRET}
                driver.current_url = "https://myaccount.google.com/security"
                driver.switch_to.alert.text = alert_text
                transport = Mock()
                transport.register.side_effect = lambda: cache.set_cached_value("fcm_credentials", bundle()["fcm_credentials"])
                try:
                    with patch.object(webdriver, "Chrome", return_value=driver), \
                         patch("worker.adapter.FCMTransport", return_value=transport), \
                         patch("gpsoauth.exchange_token", return_value={"Token": SECRET}):
                        with self.assertRaises(WorkerError) as caught:
                            authenticate_browser(adapter)
                    self.assertEqual(caught.exception.code, "decryption-error")
                finally:
                    adapter.close()
                    shutil.rmtree("worker/browser-test-artifacts", ignore_errors=True)

    def test_origin_and_cookie_helpers(self):
        from worker.browser import _extract_oauth_cookie_value, _is_google_account_origin
        self.assertTrue(_is_google_account_origin("https://accounts.google.com"))
        self.assertTrue(_is_google_account_origin("https://accounts.google.com/encryption/unlock/android"))
        self.assertTrue(_is_google_account_origin("https://myaccount.google.com", myaccount_only=True))
        self.assertTrue(_is_google_account_origin("https://myaccount.google.com/security", myaccount_only=True))
        self.assertFalse(_is_google_account_origin("https://accounts.google.com/EmbeddedSetup", myaccount_only=True))
        for bad_url in (
            "",
            "http://accounts.google.com/",
            "https://myaccount.google.com.evil.example/security",
            "https://accounts.google.com:8443/",
            "https://accounts.google.com@evil.example/",
            "https://accounts.google.com\\@evil.example/",
        ):
            with self.subTest(bad_url=bad_url):
                self.assertFalse(_is_google_account_origin(bad_url))
        self.assertEqual(_extract_oauth_cookie_value({"value": " tok ", "domain": ".google.com"}), "tok")
        self.assertEqual(_extract_oauth_cookie_value({"value": "tok", "domain": "accounts.google.com"}), "tok")
        self.assertIsNone(_extract_oauth_cookie_value({"value": "   ", "domain": ".google.com"}))
        self.assertIsNone(_extract_oauth_cookie_value({"value": "tok", "domain": "evil.example"}))
        self.assertIsNone(_extract_oauth_cookie_value({"value": "tok", "domain": "notgoogle.com"}))
        self.assertIsNone(_extract_oauth_cookie_value(None))

    def test_alert_loop_checks_rejection_failure(self):
        from selenium import webdriver
        _, _, cache = load_upstream()
        request = {"command": "authenticate", "credential_bundle": {"username": "synthetic@example.invalid"},
                   "browser_helper": {"enabled": True, "chromedriver_path": sys.executable,
                                      "artifact_directory": "worker/browser-test-artifacts"}}
        adapter = GoogleAdapter(request, lambda *args, **kwargs: None, time.monotonic() + 10)
        driver = Mock()
        driver.service.process = None
        driver.capabilities = {}
        driver.get_cookie.return_value = {"value": SECRET}
        urls = iter([
            "https://accounts.google.com/EmbeddedSetup",
            "https://myaccount.google.com/security",
            "https://accounts.google.com/v3/signin/rejected",
        ])
        type(driver).current_url = property(lambda self: next(urls))
        transport = Mock()
        transport.register.side_effect = lambda: cache.set_cached_value("fcm_credentials", bundle()["fcm_credentials"])
        try:
            with patch.object(webdriver, "Chrome", return_value=driver), \
                 patch("worker.adapter.FCMTransport", return_value=transport), \
                 patch("gpsoauth.exchange_token", return_value={"Token": SECRET}):
                with self.assertRaises(WorkerError) as caught:
                    authenticate_browser(adapter)
            self.assertEqual(caught.exception.code, "authentication-required")
        finally:
            adapter.close()
            shutil.rmtree("worker/browser-test-artifacts", ignore_errors=True)


if __name__ == "__main__":
    unittest.main()
