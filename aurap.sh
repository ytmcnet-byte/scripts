#!/usr/bin/env bash
set -euo pipefail

ZIP_URL="https://github.com/ytmcnet-byte/scripts/raw/refs/heads/main/auracloud-panel.zip"
PANEL_DIR="/var/www/panel"

start_svc() {
    local svc="$1"
    if command -v systemctl >/dev/null 2>&1 && systemctl is-system-running >/dev/null 2>&1; then
        systemctl enable --now "$svc" >/dev/null 2>&1 || systemctl start "$svc" >/dev/null 2>&1 || true
    elif command -v service >/dev/null 2>&1; then
        service "$svc" start >/dev/null 2>&1 || true
    fi
}

restart_svc() {
    local svc="$1"
    if command -v systemctl >/dev/null 2>&1 && systemctl is-system-running >/dev/null 2>&1; then
        systemctl restart "$svc" >/dev/null 2>&1 || systemctl start "$svc" >/dev/null 2>&1 || true
    elif command -v service >/dev/null 2>&1; then
        service "$svc" restart >/dev/null 2>&1 || service "$svc" start >/dev/null 2>&1 || true
    fi
}

echo "============================================================"
echo "      AuraCloud Panel Interactive Fresh Installer"
echo "============================================================"

read -rp "Database Host (e.g. db.example.com or 127.0.0.1): " DB_HOST
read -rp "Database Port [3306]: " DB_PORT
DB_PORT="${DB_PORT:-3306}"
read -rp "Database Name: " DB_NAME
read -rp "Database Username: " DB_USER
read -rsp "Database Password: " DB_PASS
echo ""
read -rp "App URL [https://panel.shivambroog.bond]: " APP_URL
APP_URL="${APP_URL:-https://panel.shivambroog.bond}"

if [ -z "${DB_HOST}" ] || [ -z "${DB_NAME}" ] || [ -z "${DB_USER}" ]; then
    echo "Error: Database Host, Database Name, aur Database Username khali nahi ho sakte."
    exit 1
fi

echo ""
echo "[1/6] Installing packages, PHP 8.4 (with sqlite3), Nginx, Redis & Node.js 22..."
export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y --no-install-recommends \
    ca-certificates curl gnupg unzip git nginx redis-server \
    mariadb-client software-properties-common python3

add-apt-repository -y ppa:ondrej/php
apt-get update -y
apt-get install -y --no-install-recommends \
    php8.4-fpm php8.4-cli php8.4-common php8.4-mysql php8.4-sqlite3 php8.4-redis \
    php8.4-mbstring php8.4-xml php8.4-curl php8.4-zip php8.4-bcmath \
    php8.4-gd php8.4-intl

curl -fsSL https://deb.nodesource.com/setup_22.x | bash -
apt-get install -y --no-install-recommends nodejs

rm -f /usr/bin/yarn
npm install -g yarn

if ! command -v composer >/dev/null 2>&1; then
    curl -sS https://getcomposer.org/installer | php -- --install-dir=/usr/local/bin --filename=composer
fi

echo "[2/6] Extracting auracloud-panel.zip into ${PANEL_DIR}..."
rm -rf /tmp/auracloud_src "${PANEL_DIR}"
mkdir -p /tmp/auracloud_src "${PANEL_DIR}"
curl -fSL "${ZIP_URL}" -o /tmp/auracloud-panel.zip
unzip -q /tmp/auracloud-panel.zip -d /tmp/auracloud_src

TOP_ITEMS=()
while IFS= read -r item; do
    TOP_ITEMS+=("$item")
done < <(ls -A /tmp/auracloud_src)

if [ "${#TOP_ITEMS[@]}" -eq 1 ] && [ -d "/tmp/auracloud_src/${TOP_ITEMS[0]}" ]; then
    cp -a "/tmp/auracloud_src/${TOP_ITEMS[0]}/." "${PANEL_DIR}/"
else
    cp -a /tmp/auracloud_src/. "${PANEL_DIR}/"
fi
rm -rf /tmp/auracloud_src /tmp/auracloud-panel.zip

echo "[3/6] Applying reseller_servers foreign key fix & creating cache/storage folders..."
MIGRATION_FILE="${PANEL_DIR}/database/migrations/2026_12_08_000000_create_reseller_tables.php"
if [ -f "${MIGRATION_FILE}" ]; then
    python3 - "${MIGRATION_FILE}" <<'PYEOF'
import sys
path = sys.argv[1]
with open(path, "r", encoding="utf-8") as f:
    content = f.read()

