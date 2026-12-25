#!/usr/bin/env bash
# Wallos's one account, the couple's, made by setup.sh's stack step rather
# than by whoever reaches Wallos first. Wallos registers its first account
# through registration.php, which is open while it holds none, and this
# registers it there, from inside its own container, in CURRENCY. Then it
# keys that account to the claim the gateway's client gives both partners,
# wallos_account: household, so the first sign-in through Authentik finds
# it at once, with no address to match (docs/decisions.md, "One Wallos
# account for the couple, by a constant claim"). Its password is random and
# kept nowhere: Wallos refuses a posted password while
# OIDC_DISABLE_PASSWORD_LOGIN is on. Like an account Wallos makes at a
# sign-in, it is marked as having its password managed by the identity
# provider, so its profile page says so rather than offering a change that
# needs the password nobody holds (local_password_set,
# includes/local_password.php at 6.2.0). An account that exists is left as
# it is, but for the claim, so it is safe to run again.
#
#   sudo ./scripts/wallos.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

require_root
load_env "${ROOT}/.env"
: "${CURRENCY:?CURRENCY must be set in .env}" "${DOMAIN:?DOMAIN must be set in .env}"

[[ "$(pm container inspect -f '{{.State.Running}}' personal-wallos 2>/dev/null)" == true ]] ||
  { echo "personal-wallos is not running, so its account was not made: make up, then this again." >&2; exit 1; }

# As www-data, which php-fpm runs as, so a journal SQLite leaves beside the
# database is one Wallos can write. The registration goes to its own nginx on
# the container's loopback, as a browser's would, so its code makes every
# row an account needs. The password stays inside this PHP process.
# shellcheck disable=SC2016  # PHP's variables, not the shell's
answer="$(pm exec -i -u www-data -e "WALLOS_CURRENCY=${CURRENCY}" \
  -e "WALLOS_DOMAIN=${DOMAIN}" personal-wallos php <<'PHP'
<?php
$code = getenv('WALLOS_CURRENCY');
$db = new SQLite3('/var/www/html/db/wallos.db');
$db->busyTimeout(10000);
if ((int) $db->querySingle('SELECT COUNT(*) FROM user') === 0) {
    $known = $db->prepare('SELECT COUNT(*) FROM currencies WHERE code = :code');
    $known->bindValue(':code', $code, SQLITE3_TEXT);
    if ((int) $known->execute()->fetchArray()[0] === 0) {
        echo "unknown\n";
        exit(0);
    }
    $password = bin2hex(random_bytes(24));
    $context = stream_context_create(['http' => [
        'method' => 'POST',
        'header' => "Content-Type: application/x-www-form-urlencoded\r\n",
        'content' => http_build_query([
            'username' => 'household', 'firstname' => 'Household', 'lastname' => '',
            'email' => 'household@' . getenv('WALLOS_DOMAIN'),
            'password' => $password, 'confirm_password' => $password,
            'main_currency' => $code, 'language' => 'en',
        ]),
        'follow_location' => 0, 'ignore_errors' => true, 'timeout' => 30,
    ]]);
    @file_get_contents('http://127.0.0.1/registration.php', false, $context);
    $headers = $http_response_header ?? [];
    if ($headers === []) {
        echo "unanswered\n";
        exit(0);
    }
    $location = '';
    foreach ($headers as $h) {
        if (stripos($h, 'Location:') === 0) {
            $location = trim(substr($h, 9));
        }
    }
    if (strpos($location, 'registered=true') === false) {
        echo 'refused: ', trim($headers[0] . ' ' . $location), "\n";
        exit(0);
    }
    $db->exec("UPDATE user SET local_password_set = 0 WHERE username = 'household'");
    echo "registered\n";
}
$db->exec("UPDATE user SET oidc_sub = 'household' WHERE id = (SELECT MIN(id) FROM user)
           AND COALESCE(oidc_sub, '') = '' AND NOT EXISTS (SELECT 1 FROM user WHERE oidc_sub = 'household')");
echo $db->changes() ? "keyed\n" : '';
function names(SQLite3 $db, string $where): string
{
    $names = [];
    $rows = $db->query("SELECT username FROM user WHERE {$where} ORDER BY id");
    while ($row = $rows->fetchArray(SQLITE3_NUM)) {
        $names[] = preg_replace('/[[:cntrl:]]/', '?', (string) $row[0]);
    }
    return implode(', ', $names);
}
echo 'held: ', $db->querySingle("SELECT COUNT(*) FROM user WHERE oidc_sub = 'household'"), "\n";
echo 'holders: ', names($db, "oidc_sub = 'household'"), "\n";
echo 'others: ', names($db, "COALESCE(oidc_sub, '') <> 'household'"), "\n";
echo 'first: ', names($db, 'id = (SELECT MIN(id) FROM user)'), "\n";
PHP
)" || { echo "Wallos could not be asked: its PHP did not run in personal-wallos." >&2; exit 1; }

said() { grep -qx -- "$1" <<<"${answer}"; }
named() { sed -n "s/^$1: //p" <<<"${answer}" | head -n1; }

if said unknown; then
  echo "Wallos lists no currency ${CURRENCY}, so its account was not made: set CURRENCY in .env to one it" >&2
  echo "lists, such as AUD, EUR or USD, then make reload." >&2
  exit 1
fi
if said unanswered; then
  echo "Wallos's nginx did not answer inside personal-wallos, so its account was not made. Its log says" >&2
  echo "why: ../tools/stack.sh . logs wallos. Then make up, and this again." >&2
  exit 1
fi
if [[ -n "$(named refused)" ]]; then
  echo "Wallos refused the registration: $(named refused). Its log says why: ../tools/stack.sh . logs wallos" >&2
  exit 1
fi
said registered && echo "Wallos: made the couple's account, household, in ${CURRENCY}."
said keyed && echo "Wallos: keyed its account to the claim wallos_account: household."
held="$(named held)" holders="$(named holders)" others="$(named others)"
case "${held}" in
  1) ;;
  0)
    echo "No Wallos account is keyed to the claim wallos_account: household, so neither partner's sign-in" >&2
    echo "reaches one. Its first account, $(named first), holds another key, which this leaves alone:" >&2
    echo "docs/05-operations.md says how to clear it." >&2
    exit 1 ;;
  '' | *[!0-9]*)
    echo "Wallos answered '${answer}'." >&2
    exit 1 ;;
  *)
    echo "Wallos's accounts ${holders} are each keyed to the claim wallos_account: household, so a sign-in" >&2
    echo "reaches whichever Wallos finds first: docs/05-operations.md says how to key one alone." >&2
    exit 1 ;;
esac
if [[ -n "${others}" ]]; then
  echo "Wallos: no sign-in reaches its accounts beside the couple's (${others}): delete any neither"
  echo "of you uses in its admin page."
fi
echo "Wallos: its account ${holders} is the couple's, and both partners sign in to it through Authentik."
