#!/usr/bin/env bashio
# shellcheck shell=bash
#
# Entrypoint for the rethink-cloud add-on.
#
# DESIGN: no Supervisor API.
# Everything is read directly from /data/options.json (which the Supervisor
# always writes before starting the add-on) using jq. We do NOT use
# bashio::config or bashio::addon.port, because those call the Supervisor API,
# which repeatedly failed with "403 forbidden / no token" on host_network
# installs. bashio is still used for log formatting only (that needs no API).
#
# PORT INVARIANT -------------------------------------------------------------
# rethink uses each port value BOTH to bind a listener AND to tell the device
# where to connect (cloud/thinq2/provisioning.ts builds
#   apiServer  = https://<hostname>:<https_port>
#   mqttServer = ssl://<hostname>:<mqtts_port>
# from the very same config values it binds with). With host_network: true the
# bound port equals the host port equals the advertised port, so the port you
# set in Options is exactly what the device is told to use.
#
# Why /data: rethink-cloud.ts resolves ca_key_file, ca_cert_file and
# bridge.storage_path RELATIVE TO THE CONFIG FILE'S DIRECTORY, so keeping
# config.json in /data persists the CA and bridge state across rebuilds.

set -e

CONFIG_PATH="/data/config.json"
OPTIONS="/data/options.json"
APP_DIR="/opt/rethink"

# Bridge state lives next to config.json. rethink resolves bridge.storage_path
# relative to the config file's directory, so the literal "state" written into
# config.json below becomes this absolute path.
BRIDGE_STORAGE_REL="state"
BRIDGE_STORAGE_DIR="/data/${BRIDGE_STORAGE_REL}"

# Must stay in sync with `ingress_port` in config.yaml. The Supervisor reads
# that value from config.yaml alone and proxies the HA panel to it, so if the
# user moves the management_port option elsewhere the panel points at a closed
# port. We cannot resolve it dynamically (that needs the Supervisor API), so we
# detect the mismatch and say so.
INGRESS_PORT=44401

# Defensive: if the Supervisor wrote no options file, fall back to an empty
# object so the jq defaults below apply.
if [[ ! -f "${OPTIONS}" ]]; then
    echo '{}' > "${OPTIONS}"
fi

# get <key> <default> — read a scalar option, falling back to <default> when the
# key is absent or null. (Empty strings are preserved.)
get() {
    jq -r --arg k "${1}" --arg d "${2}" '.[$k] // $d' "${OPTIONS}"
}

HOSTNAME="$(get hostname homeassistant)"
MQTT_URL="$(get mqtt_url 'mqtt://localhost:1883')"
MQTT_USER="$(get mqtt_user '')"
MQTT_PASS="$(get mqtt_pass '')"
DISCOVERY_PREFIX="$(get discovery_prefix homeassistant)"
RETHINK_PREFIX="$(get rethink_prefix rethink)"

HTTPS_PORT="$(get https_port 4433)"
MQTTS_PORT="$(get mqtts_port 8884)"
MQTT_PORT="$(get mqtt_port 1884)"
THINQ1_HTTPS_PORT="$(get thinq1_https_port 46030)"
THINQ1_PORT="$(get thinq1_port 47878)"
MANAGEMENT_PORT="$(get management_port 44401)"

# log_level is an array option; read it as raw JSON, defaulting if empty/unset.
LOG_JSON="$(jq -c '(.log_level // []) | if length == 0 then ["status","incoming","HTTPS"] else . end' "${OPTIONS}")"

# --- Bridge mode ------------------------------------------------------------
# Upstream has no "enabled" flag: rethink-cloud.ts gates the whole feature on
#   if (config.bridge) { ... new Bridge(new JSONStorage(config.bridge.storage_path)) }
# so the ONLY way to turn it off is to omit the `bridge` key from config.json.
# There is nothing else to configure — no upstream host/port/credentials. The
# ThinQ login is an OAuth2 flow driven from the management UI and persisted to
# <storage_path>/oauth2.json, and each appliance is then bridged individually
# via the UI (state in <storage_path>/device_<id>.json).
#
# Note the deliberate `has("bridge")` instead of `.bridge // false`: jq's `//`
# treats `false` as empty, so the shorter form cannot tell "off" from "unset".
BRIDGE_OPT="$(jq -r 'if has("bridge") and .bridge != null then (.bridge | tostring) else "unset" end' "${OPTIONS}")"

case "${BRIDGE_OPT}" in
    true)
        BRIDGE_ENABLED=true
        BRIDGE_DESC="enabled (upstream LG ThinQ cloud — log in via the management UI, then enable per device)"
        ;;
    false)
        BRIDGE_ENABLED=false
        BRIDGE_DESC="disabled"
        ;;
    *)
        # Key absent: either a fresh install (default OFF) or an upgrade from
        # <= 0.2.7, which always wrote the bridge stanza. Existing bridge users
        # are identified by a stored ThinQ login and carried over, so upgrading
        # never silently unbridges a working setup.
        if [[ -f "${BRIDGE_STORAGE_DIR}/oauth2.json" ]]; then
            BRIDGE_ENABLED=true
            BRIDGE_DESC="enabled (carried over from a pre-0.2.8 install — set 'bridge' in Options to make it explicit)"
        else
            BRIDGE_ENABLED=false
            BRIDGE_DESC="disabled (default)"
        fi
        ;;
