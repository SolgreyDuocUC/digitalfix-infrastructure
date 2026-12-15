#!/usr/bin/env bash
# ==============================================================================
# DIGITALFIX - DESPLIEGUE DEL BACKEND DESDE LA RAMA main
# ==============================================================================
# Lo ejecuta .github/workflows/deploy-main.yml dentro de la EC2.
#
# Uso:
#   bash deploy/deploy-main.sh [servicio] [dominio]
#
#   servicio: config|all|bff-gateway|ms-login|ms-user|
#             ms-workorders|ms-catalog|ms-notify|ms-admin-queues|ms-report
#   dominio:  opcional. Sin dominio se usa <ip-publica>.sslip.io.
#
#   config: no compila. Solo ajusta CORS y aplica cambios de configuracion.
#   all:    actualiza y compila todos los servicios, uno a la vez.
#
# El frontend no pasa por aqui: se despliega con el workflow de su propio repo
# en ~/frontend/digitalfix-frontend, en su propia instancia. Caddy (HTTPS) vive
# en esa instancia y enruta /api/* al puerto 8090 de esta por su IP privada.
# ==============================================================================

set -euo pipefail

TARGET="${1:-config}"
SITE_DOMAIN="${2:-}"
INFRA_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BASE_DIR="$(dirname "$INFRA_DIR")"

ORACLE_WAIT_SECONDS="${ORACLE_WAIT_SECONDS:-360}"
BACKEND_SERVICES="ms-login ms-user ms-catalog ms-workorders ms-notify ms-admin-queues ms-report bff-gateway"
INFRA_SERVICES="rabbitmq rabbitmq-node2"
BROKER_SERVICES="rabbitmq rabbitmq-node2 zookeeper-1 zookeeper-2 zookeeper-3 kafka-1 kafka-2 kafka-3 kafka-init kafka-ui"

repo_for_service() {
  case "$1" in
    bff-gateway)     echo "SolgreyDuocUC/digitalfix-bff-gateway" ;;
    ms-catalog)      echo "SolgreyDuocUC/digitalfix-ms-catalog" ;;
    ms-login)        echo "Blacknight3648/digitalfix-ms-login" ;;
    ms-user)         echo "Blacknight3648/digitalfix-ms-user" ;;
    ms-workorders)   echo "Blacknight3648/digitalfix-ms-workorders" ;;
    ms-notify)       echo "Blacknight3648/digitalfix-ms-notify" ;;
    ms-admin-queues) echo "Blacknight3648/digitalfix-ms-admin-queues" ;;
    ms-report)       echo "SolgreyDuocUC/digitalfix-ms-report" ;;
    *)               echo "" ;;
  esac
}

case "$TARGET" in
  config)
    BUILD_LIST=""
    ;;
  all)
    BUILD_LIST="$BACKEND_SERVICES"
    ;;
  *)
    if [ -z "$(repo_for_service "$TARGET")" ]; then
      echo "ERROR: servicio desconocido '$TARGET'" >&2
      exit 1
    fi
    BUILD_LIST="$TARGET"
    ;;
esac

sync_repo() {
  local service="$1"
  local slug path
  slug="$(repo_for_service "$service")"
  path="$BASE_DIR/$(basename "$slug")"

  if [ ! -d "$path/.git" ]; then
    git clone --branch main "https://github.com/$slug.git" "$path"
    return
  fi

  # El refspec explicito cubre clones hechos con --single-branch. Los archivos
  # ignorados por Git (wallet, .env) no se tocan.
  git -C "$path" fetch origin +refs/heads/main:refs/remotes/origin/main
  git -C "$path" checkout -f -B main origin/main
}

check_wallet() {
  local service="$1" wallet
  case "$service" in
    ms-login|ms-user|ms-catalog|ms-workorders|ms-report)
      wallet="$BASE_DIR/digitalfix-$service/wallet/tnsnames.ora"
      if ! sudo -n test -f "$wallet" 2>/dev/null && [ ! -f "$wallet" ]; then
        echo "ERROR: falta el wallet de Oracle en $wallet" >&2
        exit 1
      fi
      # Los contenedores corren sin root: el wallet montado debe ser legible.
      # Si la carpeta quedó con otro dueño (p. ej. copiada con sudo o creada por
      # Docker al montarla), se recupera con sudo antes de ajustar permisos.
      if ! chmod -R a+rX "$(dirname "$wallet")" 2>/dev/null; then
        sudo -n chown -R "$(id -u):$(id -g)" "$(dirname "$wallet")"
        chmod -R a+rX "$(dirname "$wallet")"
      fi
      stat -c "    wallet %a %U %n" "$wallet"
      ;;
  esac
}

# DuckDNS solo debe actualizarse desde el frontend, que es la entrada publica.
# Desde esta instancia dejaria el dominio apuntando al backend.
remove_duckdns_cron() {
  if crontab -l 2>/dev/null | grep -q duckdns; then
    crontab -l | { grep -v duckdns || true; } | crontab -
    echo "==> Cron de DuckDNS eliminado de esta instancia"
  fi
}

