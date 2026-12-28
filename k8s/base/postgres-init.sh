#!/bin/sh
# Create the role Odoo connects as, when PostgreSQL initialises its data.
#
# Odoo refuses to run as a PostgreSQL superuser (odoo/cli/server.py,
# check_postgres_user), and as the user "postgres". So the superuser is
# PGADMIN, which Odoo never uses, and Odoo gets a role of its own that may
# create databases and nothing more. The image knows PGADMIN as POSTGRES_USER.
#
# Runs once, from /docker-entrypoint-initdb.d of the postgres image. PGUSER and
# PGPASSWORD come from the secret, as they do in the odoo container.
set -eu

psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname postgres \
  -v role="$PGUSER" -v password="$PGPASSWORD" << 'SQL'
CREATE ROLE :"role" LOGIN CREATEDB PASSWORD :'password';
SQL
