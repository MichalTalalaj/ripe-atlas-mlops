# RIPE Atlas Network Degradation Early Warning System

System monitorowania i wczesnego wykrywania degradacji jakości połączeń sieciowych (wzrostu jittera oraz utraty pakietów) na podstawie globalnych pomiarów z sond **RIPE Atlas**.

## Architektura Systemu

    [RIPE Atlas REST API]
            │ (curl + jq + awk)
            ▼
    [UNIX CLI Ingestion] ──► cron + flock (co godzinę)
            │
            ▼
    [PostgreSQL Data Warehouse]
      ├── raw.ping_measurements        (V1: surowe pomiary z deduplikacją)
      ├── staging.ping_cleaned         (V2: wyliczenie jitter_ms i packet_loss_pct)
      └── analytics.ml_network_degradation (V3: agregaty per sonda + target is_degraded)
            │
            ├──► [DVC] (wersjonowanie zbiorów treningowych .parquet)
            ▼
    [CatBoost Training & MLflow] (śledzenie eksperymentów i rejestr modeli)

## Podział zadań: UNIX CLI vs. Hurtownia Danych (Stage 1)
* **Poziom OS / UNIX CLI (`curl`, `jq`, `awk`, `cron`, `flock`):** Strumieniowe pobieranie zagnieżdżonych JSON-ów z API RIPE Atlas, odrzucanie niekompletnych pomiarów (`rtt <= 0` lub brak odpowiedzi) oraz spłaszczanie do lekkiego CSV przed wejściem do bazy. Pozwala to uniknąć obciążania silnika bazy danych parsowaniem surowego tekstu.
* **Hurtownia Danych (`PostgreSQL`):** Relacyjne przechowywanie historii pomiarów, wymuszanie unikalności kluczy pomiarowych, liczenie okien i percentyli historycznych dla dziesiątek tysięcy unikalnych sond (`PERCENTILE_CONT` per `prb_id`) oraz udostępnianie spójnego widoku analitycznego dla modeli ML.

## Szybkie uruchomienie (Reproducible Environment)

1. Skopiuj plik konfiguracyjny:
   cp .env.example .env

2. Uruchom kontenery (`PostgreSQL`, `MLflow`, `ETL Worker`):
   docker-compose up -d --build

3. Uruchom ręcznie pełny przepływ danych i trening bazowego modelu:
   docker exec ripe_etl /app/scripts/01_fetch_ripe.sh
   docker exec ripe_etl /app/scripts/02_load_to_pg.sh
   docker exec ripe_etl /app/scripts/03_run_transforms.sh
   docker exec ripe_etl /app/scripts/04_export_dataset.sh
   docker exec ripe_etl python3 /app/src/train_baseline.py

4. Panel **MLflow UI** dostępny jest pod adresem: `http://localhost:5000`
