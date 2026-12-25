#!/usr/bin/env bash
# What tools/quadlet.py renders of one small stack, and what it refuses: a
# key, a flag or a value it would otherwise drop without a word, leaving a
# stack that says what no unit does.
#
#   tests/quadlet.sh         needs python3 with PyYAML, and nothing else
set -uo pipefail
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

work="$(mktemp -d)"
trap 'rm -rf "${work:?}"' EXIT
mkdir -p "${work}/host"
image=box.example.test/one

# render TEXT: the unit of a service holding TEXT past its image.
render() {
  printf 'name: box\nservices:\n  one:\n    image: %s\n    network_mode: none\n%b' "${image}" "$1" >"${work}/host/compose.yaml"
  rm -rf "${work:?}/out"
  (cd "${work}/host" && python3 -I -B -c '
import sys
sys.path.insert(0, sys.argv[1])
import quadlet
try:
    quadlet.render_units(".", sys.argv[2])
except quadlet.ModelError as e:
    sys.exit("refused: %s" % e)
print(open(sys.argv[2] + "/box-one.container").read())
' "${ROOT}/tools" "${work}/out" 2>&1)
}
gives() { out="$(render "$1")" && has "${out}" "$2"; }
refuses() { ! out="$(render "$1")" && has "${out}" "refused: " && has "${out}" "$2"; }

section "What it renders"
check='    healthcheck:\n      test: [CMD, "true"]\n      interval: 120s\n'
expect "a health check and its interval" gives "${check}" "HealthInterval=2m0s"
expect "a check turned off is off in the unit" gives '    healthcheck: {disable: true}\n' "HealthCmd=none"
expect "a port with its address" gives '    ports: ["192.0.2.1:80:8080"]\n' "PublishPort=192.0.2.1:80:8080/tcp"
expect "a read-only mount" gives '    volumes: ["/a:/b:ro"]\n' "Volume=/a:/b:ro"
expect "a line break in a word stays in it" gives '    command: ["sh", "-c", "a\\nb"]\n' 'a\nb'

section "What it refuses"
expect "a service's key it does not know" refuses '    shm_sizes: 1g\n' shm_sizes
expect "a health check's" refuses "${check}      intervall: 1s\n" intervall
expect "a network's" refuses '    networks: {n: {priority: 1}}\nnetworks: {n: {external: true}}\n' priority
expect "a dependency's condition" refuses '    depends_on: {two: {condition: service_ready}}\n' service_ready
expect "a mount's flag" refuses '    volumes: ["/a:/b:roo"]\n' roo
expect "a long mount's key" refuses '    volumes: [{type: bind, source: /a, target: /b, readonly: true}]\n' readonly
expect "a port that is none" refuses '    ports: ["80:http"]\n' http
expect "a long port's key" refuses '    ports: [{target: 80, hostip: 192.0.2.1}]\n' hostip
expect "a restart it does not know" refuses '    restart: sometimes\n' sometimes
expect "a key given twice" refuses '    restart: always\n    restart: "no"\n' twice
expect "two services of one name" refuses '    container_name: box-one\n  two:\n    image: box.example.test/two\n    network_mode: none\n    container_name: box-one\n' "another service"
finish