# La t3.medium tiene 4 GB y el stack (8 JVM Spring + 3 Kafka + 3 Zookeeper +
# 2 RabbitMQ) suma mas que eso. Sin swap, el OOM killer mata contenedores al
# azar (sobre todo durante el "docker compose build" con Maven) y el BFF
# responde 502/504 porque ms-login/ms-user/ms-workorders no estan arriba.
# Crea un swapfile persistente una sola vez; si ya hay swap no hace nada.
SWAP_SIZE_MB="${SWAP_SIZE_MB:-4096}"
ensure_swap() {
  if [ -n "$(swapon --noheadings --show=NAME 2>/dev/null)" ]; then
    echo "==> Swap activa: $(free -m | awk '/^Swap/ {print $2}') MB"
    return 0
  fi
  if ! sudo -n true 2>/dev/null; then
    echo "AVISO: sin sudo no se puede crear swap; la instancia puede quedarse sin memoria" >&2
    return 0
  fi
  local avail
  avail="$(df -Pm / | awk 'NR==2 {print $4}')"
  if [ "$avail" -lt $((SWAP_SIZE_MB + 2048)) ]; then
    echo "AVISO: solo ${avail} MB libres en disco, no se crea swap (correr 'docker system prune -af')" >&2
    return 0
  fi
  echo "==> Creando swap de ${SWAP_SIZE_MB} MB en /swapfile"
  if [ ! -f /swapfile ]; then
    sudo -n fallocate -l "${SWAP_SIZE_MB}M" /swapfile \
      || sudo -n dd if=/dev/zero of=/swapfile bs=1M count="$SWAP_SIZE_MB" status=none
  fi
  sudo -n chmod 600 /swapfile
  sudo -n mkswap /swapfile >/dev/null
  sudo -n swapon /swapfile
  grep -q '^/swapfile ' /etc/fstab || echo '/swapfile none swap sw 0 0' | sudo -n tee -a /etc/fstab >/dev/null
  sudo -n sysctl -q -w vm.swappiness=10
  free -m
}

# Espera a que los servicios con Oracle terminen de arrancar. Un ORA- en el
# arranque suele ser transitorio (Autonomous DB despertando o varios handshakes
# TLS a la vez) y el contenedor se reinicia solo (restart: unless-stopped), asi
# que se sigue esperando. Solo falla si alguno no arranca antes del plazo.
verify_oracle() {
  local pending="ms-login-service ms-user-service ms-catalog-service ms-workorders-service"
  local deadline=$((SECONDS + ORACLE_WAIT_SECONDS))
  local container logs still ora

  while [ -n "$pending" ]; do
    still=""
    for container in $pending; do
      logs="$(docker logs --since "$(docker inspect -f '{{.State.StartedAt}}' "$container")" "$container" 2>&1 || true)"
      if grep -qE 'Started [A-Za-z]+ in ' <<<"$logs"; then
        echo "    $container arriba"
      else
        ora="$(grep -m1 'ORA-' <<<"$logs" || true)"
        if [ -n "$ora" ]; then
          echo "    $container reintentando Oracle: ${ora:0:160}"
        fi
        still="$still $container"
      fi
    done
    pending="$still"

    if [ -n "$pending" ]; then
      if [ "$SECONDS" -ge "$deadline" ]; then
        echo "ERROR: no arrancaron a tiempo:$pending" >&2
        for container in $pending; do
          echo "---- ultimos logs de $container" >&2
          docker logs --tail 30 "$container" 2>&1 | grep -E 'ORA-|ERROR|Caused by' >&2 || true
        done
        return 1
      fi
      sleep 10
    fi
  done
}
detect_public_ip() {
  local token ip=""
  token="$(curl -s -m 2 -X PUT http://169.254.169.254/latest/api/token \
    -H 'X-aws-ec2-metadata-token-ttl-seconds: 60' || true)"
  if [ -n "$token" ]; then
    ip="$(curl -s -m 2 -H "X-aws-ec2-metadata-token: $token" \
      http://169.254.169.254/latest/meta-data/public-ipv4 || true)"
  fi
  if [ -z "$ip" ]; then
    ip="$(curl -s -m 5 https://checkip.amazonaws.com || true)"
  fi
  echo "$ip" | tr -d '[:space:]'
}

update_cors() {
  local ip="$1" domain="$2"
  sed -i 's/\r$//' .env
  sed -i "s#^CORS_ALLOWED_ORIGINS=.*#CORS_ALLOWED_ORIGINS=http://localhost:4200,http://localhost:4000,http://$ip:4200,https://$domain#" .env
}

# Lee una variable del .env sin ejecutarlo (puede tener valores con espacios).
env_value() {
  grep -E "^$1=" .env | tail -1 | cut -d= -f2- | tr -d '\r' || true
}