esac

bashio::log.info "Configuring rethink-cloud (reading /data/options.json directly)"
bashio::log.info "  hostname:         ${HOSTNAME}"
bashio::log.info "  mqtt_url:         ${MQTT_URL}"
bashio::log.info "  discovery_prefix: ${DISCOVERY_PREFIX}"
bashio::log.info "  rethink_prefix:   ${RETHINK_PREFIX}"
bashio::log.info "  bridge:           ${BRIDGE_DESC}"
bashio::log.info "  log:              ${LOG_JSON}"
bashio::log.info "Ports (host network — bound AND advertised to device):"
bashio::log.info "  https=${HTTPS_PORT} mqtts=${MQTTS_PORT} mqtt=${MQTT_PORT}"
bashio::log.info "  thinq1_https=${THINQ1_HTTPS_PORT} thinq1=${THINQ1_PORT} mgmt=${MANAGEMENT_PORT}"

if [[ "${MANAGEMENT_PORT}" != "${INGRESS_PORT}" ]]; then
    bashio::log.warning "management_port is ${MANAGEMENT_PORT}, but ingress is pinned to ${INGRESS_PORT}."
    bashio::log.warning "  The Home Assistant panel ('rethink' in the sidebar / OPEN WEB UI) will not"
    bashio::log.warning "  load. Set management_port back to ${INGRESS_PORT}, or reach the UI directly"
    bashio::log.warning "  at http://<your-ha-host>:${MANAGEMENT_PORT}/"
else
    bashio::log.info "Management UI available via the Home Assistant panel (ingress) and"
    bashio::log.info "  directly at http://<your-ha-host>:${MANAGEMENT_PORT}/"
fi

if [[ "${BRIDGE_ENABLED}" == "true" ]]; then
    bashio::log.warning "Bridge mode is on: appliance traffic can be forwarded to LG's real ThinQ cloud."
    bashio::log.warning "  Nothing leaves your network until you log in to ThinQ at the management UI"
    bashio::log.warning "  (port ${MANAGEMENT_PORT}) and enable the bridge for a specific device."
    bashio::log.warning "  Login and per-device state are stored in ${BRIDGE_STORAGE_DIR}."
fi

# --- Render config.json -----------------------------------------------------
# Relative file paths resolve against /data (see note above). Ports are JSON
# numbers via --argjson.
jq -n \
  --arg hostname "${HOSTNAME}" \
  --arg mqtt_url "${MQTT_URL}" \
  --arg mqtt_user "${MQTT_USER}" \
  --arg mqtt_pass "${MQTT_PASS}" \
  --arg discovery_prefix "${DISCOVERY_PREFIX}" \
  --arg rethink_prefix "${RETHINK_PREFIX}" \
  --argjson log "${LOG_JSON}" \
  --argjson https_port "${HTTPS_PORT}" \
  --argjson mqtts_port "${MQTTS_PORT}" \
  --argjson mqtt_port "${MQTT_PORT}" \
  --argjson thinq1_https_port "${THINQ1_HTTPS_PORT}" \
  --argjson thinq1_port "${THINQ1_PORT}" \
  --argjson management_port "${MANAGEMENT_PORT}" \
  --argjson bridge_enabled "${BRIDGE_ENABLED}" \
  --arg bridge_storage "${BRIDGE_STORAGE_REL}" \
  '{
    hostname: $hostname,
    homeassistant: {
      mqtt_url: $mqtt_url,
      discovery_prefix: $discovery_prefix,
      rethink_prefix: $rethink_prefix,
      mqtt_user: $mqtt_user,
      mqtt_pass: $mqtt_pass
    },
    ca_key_file: "ca.key",
    ca_cert_file: "ca.cert",
    https_port: $https_port,
    mqtts_port: $mqtts_port,
    mqtt_port: $mqtt_port,
    thinq1_https_port: $thinq1_https_port,
    thinq1_port: $thinq1_port,
    management_port: $management_port,
    log: $log
  }
  # Presence of the key IS the switch upstream, so when bridge mode is off we
  # emit no `bridge` key at all — not an empty or null stanza, which would make
  # `if (config.bridge)` truthy and read storage_path as undefined.
  + (if $bridge_enabled then { bridge: { storage_path: $bridge_storage } } else {} end)
  ' > "${CONFIG_PATH}"

bashio::log.info "Wrote ${CONFIG_PATH}, starting rethink-cloud..."

# --- Run --------------------------------------------------------------------
# NOTE: the LG appliance bootstraps against common.lgthinq.com:443. With host
# network you may set the HTTPS port (Options -> https_port) to 443 to avoid any
# port redirect — see README. DNS still has to point the device here.
cd "${APP_DIR}"
exec node dist/rethink-cloud.js "${CONFIG_PATH}"
