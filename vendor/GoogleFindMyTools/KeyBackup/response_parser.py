#
#  GoogleFindMyTools - A set of tools to interact with the Google Find My API
#  Copyright © 2024 Leon Böttger. All rights reserved.
#

import json

from example_data_provider import get_example_data

def _transform_to_byte_array(json_object):
    if isinstance(json_object, list):
        values = json_object
    elif isinstance(json_object, dict):
        values = []
        for i in range(len(json_object)):
            key = str(i)
            if key not in json_object:
                raise ValueError(f"Missing key byte index {i}.")
            values.append(json_object[key])
    else:
        raise ValueError("Unsupported key data format.")

    if not values:
        raise ValueError("Key data is empty.")

    byte_array = bytearray()
    for value in values:
        if isinstance(value, bool) or not isinstance(value, int) or not 0 <= value <= 255:
            raise ValueError(f"Invalid key byte value: {value!r}")
        byte_array.append(value)
    return byte_array


def get_fmdn_shared_key(vault_keys):
    json_object = json.loads(vault_keys)
    if not isinstance(json_object, dict):
        raise Exception("No suitable key found in the vault keys.")

    json_array = json_object.get("finder_hw")
    if not isinstance(json_array, list):
        raise Exception("No suitable key found in the vault keys.")

    candidates = []
    for index, item in enumerate(json_array):
        if not isinstance(item, dict) or "key" not in item:
            continue
        raw_epoch = item.get("epoch")
        has_epoch = isinstance(raw_epoch, int) and not isinstance(raw_epoch, bool)
        epoch_value = raw_epoch if has_epoch else 0
        try:
            processed_key = _transform_to_byte_array(item["key"])
        except (ValueError, TypeError):
            continue
        if len(processed_key) not in (16, 24, 32):
            continue
        candidates.append(((1 if has_epoch else 0, epoch_value, index), processed_key))

    if candidates:
        return max(candidates, key=lambda pair: pair[0])[1]

    raise Exception("No suitable key found in the vault keys.")


if __name__ == '__main__':
    vault_keys = get_example_data("sample_vault_keys")
    print(get_fmdn_shared_key(vault_keys).hex())