# ------------------------------------------------------------------------------
# Despliegue de la EC2 de brokers: RabbitMQ (2 nodos), Zookeeper (3), Kafka (3),
# topicos iniciales y Kafka UI. No compila nada ni usa Oracle.
# ------------------------------------------------------------------------------
deploy_brokers() {
  local bind_ip
  bind_ip="$(env_value BROKERS_BIND_IP)"
  if [ -z "$bind_ip" ] || [ -z "$(env_value BROKERS_ADVERTISED_HOST)" ]; then
    echo "ERROR: en la EC2 de brokers el .env debe definir BROKERS_BIND_IP y" >&2
    echo "       BROKERS_ADVERTISED_HOST con la IP privada de esta instancia" >&2
    echo "       (hostname -I | awk '{print \$1}')" >&2
    exit 1
  fi

  echo "==> Levantando brokers en $bind_ip"
  # shellcheck disable=SC2086
  docker compose --profile brokers up -d --remove-orphans $BROKER_SERVICES
  docker image prune -f
  docker compose --profile brokers ps

  echo "======================================================================"
  echo " Brokers listos. En el .env de la EC2 de microservicios:"
  echo "   KAFKA_BOOTSTRAP_SERVERS=$bind_ip:9094,$bind_ip:9095,$bind_ip:9096"
  echo "   RABBITMQ_ADDRESSES=$bind_ip:5672,$bind_ip:5673"
  echo "   RABBITMQ_HOST=$bind_ip"
  echo "   RABBITMQ_MANAGEMENT_URL=http://$bind_ip:15672"
  echo "======================================================================"
}

cd "$INFRA_DIR"

if [ ! -f .env ]; then
  echo "ERROR: falta $INFRA_DIR/.env (copia .ec2.env a la instancia)" >&2
  exit 1
fi

# DEPLOY_ROLE (variable de entorno o linea en .env):
#   all            -> todo en esta instancia (comportamiento anterior)
#   brokers        -> solo RabbitMQ + Zookeeper + Kafka
#   microservicios -> solo ms-* y BFF; los brokers estan en otra EC2
DEPLOY_ROLE="${DEPLOY_ROLE:-$(env_value DEPLOY_ROLE)}"
DEPLOY_ROLE="${DEPLOY_ROLE:-all}"
case "$DEPLOY_ROLE" in
  all|brokers|microservicios) ;;
  *) echo "ERROR: DEPLOY_ROLE desconocido '$DEPLOY_ROLE'" >&2; exit 1 ;;
esac

echo "==> Rol: $DEPLOY_ROLE | Objetivo: $TARGET"

remove_duckdns_cron
ensure_swap

if [ "$DEPLOY_ROLE" = "brokers" ]; then
  deploy_brokers
  exit 0
fi

if [ "$DEPLOY_ROLE" = "microservicios" ]; then
  # Los brokers viven en otra EC2: sin el perfil "brokers" compose no los levanta.
  export COMPOSE_PROFILES=""
  for var in KAFKA_BOOTSTRAP_SERVERS RABBITMQ_ADDRESSES; do
    if [ -z "$(env_value "$var")" ]; then
      echo "ERROR: con DEPLOY_ROLE=microservicios el .env debe definir $var" >&2
      echo "       apuntando a la IP privada de la EC2 de brokers" >&2
      exit 1
    fi
  done
  # Si quedaron brokers corriendo aqui de despliegues anteriores, se eliminan para
  # liberar memoria (sus volumenes se conservan).
  # shellcheck disable=SC2086
  docker compose --profile brokers rm -sf $BROKER_SERVICES >/dev/null 2>&1 || true
  UP_SERVICES="$BACKEND_SERVICES"
else
  export COMPOSE_PROFILES="brokers"
  UP_SERVICES="$INFRA_SERVICES $BACKEND_SERVICES"
fi

for service in $BUILD_LIST; do
  echo "==> Actualizando $service"
  sync_repo "$service"
done

for service in $BACKEND_SERVICES; do
  check_wallet "$service"
done

PUBLIC_IP="$(detect_public_ip)"
if [ -z "$PUBLIC_IP" ]; then
  echo "ERROR: no se pudo detectar la IP publica de la instancia" >&2
  exit 1
fi
DOMAIN="${SITE_DOMAIN:-${PUBLIC_IP//./-}.sslip.io}"

echo "==> Ajustando CORS para $DOMAIN"
update_cors "$PUBLIC_IP" "$DOMAIN"

# Se compila de a un servicio para no agotar la memoria de la instancia.
for service in $BUILD_LIST; do
  echo "==> Compilando $service"
  docker compose build "$service"
done

# Compose solo recrea los contenedores con imagen o configuracion distinta.
echo "==> Levantando el backend"
# --remove-orphans: borra contenedores de servicios que ya no existen en el
# compose (p. ej. el Kafka de un nodo "digitalfix-kafka"), que si no siguen
# ocupando puertos como 127.0.0.1:9094 y cortan el arranque a la mitad.
# shellcheck disable=SC2086
docker compose up -d --remove-orphans $UP_SERVICES

docker image prune -f
docker compose ps

echo "==> Verificando la conexion a Oracle"
verify_oracle

echo "======================================================================"
echo " Despliegue finalizado ($DEPLOY_ROLE)"
echo " URL:      https://$DOMAIN"
echo " Azure AD: esa URL debe estar registrada como Single-page application"
echo "======================================================================"
