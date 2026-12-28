#!/bin/bash
# Database creation and module installation for Odoo

LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=odoo/lib/common.sh
source "${LIB_DIR}/common.sh"

wait_for_db() {
  log "Waiting for database to be ready..."
  # Postgres can start later than Odoo in the cluster, e.g. while its image is pulled
  local timeout=300
  until pg_isready -q -d postgres; do
    timeout=$((timeout - 2))
    if [ "$timeout" -le 0 ]; then
      log "ERROR: database at ${PGHOST}:${PGPORT} is not reachable"
      return 1
    fi
    sleep 2
  done
  log "Database is ready!"
}

# Odoo master refuses to run as a PostgreSQL superuser. The role is one in
# data that an earlier noodle initialised, where it was the only role.
check_role() {
  local superuser
  superuser=$(psql -d postgres -tAc "SELECT rolsuper FROM pg_roles WHERE rolname = current_user")
  if [ "$superuser" = "t" ]; then
    log "WARNING: the database role '${PGUSER}' is a PostgreSQL superuser, the data is from an older noodle"
    log "WARNING: Odoo master refuses to start with it, run 'make reset' to delete the data, then 'make up' again"
  fi
}

# Prints absent, partial or ready
db_state() {
  local exists
  exists=$(psql -d postgres -tAc "SELECT 1 FROM pg_database WHERE datname = '${PGDATABASE}'")
  if [ "$exists" != "1" ]; then
    echo absent
    return
  fi

  local base_state
  base_state=$(psql -tAc "SELECT state FROM ir_module_module WHERE name = 'base'" 2>/dev/null || true)
  if [ "$base_state" = "installed" ]; then
    echo ready
  else
    echo partial
  fi
}

demo_args() {
  if [ "$ODOO_DEMO_DATA" = "true" ]; then
    echo --with-demo
  fi
}

create_database() {
  if [ "$(db_state)" = "partial" ]; then
    log "Found a partially initialized database (interrupted first run?), recreating it..."
    dropdb --if-exists "$PGDATABASE"
    rm -rf "/var/lib/odoo/filestore/${PGDATABASE}"
  fi

  log "Creating database '${PGDATABASE}' with modules: ${ODOO_MODULES}"
  log "Demo data: ${ODOO_DEMO_DATA}. This takes a few minutes on the first run..."
  # shellcheck disable=SC2046
  odoo -d "$PGDATABASE" -i "$ODOO_MODULES" $(demo_args) --stop-after-init --no-http
  log "Database created!"
}

# Series of the installed Odoo, e.g. 19.0, 20.0 or saas~20.1
odoo_series() {
  python3 -c 'from odoo.release import serie; print(serie)'
}

# A database from another series cannot be loaded, only upgraded by Odoo's
# upgrade service. Fail with a clear message instead of deep in module loading.
check_series() {
  local installed series
  installed=$(psql -tAc "SELECT latest_version FROM ir_module_module WHERE name = 'base'")
  series=$(odoo_series)
  if [[ "$installed" != "${series}."* ]]; then
    log "ERROR: the database was created with Odoo ${installed%.*.*}, this image runs Odoo ${series}"
    log "ERROR: run 'make reset' to delete the database, then 'make up' again"
    return 1
  fi
}

install_missing_modules() {
  # New modules on disk are not in ir_module_module yet, so compare against
  # the installed ones instead of looking for uninstalled ones
  local installed module missing=()
  installed=$(psql -tAc "SELECT name FROM ir_module_module WHERE state = 'installed'")
  IFS=',' read -ra requested <<< "$ODOO_MODULES"
  for module in "${requested[@]}"; do
    if ! grep -qxF "$module" <<< "$installed"; then
      missing+=("$module")
    fi
  done

  if [ ${#missing[@]} -eq 0 ]; then
    log "All modules already installed, skipping..."
    return
  fi

  local modules
  modules=$(IFS=,; echo "${missing[*]}")
  log "Installing missing modules: ${modules}"
  odoo -d "$PGDATABASE" -i "$modules" --stop-after-init --no-http
}

# Installed modules from the Dynamist addons directory
installed_addons() {
  local installed manifest module
  installed=$(psql -tAc "SELECT name FROM ir_module_module WHERE state = 'installed'")
  for manifest in "$ADDONS_DIR"/*/__manifest__.py; do
    [ -e "$manifest" ] || continue
    module=$(basename "$(dirname "$manifest")")
    if grep -qxF "$module" <<< "$installed"; then
      echo "$module"
    fi
  done
}

# Checksum of the files of the given modules in the addons directory
addons_hash() {
  if [ $# -eq 0 ]; then
    echo none
    return
  fi
  (cd "$ADDONS_DIR" && find "$@" -type f ! -path '*/__pycache__/*' -print0 | sort -z | xargs -0 -r sha256sum) |
    sha256sum | cut -d' ' -f1
}

record_addons_hash() {
  local modules
  mapfile -t modules < <(installed_addons)
  addons_hash "${modules[@]}" > "$ADDONS_HASH_FILE"
}

# Odoo only loads the data and views of an installed module again on an
# upgrade, so upgrade the Dynamist modules whose files changed since the last start
upgrade_changed_addons() {
  local modules
  mapfile -t modules < <(installed_addons)
  if [ ${#modules[@]} -eq 0 ]; then
    return
  fi
  if [ "$(addons_hash "${modules[@]}")" = "$(cat "$ADDONS_HASH_FILE" 2>/dev/null)" ]; then
    log "Dynamist modules unchanged, skipping upgrade..."
    return
  fi

  local list
  list=$(IFS=,; echo "${modules[*]}")
  log "Upgrading Dynamist modules: ${list}"
  odoo -d "$PGDATABASE" -u "$list" --stop-after-init --no-http
}

# Installing a theme_* module does not select it, a website only loads the
# theme it has chosen. Choose the last theme in ODOO_MODULES for the default
# website, as the theme picker of the website editor does.
apply_theme() {
  local theme current
  theme=$(tr ',' '\n' <<< "$ODOO_MODULES" | grep '^theme_' | tail -1 || true)
  if [ -z "$theme" ]; then
    return
  fi
  current=$(psql -tAc "SELECT m.name FROM website w LEFT JOIN ir_module_module m ON m.id = w.theme_id
    ORDER BY w.sequence, w.id LIMIT 1")
  if [ "$current" = "$theme" ]; then
    log "Theme ${theme} already chosen, skipping..."
    return
  fi

  log "Choosing theme ${theme} for the default website"
  NOODLE_THEME="$theme" odoo shell -d "$PGDATABASE" --no-http << 'PYTHON'
import os

website = env["website"].search([], order="sequence, id", limit=1)
theme = env["ir.module.module"].search([("name", "=", os.environ["NOODLE_THEME"])])
theme.ensure_one()
theme.with_context(website_id=website.id, host_id=website.id).button_choose_theme()
env.cr.commit()
PYTHON
}

setup_database() {
  wait_for_db
  check_role
  case "$(db_state)" in
    absent | partial) create_database ;;
    ready)
      # Separate commands, so set -e stops before the hash is recorded
      check_series
      upgrade_changed_addons
      install_missing_modules
      ;;
  esac
  apply_theme
  record_addons_hash
}

# If script is run directly (not sourced), execute setup
if [ "${BASH_SOURCE[0]}" -ef "$0" ]; then
  setup_database
fi
