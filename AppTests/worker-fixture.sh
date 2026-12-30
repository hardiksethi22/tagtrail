#!/bin/sh
read -r request
id=$(printf '%s' "$request" | /usr/bin/sed -n 's/.*"request_id":"\([^"]*\)".*/\1/p')
case "$1" in
  nonzero)
    printf '{"protocol_version":1,"request_id":"%s","event":"result","payload":{}}\n' "$id"
    exit 7
    ;;
  eof)
    printf '{"protocol_version":1,"request_id":"%s","event":"result","payload":{}}' "$id"
    ;;
  overflow)
    exec /usr/bin/awk 'BEGIN { for(i=0;i<1048577;i++) printf "x"; printf "\n" }'
    ;;
  stall)
    exec /bin/sleep 30
    ;;
  credentials)
    printf '{"protocol_version":1,"request_id":"%s","event":"credential_update","credential_bundle":{"username":"fixture@example.invalid"}}\n' "$id"
    printf '{"protocol_version":1,"request_id":"%s","event":"result","payload":{}}\n' "$id"
    ;;
  progress)
    printf '{"protocol_version":1,"request_id":"%s","event":"ready","payload":{}}\n' "$id"
    printf '{"protocol_version":1,"request_id":"%s","event":"progress","payload":{"stage":"fcm-connecting"}}\n' "$id"
    printf '{"protocol_version":1,"request_id":"%s","event":"progress","payload":{"stage":"push-received"}}\n' "$id"
    printf '{"protocol_version":1,"request_id":"%s","event":"result","payload":{}}\n' "$id"
    ;;
  unlock-or-stall)
    case "$request" in
      *'"command":"unlock_url"'*)
        printf '{"protocol_version":1,"request_id":"%s","event":"ready","payload":{}}\n' "$id"
        printf '{"protocol_version":1,"request_id":"%s","event":"result","payload":{"url":"https://accounts.google.com/fixture"}}\n' "$id"
        ;;
      *)
        exec /bin/sleep 30
        ;;
    esac
    ;;
  sound)
    case "$request" in
      *'"command":"start_sound"'*)
        printf '{"protocol_version":1,"request_id":"%s","event":"ready","payload":{}}\n' "$id"
        printf '{"protocol_version":1,"request_id":"%s","event":"result","payload":{"status":"sent","action":"start_sound","acknowledged":true}}\n' "$id"
        ;;
      *'"command":"stop_sound"'*)
        printf '{"protocol_version":1,"request_id":"%s","event":"ready","payload":{}}\n' "$id"
        printf '{"protocol_version":1,"request_id":"%s","event":"result","payload":{"status":"sent","action":"stop_sound","acknowledged":true}}\n' "$id"
        ;;
      *)
        exec /bin/sleep 30
        ;;
    esac
    ;;
  sound-unacked)
    case "$request" in
      *'"command":"start_sound"'*)
        printf '{"protocol_version":1,"request_id":"%s","event":"ready","payload":{}}\n' "$id"
        printf '{"protocol_version":1,"request_id":"%s","event":"result","payload":{"status":"sent","action":"start_sound","acknowledged":false}}\n' "$id"
        ;;
      *'"command":"stop_sound"'*)
        printf '{"protocol_version":1,"request_id":"%s","event":"ready","payload":{}}\n' "$id"
        printf '{"protocol_version":1,"request_id":"%s","event":"result","payload":{"status":"sent","action":"stop_sound","acknowledged":false}}\n' "$id"
        ;;
      *)
        printf '{"protocol_version":1,"request_id":"%s","event":"error","code":"internal-error"}\n' "$id"
        ;;
    esac
    ;;
  sound-error)
    printf '{"protocol_version":1,"request_id":"%s","event":"ready","payload":{}}\n' "$id"
    printf '{"protocol_version":1,"request_id":"%s","event":"error","code":"unsupported-device"}\n' "$id"
    ;;
  *)
    printf '{"protocol_version":1,"request_id":"%s","event":"ready","payload":{}}\n' "$id"
    printf '{"protocol_version":1,"request_id":"%s","event":"result","payload":{}}\n' "$id"
    ;;
esac
