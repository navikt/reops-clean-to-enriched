# reops-clean-to-enriched
Kafka-konsument som beriker webanalyse-hendelser — bot-filtrering, GeoIP-landsoppslag, User-Agent-parsing (nettleser/OS/enhet), cookiefri sesjonsfingeravtrykk, URL-normalisering, språknormalisering og hendelsesdatatyping.

Produserer berikede hendelser til Kafka og lagrer sesjons- og nettsteddata i PostgreSQL (brukt av Umami).

## Kafka-topics

| Leser                         | Skriver                       | Retry/DLT (via beans)                             |
|-------------------------------|-------------------------------|---------------------------------------------------|
| team-researchops.analytics-clean | team-researchops.analytics-enriched, team-researchops.analytics-website | analytics-clean-retry, analytics-clean-dlt |

## Arkitektur

```
analytics-clean (Kafka)
        │
        ▼
  EventEnrichment
   ├── IPtoASN-oppslag → land
  ├── User-Agent-parsing → nettleser / OS / enhet
  ├── Sesjons-ID (deterministisk hash: website + hostname + IP + UA + måned + salt)
  ├── Besøks-ID (deterministisk hash: sesjon + time)
  ├── URL-normalisering (path + query, ingen host)
  ├── Språknormalisering (f.eks. "nb-NO" → "nb")
  └── Hendelsesdatatyping (string / number)
        │
        ├──▶ analytics-enriched (Kafka) — berikede hendelser
        ├──▶ analytics-website (Kafka) — nettstedsoppslag
        └──▶ PostgreSQL — sessions + website-tabeller (Caffeine-cache foran)
```

### Sesjonshåndtering
- Sesjon-ID genereres deterministisk (ingen cookies) og roteres månedlig
- Besøks-ID roteres per time (speiler Umamis logikk)
- `SessionService` sjekker Caffeine-cache → DB før ny sesjon lagres
- `identify`-hendelser lagres som `session_data` (ikke `event_data`)

### Nettstedshåndtering
- Nettsteder cachet i minnet (Caffeine) med kort TTL
- Sikret REST-endepunkt for administrasjon: `WebsiteManagementController` under
  `/api/manage/websites` (Azure AD OBO + Team Catalog-eierskap). Se
  [`docs/website-management.md`](docs/website-management.md) for API, konfigurasjon og
  utrullingsnotater.
- Den gamle statiske UI-en og de uautentiserte `/api/websites`-endepunktene er fjernet.

## Forutsetninger
- Java 25
- GraalVM (for native image-bygg)
- Docker (for lokal kjøring av avhengigheter)

## Bygg
```bash
./gradlew build
```

Native image (krever GraalVM):
```bash
./gradlew nativeCompile
```

## Kjør lokalt
1. Start avhengighetene via docker-compose i `reops-event-proxy`-prosjektet (under `.compose`)
2. Kjør med `local`-profilen (deaktiverer Kafka SSL):
   ```bash
   ./gradlew bootRun -Dspring-boot.run.profiles=local
   ```

## Teknisk stack
- Spring Boot 4 / Kotlin
- Spring Kafka (konsument med retry + DLT)
- Spring Data JPA + PostgreSQL 18 (NAIS Cloud SQL)
- Flyway (DB-migrasjoner)
- Caffeine (in-memory cache)
- IPtoASN country data (PDDL; fetched on every build, local IPv4/IPv6 lookup)
- GraalVM Native Image
- NAIS (Kubernetes, Aiven Kafka, autoskalering basert på Kafka-lag)

## Country data

Country datasets are downloaded fresh during each image build and bundled in the
application image, not committed to Git. The daily `Refresh` rebuilds without cache,
so dev and prod get new country data every day. No runtime download or dashboard
attribution is required. See [country enrichment](docs/ip-country.md) and
[third-party data notices](src/main/resources/THIRD-PARTY-NOTICES.md).

## Deployments

The workflows call shared workflows in [navikt/reops-workflows](https://github.com/navikt/reops-workflows).

| Workflow | Trigger | Behaviour |
|---|---|---|
| `CI` | Pull requests | Build and test. |
| `Release` | Push to `main` | CI, build the image once, deploy it to dev and then prod, and tag the commit as `release-*` with the image reference as tag message. |
| `Refresh` | Daily at 03:37 UTC, or manually | Rebuild the newest `release-*` tag with fresh base images, fresh country data and no build cache, and deploy it to dev and then prod. Creates no tag. Does nothing until the first release. |
| `Roll back` | Manually, with a `release-*` tag | Deploy the image recorded in the tag to dev and prod, and create a new release tag so refresh keeps the rolled-back code. |
| `Deploy to test` | Manually, choose the branch in "Use workflow from" | CI, build and deploy to the test app (`reops-clean-to-enriched-test`). |

Dev and prod only get code from `main`. Release, refresh and rollback share one
concurrency group, so they run one at a time in order and are never cancelled.
A rollback lasts until the next merge to `main`, so revert the change in `main` as well.
