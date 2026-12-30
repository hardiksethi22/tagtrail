import asyncio
import base64
import binascii
import logging
import threading

from Auth.firebase_messaging import FcmRegisterConfig, FcmPushClient
from Auth.token_cache import set_cached_value, get_cached_value

_logger = logging.getLogger(__name__)

class FcmReceiver:

    _instance = None
    _listening = False
    _loop = None
    _loop_thread = None

    def __new__(cls, *args, **kwargs):
        if cls._instance is None:
            cls._instance = super(FcmReceiver, cls).__new__(cls, *args, **kwargs)
        return cls._instance

    def __init__(self):
        if hasattr(self, '_initialized') and self._initialized:
            return
        self._initialized = True

        # Define Firebase project configuration
        project_id = "google.com:api-project-289722593072"
        app_id = "1:289722593072:android:3cfcf5bc359f0308"
        api_key = "AIzaSyD_gko3P392v6how2H7UpdeXQ0v2HLettc"
        message_sender_id = "289722593072"

        # APK signing certificate SHA1
        android_cert_sha1 = "38918a453d07199354f8b19af05ec6562ced5788"
        bundle_id = "com.google.android.apps.adm"

        fcm_config = FcmRegisterConfig(
            project_id=project_id,
            app_id=app_id,
            api_key=api_key,
            messaging_sender_id=message_sender_id,
            bundle_id=bundle_id,
            android_package=bundle_id,
            android_cert_sha1=android_cert_sha1
        )

        self.credentials = get_cached_value('fcm_credentials')
        self.location_update_callbacks = []
        self.pc = FcmPushClient(self._on_notification, fcm_config, self.credentials, self._on_credentials_updated)


    def register_for_location_updates(self, callback):

        if not self._listening:
            self._start_listener_in_background()

        self.location_update_callbacks.append(callback)

        return self.credentials['fcm']['registration']['token']


    def stop_listening(self):
        if self._loop and self._loop.is_running():
            asyncio.run_coroutine_threadsafe(self.pc.stop(), self._loop)
        self._listening = False


    def get_android_id(self):

        if self.credentials is None:
            return self._start_listener_in_background()

        return self.credentials['gcm']['android_id']


    # Define a callback function for handling notifications
    def _on_notification(self, obj, notification, data_message):

        # Check if the payload is present
        if (
            isinstance(obj, dict)
            and isinstance(obj.get('data'), dict)
            and 'com.google.android.apps.adm.FCM_PAYLOAD' in obj['data']
        ):
            raw_payload = obj['data']['com.google.android.apps.adm.FCM_PAYLOAD']
            if not isinstance(raw_payload, str):
                _logger.warning("[FCMReceiver] Non-string FCM payload ignored.")
                return
            # Decode the base64 string (tolerate unpadded standard or urlsafe base64)
            base64_string = raw_payload.strip()
            if not base64_string:
                _logger.warning("[FCMReceiver] Empty FCM payload ignored.")
                return
            padded = base64_string + "=" * (-len(base64_string) % 4)
            uses_urlsafe = "-" in padded or "_" in padded
            uses_standard = "+" in padded or "/" in padded
            if uses_urlsafe and uses_standard:
                _logger.warning("[FCMReceiver] Mixed base64 alphabet payload ignored.")
                return
            normalized = padded.replace("-", "+").replace("_", "/") if uses_urlsafe else padded
            try:
                decoded_bytes = base64.b64decode(normalized, validate=True)
            except (binascii.Error, ValueError):
                _logger.warning("[FCMReceiver] Invalid base64 FCM payload ignored.")
                return
            if not decoded_bytes:
                _logger.warning("[FCMReceiver] Empty decoded FCM payload ignored.")
                return

            # Convert to hex string
            hex_string = binascii.hexlify(decoded_bytes).decode('utf-8')

            for callback in self.location_update_callbacks:
                callback(hex_string)
        else:
            _logger.debug("[FCMReceiver] Payload not found in the notification.")


    def _on_credentials_updated(self, creds):
        self.credentials = creds

        # Also store to disk
        set_cached_value('fcm_credentials', self.credentials)
        _logger.debug("[FCMReceiver] Credentials updated.")


    async def _register_for_fcm(self, max_attempts=None):
        fcm_token = None
        attempts = 0
        limit = max_attempts if max_attempts is not None else getattr(self, "_max_register_attempts", None)

        # Register or check in with FCM and get the FCM token
        while fcm_token is None:
            attempts += 1
            try:
                fcm_token = await self.pc.checkin_or_register()
            except Exception:
                await self.pc.stop()
                if limit is not None and attempts >= limit:
                    raise
                print("[FCMReceiver] Failed to register with FCM. Retrying...")
                await asyncio.sleep(5)


    async def _register_for_fcm_and_listen(self):
        await self._register_for_fcm()
        # Start the FCM listener
        await self.pc.start()

    def _run_event_loop_in_thread(self):
        """Run the event loop in a background thread"""
        asyncio.set_event_loop(self._loop)
        self._loop.run_forever()

    def _start_listener_in_background(self):
        """Start FCM listener in a background thread with its own event loop"""
        self._loop = asyncio.new_event_loop()
        self._loop_thread = threading.Thread(target=self._run_event_loop_in_thread, daemon=True)
        self._loop_thread.start()

        # Register for FCM first (blocking)
        temp_loop = asyncio.new_event_loop()
        asyncio.set_event_loop(temp_loop)
        temp_loop.run_until_complete(self._register_for_fcm())
        temp_loop.close()

        # Now start the listener in the background loop
        asyncio.run_coroutine_threadsafe(self.pc.start(), self._loop)
        self._listening = True
        print("[FCMReceiver] Listening for notifications. This can take a few seconds...")

        return self.credentials['gcm']['android_id']


if __name__ == "__main__":
    receiver = FcmReceiver()
    print(receiver.get_android_id())
