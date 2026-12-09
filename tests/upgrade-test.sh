#!/usr/bin/env bash
# Updates a site from an older zip to a newer one and checks the database migration:
# installs OLD on a brand-new WordPress, creates a share with a file (where OLD can), updates
# to NEW the way WordPress does (no activation hook), then checks the schema version, the
# tables and columns, that the old share's file still downloads intact, that a new share with
# a file works, and that debug.log has no PHP errors from the plugin.
#
# Usage: tests/upgrade-test.sh OLD.zip NEW.zip [mariadb|mysql]
# On MySQL, 1.0.2 and older never created the files table (a column was named `stored`, a
# reserved word there); the test then expects NEW to create it.
set -euo pipefail
cd "$(dirname "$0")/.."

old_zip=${1:?usage: $0 OLD.zip NEW.zip [mariadb|mysql]}
new_zip=${2:?usage: $0 OLD.zip NEW.zip [mariadb|mysql]}
db=${3:-mariadb}
project=${UPGRADE_PROJECT:-nemvo-share-upgrade}
port=${UPGRADE_PORT:-8079}
url="http://localhost:$port"
work=$(mktemp -d)
trap 'docker compose -p $project -f "$work/compose.yml" down -v >/dev/null 2>&1; rm -rf "$work"' EXIT

fail=0
expect() { # name, condition result ("1" = pass)
	if [ "$2" = 1 ]; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi
}

cp "$old_zip" "$work/old.zip"
cp "$new_zip" "$work/new.zip"
if [ "$db" = mysql ]; then
	db_service='    image: mysql:8.4
    environment: { MYSQL_DATABASE: wp, MYSQL_USER: wp, MYSQL_PASSWORD: wp, MYSQL_ROOT_PASSWORD: root }
    healthcheck: { test: ["CMD", "mysqladmin", "ping", "-h", "127.0.0.1", "-uroot", "-proot"], interval: 3s, retries: 40 }'
else
	db_service='    image: mariadb:11.4
    environment: { MARIADB_DATABASE: wp, MARIADB_USER: wp, MARIADB_PASSWORD: wp, MARIADB_ROOT_PASSWORD: root }
    healthcheck: { test: ["CMD", "healthcheck.sh", "--connect", "--innodb_initialized"], interval: 3s, retries: 30 }'
fi
cat >"$work/compose.yml" <<YAML
services:
  db:
$db_service
  wordpress:
    image: wordpress:php8.3-apache
    depends_on: { db: { condition: service_healthy } }
    ports: ["$port:80"]
    environment: { WORDPRESS_DB_HOST: db, WORDPRESS_DB_USER: wp, WORDPRESS_DB_PASSWORD: wp, WORDPRESS_DB_NAME: wp, WORDPRESS_DEBUG: "1", WORDPRESS_CONFIG_EXTRA: "define( 'WP_DEBUG_LOG', true ); define( 'WP_DEBUG_DISPLAY', false );" }
    volumes: ["$work/old.zip:/tmp/old.zip:ro", "$work/new.zip:/tmp/new.zip:ro"]
YAML

echo "== A clean WordPress on $db with $(basename "$old_zip")"
docker compose -p $project -f "$work/compose.yml" up -d >/dev/null 2>&1
dc() { docker compose -p $project -f "$work/compose.yml" exec -T wordpress "$@"; }
dc bash -c 'curl -fsSL -o /usr/local/bin/wp https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli.phar && chmod +x /usr/local/bin/wp'
wp() { dc runuser -u www-data -- wp --path=/var/www/html "$@"; }
for _ in $(seq 1 60); do wp core is-installed >/dev/null 2>&1 && break; wp db check >/dev/null 2>&1 && break; sleep 1; done
wp core install --url="$url" --title=Upgrade --admin_user=admin --admin_password=admin --admin_email=a@example.com --skip-email >/dev/null
wp rewrite structure '/%postname%/' >/dev/null
wp plugin install /tmp/old.zip --activate >/dev/null

