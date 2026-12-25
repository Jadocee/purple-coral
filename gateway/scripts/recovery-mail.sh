#!/usr/bin/env bash
# Password recovery's mail on the Pi's side, while .env sets EMAIL_SEND_FROM
# (docs/decisions.md, Password recovery by email through Cloudflare).
#
#   ./scripts/recovery-mail.sh members   the address of each account that can
#                                        sign in, one a line, for a pipe into
#                                        ../tools/email-aliases.py, which
#                                        reads its standard input for them
#   ./scripts/recovery-mail.sh relay     the worker logs in to Cloudflare's
#                                        relay with the token's file and offers
#                                        EMAIL_SEND_FROM as the sender, then
#                                        stops before naming a recipient, so
#                                        nothing is sent. A line for make smoke
#   ./scripts/recovery-mail.sh test      Authentik's test message to
#                                        EMAIL_FORWARD_TO, through Cloudflare
#
# members takes people alone: no service account, no account that is
# deactivated and none without an address. It refuses a terminal, so the
# household's addresses go only where they are piped. setup.sh's email step,
# which make email runs, and smoke.sh run it, and make test-mail runs test.
# Exits 1 when a verb could not do its work.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}" || exit 1
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
require_root
load_env "${ROOT}/.env"

usage() { sed -n '2,/^[^#]/p' "${ROOT}/scripts/${0##*/}" | sed '$d' | sed 's/^# \?//'; }

members() {
  if [[ -t 1 ]]; then
    echo "This prints the household's addresses for ../tools/email-aliases.py to read, and this output is a terminal, so nothing was printed. make email reads it." | fmt -w 80 >&2
    return 1
  fi
  # An address a member typed is data: the tool holds each line to one
  # mailbox's address before it sends anything.
  if ! pm exec gw-authentik-postgres psql -X -tAq -v ON_ERROR_STOP=1 -U authentik -d authentik -c \
       "select email from authentik_core_user where is_active and type = 'internal' and email <> '' order by 1" \
       </dev/null 2>/dev/null; then
    echo "Authentik's database did not answer, so no member's address was read: make up starts it." >&2
    return 1
  fi
}

# Python in the worker, which holds the token's file and sends the mail, so
# the check takes the same route, certificate store and file Authentik does.
# smtplib checks no certificate unless it is given a context, and the token goes
# to whatever answers.
relay() {
  if [[ -z "${EMAIL_SEND_FROM:-}" ]]; then
    printf 'note\tEMAIL_SEND_FROM is empty, so Authentik sends no mail to check\n'
    return 0
  fi
  local out
  if ! out="$(pm exec -i gw-authentik-worker python3 -I - "${EMAIL_SEND_FROM}" 2>/dev/null <<'PY'
import smtplib
import ssl
import sys

try:
    with open("/run/secrets/email_token", encoding="utf-8") as f:
        token = f.read().strip()
except OSError as err:
    print("file\t%s" % err.strerror)
    sys.exit(0)
try:
    relay = smtplib.SMTP_SSL("smtp.mx.cloudflare.net", 465, timeout=20, context=ssl.create_default_context())
except ssl.SSLCertVerificationError as err:
    print("certificate\t%s" % err.verify_message)
    sys.exit(0)
except (OSError, smtplib.SMTPException) as err:
    print("unreachable\t%s" % err)
    sys.exit(0)
try:
    relay.login("api_token", token)
    code, text = relay.mail(sys.argv[1])
    print("%d\t%s" % (code, text.decode(errors="replace")))
except smtplib.SMTPAuthenticationError as err:
    print("%d\t%s" % (err.smtp_code, err.smtp_error.decode(errors="replace")))
except (OSError, smtplib.SMTPException) as err:
    print("error\t%s" % err)
finally:
    try:
        relay.quit()
    except (OSError, smtplib.SMTPException):
        pass
PY
)"; then
    printf "bad\tthe worker could not be asked to log in to Cloudflare's relay: make up starts it\n"
    return 0
  fi
  local code="${out%%$'\t'*}" said="${out#*$'\t'}"
  said="$(tr -s '\t\r\n' '   ' <<<"${said}" | cut -c1-200)"
  case "${code}" in
    250) printf "pass\tCloudflare takes the worker's login and EMAIL_SEND_FROM as its sender\n" ;;
    535) printf 'bad\tCloudflare refuses CF_EMAIL_SEND_TOKEN at its relay (%s): make a token as docs/secrets.md says, then make reload\n' "${said% }" ;;
    550) printf 'bad\tCloudflare refuses EMAIL_SEND_FROM as a sender (%s): make email sets up Email Sending for its domain\n' "${said% }" ;;
    file) printf "bad\tthe worker cannot read its token's file (%s): make reload writes it\n" "${said% }" ;;
    certificate) printf "bad\twhat answers the worker as Cloudflare's relay has a certificate that is not the relay's (%s), so the token was not sent and no mail is either: find what answers for smtp.mx.cloudflare.net\n" "${said% }" ;;
    unreachable) printf "note\tCloudflare's relay could not be reached from the worker (%s), so its login is unchecked\n" "${said% }" ;;
    *) printf "bad\tCloudflare's relay answered the worker %s %s\n" "${code}" "${said% }" ;;
  esac
}

test_mail() {
  if [[ -z "${EMAIL_SEND_FROM:-}" || -z "${EMAIL_FORWARD_TO:-}" ]]; then
    echo "EMAIL_SEND_FROM or EMAIL_FORWARD_TO is empty, so Authentik sends no mail: docs/01-install.md says how to set them." >&2
    return 1
  fi
  local out
  if out="$(pm exec gw-authentik-worker ak test_email "${EMAIL_FORWARD_TO}" 2>&1 </dev/null)"; then
    echo "Authentik sent its test message to EMAIL_FORWARD_TO through Cloudflare, from EMAIL_SEND_FROM. If it has not arrived within a few minutes, Email Sending's activity log in Cloudflare's dashboard says why." | fmt -w 80
    return 0
  fi
  # The worker tries a refused message again, so the command often gives up
  # waiting rather than failing, and its last line holds the whole message.
  # The exception's name, and the relay's own answer, say more.
  local name why
  name="$(grep -v '^{' <<<"${out}" | grep -v '^ ' | tail -n 1 | cut -d: -f1 | cut -c1-120)"
  why="$(relay | cut -f2-)"
  echo "Authentik could not send its test message (${name:-no answer}). Its relay, asked again: ${why}." | fmt -w 80 >&2
  return 1
}

case "${1:-}" in
  members) members ;;
  relay) relay ;;
  test) test_mail ;;
  -h|--help) usage ;;
  *) usage >&2; exit 1 ;;
esac
