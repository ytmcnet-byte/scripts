#!/usr/bin/env bash
set -euo pipefail

ZIP_URL="https://github.com/ytmcnet-byte/scripts/raw/refs/heads/main/auracloud-panel.zip"
PANEL_DIR="/var/www/panel"
DB_NAME="${DB_NAME:-auracloud}"
DB_USER="${DB_USER:-aurauser}"
DB_PASS="${DB_PASS:-AuraPass123!}"
DOMAIN_URL="${DOMAIN_URL:-https://panel.shivambroog.bond}"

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

echo "[1/7] Installing base packages, PHP 8.4, Nginx, Redis, MariaDB & Node.js 22..."
export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y --no-install-recommends \
    ca-certificates curl gnupg unzip git nginx redis-server \
    mariadb-server software-properties-common python3

add-apt-repository -y ppa:ondrej/php
apt-get update -y
apt-get install -y --no-install-recommends \
    php8.4-fpm php8.4-cli php8.4-common php8.4-mysql php8.4-redis \
    php8.4-mbstring php8.4-xml php8.4-curl php8.4-zip php8.4-bcmath \
    php8.4-gd php8.4-intl

curl -fsSL https://deb.nodesource.com/setup_22.x | bash -
apt-get install -y --no-install-recommends nodejs

# Ensure Classic Yarn v1 works cleanly without Yarn Berry conflict
rm -f /usr/bin/yarn
npm install -g yarn

if ! command -v composer >/dev/null 2>&1; then
    curl -sS https://getcomposer.org/installer | php -- --install-dir=/usr/local/bin --filename=composer
fi

echo "[2/7] Downloading and extracting auracloud-panel.zip into ${PANEL_DIR}..."
rm -rf /tmp/auracloud_src "${PANEL_DIR}"
mkdir -p /tmp/auracloud_src "${PANEL_DIR}"
curl -fSL "${ZIP_URL}" -o /tmp/auracloud-panel.zip
unzip -q /tmp/auracloud-panel.zip -d /tmp/auracloud_src

# Handle zip with or without a single top-level directory
TOP_ITEMS=("$(ls -A /tmp/auracloud_src)")
if [ "${#TOP_ITEMS[@]}" -eq 1 ] && [ -d "/tmp/auracloud_src/${TOP_ITEMS[0]}" ]; then
    cp -a "/tmp/auracloud_src/${TOP_ITEMS[0]}/." "${PANEL_DIR}/"
else
    cp -a /tmp/auracloud_src/. "${PANEL_DIR}/"
fi
rm -rf /tmp/auracloud_src /tmp/auracloud-panel.zip

echo "[3/7] Fixing reseller_servers foreign key type mismatch against users.id..."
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

echo "[4/7] Starting MariaDB & Redis and creating database/user..."
start_svc mariadb
if ! mysqladmin ping --silent >/dev/null 2>&1; then
    mysqld_safe --user=mysql >/var/log/mysqld-nonkvm.log 2>&1 &
    sleep 3
fi

start_svc redis-server
if ! redis-cli ping >/dev/null 2>&1; then
    redis-server --daemonize yes >/dev/null 2>&1 || true
fi

mysql -e "CREATE DATABASE IF NOT EXISTS \`${DB_NAME}\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER IF NOT EXISTS '${DB_USER}'@'127.0.0.1' IDENTIFIED BY '${DB_PASS}';
CREATE USER IF NOT EXISTS '${DB_USER}'@'localhost' IDENTIFIED BY '${DB_PASS}';
GRANT ALL PRIVILEGES ON \`${DB_NAME}\`.* TO '${DB_USER}'@'127.0.0.1';
GRANT ALL PRIVILEGES ON \`${DB_NAME}\`.* TO '${DB_USER}'@'localhost';
FLUSH PRIVILEGES;"

echo "[5/7] Installing Composer dependencies & configuring .env..."
cd "${PANEL_DIR}"
if [ ! -f "${PANEL_DIR}/.env" ] && [ -f "${PANEL_DIR}/.env.example" ]; then
    cp "${PANEL_DIR}/.env.example" "${PANEL_DIR}/.env"
fi

if [ -f "${PANEL_DIR}/composer.json" ]; then
    COMPOSER_ALLOW_SUPERUSER=1 composer install --no-dev --no-interaction --prefer-dist --optimize-autoloader
fi

if [ -f "${PANEL_DIR}/artisan" ]; then
    php artisan key:generate --force || true
fi

echo "[6/7] Configuring Nginx for PHP 8.4-FPM..."
cat <<EOF > /etc/nginx/sites-available/auracloud
server {
    listen 80 default_server;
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

echo "[7/7] Setting permissions & starting PHP 8.4-FPM + Nginx..."
chown -R www-data:www-data "${PANEL_DIR}"
chmod -R 775 "${PANEL_DIR}/storage" "${PANEL_DIR}/bootstrap/cache"

mkdir -p /run/php
start_svc php8.4-fpm
nginx -t
restart_svc php8.4-fpm
restart_svc nginx

echo "============================================================"
echo "Installation completed in ${PANEL_DIR}"
echo "DB Name : ${DB_NAME}"
echo "DB User : ${DB_USER}"
echo "DB Pass : ${DB_PASS}"
echo "App URL : ${DOMAIN_URL}"
echo "============================================================"
