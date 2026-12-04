# Clúster Apache Kafka (3 Zookeeper + 3 Brokers + Kafka UI)

Este directorio levanta de forma aislada el clúster completo de Kafka para demostración y pruebas de alta disponibilidad, sin afectar el `docker-compose.yml` principal de desarrollo.

## Qué incluye
- **3 nodos Zookeeper** (`zookeeper-1`, `zookeeper-2`, `zookeeper-3`) para coordinación y quórum del clúster.
- **3 brokers Kafka** (`kafka-1`, `kafka-2`, `kafka-3`) con `KAFKA_DEFAULT_REPLICATION_FACTOR=3`, `KAFKA_MIN_INSYNC_REPLICAS=2` y `KAFKA_LOG_RETENTION_HOURS=168` (7 días).
- **2 tópicos creados automáticamente** (`kafka-init`) con **3 particiones** y **factor de replicación 3**:
  - `workorders.events`
  - `audit.timeline`
- **Kafka UI** en [http://localhost:8088](http://localhost:8088) para administrar brokers, tópicos, particiones, mensajes, consumer groups, offsets y lag.

## Levantar y verificar

```powershell
cd "C:\Users\GAMER\Desktop\Proyectos Semestrales\DigitalFix\digitalfix-infrastructure\kafka"
docker compose up -d
```

Verificar estado de tópicos, particiones y réplicas (ISR):

```powershell
docker exec digitalfix-kafka-1 kafka-topics --bootstrap-server kafka-1:9092 --describe
```

Ver consumer groups, offsets y lag por CLI:

```powershell
docker exec digitalfix-kafka-1 kafka-consumer-groups --bootstrap-server kafka-1:9092 --all-groups --describe
```

Probar tolerancia a fallos (detener un broker y verificar que los tópicos siguen operando):

```powershell
docker stop digitalfix-kafka-2
docker exec digitalfix-kafka-1 kafka-topics --bootstrap-server kafka-1:9092 --describe
docker start digitalfix-kafka-2
```

Apagar el clúster al terminar:

```powershell
docker compose down
```

