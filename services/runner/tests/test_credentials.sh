#!/usr/bin/env bash
# =============================================================================
# tests/test_credentials.sh — Contraseña/usuario por contenedor y ENVIRONMENT
# Autor: Jesús Montalvo <jmontalvo_m@outlook.com>
# =============================================================================
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
setup_env

mkenv() { # nombre líneas...
    local name="$1"; shift
    { echo "SERVER_HOST=127.0.0.1"; echo "SERVER_USER=tester"; echo "SERVER_KEY=$T/key"; printf '%s\n' "$@"; } > "$T/servers/$name.env"
    chmod 600 "$T/servers/$name.env"
}

# --- ENVIRONMENT -------------------------------------------------------------
mkenv prod ENVIRONMENT=production DB_PASSWORD=x
run_runner servers
assert_eq "servers: sin ENVIRONMENT es develop" develop "$(jqv '.servers[]|select(.name=="gate").environment')"
assert_eq "servers: ENVIRONMENT=production" production "$(jqv '.servers[]|select(.name=="prod").environment')"
mkenv badenv "ENVIRONMENT='Prod;id'" DB_PASSWORD=x
run_runner servers
assert_eq "servers: ENVIRONMENT inválido degrada a develop" develop "$(jqv '.servers[]|select(.name=="badenv").environment')"
run_runner containers --server badenv
assert_eq "ENVIRONMENT inválido: E_CONFIG" E_CONFIG "$(jqv .error.code)"
rm "$T/servers/badenv.env" "$T/servers/prod.env"

# --- contraseña por contenedor ----------------------------------------------
mkenv multi DB_PASSWORD__fakemysql=pwMYSQL DB_PASSWORD__fakepg=pwPG DB_USER__fakemysql=ro_user
: > "$T/envlog"; : > "$T/ssh.log"
run_runner dump --server multi --container fakemysql --db appdb --job-id m1
assert_eq "multi: dump mysql ok sin DB_PASSWORD global" true "$(jqv .ok)"
assert_contains "multi: mysql usa su contraseña" "MYSQL_PWD=pwMYSQL" "$(cat "$T/envlog")"
assert_not_contains "multi: mysql no usa la de pg" "pwPG" "$(cat "$T/envlog")"
assert_contains "multi: usuario por contenedor" "-u ro_user" "$(grep 'TOOL=mysqldump' "$T/envlog")"
assert_contains "multi: contraseña por stdin, no argv" "STDIN: pwMYSQL" "$(cat "$T/ssh.log")"
assert_not_contains "multi: contraseña fuera de argv" "pwMYSQL" "$(grep '^ARGV' "$T/ssh.log")"
: > "$T/envlog"
run_runner dump --server multi --container fakepg --db pgapp --job-id m2
assert_eq "multi: dump pg ok" true "$(jqv .ok)"
assert_contains "multi: pg usa su contraseña" "PGPASSWORD=pwPG" "$(cat "$T/envlog")"
assert_not_contains "multi: pg no usa la de mysql" "pwMYSQL" "$(cat "$T/envlog")"
assert_contains "multi: pg con usuario por defecto" "-U postgres" "$(grep 'TOOL=pg_dump' "$T/envlog")"
rm -f "$T"/dumps/multi/*

# containers lista ambos aunque cada uno tenga contraseña distinta
run_runner containers --server multi
assert_eq "multi: containers ok" true "$(jqv .ok)"
assert_eq "multi: ambos con conteo" 2 "$(jqv '[.containers[]|select(.db_count != null)]|length')"

# --- sin contraseña para un contenedor ---------------------------------------
mkenv partial DB_PASSWORD__fakemysql=pwMYSQL
run_runner containers --server partial
assert_eq "partial: containers sigue ok" true "$(jqv .ok)"
assert_eq "partial: el que tiene contraseña lista BDs" 2 "$(jqv '.containers[]|select(.name=="fakemysql").db_count')"
assert_eq "partial: el que no, db_count null" null "$(jqv '.containers[]|select(.name=="fakepg").db_count')"
assert_contains "partial: indica la variable a definir" "DB_PASSWORD__fakepg" "$(jqv '.containers[]|select(.name=="fakepg").list_error')"
run_runner dbs --server partial --container fakepg
assert_eq "partial: dbs sin contraseña: E_CONFIG" E_CONFIG "$(jqv .error.code)"
assert_contains "partial: dbs nombra la variable" "DB_PASSWORD__fakepg" "$(jqv .error.message)"
: > "$T/ssh.log"
run_runner dump --server partial --container fakepg --db pgapp
assert_eq "partial: dump sin contraseña: E_CONFIG" E_CONFIG "$(jqv .error.code)"
assert_eq "partial: dump no deja archivos" 0 "$(find "$T/dumps/partial" -type f 2>/dev/null | wc -l)"

# --- respaldo DB_PASSWORD y prioridad ---------------------------------------
mkenv mixed DB_PASSWORD=pwDEFAULT DB_PASSWORD__fakepg=pwPG
: > "$T/envlog"
run_runner dump --server mixed --container fakemysql --db appdb --job-id x1
assert_contains "mixed: sin específica usa DB_PASSWORD" "MYSQL_PWD=pwDEFAULT" "$(cat "$T/envlog")"
: > "$T/envlog"
run_runner dump --server mixed --container fakepg --db pgapp --job-id x2
assert_contains "mixed: la específica gana" "PGPASSWORD=pwPG" "$(cat "$T/envlog")"
assert_not_contains "mixed: no mezcla" "pwDEFAULT" "$(cat "$T/envlog")"

# --- validación de las variables por contenedor ------------------------------
mkenv badpw DB_PASSWORD__fakemysql=
run_runner containers --server badpw
assert_eq "DB_PASSWORD__x vacío: E_CONFIG" E_CONFIG "$(jqv .error.code)"
mkenv baduser DB_PASSWORD=x "DB_USER__fakemysql='ro;ot'"
run_runner containers --server baduser
assert_eq "DB_USER__x inyectado: E_CONFIG" E_CONFIG "$(jqv .error.code)"

# --- sufijos que colisionan --------------------------------------------------
mkenv clash DB_PASSWORD__my_db=pw1
FAKE_PS_EXTRA='my-db|mysql:8\nmy.db|mysql:8' run_runner dbs --server clash --container my-db
assert_eq "colisión de sufijo: E_CONFIG" E_CONFIG "$(jqv .error.code)"
assert_contains "colisión: explica" "comparten el sufijo" "$(jqv .error.message)"

# --- redacción de contraseñas específicas ------------------------------------
mkenv leak DB_PASSWORD__fakemysql=SecretoMySQL99 DB_PASSWORD__fakepg=SecretoPG99
cat > "$T/leakssh" <<'EOF2'
#!/usr/bin/env bash
cat >/dev/null
echo "Access denied SecretoMySQL99 y SecretoPG99" >&2
exit 3
EOF2
chmod +x "$T/leakssh"
OUT="$(DBSYNC_SERVERS_DIR="$T/servers" DBSYNC_DUMPS_DIR="$T/dumps" DBSYNC_KNOWN_HOSTS="$T/known_hosts" \
    DBSYNC_SSH_BIN="$T/leakssh" "$RUNNER" containers --server leak 2>/dev/null)"
assert_eq "leak: E_SSH" E_SSH "$(jqv .error.code)"
assert_not_contains "leak: contraseña de mysql redactada" "SecretoMySQL99" "$OUT"
assert_not_contains "leak: contraseña de pg redactada" "SecretoPG99" "$OUT"

finish
