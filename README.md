# DigitalFix - Infraestructura Central

## 1. Descripcion general

DigitalFix es una plataforma para la gestion de ordenes de trabajo de mantencion electrica y field service, destinada a una red de empresas de mantencion que hoy coordinan su operacion por telefono y chat, sin trazabilidad ni visibilidad de estado para el cliente.

La plataforma centraliza:

- La creacion, asignacion y seguimiento de ordenes de trabajo.
- La administracion del catalogo de servicios tecnicos y el stock de repuestos.
- La notificacion al cliente (email/push) y el despacho de tickets a los tecnicos en terreno.
- Un panel de operaciones con KPIs en tiempo real (ordenes por hora, tiempo de resolucion, estados activos).
- La auditoria de eventos tecnicos del ciclo de vida de cada orden.

El acceso a la plataforma se realiza mediante login corporativo con Azure AD (IDaaS). El frontend es una aplicacion Angular con MSAL, y el backend esta compuesto por microservicios Spring Boot expuestos a traves de AWS API Gateway, protegidos mediante validacion de JWT.

### 1.1 Actores y roles

| Rol | Responsabilidad |
|---|---|
| Admin / Superadmin | Administra usuarios, técnicos, catálogo de servicios/repuestos, cuadrillas y visualiza KPIs. |
| Supervisor (Operador) | Acepta, edita, anula/elimina órdenes, asigna cuadrillas, reenvía confirmaciones y cierra el trabajo. |
| Técnico | Portal operativo de mínimo privilegio (JWT local HS256): toma trabajos disponibles, inicia/cierra atenciones de su cuadrilla, agenda trabajos derivados y solicita repuestos (reposición/reserva con IVA incluido). |
| Cliente | Crea órdenes en el portal público, sigue su estado en tiempo real vía link único (Kafka SSE), edita contacto/dirección o cancela su orden. |
| Auditor | Consulta el timeline de eventos. Acceso de solo lectura. |

### 1.2 Flujo de llamadas seguras

El flujo de toda peticion autenticada hacia el backend es siempre el mismo:

```
Cliente (Angular + MSAL) -> JWT -> [AWS API Gateway] -> digitalfix-bff-gateway -> microservicio de dominio
                                                                                   |
                     ms-workorders --HTTP--> ms-admin-queues <--AMQP--> RabbitMQ
                                                   |  (topologia, publicacion, listeners, reintentos, DLQ)
                                                   +--HTTP--> ms-notify (correo, despacho, informe)
```

- **BFF (`digitalfix-bff-gateway`, puerto 8090):** unica puerta de entrada del frontend. Valida la firma, el issuer, el audience y la vigencia del JWT de Entra ID, exige el scope `access_as_user`, aplica la autorizacion por rol y enruta por la red interna `digitalfix-net`.
- **Microservicios de dominio:** vuelven a validar el token y aplican sus propias reglas por rol (defensa en profundidad).
- **AWS API Gateway (JWT Authorizer):** queda delante del BFF en el despliegue en AWS.
- **Roles de negocio:** viven en la base de datos (ms-user), no en Entra ID. El BFF y los microservicios los consultan con `GET /api/user/me`.

## 2. Organizacion del ecosistema polirepo

Este repositorio (`digitalfix-infrastructure`) es el repositorio central del proyecto. No contiene codigo de aplicacion: concentra la orquestacion de infraestructura compartida (mensajeria, streaming y despliegue local) y la documentacion de arquitectura que da contexto al resto de los repositorios del equipo.

El sistema se desarrolla bajo una estrategia multi-repo: un repositorio por cada componente desplegable. Los repositorios actuales del proyecto son:

