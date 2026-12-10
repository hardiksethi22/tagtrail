#
#  GoogleFindMyTools - A set of tools to interact with the Google Find My API
#  Copyright © 2024 Leon Böttger. All rights reserved.
#

import json
import os
import threading

SECRETS_FILE = 'secrets.json'

# TagTrail: opt-in process-local storage; original CLI disk behavior is preserved.
_memory_store = None
_update_callback = None
_memory_lock = threading.RLock()


def configure_memory_store(values, update_callback):
    global _memory_store, _update_callback
    import copy
    with _memory_lock:
        _memory_store = copy.deepcopy(values)
        _update_callback = update_callback


def memory_snapshot():
    import copy
    with _memory_lock:
        return copy.deepcopy(_memory_store)


def get_cached_value_or_set(name: str, generator: callable):

    existing_value = get_cached_value(name)

    if existing_value is not None:
        return existing_value

    value = generator()
    set_cached_value(name, value)
    return value


def get_cached_value(name: str):
    if _memory_store is not None:
        import copy
        with _memory_lock:
            return copy.deepcopy(_memory_store.get(name))
    secrets_file = _get_secrets_file()

    if os.path.exists(secrets_file):
        with open(secrets_file, 'r') as file:
            try:
                data = json.load(file)
                value = data.get(name)
                if value:
                    return value
            except json.JSONDecodeError:
                return None
    return None


def set_cached_value(name: str, value: str):
    if _memory_store is not None:
        import copy
        with _memory_lock:
            _memory_store[name] = copy.deepcopy(value)
            if _update_callback is not None:
                _update_callback(memory_snapshot())
        return
    secrets_file = _get_secrets_file()

    if os.path.exists(secrets_file):
        with open(secrets_file, 'r') as file:
            try:
                data = json.load(file)
            except json.JSONDecodeError:
                raise Exception("Could not read secrets file. Aborting.")
    else:
        data = {}
    data[name] = value
    with open(secrets_file, 'w') as file:
        json.dump(data, file)


def _get_secrets_file():
    script_dir = os.path.dirname(os.path.abspath(__file__))
    return os.path.join(script_dir, SECRETS_FILE)