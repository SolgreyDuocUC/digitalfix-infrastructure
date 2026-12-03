# Documentación de Infraestructura y Gestión del Proyecto (Enfoque PMBOK) — DigitalFix

Este documento consolida la arquitectura, el alcance, las comunicaciones entre microservicios, el despliegue y la gestión de riesgos de **DigitalFix** siguiendo las áreas de conocimiento del **PMBOK** para facilitar la revisión técnica y docente.

---

## 1. Gestión de la Integración y Acta de Constitución

- **Proyecto:** DigitalFix — Plataforma corporativa y portal de clientes para gestión de órdenes de trabajo eléctricas y *field service*.
- **Equipo responsable:** Solgrey Medina (`SolgreyDuocUC`) y Cristopher (`Blacknight3648`).
- **Repositorio orquestador:** [`digitalfix-infrastructure`](https://github.com/SolgreyDuocUC/digitalfix-infrastructure) (rama `main`).
- **Objetivo técnico:** Operar un ecosistema de microservicios desacoplados con autenticación federada (Microsoft Entra ID), puerta de entrada única (BFF Gateway), mensajería confiable (RabbitMQ en clúster con DLQ), streaming de eventos en tiempo real (Apache Kafka) y persistencia en Oracle Autonomous Database.

---

## 2. Gestión del Alcance y Estructura de Desglose del Trabajo (EDT / WBS)

El proyecto se organiza en un **ecosistema polirepo** donde cada componente mantiene su propio ciclo de vida y su rama `main` sincronizada:

### 2.1 Paquetes de Trabajo (Repositorios)

| Área / Capa | Repositorio | Organización | Rama | Responsabilidad Principal |
|---|---|---|---|---|
| **Orquestación** | `digitalfix-infrastructure` | `SolgreyDuocUC` | `main` | Docker Compose centralizado, Caddy HTTPS, configuración RabbitMQ/Kafka y documentación. |
| **Frontend Corporativo** | `digitalfix-frontend` | `Blacknight3648` | `main` | SPA Angular + MSAL (Entra ID) para operación interna, dashboard en vivo, catálogo y mensajería. |
| **Portal Clientes y Comercial** | `digital-fix-portal-cliente` | `SolgreyDuocUC` | `main` | Portal para clientes externos y módulo comercial (cotizaciones en 3 bloques, campañas con imágenes en Drive). |
| **Puerta de Entrada (BFF)** | `digitalfix-bff-gateway` | `SolgreyDuocUC` | `main` | Validación JWT (Entra ID), autorización jerárquica por roles y enrutamiento interno hacia microservicios. |
| **Identidad y Usuarios** | `digitalfix-ms-login` | `Blacknight3648` | `main` | Sesiones de aplicación y auditoría de intentos de acceso. |
| **Identidad y Usuarios** | `digitalfix-ms-user` | `Blacknight3648` | `main` | Gestión de usuarios, roles de negocio (`SUPERADMIN`, `ADMIN`, `SUPERVISOR`, `TECNICO`, `CLIENTE`, `AUDITOR`) y áreas. |
| **Core Operacional** | `digitalfix-ms-workorders` | `Blacknight3648` | `main` | Ciclo de vida de órdenes de trabajo, cuadrillas, clientes y **productor dual de eventos** (HTTP a `ms-admin-queues` + **Kafka `workorders.events`**). |
| **Core Operacional** | `digitalfix-ms-catalog` | `SolgreyDuocUC` | `main` | Catálogo técnico de servicios, tarifas y control de stock de repuestos. |
| **Mensajería RabbitMQ** | `digitalfix-ms-admin-queues` | `Blacknight3648` | `main` | Único cliente AMQP conectado al clúster RabbitMQ: topología, publicación, listeners, reintentos y DLQ. |
| **Notificaciones** | `digitalfix-ms-notify` | `Blacknight3648` | `main` | Envío de correos, tickets de despacho e informes técnicos a partir de entregas HTTP de `ms-admin-queues`. |
| **Analítica (Kafka)** | `digitalfix-ms-report` | `SolgreyDuocUC` | `main` | **Consumidor Kafka** del tópico `workorders.events`; cálculo de KPIs operacionales en tiempo real. |
| **Auditoría** | `digitalfix-ms-audit` | `SolgreyDuocUC` | `main` | Persistencia y consulta de timeline de eventos (solo lectura). |

---

## 3. Gestión de las Comunicaciones e Integración entre Servicios

### 3.1 Flujo Síncrono (Seguridad e Identidad)
```text
Frontend (Angular + MSAL / Entra ID)
   └── Authorization: Bearer <JWT>
         └── Caddy (HTTPS) -> digitalfix-bff-gateway (:8090)
                                 ├── Valida firma JWKS, issuer, audience y rol (via ms-user /api/user/me)
                                 └── Enruta por red Docker interna `digitalfix-net` a cada microservicio
```

### 3.2 Flujo Asíncrono de Comandos (RabbitMQ)
- **Productor de negocio:** `ms-workorders` envía eventos post-commit por HTTP (`POST /internal/v1/eventos/{flujo}`) a `ms-admin-queues`.
- **Broker y orquestación:** `ms-admin-queues` publica con *publisher confirms* en `rabbitmq-node1` / `rabbitmq-node2` (colas quorum `q.cmd.email`, `q.cmd.dispatch`, `q.cmd.report` y sus respectivas `.dlq` vía `cmd.dead.dlx`).
- **Entrega final:** `ms-admin-queues` consume con ACK manual y despacha por HTTP a `ms-notify` (`/internal/v1/notificaciones/{email,despacho,informe}`), reintentando hasta 3 veces ante errores 5xx antes de derivar a DLQ.

### 3.3 Flujo de Streaming en Tiempo Real (Apache Kafka)
- **Productor:** `digitalfix-ms-workorders` (en [`Blacknight3648/digitalfix-ms-workorders`](https://github.com/Blacknight3648/digitalfix-ms-workorders), rama `main`):
  - `OrdenTrabajoEventosListener` (`@TransactionalEventListener(phase = TransactionPhase.AFTER_COMMIT)`)
  - `KafkaEventosProducer` (`integration/kafka/KafkaEventosProducer.java`) y `KafkaProducerConfig` (`config/KafkaProducerConfig.java`)
  - Publica `WorkOrderKafkaEvent` en el tópico **`workorders.events`** (`${kafka.topics.workorders-events:workorders.events}`) con `orderId` como clave de partición (`digitalfix.kafka.enabled=true` por defecto).
- **Consumidor:** `digitalfix-ms-report` (`WorkOrderKafkaListener`, `@KafkaListener` en `workorders.events`, `groupId = report-kpi-group`) actualiza las métricas de órdenes por hora, tiempo promedio de resolución y estados activos.

---

## 4. Gestión de la Calidad y Operación (Topología Docker Compose)

Todos los servicios se orquestan desde `docker-compose.yml` sobre la red compartida `digitalfix-net` (`external: true` en producción):

| Servicio Compose | Contenedor | Puerto Host | Puerto Contenedor | Rol / Notas operativas |
|---|---|---|---|---|
| `frontend` | `digitalfix-frontend` | `4200` | `80` | Nginx sirviendo Angular 18+ SPA |
| `bff-gateway` | `digitalfix-bff-gateway` | `8090` | `8090` | Puerta de entrada única API |
| `ms-login` | `ms-login-service` | Interno | `8081` | Oracle Wallet + Hikari pool optimizado |
| `ms-user` | `ms-user-service` | Interno | `8082` | Oracle Wallet + Hikari pool optimizado |
| `ms-workorders` | `ms-workorders-service` | `127.0.0.1:8085` | `8080` | Expuesto a loopback para portal cliente; conectado a Kafka `kafka:9092` |
| `ms-catalog` | `ms-catalog-service` | `127.0.0.1:8088` | `8080` | Expuesto a loopback para portal cliente |
| `ms-notify` | `ms-digitalfix-notify` | Interno | `8083` | Contexto de build `../digitalfix-ms-notify` |
| `ms-admin-queues` | `ms-admin-queues` | Interno | `8084` | `JwtDecoder` lazy por `jwk-set-uri` para arranque resiliente |
| `ms-report` | `ms-report-service` | Interno | `8086` | Consumidor Kafka `kafka:9092` |
| `kafka` | `digitalfix-kafka` | `127.0.0.1:9094` | `9092` (interno) | `apache/kafka:3.9.0` KRaft |
| `rabbitmq` / `rabbitmq-node2` | `digitalfix-rabbitmq-node1` / `-node2` | `127.0.0.1:15672` / `15673` | `5672` / `15672` | Clúster 2 nodos con colas quorum |

---

## 5. Gestión de Riesgos, Seguridad y Control de Cambios

| Riesgo | Impacto | Mitigación Implementada / Plan de Respuesta |
|---|---|---|
| **Exposición de credenciales (ej. archivo `.env` adjuntado fuera de Git)** | Crítico | `.env` y `.env.prod` están excluidos en `.gitignore`; ante cualquier archivo `.env` compartido externamente (como `_.env` en AVA), se debe **rotar inmediatamente** contraseñas de BD Oracle, RabbitMQ, correo y secretos de Entra ID y regenerar el `.env` solo en el servidor. |
| **Acceso restringido a repositorios privados** | Medio | Verificar que los docentes/revisores cuenten con acceso como colaboradores en los repositorios privados de `SolgreyDuocUC` (ej. `digitalfix-bff-gateway`) o visibilidad adecuada durante la evaluación. |
| **Bloqueo al arranque de microservicios por validación OIDC externa** | Alto | `ms-admin-queues` utiliza `NimbusJwtDecoder.withJwkSetUri(...)` de resolución perezosa en lugar de `fromIssuerLocation(...)`, evitando caídas si el DNS/red aún se está inicializando. |
| **Pérdida de conexiones inactivas con Oracle Autonomous DB** | Medio | Configuración explícita de HikariCP (`MINIMUM_IDLE=3`, `KEEPALIVE_TIME=120000`, `MAX_LIFETIME=900000`) en todos los microservicios con persistencia Oracle. |
| **Fallas en procesamiento de mensajes** | Medio | Reintentos acotados y derivación automática a Dead Letter Queues (`*.dlq` en RabbitMQ y `*.DLT` en Kafka) sin pérdida de eventos. |
