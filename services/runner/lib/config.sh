#!/usr/bin/env bash
# =============================================================================
# services/runner/lib/config.sh — Carga y validación de servers/<nombre>.env
# Autor: Jesús Montalvo <jmontalvo_m@outlook.com>
# =============================================================================

# shellcheck disable=SC2034  # las variables las consumen remote.sh, discovery.sh y dump.sh
# load_server <nombre> — carga el .env del servidor y deja las variables
# SERVER_ID, SERVER_HOST, SERVER_USER, SERVER_KEY, SERVER_PORT,
# DB_ACCESS_MODE, DB_USER, DB_PASSWORD, DB_PORT_OVERRIDE y ENVIRONMENT listas.
# DB_PASSWORD__<contenedor> y DB_USER__<contenedor> (ver container_suffix)
# tienen prioridad sobre DB_PASSWORD y DB_USER; se aplican con apply_container_creds.
load_server() {
    local name="$1"
    valid_server "$name" || fail E_INVALID_NAME "Nombre de servidor inválido: $name"
    [[ "$name" != "example" ]] || fail E_SERVER_NOT_FOUND "El servidor 'example' es solo plantilla"

    local file="$SERVERS_DIR/$name.env"
    [[ -f "$file" ]] || fail E_SERVER_NOT_FOUND "No existe el servidor: $name"

    local perms
    perms="$(stat -c '%a' "$file" 2>/dev/null || echo 600)"
    if [[ "${perms: -2}" != "00" ]]; then
        log "WARN $file tiene permisos $perms; se recomienda chmod 600"
    fi

    local var vars
    mapfile -t vars < <(compgen -v | grep -E '^(DB_PASSWORD|DB_USER)(__|$)' || true)
    for var in "${vars[@]}"; do unset "$var"; done
    unset SERVER_HOST SERVER_USER SERVER_KEY SERVER_PORT DB_ACCESS_MODE DB_PORT ENVIRONMENT
    # shellcheck source=/dev/null
    source "$file"

    SERVER_ID="$name"
    # Una llave dedicada del entorno tiene prioridad sobre la del .env (despliegue en contenedor)
    [[ -z "${DBSYNC_SSH_KEY:-}" ]] || SERVER_KEY="$DBSYNC_SSH_KEY"
    SERVER_PORT="${SERVER_PORT:-22}"
    DB_ACCESS_MODE="${DB_ACCESS_MODE:-docker}"
    DB_USER="${DB_USER:-root}"
    DB_PORT_OVERRIDE="${DB_PORT:-}"
    ENVIRONMENT="${ENVIRONMENT:-develop}"
    DB_PASSWORD="${DB_PASSWORD:-}"

    for var in SERVER_HOST SERVER_USER SERVER_KEY; do
        [[ -n "${!var:-}" ]] || fail E_CONFIG "Falta la variable $var en servers/$name.env"
    done

    # shellcheck disable=SC2153
    valid_host "$SERVER_HOST"     || fail E_CONFIG "SERVER_HOST inválido en servers/$name.env"
    valid_sshuser "$SERVER_USER"  || fail E_CONFIG "SERVER_USER inválido en servers/$name.env"
    valid_port "$SERVER_PORT"     || fail E_CONFIG "SERVER_PORT inválido en servers/$name.env"
    valid_mode "$DB_ACCESS_MODE"  || fail E_CONFIG "DB_ACCESS_MODE inválido en servers/$name.env"
    valid_dbuser "$DB_USER"       || fail E_CONFIG "DB_USER inválido en servers/$name.env"
    valid_environment "$ENVIRONMENT" || fail E_CONFIG "ENVIRONMENT inválido en servers/$name.env (minúsculas, números y guiones)"
    if [[ -n "${DB_PASSWORD:-}" ]]; then
        valid_password "$DB_PASSWORD" || fail E_CONFIG "DB_PASSWORD muy largo o con salto de línea en servers/$name.env"
    fi
    mapfile -t vars < <(compgen -v | grep '^DB_PASSWORD__' || true)
    for var in "${vars[@]}"; do
        valid_password "${!var}" || fail E_CONFIG "$var vacío, muy largo o con salto de línea en servers/$name.env"
    done
    mapfile -t vars < <(compgen -v | grep '^DB_USER__' || true)
    for var in "${vars[@]}"; do
        valid_dbuser "${!var}" || fail E_CONFIG "$var inválido en servers/$name.env"
    done
    DB_USER_DEFAULT="$DB_USER"
    DB_PASSWORD_DEFAULT="${DB_PASSWORD:-}"
    if [[ -n "$DB_PORT_OVERRIDE" ]]; then
        valid_port "$DB_PORT_OVERRIDE" || fail E_CONFIG "DB_PORT inválido en servers/$name.env"
    fi

    SERVER_KEY="${SERVER_KEY/#\~/$HOME}"
    [[ -r "$SERVER_KEY" ]] || fail E_CONFIG "No se puede leer SERVER_KEY: $SERVER_KEY"
}

# apply_container_creds <contenedor> — deja DB_USER/DB_PASSWORD del contenedor.
# No aborta: devuelve 1 y deja el motivo en CRED_ERR (sin valores secretos).
CRED_ERR=""
apply_container_creds() {
    local container="$1" suffix i other pw_var user_var
    suffix="$(container_suffix "$container")"
    pw_var="DB_PASSWORD__$suffix"; user_var="DB_USER__$suffix"
    CRED_ERR=""
    if [[ -n "${!pw_var+x}${!user_var+x}" ]]; then
        for i in "${!DISC_NAMES[@]}"; do
            other="${DISC_NAMES[$i]}"
            if [[ "$other" != "$container" && "$(container_suffix "$other")" == "$suffix" ]]; then
                CRED_ERR="Los contenedores $container y $other comparten el sufijo $suffix en servers/$SERVER_ID.env"
                return 1
            fi
        done
    fi
    DB_PASSWORD="${!pw_var:-$DB_PASSWORD_DEFAULT}"
    DB_USER="${!user_var:-$DB_USER_DEFAULT}"
    if [[ -z "$DB_PASSWORD" ]]; then
        CRED_ERR="Falta $pw_var (o DB_PASSWORD) en servers/$SERVER_ID.env"
        return 1
    fi
}

# effective_db_user <engine> — en PostgreSQL 'root' se traduce a 'postgres'
effective_db_user() {
    if [[ "$1" == "postgresql" && "$DB_USER" == "root" ]]; then
        printf 'postgres'
    else
        printf '%s' "$DB_USER"
    fi
}

# effective_db_port <engine>
effective_db_port() {
    if [[ -n "$DB_PORT_OVERRIDE" ]]; then
        printf '%s' "$DB_PORT_OVERRIDE"
    elif [[ "$1" == "mysql" ]]; then
        printf '3306'
    else
        printf '5432'
    fi
}