schema() { # tables, stored column, stored_name column, schema version
	wp eval 'global $wpdb; $t = $wpdb->prefix . "nemvo_share_"; $f = $t . "files"; $has = $wpdb->get_var( $wpdb->prepare( "SHOW TABLES LIKE %s", $f ) ) === $f; echo count( $wpdb->get_col( $wpdb->prepare( "SHOW TABLES LIKE %s", $wpdb->esc_like( $t ) . "%" ) ) ), " ", $has ? (int) (bool) $wpdb->get_var( "SHOW COLUMNS FROM {$f} LIKE \"stored\"" ) : 0, " ", $has ? (int) (bool) $wpdb->get_var( "SHOW COLUMNS FROM {$f} LIKE \"stored\\_name\"" ) : 0, " ", get_option( "nemvo_share_db_version" );'
}
before=$(schema)
echo "     before the update: tables, stored, stored_name, version = $before"

dc bash -c 'head -c 600000 /dev/urandom > /tmp/old-file.zip && chmod 644 /tmp/old-file.zip'
want=$(dc sha256sum /tmp/old-file.zip | cut -d' ' -f1)
old_link=""
if [ "$db" = mysql ]; then
	expect "the old version is missing the files table on MySQL ($before)" "$(grep -q '^2 0 0 1$' <<<"$before" && echo 1)"
else
	expect "the old version has the column stored ($before)" "$(grep -q '^3 1 0 1$' <<<"$before" && echo 1)"
	old_link=$(wp nemvo-share create --title="Before the update" --file=/tmp/old-file.zip --expires=1d --porcelain)
	expect "a share with a file made before the update ($old_link)" "$(grep -qE '/share/[A-Za-z0-9]{24}/$' <<<"$old_link" && echo 1)"
fi

echo "== Updating to $(basename "$new_zip")"
wp plugin install /tmp/new.zip --force >/dev/null 2>&1
wp eval 'echo "";' >/dev/null # the next request runs the upgrade (plugins_loaded)
after=$(schema)
expect "after the update: three tables, stored renamed to stored_name, version 2 ($after)" "$([ "$after" = '3 0 1 2' ] && echo 1)"
expect "no database error recorded" "$([ "$(wp eval 'echo get_option( "nemvo_share_db_error", "-" );')" = - ] && echo 1)"
expect "Site Health: tables good" "$([ "$(wp eval 'echo NemvoShare\Health::test_database()["status"];')" = good ] && echo 1)"

download() { # link -> sha256 of the first file
	local page file
	page=$(curl -s "$1")
	file=$(grep -o 'href="[^"]*/download/[0-9]*/"' <<<"$page" | head -1 | sed 's/href="//;s/"$//')
	[ -n "$file" ] && curl -s "$file" | sha256sum | cut -d' ' -f1
}
if [ -n "$old_link" ]; then
	expect "the old share's file still downloads intact" "$([ "$(download "$old_link")" = "$want" ] && echo 1)"
fi
new_link=$(wp nemvo-share create --title="After the update" --file=/tmp/old-file.zip --expires=1d --porcelain)
expect "a new share with a file downloads intact" "$([ "$(download "$new_link")" = "$want" ] && echo 1)"
removed=$(wp eval 'global $wpdb; $id = (int) $wpdb->get_var( "SELECT MAX(id) FROM {$wpdb->prefix}nemvo_share_shares" ); NemvoShare\Shares::purge( $id ); echo (int) $wpdb->get_var( $wpdb->prepare( "SELECT COUNT(*) FROM {$wpdb->prefix}nemvo_share_files WHERE share_id = %d AND stored_name = %s", $id, "" ) );')
expect "deleting a share's contents empties stored_name ($removed)" "$([ "$removed" = 1 ] && echo 1)"
errors=$(dc bash -c 'grep -E "PHP (Fatal|Warning|Notice|Deprecated)" /var/www/html/wp-content/debug.log 2>/dev/null | grep -c nemvo-share || true')
expect "no PHP errors from the plugin in debug.log ($errors)" "$([ "$errors" = 0 ] && echo 1)"

[ $fail = 0 ] && echo "UPGRADE TEST PASSED" || { echo "UPGRADE TEST FAILED"; exit 1; }