| Repositorio | Organizacion | Tecnologia | Responsabilidad | Exposicion |
|---|---|---|---|---|
| [digitalfix-frontend](https://github.com/Blacknight3648/digitalfix-frontend.git) | Blacknight3648 | Angular + MSAL | Interfaz de usuario, login corporativo, consumo del API Gateway. | Publica (SPA) |
| [digitalfix-ms-login](https://github.com/Blacknight3648/digitalfix-ms-login.git) | Blacknight3648 | Spring Boot + Oracle | Autenticacion/sesion de aplicacion e integracion con el flujo de identidad; auditoria de intentos de login. | `/api/v1/login/*`, `/api/v1/audit/*` |
| [digitalfix-bff-gateway](https://github.com/SolgreyDuocUC/digitalfix-bff-gateway.git) | SolgreyDuocUC | Spring Boot + Spring Security | BFF / gateway: valida el JWT y el rol, y enruta a los microservicios. | Publica: `:8090/api/**` |
| [digitalfix-ms-user](https://github.com/Blacknight3648/digitalfix-ms-user.git) | Blacknight3648 | Spring Boot + Oracle | Usuarios, roles, empresas y areas; aprovisionamiento en el primer login. | `/api/user/*` |
| [digitalfix-ms-workorders](https://github.com/Blacknight3648/digitalfix-ms-workorders.git) | Blacknight3648 | Spring Boot + Oracle + Kafka | Ordenes de trabajo y de servicio, clientes, proveedores, cuadrillas, catalogo de servicios, regiones y comunas. **Productor dual** de eventos: HTTP a `ms-admin-queues` (RabbitMQ) y **productor Kafka** hacia `workorders.events` (`KafkaEventosProducer`). | `/api/ordenes-trabajo/*`, `/api/clientes/*`, `/api/servicios/*`, ... |
| [digitalfix-ms-notify](https://github.com/Blacknight3648/digitalfix-ms-notify.git) | Blacknight3648 | Spring Boot | Logica de negocio de las comunicaciones: correos, tickets de despacho e informes. Sin RabbitMQ: recibe los mensajes de ms-admin-queues. | Interna: `/internal/v1/notificaciones/*` |
| [digitalfix-ms-admin-queues](https://github.com/Blacknight3648/digitalfix-ms-admin-queues.git) | Blacknight3648 | Spring Boot + Spring AMQP | **Mensajeria centralizada**: unico servicio conectado a RabbitMQ. Topologia, publicacion de eventos, listeners con entrega HTTP a los destinos, reintentos y DLQ, y administracion. | `/api/v1/queues`, `/exchanges`, `/bindings`, `/listeners` (via BFF, SUPERADMIN); interna: `/internal/v1/eventos/{flujo}` |
| [digitalfix-ms-catalog](https://github.com/SolgreyDuocUC/digitalfix-ms-catalog.git) | SolgreyDuocUC | Spring Boot + Oracle | CRUD de servicios tecnicos, tarifas y stock de repuestos. | `/api/catalog/*` |
| [digitalfix-ms-report](https://github.com/SolgreyDuocUC/digitalfix-ms-report.git) | SolgreyDuocUC | Spring Boot + Kafka + Oracle | **Consumidor Kafka** (`WorkOrderKafkaListener` en `workorders.events`); agregaciones y KPIs de lectura en tiempo real. | `/api/report/*` (solo lectura) |
| [digitalfix-ms-audit](https://github.com/SolgreyDuocUC/digitalfix-ms-audit.git) | SolgreyDuocUC | Spring Boot + Kafka + Oracle | Consumidor de eventos; persistencia y consulta del timeline. | `/api/audit/*` (solo lectura) |

Cada repositorio mantiene su propio ciclo de vida (build, test, deploy), su propio `README.md` con el detalle de endpoints, variables de entorno y forma de levantarlo localmente, y su propia rama `main` protegida. La documentación de gestión del proyecto bajo enfoque PMBOK está disponible en [`docs/PMBOK.md`](docs/PMBOK.md).

### 2.1 Estado de integración de componentes y streaming

Ya incorporados:
- BFF Gateway (`digitalfix-bff-gateway`, `:8090`) con validación dual JWT (Entra ID RS256 + JWT local HS256 para técnicos y clientes) y enrutamiento por roles.
- Administrador centralizado de RabbitMQ y Kafka (`digitalfix-ms-admin-queues`, `:8084`), conectado al clúster RabbitMQ de 2 nodos (`RABBITMQ_MANAGEMENT_URL=http://rabbitmq:15672`).
- Streaming en Apache Kafka con **Apache Zookeeper** (`confluentinc/cp-zookeeper:7.5.0`, `:2181`), **Apache Kafka** (`confluentinc/cp-kafka:7.5.0`, `:9092` interno / `:9094` host, `KAFKA_AUTO_CREATE_TOPICS_ENABLE=false` con tópicos `workorders.events` y `audit.timeline` de 3 particiones y retención de 7 días) y **Kafka UI** (`provectuslabs/kafka-ui:latest` en `http://localhost:8089`, evitando colisión con `8080–8088` y `8090`): productor `KafkaEventosProducer` en `digitalfix-ms-workorders`, consumidor `WorkOrderKafkaListener` en `digitalfix-ms-report` y consumidor SSE `SeguimientoSseRegistry` para seguimiento público en tiempo real (`/seguimiento/{token}`).
- Portal Operativo de Técnicos (`/tecnico`) con acceso sin Entra ID, configuración de clave por correo, toma de trabajos disponibles, cierre con facturación de reposición y reserva con IVA incluido, y notificación por correo al asignar cuadrilla.
- Gestión completa de OTs en administración: edición acotada (correo, dirección, observaciones y servicios sin alterar cliente/RUN), anulación, eliminación y reenvío de confirmación con modal de verificación de correo.

#### Mapa explícito de puertos (`localhost` y red interna `digitalfix-net`)

| Servicio | Puerto Interno (`digitalfix-net`) | Puerto Host (`127.0.0.1` / público) | URL / Uso |
|---|---|---|---|
| **Frontend Angular SSR** | `4000` | `4200` | `http://localhost:4200` (local) / `https://digitalfix.duckdns.org` (AWS) |
| **BFF Gateway** | `8090` | `8090` | `http://localhost:8090/api/**` (Caddy `/api/*` en AWS/Contabo) |
| **ms-login** | `8081` | Solo interno | Autenticación Entra ID y auditoría de logins |
| **ms-user** | `8082` | Solo interno | Usuarios, roles, técnicos y auth local HS256 |
| **ms-notify** | `8083` | Solo interno | Envío SMTP Brevo y plantillas Thymeleaf |
| **ms-admin-queues** | `8084` | Solo interno | Administración RabbitMQ/Kafka y puente AMQP |
| **ms-catalog** | `8085` | Solo interno | Catálogo de servicios, repuestos y stock |
| **ms-report** | `8086` | Solo interno | Consumidor Kafka y KPIs en tiempo real |
| **ms-audit** | `8087` | Solo interno | Consumidor Kafka y timeline de auditoría |
| **ms-workorders** | `8088` (o `8080` en standalone) | Solo interno | Órdenes de trabajo, cuadrillas, SSE Kafka |
| **RabbitMQ Node 1 (UI)** | `5672` (AMQP) / `15672` (HTTP) | `127.0.0.1:15672` | `http://localhost:15672` (`admin` / `admin123`) |
| **RabbitMQ Node 2 (UI)** | `5672` (AMQP) / `15672` (HTTP) | `127.0.0.1:15673` | `http://localhost:15673` (`admin` / `admin123`) |
| **Apache Zookeeper** | `2181` | `127.0.0.1:2181` | Coordinación del clúster Kafka |
| **Apache Kafka Broker** | `9092` | `127.0.0.1:9094` | `kafka:9092` (contenedores) / `localhost:9094` (host) |
| **Kafka UI (`provectuslabs`)** | `8080` | `127.0.0.1:8089` | `http://localhost:8089` |

#### Cómo acceder en AWS (`digitalfix.duckdns.org`) y en Contabo

- **Aplicación web y API pública:**
  - **AWS:** Caddy (instancia frontend) atiende `https://digitalfix.duckdns.org` en los puertos `80`/`443` y enruta `/api/*` hacia el BFF (`:8090`) en la instancia backend por su IP privada.
  - **Contabo:** El despliegue en Contabo expone el sistema bajo su dominio configurado (`https://digital-fix-cl.duckdns.org` / `https://portal-digital-fix.duckdns.org` para el portal cliente) con Caddy como proxy inverso hacia el frontend y el BFF (`:8090`).
- **Consolas de Kafka UI (`:8089`) y RabbitMQ UI (`:15672` / `:15673`):**
  Por seguridad están enlazadas solo a `127.0.0.1` en el servidor (no abiertas a Internet). Para verlas en tu navegador local abre un **túnel SSH**:
  - **En AWS EC2 (instancia backend):**
    ```bash
    ssh -i tu-llave.pem -L 8089:127.0.0.1:8089 -L 15672:127.0.0.1:15672 -L 15673:127.0.0.1:15673 ubuntu@<IP_EC2_BACKEND>
    ```
  - **En Contabo:**
    ```bash
    ssh -L 8089:127.0.0.1:8089 -L 15672:127.0.0.1:15672 -L 15673:127.0.0.1:15673 <USUARIO>@<IP_CONTABO>
    ```
  Con el túnel abierto, entra desde tu navegador local a:
  - **Kafka UI:** `http://localhost:8089`
  - **RabbitMQ Node 1:** `http://localhost:15672` (`admin` / `admin123`)
  - **RabbitMQ Node 2:** `http://localhost:15673` (`admin` / `admin123`)

> **Nota de migración KRaft → Zookeeper:** si anteriormente levantaste el volumen `kafka-data` con la imagen KRaft (`apache/kafka:3.9.0`), ejecuta `docker compose down -v` (o elimina el volumen `kafka-data`) antes de levantar con `confluentinc/cp-kafka:7.5.0` para evitar conflicto con los metadatos previos.

Pendiente opcional / evolución futura:
- AWS API Gateway con JWT Authorizer delante del BFF (actualmente cubierto por Caddy HTTPS + BFF Gateway en Contabo).

## 3. Estructura de este repositorio

```
digitalfix-infrastructure/
├── apps/   # Orquestacion de microservicios de dominio, BFF y persistencia (proxima etapa)
├── kafka/  # Cluster de Apache Kafka (Zookeeper, Brokers y Kafka UI) (proxima etapa)
└── mq/     # Cluster de RabbitMQ (nodos de mensajeria y Management UI)
```

Cada carpeta contiene su propio `docker-compose.yml` para permitir el despliegue independiente de cada componente de infraestructura, tanto en desarrollo local como en instancias EC2 dedicadas (`ec2-apps`, `ec2-mq`, `ec2-kafka`).

## 4. Seguridad e identidad

- App Registration "DigitalFix" en Azure AD: `clientId`, `redirectUri`, `authority = https://login.microsoftonline.com/<TENANT_ID>/`.
- Frontend (MSAL Angular): protege rutas mediante guards y adjunta `Authorization: Bearer <access_token>` a cada request saliente mediante un interceptor.
- AWS API Gateway (HTTP API) con JWT Authorizer: `issuer = https://login.microsoftonline.com/<TENANT_ID>/v2.0`, `audience = api://<API_CLIENT_ID>`.
- BFF y microservicios (Spring Security / OAuth2 Resource Server): `JwtDecoder` con validadores explicitos de firma (JWKS del tenant), `exp`/`nbf`, issuer (v1 y v2) y audience (`clientId` o `api://clientId`). Autorizacion por rol con jerarquia: `SUPERADMIN` hereda `ADMIN`, `SUPERVISOR`, `TECNICO`, `CLIENTE` y `AUDITOR`.
- El rol de negocio se resuelve en ms-user (`GET /api/user/me`) y se guarda en cache 5 minutos. Una falla de ms-user no se guarda en cache.

Ningun servicio debe confiar en un JWT sin validar su firma, `issuer` y `audience`. La validacion de presencia del header, sin verificar estos claims, no se considera una implementacion valida.

Las credenciales y secretos (client secrets, cadenas de conexion, usuarios de base de datos) nunca se suben a los repositorios. En desarrollo local se gestionan mediante variables de entorno o archivos `.env` ignorados por Git; en AWS se gestionan mediante variables de entorno de la instancia o AWS Secrets Manager.

## 5. Mensajeria asincrona (RabbitMQ)

Directorio: `mq/`

Canal orientado al procesamiento asincrono de comandos de trabajo y tareas operativas desacopladas mediante colas y Dead Letter Exchanges (DLX).

Topologia de colas principales y DLQ:

| Cola principal | Proposito | DLQ | Binding direct | Binding topic |
|---|---|---|---|---|
| `q.cmd.email` | Email/push al cliente (asignada, tecnico en camino, cerrada). | `q.cmd.email.dlq` | `email.send` | `email.*` |
| `q.cmd.dispatch` | Ticket de despacho / orden de terreno al tecnico. | `q.cmd.dispatch.dlq` | `dispatch.ticket` | `dispatch.#` |
| `q.cmd.report` | Generacion de PDF (informe tecnico o certificado de trabajo). | `q.cmd.report.dlq` | `report.gen` | `report.*` |

Exchanges definidos:

- `cmd.direct` (direct): enrutamiento puntual mediante routing keys exactas.
- `cmd.topic` (topic): enrutamiento por patrones.
- `cmd.dead.dlx` (direct): enrutamiento de mensajes rechazados o no entregables hacia sus DLQ correspondientes.

Buenas practicas exigidas a los consumidores: envelope comun (`eventType`, `eventId`, `timestamp`, `traceId`, `data`), ACK/NACK explicitos, idempotencia en el procesamiento y metricas de tasa de DLQ.

Roles en la mensajeria:

| Rol | Componente | Detalle |
|---|---|---|
| Mensajeria centralizada | `ms-admin-queues` | **Unico servicio conectado a RabbitMQ.** Declara la topologia (`TopologiaRabbitConfig`, desde `app.rabbitmq`), publica los eventos que recibe por `POST /internal/v1/eventos/{flujo}` (espera el publisher confirm), consume cada cola con ACK manual y entrega el mensaje por HTTP al destino del flujo. Respuesta 4xx del destino: NACK y DLQ; 5xx o sin respuesta: reintenta hasta 3 veces (`x-retry-count`) y despues DLQ. Tambien expone la API de colas, exchanges, bindings y listeners (panel **Mensajeria**, SUPERADMIN) y protege `q.cmd.*` y `cmd.*` contra el borrado. |
| Productor | `ms-workorders` | Solo negocio: despues del commit entrega a ms-admin-queues los avisos de la OT (flujo `email` con el estado como subtipo, `dispatch` al asignar cuadrilla, `report` al cerrar). No conoce colas ni exchanges. |
| Destino | `ms-notify` | Solo negocio: recibe los mensajes en `/internal/v1/notificaciones/{email,despacho,informe}` y responde 2xx/4xx/5xx segun el resultado. |

En la plataforma centralizada el broker es un clúster de 2 nodos del `docker-compose.yml` raiz: `rabbitmq` (`rabbit@rabbitmq-node1`, al que conectan los microservicios) y `rabbitmq-node2` (`rabbit@rabbitmq-node2`):
- Clúster: peer discovery `classic_config` (`mq/rabbitmq-cluster.conf`) y Erlang cookie compartida (`RABBITMQ_ERLANG_COOKIE`). Verificación: `docker exec digitalfix-rabbitmq-node1 rabbitmqctl cluster_status`.
- Colas quorum: las 6 colas de la topologia se replican en ambos nodos. Con 2 nodos, si cae uno las colas se detienen hasta que vuelva (la mayoría es 2/2), pero no se pierden mensajes.
- Failover del cliente: ms-admin-queues (unico cliente AMQP) conecta con `RABBITMQ_ADDRESSES=rabbitmq-node1:5672,rabbitmq-node2:5672` y se reconecta al otro nodo si cae el suyo.
- AMQP 5672: solo dentro de `digitalfix-net`.
- Consola de administracion: publicada solo en `127.0.0.1:15672` (node1) y `127.0.0.1:15673` (node2). En la nube se abre por tunel SSH (`ssh -L 15672:localhost:15672 usuario@servidor`).
- Credenciales: `RABBITMQ_USERNAME` / `RABBITMQ_PASSWORD` del `.env`.

## 6. Streaming y auditoria (Apache Kafka)

Servicio en `docker-compose.yml`: `kafka` (`apache/kafka:3.9.0`, modo KRaft, puerto interno `kafka:9092`, host `127.0.0.1:9094`).

Flujo implementado en `main`:
- **Productor (`digitalfix-ms-workorders`)**: `OrdenTrabajoEventosListener` (`@TransactionalEventListener(phase = TransactionPhase.AFTER_COMMIT)`) invoca a `KafkaEventosProducer` (`config/KafkaProducerConfig.java` + `integration/kafka/KafkaEventosProducer.java`), el cual publica `WorkOrderKafkaEvent` en el tópico **`workorders.events`** usando `orderId` como partition key (`digitalfix.kafka.enabled=true` por defecto).
- **Consumidor (`digitalfix-ms-report`)**: `WorkOrderKafkaListener` (`@KafkaListener` sobre `workorders.events`, grupo `report-kpi-group`) procesa los eventos y actualiza los KPIs operacionales en tiempo real.

| Topico | Particiones | Replicas | Politica | Retencion | Productor / Consumidor | Proposito |
|---|---|---|---|---|---|---|
| `workorders.events` | 3 | 1 (local/VPS) | delete | 3-7 dias | Productor: `ms-workorders` / Consumidor: `ms-report` | Fuente de verdad de eventos de la orden de trabajo (`WORK_ORDER_CREATED`, `CREW_DISPATCH_ASSIGNED`, `WORK_ORDER_STATUS_CHANGED`). |
| `audit.timeline` | 3 | 1 | compact,delete | 14-30 dias | `ms-audit` | Historial de quien, que, cuando y desde donde. |
| `*.DLT` (por consumidor) | 3 | 1 | delete | 7-14 dias | Consumidores Kafka | Mensajes que fallaron tras N reintentos, con metadatos de error. |

## 7. Instrucciones de ejecucion de la infraestructura local

### Prerrequisitos

- Docker Engine 24.0 o superior.
- Docker Compose v2 o superior.
- Red local o puente Docker con soporte para nombres de contenedor.

### Despliegue Centralizado Completo (Toda la Plataforma)

Para levantar todos los microservicios, el broker RabbitMQ y el frontend con un solo comando (ideal para revisión docente y evaluación):

1. **Variables de entorno centralizadas**:
   - En la raíz de `digitalfix-infrastructure/` se dispone de un archivo `.env` configurado (y la plantilla `.env.example`).
   - Centraliza la conexión Oracle Autonomous, credenciales de Azure AD, puertos locales y nombres de red internos Docker.
   - Si no existe el archivo `.env`, créalo copiando `.env.example`:
     ```bash
     cp .env.example .env    # Linux / macOS
     copy .env.example .env  # Windows CMD / PowerShell
     ```

2. **Levantar toda la plataforma**:
   ```bash
   cd digitalfix-infrastructure
   docker compose up -d --build
   ```

3. **Verificación y logs**:
   ```bash
   docker compose ps
   docker compose logs -f
   ```

Contenedores que se levantan (red `digitalfix-net`):

| Contenedor | Puerto en el host | Puerto interno | Rol |
|---|---|---|---|
| `digitalfix-frontend` | `4200` | 4000 | Angular SSR |
| `digitalfix-bff-gateway` | `8090` | 8090 | Unica entrada al backend |
| `digitalfix-rabbitmq-node1` | `127.0.0.1:15672` (consola) | 5672 / 15672 | Broker, nodo 1 del clúster |
| `digitalfix-rabbitmq-node2` | `127.0.0.1:15673` (consola) | 5672 / 15672 | Broker, nodo 2 del clúster |
| `ms-login-service` | — | 8081 | Sesion y auditoria de accesos |
| `ms-user-service` | — | 8082 | Usuarios y roles |
| `ms-digitalfix-notify` | — | 8083 | Correos, despacho e informes (recibe de ms-admin-queues) |
| `ms-admin-queues` | — | 8084 | Mensajeria centralizada (RabbitMQ) |
| `ms-workorders-service` | — | 8080 | Ordenes de trabajo (productor) |
| `ms-catalog-service` | — | 8080 | Catalogo (en desarrollo) |

Los microservicios no publican puertos en el host (`expose` en vez de `ports`): solo se accede a ellos a traves del BFF.

Para mas detalles sobre puertos y contenedores, consulta [docs/contenedores.md](docs/contenedores.md). La matriz de funcionalidades del proyecto esta en [docs/matrizFuncionalidades.md](docs/matrizFuncionalidades.md).

### Despliegue de RabbitMQ

Desde el subdirectorio `mq/`:

```bash
cd mq
docker compose up -d
docker compose ps
docker compose logs -f
docker compose down
```

O desde la raiz del repositorio, indicando la ruta del archivo:

```bash
docker compose -f mq/docker-compose.yml up -d
docker compose -f mq/docker-compose.yml ps
docker compose -f mq/docker-compose.yml logs -f
docker compose -f mq/docker-compose.yml down
```

Acceso y puertos expuestos:

- Protocolo AMQP (microservicios): `localhost:5672`
- Consola de gestion web (Management UI): `http://localhost:15672`
  - Usuario: `digitalfix`
  - Contrasena: `digitalfix_pass`

### Despliegue de Kafka (proxima etapa)

```bash
cd kafka
docker compose up -d
```

### Despliegue de Apps (proxima etapa)

```bash
cd apps
docker compose up -d
```

## 8. Guia para desarrolladores

Esta seccion describe como preparar el entorno para desarrollar sobre los microservicios y el frontend del proyecto, dado que cada componente vive en su propio repositorio.

### 8.1 Requisitos previos generales

- Git.
- JDK 21 (requerido por Spring Boot 4.x en todos los microservicios).
- Apache Maven (o el wrapper `mvnw` incluido en cada microservicio).
- Node.js 20 LTS o superior y npm.
- Angular CLI (`npm install -g @angular/cli`).
- Docker Desktop (para levantar RabbitMQ, Kafka y bases de datos locales).
- Cliente de Oracle Database (driver JDBC) para los microservicios que persisten en Oracle: `ms-digitalfix-login`, `ms-digitalfix-workorders`, `ms-digitalfix-catalog`, `ms-digitalfix-report`, `ms-digitalfix-audit`.
- Cuenta de GitHub con acceso de colaborador a los ocho repositorios del proyecto.

### 8.2 Organizacion local de los repositorios

Se recomienda clonar todos los repositorios dentro de una misma carpeta de trabajo, manteniendo el nombre original de cada uno:

```bash
mkdir digitalfix && cd digitalfix

git clone https://github.com/Blacknight3648/digitalfix-frontend.git
git clone https://github.com/Blacknight3648/digitalfix-ms-login.git
git clone https://github.com/Blacknight3648/digitalfix-ms-user.git
git clone https://github.com/Blacknight3648/digitalfix-ms-workorders.git
git clone https://github.com/Blacknight3648/digitalfix-ms-notify.git
git clone https://github.com/SolgreyDuocUC/digitalfix-ms-catalog.git
git clone https://github.com/SolgreyDuocUC/digitalfix-ms-report.git
git clone https://github.com/SolgreyDuocUC/digitalfix-ms-audit.git
git clone https://github.com/SolgreyDuocUC/digitalfix-infrastructure.git
```

Esta estructura de carpetas planas (un directorio por repositorio) es la que mejor se adapta tanto a un workspace multi-root de Visual Studio Code como a la apertura de proyectos independientes en IntelliJ IDEA.

### 8.3 Desarrollo con Visual Studio Code

Visual Studio Code se utiliza principalmente para el desarrollo del frontend (`digitalfix-frontend`), aunque tambien puede usarse para editar cualquier microservicio.

1. Instalar las siguientes extensiones:
   - Extension Pack for Java (Microsoft).
   - Spring Boot Extension Pack (VMware/Microsoft).
   - Angular Language Service.
   - ESLint.
   - Docker.
   - GitHub Pull Requests and Issues.

2. Abrir un workspace multi-root que incluya los repositorios sobre los que se va a trabajar. En el menu `File > Add Folder to Workspace`, agregar cada carpeta de repositorio clonado y guardar el workspace como `digitalfix.code-workspace`. Esto permite ver y editar frontend y microservicios desde una sola ventana sin mezclar el control de versiones de cada repositorio (cada carpeta conserva su propio `.git`).

3. Para el frontend (`digitalfix-frontend`):

   ```bash
   cd digitalfix-frontend
   npm install
   ng serve
   ```

   La aplicacion queda disponible en `http://localhost:4200`. Verificar en el `environment.ts` del proyecto la configuracion de MSAL (`clientId`, `authority`, `redirectUri`) y la URL base del API Gateway o del BFF contra el que se debe apuntar en el entorno de desarrollo.

4. Para depurar un microservicio Spring Boot desde Visual Studio Code, usar la vista "Run and Debug" y crear una configuracion de tipo "Java" apuntando a la clase principal (`*Application.java`) del microservicio, o adjuntar el depurador a un proceso ya iniciado con `mvnw spring-boot:run -Dspring-boot.run.jvmArguments="-Xdebug -Xrunjdwp:transport=dt_socket,server=y,suspend=n,address=5005"`.

5. Configurar las variables de entorno o el archivo `application-local.yml` de cada microservicio antes de ejecutarlo (ver seccion 8.5).

### 8.4 Desarrollo con IntelliJ IDEA

IntelliJ IDEA se utiliza para el desarrollo de los microservicios Spring Boot. Cada microservicio se abre como un proyecto independiente, ya que se trata de repositorios separados sin un `pom.xml` padre comun.

1. Verificar que el JDK configurado en `File > Project Structure > SDKs` corresponda a JDK 17.
2. Abrir cada microservicio con `File > Open` seleccionando la carpeta raiz del repositorio clonado (la que contiene el `pom.xml`). IntelliJ detecta el proyecto Maven e importa las dependencias automaticamente.
3. Instalar el plugin de Lombok (`Settings > Plugins > Lombok`) y habilitar "Annotation Processing" en `Settings > Build, Execution, Deployment > Compiler > Annotation Processors`, requerido por los microservicios que usan Lombok.
4. Para trabajar simultaneamente en varios microservicios, abrir cada uno en una ventana distinta de IntelliJ (`File > Open` elige "New Window"), en vez de intentar importarlos como modulos de un unico proyecto.
5. Crear una configuracion de ejecucion (`Run/Debug Configurations`) de tipo "Spring Boot" por cada microservicio, indicando en la pestana "Environment variables" las variables descritas en la seccion 8.5.
6. Para los microservicios que integran RabbitMQ o Kafka, levantar primero la infraestructura correspondiente con Docker Compose (seccion 7) antes de iniciar el microservicio desde IntelliJ.
7. Si se requiere inspeccionar Oracle Database, instalar y configurar el plugin de bases de datos integrado de IntelliJ (`Database` tool window) con el driver Oracle y las credenciales del entorno de desarrollo.

### 8.5 Variables de entorno y configuracion por servicio

Cada microservicio define su propio `application.yml` o `application.properties`, con perfiles separados (por ejemplo `local`, `dev`, `prod`). Como minimo, cada microservicio backend requiere:

- `SPRING_PROFILES_ACTIVE`: perfil activo (`local` en el equipo del desarrollador).
- `AZURE_TENANT_ID` y `API_CLIENT_ID` (o el `issuer-uri` equivalente): usados por Spring Security para validar el JWT.
- Variables de conexion a Oracle (`DB_URL`, `DB_USER`, `DB_PASSWORD`) en los microservicios que persisten datos.
- `RABBITMQ_HOST`, `RABBITMQ_PORT`, `RABBITMQ_USER`, `RABBITMQ_PASSWORD` en los microservicios que publican o consumen colas (por defecto, los valores definidos en `mq/docker-compose.yml`: usuario `digitalfix`, contrasena `digitalfix_pass`, puerto `5672`).
- `KAFKA_BOOTSTRAP_SERVERS` en los microservicios consumidores de Kafka.

Ninguna de estas variables ni sus valores reales deben quedar hardcodeados en el codigo fuente ni subirse a los repositorios; el detalle exacto de cada una se documenta en el `README.md` propio de cada microservicio.

### 8.6 Puertos de los microservicios

Cada microservicio tiene un puerto unico en desarrollo local, para poder levantarlos todos a la vez sin conflictos. El puerto se fija con la variable `PORT` o `SERVER_PORT` del `.env` de cada repositorio. El `8080` no se asigna a ningun servicio en local porque suele estar ocupado por Apache/XAMPP.

| Componente | Puerto local | Variable | Notas |
|---|---|---|---|
| digitalfix-frontend | `4200` | - | `ng serve`. En Docker el contenedor escucha en `4000`. |
| digitalfix-ms-login | `8081` | `PORT` | Destino de `apiBaseUrl` en el `environment.ts` del frontend. |
| digitalfix-ms-user | `8082` | `PORT` | |
| digitalfix-ms-notify | `8083` | `PORT` | |
| digitalfix-ms-catalog | `8088` | `SERVER_PORT` | Docker Compose publica `8088` -> `8080` del contenedor. ms-workorders lo llama con `MS_CATALOG_URL`. |
| digitalfix-ms-admin-queues | `8084` | `PORT` | En Docker no se publica. |
| digitalfix-bff-gateway | `8090` | `SERVER_PORT` | Unico backend publicado en el host. |
| digitalfix-ms-workorders | `8085` | `SERVER_PORT` / `APP_PORT` | Docker Compose publica `8085` -> `8080` del contenedor. |
| digitalfix-ms-report | `8086` | - | Reservado (sin implementacion aun). |
| digitalfix-ms-audit | `8087` | - | Reservado (sin implementacion aun). |
| RabbitMQ | `5672` / `15672` | `RABBITMQ_PORT` | AMQP / consola de gestion (`mq/docker-compose.yml`). |

Al agregar un microservicio nuevo, tomar el siguiente puerto libre de esta tabla y actualizarla en el mismo Pull Request.

En AWS cada servicio corre en su propia EC2, por lo que los puertos de despliegue no necesitan ser unicos y pueden diferir de los locales: `ms-login` se publica en `8080` ([`deploy/ec2-frontend-login`](deploy/ec2-frontend-login/docker-compose.yml)) y `ms-workorders` en `8081` ([`deploy/ec2-workorders`](deploy/ec2-workorders/docker-compose.yml)).

### 8.7 Ejecucion local coordinada

Orden recomendado para levantar un entorno de desarrollo completo:

1. Levantar la infraestructura compartida necesaria (`mq/`, y cuando corresponda `kafka/`) desde este repositorio.
2. Levantar los microservicios de dominio desde IntelliJ IDEA o linea de comandos (`mvnw spring-boot:run`), en el orden que sus dependencias requieran (por ejemplo, servicios consumidores de eventos despues de que la infraestructura de mensajeria este disponible). Cada uno queda en el puerto indicado en la seccion 8.6.
3. Levantar el frontend con `ng serve` desde Visual Studio Code, apuntando su configuracion al API Gateway/BFF del entorno de desarrollo.

### 8.8 Control de versiones por repositorio

- Cada repositorio se sube con su propio `.gitignore` correspondiente a su tecnologia: Maven/Spring Boot en los microservicios, Node/Angular en el frontend. Solo debe versionarse codigo fuente y archivos de configuracion, nunca artefactos de build (`target/`, `dist/`, `node_modules/`) ni carpetas de IDE (`.idea/`, `.vscode/`).
- La rama `main` de cada repositorio esta protegida: no se permite push directo, unicamente integracion via Pull Request aprobado.

## 9. Metodologia de trabajo (Kanban + GitHub)

El equipo gestiona todo el desarrollo del proyecto semestral con Kanban sobre GitHub y GitHub Projects. El detalle completo del flujo esta en la guia entregada por la asignatura; a continuacion se resumen los puntos que todo integrante debe respetar sin excepcion.

### 9.1 Tablero unico

- Existe un unico GitHub Project (tablero Kanban) para todo el equipo, que enlaza los ocho repositorios del proyecto (frontend, microservicios de dominio y este repositorio de infraestructura).
- El tablero usa un campo personalizado "Servicio" para clasificar cada tarjeta segun el repositorio al que pertenece: `Frontend`, `MS-Login`, `MS-User`, `MS-Workorders`, `MS-Catalog`, `MS-Notify`, `MS-Report`, `MS-Audit`, `Infra`.
- Columnas: `Backlog`, `To Do`, `In Progress`, `In Review`, `Done`. Limite recomendado de trabajo en curso: 1-2 tarjetas en `In Progress` por integrante.
- El tablero es la fuente de verdad del avance del proyecto; no reemplaza a informes de avance separados.

### 9.2 Issues

- Cada tarjeta del tablero corresponde a un Issue de GitHub, nunca a texto suelto.
- Todo Issue debe tener: titulo claro y accionable, descripcion con criterio de aceptacion, etiqueta (`feature`, `bug`, `doc`, `chore`), responsable asignado y, si corresponde, milestone.

### 9.3 Ramas y commits

- Una rama por tarea/issue: `feature/nombre-corto`, `fix/nombre-corto`. Nunca trabajar directo sobre `main`.
- Commits descriptivos en presente, siguiendo la convencion Conventional Commits: `feat:`, `fix:`, `docs:`, `refactor:`, `test:`.

### 9.4 Pull Requests

- Todo Pull Request debe referenciar el Issue relacionado (`Closes #12`) para que la tarjeta se mueva automaticamente a `Done` al hacer merge.
- Debe ser revisado y aprobado por al menos un integrante distinto al autor antes de integrarse.
- Sin Pull Request aprobado no hay integracion a `main`.

### 9.5 Cambios que afectan a mas de un repositorio

- Cuando un cambio afecta a mas de un servicio (por ejemplo, un cambio de contrato de API entre un microservicio y el frontend, o un cambio en la topologia de `mq/`/`kafka/` que este repositorio expone), debe reflejarse con Pull Requests coordinados en cada repositorio afectado, referenciando el mismo Issue o milestone comun.
- Para referenciar un Issue de otro repositorio se usa la sintaxis `organizacion/repositorio#numero_issue` (por ejemplo, `Blacknight3648/digitalfix-ms-workorders#12`).
- La descripcion del Pull Request debe indicar explicitamente si el cambio requiere actualizar otro microservicio o el frontend, para evitar integrar cambios incompletos.

## 10. Estandares operativos

- Seguridad de credenciales: no almacenar secretos productivos en ningun repositorio. En entornos productivos (AWS EC2) las credenciales se suministran mediante variables de entorno del sistema o AWS Secrets Manager.
- Segregacion de despliegue: la separacion en carpetas (`apps`, `kafka`, `mq`) permite desplegar cada componente de manera independiente en instancias EC2 especificas (`ec2-apps`, `ec2-kafka`, `ec2-mq`) o en un entorno de  Desarrpolladores: DUOC UC
desarrollo local consolidado.
- Red interna: todo nuevo contenedor o servicio agregado debe asociarse explicitamente a la red `digitalfix-net` para garantizar la resolucion DNS y conectividad entre microservicios y brokers.
- Trazabilidad: todo Pull Request mergeado debe estar vinculado a un Issue, verificable directamente en GitHub; no se aceptan cierres manuales de tarjetas sin codigo asociado.