old = "$table->foreignId('assigned_user_id')->nullable()->constrained('users')->nullOnDelete();"
new = (
    "$table->unsignedInteger('assigned_user_id')->nullable();\n"
    "            $table->foreign('assigned_user_id')->references('id')->on('users')->nullOnDelete();"
)
if old in content:
    with open(path, "w", encoding="utf-8") as f:
        f.write(content.replace(old, new, 1))
PYEOF
fi

mkdir -p "${PANEL_DIR}/bootstrap/cache" \
         "${PANEL_DIR}/storage/framework/views" \
         "${PANEL_DIR}/storage/framework/cache/data" \
         "${PANEL_DIR}/storage/framework/sessions" \
         "${PANEL_DIR}/storage/logs"
chown -R www-data:www-data "${PANEL_DIR}"
chmod -R 775 "${PANEL_DIR}/storage" "${PANEL_DIR}/bootstrap/cache"

echo "[4/6] Installing Composer packages & writing .env..."
cd "${PANEL_DIR}"
if [ ! -f "${PANEL_DIR}/.env" ] && [ -f "${PANEL_DIR}/.env.example" ]; then
    cp "${PANEL_DIR}/.env.example" "${PANEL_DIR}/.env"
elif [ ! -f "${PANEL_DIR}/.env" ]; then
    touch "${PANEL_DIR}/.env"
fi

if [ -f "${PANEL_DIR}/composer.json" ]; then
    COMPOSER_ALLOW_SUPERUSER=1 composer install --no-dev --no-interaction --prefer-dist --optimize-autoloader
fi

grep -q '^APP_KEY=' .env || echo 'APP_KEY=' >> .env
php artisan key:generate --force

python3 - "${PANEL_DIR}/.env" "${APP_URL}" "${DB_HOST}" "${DB_PORT}" "${DB_NAME}" "${DB_USER}" "${DB_PASS}" <<'PYEOF'
import sys

env_path, app_url, db_host, db_port, db_name, db_user, db_pass = sys.argv[1:8]

def q(val: str) -> str:
    escaped = val.replace("\\", "\\\\").replace('"', '\\"')
    return f'"{escaped}"'

updates = {
    "APP_URL": q(app_url),
    "DB_CONNECTION": "mysql",
    "DB_HOST": q(db_host),
    "DB_PORT": q(db_port),
    "DB_DATABASE": q(db_name),
    "DB_USERNAME": q(db_user),
    "DB_PASSWORD": q(db_pass),
    "SESSION_DOMAIN": "null",
    "SESSION_SECURE_COOKIE": "true",
}

with open(env_path, "r", encoding="utf-8") as f:
    lines = f.read().splitlines()

seen = set()
new_lines = []
for line in lines:
    if "=" in line and not line.lstrip().startswith("#"):
        key = line.split("=", 1)[0].strip()
        if key in updates:
            new_lines.append(f"{key}={updates[key]}")
            seen.add(key)
            continue
    new_lines.append(line)

for key, val in updates.items():
    if key not in seen:
        new_lines.append(f"{key}={val}")

with open(env_path, "w", encoding="utf-8") as f:
    f.write("\n".join(new_lines) + "\n")
PYEOF

echo "[5/6] Configuring Nginx on port 8080..."
cat <<EOF > /etc/nginx/sites-available/auracloud
server {
    listen 8080 default_server;
    server_name _;

    root ${PANEL_DIR}/public;
    index index.php index.html;

    client_max_body_size 100M;

    location / {
        try_files \$uri \$uri/ /index.php?\$query_string;
    }

    location ~ \.php\$ {
        include snippets/fastcgi-php.conf;
        fastcgi_pass unix:/run/php/php8.4-fpm.sock;
        fastcgi_param SCRIPT_FILENAME \$document_root\$fastcgi_script_name;
        include fastcgi_params;
    }

    location ~ /\.(?!well-known).* {
        deny all;
    }
}
EOF

rm -f /etc/nginx/sites-enabled/default
ln -sf /etc/nginx/sites-available/auracloud /etc/nginx/sites-enabled/auracloud

echo "[6/6] Starting Redis, PHP 8.4-FPM & Nginx..."
start_svc redis-server
redis-cli ping >/dev/null 2>&1 || redis-server --daemonize yes >/dev/null 2>&1 || true

mkdir -p /run/php
start_svc php8.4-fpm
nginx -t
restart_svc php8.4-fpm
restart_svc nginx
chown -R www-data:www-data "${PANEL_DIR}"
chmod -R 775 "${PANEL_DIR}/storage" "${PANEL_DIR}/bootstrap/cache"

echo "============================================================"
echo "Setup complete! Ab migrations run karein:"
echo "cd ${PANEL_DIR} && php artisan migrate --force && php artisan optimize:clear"
echo "============================================================"
